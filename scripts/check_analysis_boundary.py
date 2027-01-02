#!/usr/bin/env python3
"""The analyses stay on their own: numbers in, report out.

Each folder of Sources/Analysis is one SwiftPM target whose only dependency is AnalysisCommon, so the compiler keeps SpinLab and
every other analysis out of it. This check holds what the compiler does not see, for every folder found there, with nothing to
register:

- Package.swift builds exactly these folders, by the one block that gives them their dependency;
- a file imports nothing but Foundation, CryptoKit and AnalysisCommon (SwiftPM can let an undeclared import through when that
  module happens to be built already);
- no file, network, process, settings, clock, random number, thread or screen;
- no state that can change: no class or actor, no stored `static var`, no global `var`.

It reads the code by name, so it stops mistakes and short cuts, not someone who sets out to hide a call."""
import argparse
import importlib.util
import os
import re
import sys

FOLDER = "Sources/Analysis"
COMMON = "Common"
IMPORTS = {"Foundation", "CryptoKit"}
MANIFEST = (
    'let analysisTargets: [Target] = [.target(name: "AnalysisCommon", path: "Sources/Analysis/Common")]'
    ' + analyses.map { .target(name: "Analysis\\($0)", dependencies: ["AnalysisCommon"], path: "Sources/Analysis/\\($0)") }',
    'let analysisDependencies: [Target.Dependency] = ["AnalysisCommon"] + analyses.map { .init(stringLiteral: "Analysis\\($0)") }',
)
IMPORT = re.compile(r"(?:^|[;{}])\s*(?:@\w+(?:\([^)]*\))?\s*)*(?:(?:public|package|internal|fileprivate|private)\s+)?import\s+"
                    r"(?:(?:struct|class|enum|protocol|typealias|func|let|var|actor)\s+)?([A-Za-z_]\w*)", re.M)
# Types and functions of the system that reach past the numbers; functions count only where they are called.
TYPES = {
    "a file": r"FileManager|FileHandle|FileWrapper|InputStream|OutputStream|URL|NSURL|Bundle|NSData|FILE",
    "the network": r"URLSession|URLRequest|NWConnection|NWListener|CFSocket\w*|CFStream\w*",
    "a process or its surroundings": r"Process|ProcessInfo|CommandLine|Host",
    "settings": r"UserDefaults|NSUserDefaults|CFPreferences\w*|NSUbiquitousKeyValueStore",
    "somebody else": r"NotificationCenter|DistributedNotificationCenter|NSWorkspace|NSApplication|NSApp",
    "the clock, chance or the place": r"Date|ContinuousClock|SuspendingClock|DispatchTime|UUID|SystemRandomNumberGenerator|Locale|TimeZone|Calendar",
    "a thread": r"Task|Thread|DispatchQueue|DispatchSemaphore|DispatchGroup|OperationQueue|NSLock|NSRecursiveLock|RunLoop|Timer",
    "state that can change": r"class|actor|NSCache|NSMutable\w+|ManagedBuffer|Unsafe\w*Pointer|TaskLocal|NSObject",
}
CALLS = {
    "a file": r"f?open|creat|unlink|mmap",
    "the network": r"socket|connect",
    "a process or its surroundings": r"getenv|setenv|system|popen|posix_spawn|fork|dlopen|dlsym|exit|abort",
    "somebody else": r"NSLog|print|debugPrint|dump|f?puts|f?printf|putchar|withUnsafe\w+",
    "the clock, chance or the place": r"clock_gettime|gettimeofday|time|CFAbsoluteTimeGetCurrent|arc4random\w*|drand48|srand48|s?rand|srandom",
    "a thread": r"pthread_\w+",
}
REACHES = (
    *((why, re.compile(rf"(?<![\w$])`?(?:{names})\b")) for why, names in TYPES.items()),
    *((why, re.compile(rf"(?<![\w.$])(?<!func )(?:{names})\s*\(")) for why, names in CALLS.items()),
    ("a file", re.compile(r"(?<!append)(?<!insert)\(\s*contentsOf\s*:|\bcontentsOfFile\b|\.write\s*\(\s*to(?:File)?\s*:")),
    ("the clock, chance or the place", re.compile(r"\.\s*(?:random(?:Element)?|shuffled?|now|autoupdatingCurrent)\b")),
    ("state that can change", re.compile(r"nonisolated\s*\(\s*unsafe\s*\)|@\w*objc\w*")),
)
# `static var x: T { ... }` is calculated each time; `static var x = ...` or `static var x: T` is kept.
STATIC_VAR = re.compile(r"\bstatic\s+(?:[\w()]+\s+)*?var\s+`?\w+`?([^\n{=]*)(.?)", re.S)
VAR = re.compile(r"(?<![\w.$`])var\s+`?(\w+)`?")


