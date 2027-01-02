#!/usr/bin/env python3
"""Directory = ownership, and dependencies point downwards. Rules: scripts/architecture_rules.json.

Checks the tree: file placement, workflow-named files, duplicate file names per target, unique
top-level type names, reverse dependencies between areas (ratcheted by scripts/architecture_baseline.json),
skipped or reversed layers inside an area (UI -> State -> Logic -> Storage; skipping a layer counts
only for types that do work, i.e. classes, actors, protocols and structs or enums named like a service
(...Service, ...Store, ...Loader, see BEHAVIOUR_SUFFIXES); other structs and enums may be passed up; ratcheted by
scripts/architecture_layer_baseline.json), folders that take no new file, the governance deadline, and that the check itself still
sees what it is meant to see.
With --base-ref it also refuses rule or baseline loosening compared with that ref. CI runs the
copy of this script found on the base branch, so a PR cannot relax the check applied to itself.

Dependency detection is by name, an approximation. It does NOT see:
  - calls to extension methods, free functions or global constants declared in another layer;
  - calls forwarded through SpinLabAppState or an <Area>AppContext protocol, or through any other
    protocol or closure handed in from outside (only the type names written in a file count);
  - a layer mix inside one folder (a folder has one layer; files are not classified one by one);
and a nested type or generic parameter sharing a top-level type's name can be a false positive.
"""
import argparse
import datetime
import json
import os
import re
import subprocess
import sys

RULES = "scripts/architecture_rules.json"
BASELINE = "scripts/architecture_baseline.json"
LAYER_BASELINE = "scripts/architecture_layer_baseline.json"
SHARED = "shared"
APPROVAL_LABEL = "architecture-approved"
WATCHED = (RULES, BASELINE, LAYER_BASELINE, "scripts/check_architecture.py", ".github/workflows/architecture-guard.yml",
           "Package.swift")
VERB = r"(?:Ingest|Build|Analyze|Extract|Save|Load)?"
IDENT = re.compile(r"(?<![\w$#])`?([A-Za-z_]\w*)`?")
# A skipped layer counts only for types that do work: classes, actors and protocols, and structs or
# enums whose name says they are a service, store or entry point. Other structs and enums of a lower
# layer are data and may be passed up through the layers.
BEHAVIOUR_KINDS = {"class", "actor", "protocol"}
BEHAVIOUR_SUFFIXES = ("Service", "Store", "Resolver", "Loader", "Parser", "Coordinator", "Manager", "Scanner",
                      "Writer", "Reader", "Importer", "Exporter")
ALIAS = re.compile(r"\s*=\s*`?([A-Za-z_]\w*)`?")
DECL = re.compile(r"(?<![\w.])(class|struct|enum|protocol|actor|typealias)\s+`?([A-Za-z_]\w*)`?")


def strip_code(text):
    """Blank comments and string literals, keeping the code inside \\( ) interpolations."""
    out, i, n = [], 0, len(text)

    def scan_string(i, hashes, quote):
        close = quote + "#" * hashes
        escape = "\\" + "#" * hashes
        while i < n:
            if text.startswith(close, i):
                return i + len(close)
            if text.startswith(escape, i):
                j = i + len(escape)
                if j < n and text[j] == "(":
                    out.append(" ")
                    i = scan_code(j + 1, True)
                    out.append(" ")
                    continue
                i = j + 1
                continue
            if text[i] == "\n":
                out.append("\n")
            i += 1
        return n

    def scan_code(i, in_interpolation):
        depth = 0
        while i < n:
            c = text[i]
            if text.startswith("//", i):
                end = text.find("\n", i)
                i = n if end < 0 else end
                continue
            if text.startswith("/*", i):
                level, i = 1, i + 2
                while i < n and level:
                    if text.startswith("/*", i):
                        level, i = level + 1, i + 2
                    elif text.startswith("*/", i):
                        level, i = level - 1, i + 2
                    else:
                        if text[i] == "\n":
                            out.append("\n")
                        i += 1
                continue
            m = re.compile(r'(#*)("""|")').match(text, i)
            if m:
                out.append('""')
                i = scan_string(m.end(), len(m.group(1)), m.group(2))
                continue
            if in_interpolation:
                if c == "(":
                    depth += 1
                elif c == ")":
                    if depth == 0:
                        return i + 1
                    depth -= 1
            out.append(c)
            i += 1
        return n

    scan_code(0, False)
    return "".join(out)


