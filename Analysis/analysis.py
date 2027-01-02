#!/usr/bin/env python3
"""Keeps the analyses what they are: a table in, a report out, each on its own.

  python3 analysis.py new <Name>     makes the empty shell of an analysis, for example `new Seebeck`
  python3 analysis.py check          checks the shells, builds and tests everything, and runs each analysis alone
  python3 analysis.py check --quick  only what needs no Swift
  python3 analysis.py locks          only whether the framework and the checks changed beside an analysis (CI asks this in a second workflow)
  python3 analysis.py example <Name> writes the report of its example table and INPUT.md, to be read and then kept

An analysis is a folder Tools/<Name>. Package.swift and List/List.swift are made from these folders, so nothing is registered by hand."""
import argparse
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

HERE = pathlib.Path(__file__).resolve().parent
TODO = "TODO"

PACKAGE = """// swift-tools-version: 6.0
// Made by analysis.py from the folders in Tools. Do not edit: change analysis.py.
import PackageDescription

let analyses = [%s]
let strict: [SwiftSetting] = [.enableUpcomingFeature("MemberImportVisibility")]

// Nothing of SpinLab is here, and an analysis sees the framework and nothing else.
let package = Package(
    name: "Analysis",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "AnalysisList", targets: ["AnalysisList", "AnalysisFramework"]),
        .executable(name: "analyze", targets: ["analyze"]),
    ],
    targets: analyses.flatMap { name -> [Target] in [
        .target(name: "Analysis\\(name)", dependencies: ["AnalysisFramework"], path: "Tools/\\(name)/Sources", swiftSettings: strict),
        .testTarget(name: "Analysis\\(name)Tests", dependencies: [.init(stringLiteral: "Analysis\\(name)"), "AnalysisFramework"], path: "Tools/\\(name)/Tests"),
    ] } + [
        .target(name: "AnalysisFramework", path: "Framework", swiftSettings: strict),
        .target(name: "AnalysisList", dependencies: ["AnalysisFramework"] + analyses.map { .init(stringLiteral: "Analysis\\($0)") }, path: "List"),
        .executableTarget(name: "analyze", dependencies: ["AnalysisList", "AnalysisFramework"], path: "Program"),
        .testTarget(name: "AnalysisFrameworkTests", dependencies: ["AnalysisList", "AnalysisFramework"], path: "Tests"),
    ]
)
"""
LIST = """// Made by analysis.py from the folders in Tools. Do not edit.
import AnalysisFramework
%s
/// Every analysis there is.
public let analyses: [Analysis] = [
%s]
"""
CALCULATION = '''import AnalysisFramework

/// TODO: what this analysis finds out, in one line.
public let analysis = Analysis(
    title: "TODO: 中文名",
    answers: "TODO: the questions it answers, in Chinese and English words a researcher uses",
    example: "TODO: one such question",
    columns: [
        // Everything the calculation reads. .required: every row has it. .optional: may be missing. .each: a condition; each value gets its own result.
        .number("x", unit: "K", .required, "TODO: what this is and how it is measured"),
        .number("y", unit: "V", .required, "TODO"),
        .text("device", .each, "The name of the device"),
    ],
    help: """
    TODO: what the answer means, what each `state` means, what is taken for granted and what it cannot tell.
    """,
    methods: [.init(formula: "TODO: y = a x", paper: "TODO: Author et al., Journal volume, page (year)", doi: "TODO")],
    version: 1
) { rows in
    let (x, y) = try (rows.numbers("x"), rows.numbers("y"))
    guard rows.count > 1 else { throw AnalysisRefusal("TODO: say what is missing") }
    let slope = zip(x, y).map { $0 * $1 }.reduce(0, +) / x.map { $0 * $0 }.reduce(0, +)
    return .init(state: "TODO", summary: ["TODO: 答案放第一句：a = \\(significant(slope)) V/K", "TODO: 然后是前提和没有排除的"])
}
'''
TEST = '''import AnalysisFramework
import Testing
@testable import Analysis%s

/// Made-up data whose answer is known, and data that have none.
struct %sTests {
    @Test func findsTheKnownAnswer() throws {
        // TODO: data made from a known answer, and that answer.
        let outcome = try analysis.run(.init(csv: "x_K,y_V\\n1,2\\n2,4\\n"))
        #expect(outcome.reports.first?.summary.first?.contains("TODO") == false)
    }

    @Test func refusesWhatIsNotEnough() throws {
        #expect(try analysis.run(.init(csv: "x_K,y_V\\n1,2\\n")).reports.isEmpty)
    }
}
'''
METHOD = """# TODO: 中文名

方法版本 1

## 公式

TODO

## 出处

TODO: 作者，期刊，卷，页（年），DOI

## 前提

TODO

## 我们自己的选择

TODO: 文献里没有、这里自己定的，和理由；没有就写没有

## 不能回答的

TODO

## 例子

TODO: example.csv 是编的数据，答案是什么，怎么算出来的
"""
EXAMPLE = "# TODO: made-up data. Say here what the true answer is.\nx_K,y_V,device\n1,2.0,a\n2,4.1,a\n3,5.9,a\n"

