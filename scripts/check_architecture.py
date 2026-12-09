#!/usr/bin/env python3
"""Directory = ownership, and dependencies point downwards. Rules: scripts/architecture_rules.json.

Checks the tree: file placement, workflow-named files, duplicate file names per target, unique
top-level type names, reverse dependencies (ratcheted by scripts/architecture_baseline.json),
the governance deadline, and that the check itself still sees what it is meant to see.
With --base-ref it also refuses rule or baseline loosening compared with that ref. CI runs the
copy of this script found on the base branch, so a PR cannot relax the check applied to itself.

Dependency detection is by name, an approximation. It does NOT see:
  - calls to extension methods, free functions or global constants declared in another layer;
  - calls forwarded through SpinLabAppState (only the type names written in a file count);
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
APPROVAL_LABEL = "architecture-approved"
WATCHED = (RULES, BASELINE, "scripts/check_architecture.py", ".github/workflows/architecture-guard.yml",
           "Package.swift")
VERB = r"(?:Ingest|Build|Analyze|Extract|Save|Load)?"
IDENT = re.compile(r"(?<![\w$#])`?([A-Za-z_]\w*)`?")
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
    """Return (shared, file_private, brace_balance) for declarations at brace depth 0."""
    shared, private, depth, pos = [], [], 0, 0
    for m in DECL.finditer(code):
        chunk = code[pos:m.start()]
        depth += chunk.count("{") - chunk.count("}")
        pos = m.start()
        if depth != 0:
            continue
        head = code[max(code.rfind(c, 0, m.start()) for c in "\n;}{") + 1:m.start()]
        (private if re.search(r"\b(private|fileprivate)\b", head) else shared).append(m.group(2))
    chunk = code[pos:]
    return shared, private, depth + chunk.count("{") - chunk.count("}")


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
                            f"{', '.join(d or '.' for d in allowed)}; a lasting new folder goes into {RULES}.")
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
    """Return {(from_layer, to_layer, type): [files]} for every dependency that points upwards."""
    modules = {"SpinLabApp", *rules["modules"]}
    sources, declared = {}, {}
    for path, layer in classified.items():
        with open(os.path.join(root, path), encoding="utf-8") as handle:
            code = strip_code(handle.read())
        shared, private, balance = top_level_types(code)
        if balance:
            errors.append(f"self-check: {path}: braces do not balance after stripping comments and strings "
                          "(#if branches that split a brace, or a construct the scanner cannot read).")
        sources[path] = (layer, code, set(private))
        for name in shared:
            if name in declared:
                errors.append(f"{path}: top-level type {name} is already declared in {declared[name][0]}; "
                              "top-level type names are unique repository-wide. Rename one or nest it.")
            else:
                declared[name] = (path, layer)
    if not declared:
        errors.append("self-check: no top-level type declaration found.")
    found = {}
    for path, (layer, code, private) in sources.items():
        for name in referenced_names(code, modules) - private:
            if name not in declared:
                continue
            target = declared[name][1]
            if target["name"] != layer["name"] and target["rank"] >= layer["rank"]:
                found.setdefault((layer["name"], target["name"], name), []).append(path)
    return found


def load_baseline(data):
    return {(e["from"], e["to"], e["type"]) for e in data["reverse_dependencies"]}


def check_tree(root, rules):
    errors = []
    files = swift_files(root, rules["source_root"])
    if not files:
        return [f"self-check: no Swift file under {rules['source_root']}/."], {}, set()
    classified = check_placement(rules, files, errors)
    return errors, dependencies(rules, root, classified, errors), set(classified)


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
    }


def compare_with_base(root, base_ref, rules, baseline, labels, errors):
    """Refuse loosening relative to base_ref. Returns the watched files changed by this branch."""
    if git(root, "rev-parse", "--verify", "--quiet", base_ref + "^{commit}").returncode:
        errors.append(f"cannot read base ref {base_ref}.")
        return []
    diff = git(root, "diff", "--name-only", base_ref + "...HEAD", "--", *WATCHED)
    changed = diff.stdout.split() if not diff.returncode else list(WATCHED)
    present = git(root, "ls-tree", "--name-only", base_ref, "--", RULES, BASELINE)
    if present.returncode:
        errors.append(f"cannot list {base_ref}.")
        return changed
    if RULES not in present.stdout.split():
        return changed  # The change that introduces the check has nothing to compare with.
    try:
        old = json.loads(git(root, "show", f"{base_ref}:{RULES}").stdout)
        old_baseline = load_baseline(json.loads(git(root, "show", f"{base_ref}:{BASELINE}").stdout))
    except (ValueError, KeyError):
        errors.append(f"cannot read the rules or baseline of {base_ref}.")
        return changed

    for entry in sorted(baseline - old_baseline):
        errors.append(f"{BASELINE}: new entry {entry[0]} -> {entry[1]}: {entry[2]}; the baseline only shrinks.")
    old_exceptions = {e["path"] for e in old["exceptions"]}
    for entry in rules["exceptions"]:
        if entry["path"] not in old_exceptions:
            errors.append(f"{RULES}: new exception {entry['path']}; exceptions only shrink. Move the file instead.")
    if old["governance_complete"] and not rules["governance_complete"]:
        errors.append(f"{RULES}: governance_complete cannot go back to false.")
    if rules["governance_deadline"] > old["governance_deadline"]:
        errors.append(f"{RULES}: governance_deadline cannot be postponed.")

    directional = [key for key, value in structure(old).items()
                   if json.dumps(structure(rules)[key]) != json.dumps(value)]
    if set(old["forbidden_dir_names"]) - set(rules["forbidden_dir_names"]):
        directional.append("forbidden_dir_names (removal)")
    if set(rules["workflow_name_exempt_dirs"]) - set(old["workflow_name_exempt_dirs"]):
        directional.append("workflow_name_exempt_dirs (addition)")
    if directional and APPROVAL_LABEL not in labels:
        errors.append(f"{RULES}: changing {', '.join(directional)} needs the '{APPROVAL_LABEL}' PR label, "
                      "added only with Jack's explicit say-so.")
    return changed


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
        errors, found, files = check_tree(root, rules)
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
        with open(path, encoding="utf-8") as handle:
            baseline = load_baseline(json.load(handle))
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
    check_governance(root, rules, baseline, files, args.today, errors)
    changed = []
    if args.base_ref:
        labels = {label.strip() for label in args.labels.split(",") if label.strip()}
        changed = compare_with_base(root, args.base_ref, rules, baseline, labels, errors)

    status = ("治理完成" if rules["governance_complete"] and not errors else
              f"治理未完成：剩余 {len(baseline)} 条反向依赖（截止 {rules['governance_deadline']}）")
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