def top_level_types(code):
    """Return (shared, file_private, brace_balance, kinds) for declarations at brace depth 0.

    kinds maps each name to class/struct/enum/protocol/actor, or to ('typealias', aliased name)."""
    shared, private, depth, pos, kinds = [], [], 0, 0, {}
    for m in DECL.finditer(code):
        chunk = code[pos:m.start()]
        depth += chunk.count("{") - chunk.count("}")
        pos = m.start()
        if depth != 0:
            continue
        head = code[max(code.rfind(c, 0, m.start()) for c in "\n;}{") + 1:m.start()]
        (private if re.search(r"\b(private|fileprivate)\b", head) else shared).append(m.group(2))
        alias = ALIAS.match(code, m.end()) if m.group(1) == "typealias" else None
        kinds[m.group(2)] = ("typealias", alias.group(1) if alias else None) if m.group(1) == "typealias" else m.group(1)
    chunk = code[pos:]
    return shared, private, depth + chunk.count("{") - chunk.count("}"), kinds


def referenced_names(code, modules):
    names = set()
    for m in IDENT.finditer(code):
        start = m.start()
        if start and code[start - 1] == ".":
            # `value.Name` is a member, not a type use; `Module.Name` is a type use.
            qualifier = re.search(r"(\w+)\.$", code[max(0, start - 80):start])
            if not qualifier or qualifier.group(1) not in modules:
                continue
        names.add(m.group(1))
    return names


def swift_files(root, source_root):
    found = []
    for directory, dirs, files in os.walk(os.path.join(root, source_root)):
        dirs[:] = sorted(d for d in dirs if not d.startswith("."))
        for name in sorted(files):
            if name.endswith(".swift"):
                found.append(os.path.relpath(os.path.join(directory, name), root).replace(os.sep, "/"))
    return found


def classify(rules, path):
    """Return (layer, directory relative to the layer root) or None."""
    for layer in rules["layers"]:
        for base in layer["roots"]:
            if path.startswith(base + "/"):
                return layer, os.path.dirname(path[len(base) + 1:])
    return None


def workflow_of(rules, filename):
    # Longest name first so that no workflow name can shadow a longer one.
    for workflow in sorted(rules["workflows"], key=len, reverse=True):
        if re.match(VERB + re.escape(workflow) + r"(?=[A-Z+.]|$)", filename):
            return workflow
    return None


def sublayer_of(layer, rel):
    """Return the in-area layer of a folder ('UI', 'State', 'Logic', 'Storage' or SHARED), or None."""
    if "sublayers" not in layer:
        return None
    parts = rel.split("/") if rel else []
    if len(parts) > 2 and parts[0] == "Workflows":
        rel = "/".join(parts[2:])
        table, shared = layer.get("workflow_sublayers", {}), {}
    else:
        table, shared = layer["sublayers"], layer.get("shared_dirs", {})
    return SHARED if rel in shared else table.get(rel)


def check_sublayer_rules(rules, errors):
    """Every folder of a layered area has exactly one in-area layer; shared folders give a reason."""
    order = rules.get("in_area_layers")
    if order is None:
        return
    for layer in rules["layers"]:
        name = layer["name"]
        if ("sublayers" in layer) == bool(str(layer.get("unlayered_reason", "")).strip()):
            errors.append(f"{RULES}: {name} needs either 'sublayers' (each folder's layer: {', '.join(order)}) "
                          "or an 'unlayered_reason' saying why the area has no UI/State/Logic/Storage layers.")
        if "sublayers" not in layer:
            continue
        for table, folders, shared in (("sublayers", layer["subdirs"], layer.get("shared_dirs", {})),
                                       ("workflow_sublayers", layer.get("workflow_subdirs", []), {})):
            declared = layer.get(table, {})
            for folder in folders:
                if (folder in declared) == (folder in shared):
                    errors.append(f"{RULES}: {name} folder '{folder or '.'}' needs exactly one in-area layer: "
                                  f"add it to '{table}' as one of {', '.join(order)}, or to 'shared_dirs' "
                                  "with the reason it fits no layer.")
            for folder, value in declared.items():
                if folder not in folders:
                    errors.append(f"{RULES}: {name} '{table}' names '{folder}', which is not an allowed folder.")
                if value not in order:
                    errors.append(f"{RULES}: {name} folder '{folder}' has unknown layer '{value}'; "
                                  f"use one of {', '.join(order)}.")
            for folder, reason in shared.items():
                if folder not in folders:
                    errors.append(f"{RULES}: {name} 'shared_dirs' names '{folder}', which is not an allowed folder.")
                if not str(reason).strip():
                    errors.append(f"{RULES}: {name} shared folder '{folder}' needs a reason.")