# What is left of the system without any import. The compiler keeps the rest out: without Foundation an analysis can name neither files nor
# the network, and in Swift 6 a variable outside a function does not compile.
FORBIDDEN = {
    r"\b(?:print|debugPrint|dump|readLine)\b": "writes or reads past its report",
    r"\bCommandLine\b": "reads the command line",
    r"\b(?:random|randomElement|shuffled?|SystemRandomNumberGenerator)\b": "uses chance: the same table has to give the same report",
    r"\b(?:Task|TaskGroup|TaskLocal|async|await|[aA]ctor|MainActor|globalActor|Async\w*|\w*Clock)\b|\.(?:continuous|suspending)\b": "uses threads or the clock, or keeps something for the next calculation",
    r"\b(?:Unmanaged|OpaquePointer|ManagedBuffer\w*|class|any\s+Sendable|(?:En|De)codingError|with(?:Contiguous|CString|Memory|UTF8)\w*|baseAddress|bitPattern|pointee|utf8Start|_\w*ByName)\b|\bas!": "can keep something for the next calculation. Use struct, enum and functions",
    r"\b(?:fatalError|preconditionFailure|assertionFailure)\b": "stops the whole program: `throw AnalysisRefusal(…)` says what is wrong and goes on with the next rows",
    r"\b(?:hashValue|Hasher|ObjectIdentifier)\b": "uses numbers that differ from run to run",
    r"\b\w*[uU]nsafe\w*|\bnonisolated\b|\bunowned\b": "goes round the compiler",
    r"@(?!escaping\b|discardableResult\b)\s*[A-Za-z_]\w*|#\s*[A-Za-z]\w*|\b_silgen_name\b": "goes round the compiler",
}


# Outside this folder, and what runs the check: may not change beside an analysis.
AROUND = [".github/workflows/architecture-guard.yml", ".github/workflows/rule-drift-guard.yml", "scripts/tests/test_analysis_shells.py"]


def names(root):
    return sorted(path.name for path in (root / "Tools").iterdir() if path.is_dir()) if (root / "Tools").is_dir() else []


def generated(found):
    return {
        "Package.swift": PACKAGE % ", ".join(f'"{name}"' for name in found),
        "List/List.swift": LIST % ("".join(f"import Analysis{name}\n" for name in found), "".join(f'    Analysis{name}.analysis.named("{name.lower()}"),\n' for name in found)),
    }


def write_lists(root):
    for name, text in generated(names(root)).items():
        (root / name).parent.mkdir(exist_ok=True)
        (root / name).write_text(text, encoding="utf-8")


def code_of(text):
    """Without the comment lines. A line with a backslash stays: in a text of several lines it can hold code."""
    return "\n".join("" if line.lstrip().startswith("//") and "\\" not in line else line for line in text.split("\n"))