def scanner():
    """The Swift scanner of check_architecture.py, from beside this file."""
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "check_architecture.py")
    spec = importlib.util.spec_from_file_location("check_architecture", path)
    module = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    spec.loader.exec_module(module)
    return module.strip_code


def check_source(name, folder, code):
    """Problems of one file, given without its comments and strings."""
    errors = []
    allowed = IMPORTS if folder == COMMON else IMPORTS | {"AnalysisCommon"}
    for module in IMPORT.findall(code):
        if module not in allowed:
            errors.append(f"{name}: imports {module}. An analysis may import only {', '.join(sorted(allowed))}.")
    body = IMPORT.sub("", code)
    for why, pattern in REACHES:
        found = pattern.search(body)
        if found:
            errors.append(f"{name}: `{found.group().strip()}` reaches {why}. An analysis gets numbers and gives a report; "
                          "reading, keeping and publishing belong to SpinLab.")
    for found in STATIC_VAR.finditer(body):
        if found.group(2) != "{":
            errors.append(f"{name}: `{found.group().split(chr(10))[0].strip()}` is state that outlives a calculation. Use `let` or calculate it.")
    for found in VAR.finditer(body):
        before = body[:found.start()]
        if before.count("{") == before.count("}"):
            errors.append(f"{name}: global `var {found.group(1)}` is shared state. Use `let`, or a value inside the calculation.")
    return errors


def check_manifest(text, folders):
    errors = []
    flat = re.sub(r"\s+", " ", re.sub(r"(?m)^\s*//.*$", "", text))
    listed = re.findall(r"let analyses = \[([^\]]*)\]", flat)
    names = re.findall(r'"([^"]+)"', listed[0]) if len(listed) == 1 else None
    if names is None or sorted(names) != sorted(folders - {COMMON}) or len(set(names)) != len(names):
        errors.append(f"Package.swift: `let analyses` must name each folder of {FOLDER} but {COMMON} once: {', '.join(sorted(folders - {COMMON}))}.")
    for line in MANIFEST:
        if flat.count(line) != 1:
            errors.append(f"Package.swift: this line must stand as it is, because it alone gives the analyses their dependency: {line}")
        flat = flat.replace(line, "")
    flat = re.sub(r"let analyses = \[[^\]]*\]", "", flat)
    for found in re.findall(r'"Analysis\w*[^"]*"|"[^"]*Sources/Analysis[^"]*"|\banalyses\b', flat):
        errors.append(f"Package.swift: {found} gives an analysis something outside the block for the analyses.")
    if len(re.findall(r"\banalysisTargets\b", flat)) != 1 or "targets: analysisTargets + [" not in flat:
        errors.append("Package.swift: the package must take its analyses as `targets: analysisTargets + [`, and nothing else may touch them.")
    if re.search(r"\bpackage\s*\.|\.dependencies\b|\bvar\b", flat):
        errors.append("Package.swift: no change to the package after it is declared; an analysis could get a dependency there.")
    return errors


def check(root):
    base = os.path.join(root, FOLDER)
    if not os.path.isdir(base):
        return [f"self-check: there is no {FOLDER}/."], 0
    errors, folders, files = [], set(), 0
    strip = scanner()
    for directory, names, entries in os.walk(base):
        for name in [*names, *entries]:
            if os.path.islink(os.path.join(directory, name)):
                errors.append(f"{os.path.relpath(os.path.join(directory, name), root)}: no links inside {FOLDER}.")
        inside = os.path.relpath(directory, base).replace(os.sep, "/")
        for entry in sorted(entries):
            path = os.path.join(directory, entry)
            name = os.path.relpath(path, root).replace(os.sep, "/")
            if entry == ".DS_Store" or os.path.islink(path):
                continue
            if inside == "." or not entry.endswith(".swift"):
                errors.append(f"{name}: only Swift files, each inside the folder of one analysis.")
                continue
            folder = inside.split("/")[0]
            folders.add(folder)
            files += 1
            with open(path, encoding="utf-8") as handle:
                errors += check_source(name, folder, strip(handle.read()))
    if not files:
        errors.append(f"self-check: no Swift file under {FOLDER}/.")
    with open(os.path.join(root, "Package.swift"), encoding="utf-8") as handle:
        errors += check_manifest(handle.read(), folders)
    return errors, files


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", default=".")
    errors, files = check(parser.parse_args(argv).root)
    for error in errors:
        print(f"[analysis boundary] {error}")
    print(f"[analysis boundary] {'FAIL: %d problem(s)' % len(errors) if errors else 'OK'}; {files} files.")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