def check_placement(rules, files, errors):
    exceptions = {e["path"]: e for e in rules["exceptions"]}
    used_exceptions, used_dirs, layer_counts, used_workflows = set(), set(), {}, set()
    classified = {}

    def violation(path, message):
        if path in exceptions:
            used_exceptions.add(path)
        else:
            errors.append(f"{path}: {message}")

    for path in files:
        found = classify(rules, path)
        if not found:
            violation(path, "is not inside any layer. Move it into the folder of the area that owns it "
                            "(see 'layers' in " + RULES + ").")
            continue
        layer, rel = found
        name = layer["name"]
        classified[path] = layer
        layer_counts[name] = layer_counts.get(name, 0) + 1
        parts = rel.split("/") if rel else []
        bad = [p for p in parts if p in rules["forbidden_dir_names"]]
        if bad:
            violation(path, f"'{bad[0]}/' is a forbidden catch-all or retired folder. Put the file in the "
                            "owning area's UI/State/Logic/Storage folder.")
        allowed = layer["subdirs"]
        match = rel if rel in allowed else None
        workflow_dir = parts[1] if len(parts) > 2 and parts[0] == "Workflows" else None
        if match is None and workflow_dir in rules["workflows"] and "/".join(parts[2:]) in layer.get("workflow_subdirs", []):
            match = rel
        if match is None:
            violation(path, f"folder '{rel or '.'}' is not allowed in {name}. Use one of: "
                            f"{', '.join(d or '.' for d in allowed)}; a lasting new folder goes into {RULES}."
                            + "".join(f" {closed['instead']}" for closed in rules.get("closed_folders", []) if layer["name"] in closed["folder"].split("/")))
        else:
            used_dirs.add((name, match))
        if workflow_dir:
            used_workflows.add(workflow_dir)
        if name in rules["workflow_named_layers"] and (not parts or parts[0] not in rules["workflow_name_exempt_dirs"]):
            workflow = workflow_of(rules, os.path.basename(path)[:-len(".swift")])
            if workflow and workflow_dir != workflow:
                violation(path, f"is named after the {workflow} workflow, so it belongs in "
                                f"Workflows/{workflow}/ (or rename it if it is shared).")

    # Self-check: a rule that matches nothing means the check no longer sees what it guards.
    for layer in rules["layers"]:
        if not layer_counts.get(layer["name"]):
            errors.append(f"self-check: layer {layer['name']} matched no Swift file; fix its roots in {RULES}.")
        for directory in layer["subdirs"]:
            if layer_counts.get(layer["name"]) and (layer["name"], directory) not in used_dirs:
                errors.append(f"self-check: {layer['name']} folder '{directory or '.'}' is allowed but empty; "
                              f"remove it from {RULES}.")
    for workflow in rules["workflows"]:
        if workflow not in used_workflows:
            errors.append(f"self-check: workflow {workflow} has no files under Workflows/; remove it from {RULES}.")
    for path in exceptions:
        if path not in used_exceptions:
            errors.append(f"{RULES}: exception for {path} is no longer needed; remove it.")
        if not exceptions[path].get("reason"):
            errors.append(f"{RULES}: exception for {path} needs a reason.")

    seen = {}
    for path in files:
        key = ("/".join(path.split("/")[:2]), os.path.basename(path).lower())
        if key in seen:
            errors.append(f"{path}: same file name as {seen[key]} in one target; rename one.")
        seen.setdefault(key, path)
    return classified