def source_problems(where, text):
    """One file of a calculation. Everything but comment lines counts, also inside a text, so nothing can hide there."""
    code, problems = code_of(text).replace("`", " "), []
    if re.search(r"/\*|\*/", text):
        problems.append(f"{where}: comments begin with //, not with /*: code can hide behind those.")
    for line in re.findall(r"^.*\bimport\b.*$", code, re.M):
        if line.strip() != "import AnalysisFramework":
            problems.append(f"{where}: `{line.strip()}`. An analysis imports AnalysisFramework and nothing else: it has the functions of maths (Framework/Maths.swift) and the table. "
                            "Files, settings, the network, SpinLab and other analyses are out of reach on purpose: the table brings all data, and the report takes all results.")
    for pattern, why in FORBIDDEN.items():
        for match in list(re.finditer(pattern, code))[:1]:
            line = code.count("\n", 0, match.start()) + 1
            problems.append(f"{where}:{line}: `{match.group().strip()}` {why}. A calculation is one function from the table to the report.")
    return problems


def check_shells(root):
    """Everything that can be said without Swift, each time with what to do about it."""
    problems, found = [], names(root)
    for path, text in generated(found).items():
        if not (root / path).is_file() or (root / path).read_text(encoding="utf-8") != text:
            problems.append(f"{path} is not what the folders in Tools give. Run: python3 Analysis/analysis.py new, which only writes it again. Do not edit it by hand.")
    problems += [f"Tools/{path.name}: in Tools are the folders of the analyses and nothing else." for path in sorted((root / "Tools").glob("*")) if not path.is_dir()]
    for name in found:
        folder = root / "Tools" / name
        if not re.fullmatch(r"[A-Z][A-Za-z0-9]{2,30}", name):
            problems.append(f"Tools/{name}: a name begins with a capital and has letters and digits only, for example Seebeck.")
        if len({other[:3].lower() for other in found}) < len(found):
            problems.append("Two analyses begin with the same three letters. The ids of their results begin with them, so they have to differ.")
        for needed, what in {"Sources": "the calculation", "Tests": "made-up data with known answers", "Method.md": "where the method comes from", "example.csv": "an example table with made-up numbers",
                             "example.txt": f"the report of the example (python3 Analysis/analysis.py example {name} writes it; read it before you keep it)"}.items():
            if not (folder / needed).exists():
                problems.append(f"Tools/{name}/{needed} is missing: {what}.")
        for path in sorted(folder.rglob("*")):
            where = path.relative_to(root)
            inside = path.relative_to(folder).parts[0]
            if path.is_symlink():
                problems.append(f"{where}: no links.")
            elif path.is_file():
                if inside not in ("Sources", "Tests", "Method.md", "example.csv", "example.txt") or (inside in ("Sources", "Tests") and path.suffix != ".swift"):
                    problems.append(f"{where}: an analysis has Sources/*.swift, Tests/*.swift, Method.md, example.csv and example.txt, and no other file.")
                    continue
                text = path.read_text(encoding="utf-8")
                if TODO in text:
                    problems.append(f"{where}: line {text[:text.index(TODO)].count(chr(10)) + 1} still says {TODO}. Fill it in.")
                if inside == "Sources":
                    problems += source_problems(where, text)
        sources = "\n".join(code_of(path.read_text(encoding="utf-8")) for path in sorted(folder.glob("Sources/**/*.swift")))
        if len(re.findall(r"\bpublic\b|\b(?:open|package)\s+(?:class|func|var|let|struct|enum|init|static|final)\b", sources)) != 1 or "public let analysis = Analysis(" not in sources:
            problems.append(f"Tools/{name}/Sources: exactly one thing is public, `public let analysis = Analysis(…)`. Everything else stays inside.")
        tests = "\n".join(code_of(path.read_text(encoding="utf-8")) for path in sorted(folder.glob("Tests/**/*.swift")))
        if "@Test" not in tests or "#expect" not in tests:
            problems.append(f"Tools/{name}/Tests: write at least one @Test with made-up data whose answer is known and #expect that answer.")
        method = (folder / "Method.md").read_text(encoding="utf-8") if (folder / "Method.md").is_file() else ""
        parts = dict(re.findall(r"^## (.+)\n((?:(?!## ).*\n?)*)", method, re.M))
        problems += [f"Tools/{name}/Method.md: the part `## {part}` is missing or empty." for part in re.findall(r"^## (.+)$", METHOD, re.M) if not parts.get(part, "").strip()]
        version = re.search(r"^\s*version: (\d+)", sources, re.M)
        if not version:
            problems.append(f"Tools/{name}/Sources: the analysis says its version on a line of its own, for example `version: 1`.")
        elif f"方法版本 {version.group(1)}\n" not in method:
            problems.append(f"Tools/{name}/Method.md: has to say `方法版本 {version.group(1)}`, the version of the code. When the method changed, change the page too.")
        dois = re.findall(r'doi: "([^"]*)"', sources)
        if not dois or any(not re.fullmatch(r"10\.\d{4,9}/\S+", doi) for doi in dois):
            problems.append(f"Tools/{name}/Sources: `methods` needs at least one paper with its DOI, for example 10.1103/PhysRevB.110.174402.")
        problems += [f"Tools/{name}/Method.md: does not name doi:{doi}, which the code gives as its source." for doi in dois if doi not in method]
    return problems


def protected(root, base, labels):
    """What holds the analyses in place may not change unnoticed beside an analysis."""
    done = subprocess.run(["git", "-C", str(root), "diff", "--name-only", "--no-renames", "--relative", f"{base}...HEAD", "--", "."], capture_output=True, text=True)
    around = subprocess.run(["git", "-C", str(root.parent), "diff", "--name-only", "--no-renames", "--relative", f"{base}...HEAD", "--", *AROUND], capture_output=True, text=True)
    if done.returncode or around.returncode:
        return [f"cannot compare with {base}: {(done.stderr + around.stderr).strip()}"]
    if "architecture-approved" in labels.split(","):
        return []
    paths, label = done.stdout.splitlines(), "needs the label architecture-approved, which only Jack gives"
    touched = sorted({path.split("/")[1] for path in paths if path.startswith("Tools/")})
    own = [path for path in paths if not path.startswith("Tools/") and path not in ("Package.swift", "List/List.swift", "INPUT.md", "README.md")]
    problems = [f"{path}: this is the framework every analysis rests on, not part of one. An analysis is added in Tools alone. A change here {label}, in a pull request of its own."
                for path in own + (around.stdout.splitlines() if touched else [])]
    if len(touched) > 1:
        problems.append(f"{', '.join(touched)}: one analysis for each pull request, so that none is changed unnoticed beside another. Both at once {label}.")
    return problems


def swift(where, *words, capture=False):
    done = subprocess.run(["swift", *words, "--package-path", str(where)] if not capture else ["swift", "run", "--package-path", str(where), *words],
                          stdout=subprocess.PIPE if capture else None, text=True)
    if done.returncode:
        sys.exit(f"[analyses] FAIL: swift {' '.join(words)}. The lines above say why.")
    return done.stdout


def copy(root, folder, keep):
    """The package apart from everything around it, with these analyses only."""
    shutil.copytree(root, folder, ignore=shutil.ignore_patterns(".build"))
    for name in set(names(root)) - set(keep):
        shutil.rmtree(folder / "Tools" / name)
    write_lists(folder)
    return folder


def write_report(root, name):
    folder = root / "Tools" / name
    report = swift(root, "analyze", name.lower(), str(folder / "example.csv"), capture=True)
    (folder / "example.txt").write_text(report, encoding="utf-8")
    (root / "INPUT.md").write_text(swift(root, "analyze", "manual", capture=True), encoding="utf-8")
    return report