def dependencies(rules, root, classified, errors):
    """Return ({(from_layer, to_layer, type): [files]} for every dependency that points upwards,
    {(area, from_sublayer, to_sublayer, type): [files]} for every skipped or reversed layer inside an area)."""
    modules = {"SpinLabApp", *rules["modules"]}
    sources, declared, kinds = {}, {}, {}
    for path, layer in classified.items():
        with open(os.path.join(root, path), encoding="utf-8") as handle:
            code = strip_code(handle.read())
        shared, private, balance, file_kinds = top_level_types(code)
        if balance:
            errors.append(f"self-check: {path}: braces do not balance after stripping comments and strings "
                          "(#if branches that split a brace, or a construct the scanner cannot read).")
        sources[path] = (layer, code, set(private), sublayer_of(layer, classify(rules, path)[1]))
        for name in shared:
            if name in declared:
                errors.append(f"{path}: top-level type {name} is already declared in {declared[name][0]}; "
                              "top-level type names are unique repository-wide. Rename one or nest it.")
            else:
                declared[name] = (path, layer)
                kinds[name] = file_kinds[name]
    if not declared:
        errors.append("self-check: no top-level type declaration found.")
    found, inside = {}, {}
    for path, (layer, code, private, sub) in sources.items():
        references = referenced_names(code, modules) - private
        # Workflow Logic must consume input values even when the store lives in
        # another area or in a shared folder exempt from the sublayer check.
        if re.search(r"/Workbench/Workflows/[^/]+/Logic/", path):
            for name in sorted(references):
                if (name[0].isupper() and name.endswith("WorkspaceStore")) or name in {
                        "WorkbenchFeatureStore", "SpinLabAppState"}:
                    errors.append(f"{path}: workflow Logic references {name}. Pass explicit inputs "
                                  "and keep page and run state in the caller (specs/02_STRUCTURE.md §3).")
        for name in references:
            if name not in declared:
                continue
            target = declared[name][1]
            if target["name"] != layer["name"]:
                if target["rank"] >= layer["rank"]:
                    found.setdefault((layer["name"], target["name"], name), []).append(path)
            elif sub and in_area_violation(rules, layer, sub, sources[declared[name][0]][3],
                                           does_work(kinds, name)):
                inside.setdefault((layer["name"], sub, sources[declared[name][0]][3], name), []).append(path)
    return found, inside


def does_work(kinds, name):
    """True for a class, actor or protocol, or a struct or enum named like a service (BEHAVIOUR_SUFFIXES).

    A top-level typealias is followed to the aliased type; either name may carry the suffix."""
    names, kind = [name], kinds.get(name)
    while isinstance(kind, tuple) and kind[1] in kinds and kind[1] not in names:
        names.append(kind[1])
        kind = kinds[kind[1]]
    return kind in BEHAVIOUR_KINDS or any(n.endswith(BEHAVIOUR_SUFFIXES) for n in names)


def area_order(rules, layer):
    """The in-area layers this area actually has, top first: a skip is measured over these."""
    present = {*layer.get("sublayers", {}).values(), *layer.get("workflow_sublayers", {}).values()}
    return [name for name in rules.get("in_area_layers", []) if name in present]


def in_area_violation(rules, layer, source, target, works):
    """'reverse', 'skip' or None for a use of a `target`-layer type from a `source`-layer file.

    Any use of a higher layer is a reverse dependency. Skipping a lower layer counts only for a type that
    does work (`works`, see does_work); other structs and enums are data and may be passed up."""
    if not target or target == source or target == SHARED:
        return None
    if source == SHARED:
        return "reverse"  # a shared folder sits below every layer of its area
    order = area_order(rules, layer)
    i, j = order.index(source), order.index(target)
    if j < i:
        return "reverse"
    return "skip" if j > i + 1 and works else None


def load_baseline(data):
    return {(e["from"], e["to"], e["type"]) for e in data["reverse_dependencies"]}


def load_layer_baseline(data):
    return {(e["area"], e["from"], e["to"], e["type"]) for e in data["in_area_dependencies"]}


def read_layer_baseline(root):
    path = os.path.join(root, LAYER_BASELINE)
    if not os.path.exists(path):
        return set()
    with open(path, encoding="utf-8") as handle:
        return load_layer_baseline(json.load(handle))


def write_layer_baseline(root, keep):
    rows = [json.dumps({"area": a, "from": f, "to": t, "type": n}) for a, f, t, n in sorted(keep)]
    with open(os.path.join(root, LAYER_BASELINE), "w", encoding="utf-8") as handle:
        handle.write('{"in_area_dependencies": [\n' + ",\n".join("  " + r for r in rows) + "\n]}\n")


def check_closed_folders(root, rules, files, errors):
    """A folder that takes no new file: every file in it is listed, and one listed with a number of lines may only shrink."""
    folders = [closed["folder"] for closed in rules.get("closed_folders", [])]
    errors += [f"{RULES}: closed_folders names {folder} twice." for folder in sorted(set(folders)) if folders.count(folder) > 1]
    for closed in rules.get("closed_folders", []):
        folder, listed = closed["folder"], closed["files"]
        found = {path[len(folder):]: path for path in files if path.startswith(folder)}
        for name, path in found.items():
            if name not in listed:
                errors.append(f"{path}: {folder} takes no new file. {closed['instead']}")
            elif listed[name] is not None:
                with open(os.path.join(root, path), encoding="utf-8") as handle:
                    lines = sum(1 for _ in handle)
                if lines > listed[name]:
                    errors.append(f"{path}: {lines} lines, and it may only shrink from {listed[name]}. {closed['instead']}")
        for name in sorted(set(listed) - set(found)):
            errors.append(f"{RULES}: {folder}{name} no longer exists; remove it from 'closed_folders'.")


def loosened_folders(old, rules):
    """Which closed folders let in more than before."""
    now = {closed["folder"]: closed["files"] for closed in rules.get("closed_folders", [])}
    out = []
    for closed in old.get("closed_folders", []):
        folder, files = closed["folder"], now.get(closed["folder"])
        if files is None or any(name not in closed["files"] or (closed["files"][name] is not None and (lines is None or lines > closed["files"][name]))
                                for name, lines in files.items()):
            out.append(f"closed_folders ({folder})")
    return out


def check_tree(root, rules):
    errors = []
    files = swift_files(root, rules["source_root"])
    if not files:
        return [f"self-check: no Swift file under {rules['source_root']}/."], {}, {}, set()
    check_sublayer_rules(rules, errors)
    classified = check_placement(rules, files, errors)
    check_closed_folders(root, rules, files, errors)
    found, inside = dependencies(rules, root, classified, errors)
    return errors, found, inside, set(classified)


def check_governance(root, rules, baseline, files, today, errors):
    deadline = datetime.date.fromisoformat(rules["governance_deadline"])
    if not rules["governance_complete"]:
        if today > deadline:
            errors.append(f"governance deadline {deadline} has passed and governance is not complete: "
                          "finish issue #324 (empty the baseline, extract the modules).")
        return
    if baseline:
        errors.append("governance_complete is true but the reverse-dependency baseline is not empty.")
    if rules["exceptions"]:
        errors.append("governance_complete is true but the rules still list exceptions; move those files instead.")
    package = os.path.join(root, "Package.swift")
    text = strip_package_comments(open(package, encoding="utf-8").read()) if os.path.exists(package) else ""
    for module in rules["modules"]:
        if not re.search(r"\.target\(\s*name:\s*\"" + module + r"\"", text):
            errors.append(f"governance_complete is true but Package.swift has no target {module}.")
        if not any(f.startswith(f"{rules['source_root']}/{module}/") for f in files):
            errors.append(f"governance_complete is true but {rules['source_root']}/{module}/ has no source.")


def strip_package_comments(text):
    return re.sub(r"(?m)^\s*//.*$", "", text)


def git(root, *args):
    return subprocess.run(["git", "-C", root, *args], capture_output=True, text=True)


def structure(rules):
    return {
        "layer order or roots": [(l["name"], l["rank"], l["roots"]) for l in rules["layers"]],
        "source_root": rules["source_root"],
        "modules": rules["modules"],
        "required_check": rules["required_check"],
        "workflow_named_layers": rules["workflow_named_layers"],
        "in-area layer order": rules.get("in_area_layers"),
    }


def sublayer_assignments(rules):
    """{(area, table, folder): layer} for every folder that has an in-area layer (SHARED included)."""
    out = {}
    for layer in rules["layers"]:
        out[(layer["name"], "area", "")] = "layered" if "sublayers" in layer else "unlayered"
        for table in ("sublayers", "workflow_sublayers"):
            for folder, value in layer.get(table, {}).items():
                out[(layer["name"], table, folder)] = value
        for folder in layer.get("shared_dirs", {}):
            out[(layer["name"], "sublayers", folder)] = SHARED
    return out