def run_alone(root):
    """The four things every analysis has to do: work without SpinLab and without the others, take a table, and say the same each time."""
    found = names(root)
    with tempfile.TemporaryDirectory() as temporary:
        whole = copy(root, pathlib.Path(temporary, "whole", "Analysis"), found)
        # The tests come last: a test cannot write its own answer.
        each = {name: copy(root, pathlib.Path(temporary, name, "Analysis"), [name]) for name in found}
        expected = {name: (root / "Tools" / name / "example.txt").read_text(encoding="utf-8") for name in found}
        page = (root / "INPUT.md").read_text(encoding="utf-8") if (root / "INPUT.md").is_file() else None
        manual, problems = swift(whole, "analyze", "manual", capture=True), 0
        if manual != page:
            print(f"[analyses] INPUT.md is not what the analyses ask for today. Run python3 Analysis/analysis.py example {found[0]}, or write this into it:\n{manual}", flush=True)
            problems += 1
        for name in found:
            example = each[name] / "Tools" / name
            lines = (example / "example.csv").read_text(encoding="utf-8").splitlines(True)
            # The same rows the other way round are the same table.
            head = next(index for index, line in enumerate(lines) if line.strip() and not line.startswith("#"))
            turned = pathlib.Path(temporary, "turned.csv")
            turned.write_text("".join([*lines[:head + 1], *reversed(lines[head + 1:])]), encoding="utf-8")
            alone = each[name]
            for where, table in ((whole, example / "example.csv"), (alone, turned)):
                report = swift(where, "analyze", name.lower(), str(table), capture=True)
                if report != expected[name]:
                    print(f"[analyses] Tools/{name}/example.txt is not what the analysis gives {'alone, with the rows the other way round' if where == alone else 'today'}:\n{report}\n"
                          f"[analyses] When the old one was right, the analysis is wrong. When this one is right, run python3 Analysis/analysis.py example {name}, and raise `version` if the method changed.", flush=True)
                    problems += 1
                    break
            else:
                print(f"[analyses] {name}: works without SpinLab and without the other analyses", flush=True)
        # What the compiler only warns of is an error here: among it are the ways to keep something from one calculation to the next.
        swift(whole, "test", "-Xswiftc", "-warnings-as-errors")
        if problems:
            sys.exit(f"[analyses] FAIL: {problems} problem(s)")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("what", choices=["new", "check", "locks", "example"])
    parser.add_argument("name", nargs="?")
    parser.add_argument("--quick", action="store_true")
    parser.add_argument("--root", type=pathlib.Path, default=HERE, help=argparse.SUPPRESS)
    parser.add_argument("--base", help=argparse.SUPPRESS)
    parser.add_argument("--labels", default="", help=argparse.SUPPRESS)
    given = parser.parse_args()
    root = given.root.resolve()
    if given.what == "new":
        if given.name:
            name = given.name[:1].upper() + given.name[1:]
            folder = root / "Tools" / name
            if folder.exists():
                sys.exit(f"Tools/{name} is there already.")
            for path, text in {"Sources/%s.swift" % name: CALCULATION, "Tests/%sTests.swift" % name: TEST % (name, name), "Method.md": METHOD, "example.csv": EXAMPLE}.items():
                (folder / path).parent.mkdir(parents=True, exist_ok=True)
                (folder / path).write_text(text, encoding="utf-8")
            print(f"Made Tools/{name}. Fill in every {TODO}, then: python3 Analysis/analysis.py example {name}, and python3 Analysis/analysis.py check")
        write_lists(root)
        return
    if given.what == "example":
        folder = root / "Tools" / (given.name or "")
        if not (folder / "example.csv").is_file():
            sys.exit("example <Name>: the folder in Tools, for example Symmetry")
        print(write_report(root, folder.name))
        return
    problems = ([] if given.what == "locks" else check_shells(root)) + (protected(root, given.base, given.labels) if given.base else [])
    for problem in problems:
        print(f"[analyses] {problem}")
    if problems:
        sys.exit(f"[analyses] FAIL: {len(problems)} problem(s). How an analysis is made: Analysis/README.md")
    print(f"[analyses] {len(names(root))} {'analyses, and what holds them in place is as it was' if given.what == 'locks' else 'shell(s) in order'}: {', '.join(names(root))}", flush=True)
    if given.what == "check" and not given.quick:
        run_alone(root)


if __name__ == "__main__":
    main()