def compare_with_base(root, base_ref, rules, baseline, layer_baseline, labels, errors):
    """Refuse loosening relative to base_ref. Returns the watched files changed by this branch."""
    if git(root, "rev-parse", "--verify", "--quiet", base_ref + "^{commit}").returncode:
        errors.append(f"cannot read base ref {base_ref}.")
        return []
    diff = git(root, "diff", "--name-only", base_ref + "...HEAD", "--", *WATCHED)
    changed = diff.stdout.split() if not diff.returncode else list(WATCHED)
    present = git(root, "ls-tree", "--name-only", base_ref, "--", RULES, BASELINE, LAYER_BASELINE)
    if present.returncode:
        errors.append(f"cannot list {base_ref}.")
        return changed
    if RULES not in present.stdout.split():
        return changed  # The change that introduces the check has nothing to compare with.
    try:
        old = json.loads(git(root, "show", f"{base_ref}:{RULES}").stdout)
        old_baseline = load_baseline(json.loads(git(root, "show", f"{base_ref}:{BASELINE}").stdout))
        old_layer_baseline = (load_layer_baseline(json.loads(git(root, "show", f"{base_ref}:{LAYER_BASELINE}").stdout))
                              if LAYER_BASELINE in present.stdout.split() else None)
    except (ValueError, KeyError):
        errors.append(f"cannot read the rules or baseline of {base_ref}.")
        return changed

    for entry in sorted(baseline - old_baseline):
        errors.append(f"{BASELINE}: new entry {entry[0]} -> {entry[1]}: {entry[2]}; the baseline only shrinks.")
    if old_layer_baseline is not None:
        for entry in sorted(layer_baseline - old_layer_baseline):
            errors.append(f"{LAYER_BASELINE}: new entry {entry[0]} {entry[1]} -> {entry[2]}: {entry[3]}; "
                          "the baseline only shrinks.")
    old_exceptions = {e["path"] for e in old["exceptions"]}
    for entry in rules["exceptions"]:
        if entry["path"] not in old_exceptions:
            errors.append(f"{RULES}: new exception {entry['path']}; exceptions only shrink. Move the file instead.")
    if old["governance_complete"] and not rules["governance_complete"]:
        errors.append(f"{RULES}: governance_complete cannot go back to false.")
    if rules["governance_deadline"] > old["governance_deadline"]:
        errors.append(f"{RULES}: governance_deadline cannot be postponed.")

    directional = [key for key, value in structure(old).items()
                   if json.dumps(structure(rules)[key]) != json.dumps(value)
                   and not (key == "in-area layer order" and value is None)]
    new_assignments = sublayer_assignments(rules)
    old_assignments = sublayer_assignments(old) if "in_area_layers" in old else {}
    moved = sorted(f"{area} {'(whole area)' if table == 'area' else repr(folder)}"
                   for (area, table, folder), value in old_assignments.items()
                   if (area, table, folder) in new_assignments and new_assignments[(area, table, folder)] != value)
    if moved:
        directional.append("the in-area layer of " + ", ".join(moved))
    if set(old["forbidden_dir_names"]) - set(rules["forbidden_dir_names"]):
        directional.append("forbidden_dir_names (removal)")
    if set(rules["workflow_name_exempt_dirs"]) - set(old["workflow_name_exempt_dirs"]):
        directional.append("workflow_name_exempt_dirs (addition)")
    directional += loosened_folders(old, rules)
    if directional and APPROVAL_LABEL not in labels:
        errors.append(f"{RULES}: changing {', '.join(directional)} needs the '{APPROVAL_LABEL}' PR label, "
                      "added only with Jack's explicit say-so.")
    return changed


def in_area_message(rules, key, users):
    area, source, target, name = key
    layer = next(l for l in rules["layers"] if l["name"] == area)
    more = f" (+{len(users) - 1} more files)" if len(users) > 1 else ""
    head = f"{users[0]}: in {area}, {source} uses {name} from {target}"
    if source == SHARED:
        return (f"{head}{more}; a shared folder sits below every layer of {area}. Move {name} into a shared "
                "folder, or move the using code into the layer it belongs to.")
    order = area_order(rules, layer)
    if order.index(target) > order.index(source):
        middle = " / ".join(order[order.index(source) + 1:order.index(target)])
        return (f"{head}, skipping {middle}{more}. {name} does work (a class, actor or protocol, or a struct "
                f"or enum named like a service), so it is not passed up as data: call it through a {middle} entry point instead, or move the using code to the layer "
                f"just above {target}.")
    return (f"{head}, a higher layer{more}. Move {name} down to {source} or below, move the using code up to "
            f"{target} or above, or invert it with a protocol declared in {source}.")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", default=".", help="repository tree to check")
    parser.add_argument("--base-ref", help="refuse loosening compared with this git ref")
    parser.add_argument("--labels", default="", help="comma-separated PR labels")
    parser.add_argument("--summary", help="append a Markdown summary to this file")
    parser.add_argument("--today", type=datetime.date.fromisoformat, default=datetime.date.today())
    parser.add_argument("--write-baseline", action="store_true",
                        help="record the current reverse dependencies, removing only (adds are refused)")
    args = parser.parse_args(argv)
    root = args.root

    try:
        with open(os.path.join(root, RULES), encoding="utf-8") as handle:
            rules = json.load(handle)
        errors, found, inside, files = check_tree(root, rules)
        path = os.path.join(root, BASELINE)
        if args.write_baseline:
            previous = None
            if os.path.exists(path):
                with open(path, encoding="utf-8") as handle:
                    previous = load_baseline(json.load(handle))
            keep = set(found) if previous is None else previous & set(found)
            with open(path, "w", encoding="utf-8") as handle:
                rows = [json.dumps({"from": f, "to": t, "type": n}) for f, t, n in sorted(keep)]
                handle.write('{"reverse_dependencies": [\n' + ",\n".join("  " + r for r in rows) + "\n]}\n")
            if "in_area_layers" in rules:
                exists = os.path.exists(os.path.join(root, LAYER_BASELINE))
                write_layer_baseline(root, read_layer_baseline(root) & set(inside) if exists else set(inside))
        with open(path, encoding="utf-8") as handle:
            baseline = load_baseline(json.load(handle))
        layer_baseline = read_layer_baseline(root)
    except (OSError, ValueError, KeyError) as error:
        print(f"[architecture] cannot run: {type(error).__name__}: {error}", file=sys.stderr)
        return 2

    for source, target, name in sorted(set(found) - baseline):
        users = found[(source, target, name)]
        errors.append(f"{users[0]}: {source} uses {name} from {target}, a higher or sibling layer"
                      f"{f' (+{len(users) - 1} more files)' if len(users) > 1 else ''}. Move the using code to "
                      f"{target} or above, move {name} down to a layer {source} may use, or invert it with a "
                      f"protocol declared in {source}.")
    for source, target, name in sorted(baseline - set(found)):
        errors.append(f"{BASELINE}: {source} -> {target}: {name} no longer exists; remove it "
                      "(python3 scripts/check_architecture.py --write-baseline).")
    for key in sorted(set(inside) - layer_baseline):
        errors.append(in_area_message(rules, key, inside[key]))
    for area, source, target, name in sorted(layer_baseline - set(inside)):
        errors.append(f"{LAYER_BASELINE}: {area} {source} -> {target}: {name} no longer occurs; remove it "
                      "(python3 scripts/check_architecture.py --write-baseline).")
    check_governance(root, rules, baseline, files, args.today, errors)
    changed = []
    if args.base_ref:
        labels = {label.strip() for label in args.labels.split(",") if label.strip()}
        changed = compare_with_base(root, args.base_ref, rules, baseline, layer_baseline, labels, errors)

    status = ("治理完成" if rules["governance_complete"] and not errors else
              f"治理未完成：剩余 {len(baseline)} 条反向依赖（截止 {rules['governance_deadline']}）")
    if "in_area_layers" in rules:
        status += f"；区内跳层/反向基线 {len(layer_baseline)} 条（只减不增）"
    for error in errors:
        print(f"[architecture] {error}")
    print(f"[architecture] {'FAIL: %d problem(s)' % len(errors) if errors else 'OK'}; {len(files)} files. {status}")
    if args.summary:
        with open(args.summary, "a", encoding="utf-8") as handle:
            handle.write(f"## Architecture\n\n{status}\n")
            if changed:
                handle.write("\nThis change edits the guard or what it reads:\n"
                             + "".join(f"- `{c}`\n" for c in changed))
            if errors:
                handle.write("\n" + "".join(f"- {e}\n" for e in errors))
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
