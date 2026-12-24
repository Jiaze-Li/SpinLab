"""TEMPORARY EXPERIMENT, never merged: what does the Swift suite notice when scripts are wrong?"""
import os, re, subprocess, sys, time
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(REPO)
MODE = open(".exp-mode").read().strip()
HITS = "/tmp/poison-hits.log"
T0 = time.time()
KEEP = {"scripts/run_tests_in_parallel.py", "scripts/run_tests_in_parallel_orig.py", "scripts/run_full_tests.sh",
        "scripts/swift_test_watchdog.py", "scripts/test_machine_guard.py", "scripts/test_files.py", "scripts/test_files_reaper.sh"}
def say(*a): print("[tests]", *a, flush=True)
def run(args, **k): return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace", **k)
def swift(flt, limit=900):
    t = time.time()
    try: out = run(["swift", "test", "--skip-build", "--filter", flt], timeout=limit); text, code = out.stdout, out.returncode
    except subprocess.TimeoutExpired as e: text, code = (e.stdout or b"").decode("utf8", "replace") if isinstance(e.stdout, bytes) else (e.stdout or ""), "TIMEOUT"
    failed = sorted(set(re.findall(r"✘ Test (.+?) (?:with \d+ test cases )?failed after", text)) | set(re.findall(r"Test Case '-\[(.+?)\]' failed", text)))
    count = re.findall(r"Test run with (\d+) tests?", text)
    return code, failed, count, time.time() - t, text
def restore():
    subprocess.run(["git", "checkout", "-q", "--", "scripts"], check=True)
def poison(path):
    n = os.path.basename(path)
    if path.endswith(".py") or n == "delivery_checks": body = f"open({HITS!r}, 'a').write({path!r} + '\\n')\nraise SystemExit(97)\n"
    elif path.endswith(".sh"): body = f"#!/bin/bash\necho {path} >> {HITS}\nexit 97\n"
    elif path.endswith(".mjs"): body = f"import fs from 'node:fs'; fs.appendFileSync({HITS!r}, {path!r} + '\\n'); process.exit(97);\n"
    elif path.endswith(".js"): body = f"require('fs').appendFileSync({HITS!r}, {path!r} + '\\n'); process.exit(97);\n"
    else: body = "POISON\n"
    open(path, "w").write(body)

if MODE == "poison":
    files = [l.strip() for l in open(".exp-poison") if l.strip()]
    assert not set(files) & KEEP
    open(HITS, "w").close(); os.chmod(HITS, 0o666)
    for f in files: poison(f)
    say("poisoned", len(files), "files that no Swift test should reach")
    r = run([sys.executable, "-u", "scripts/run_tests_in_parallel_orig.py", *sys.argv[1:]])
    lines = [l for l in r.stdout.splitlines() if l.startswith("[tests]") and "✔" not in l]
    for l in lines:
        if re.search(r"chunk \d+: exit|tests in|ran|✘ Test .* failed after|missing|fewer", l): say("ALL", l[8:320])
    say("ALL exit", r.returncode, "after", round(time.time() - T0), "s; poisoned files executed:", sorted(set(open(HITS).read().split())))
    bad = sorted(set(re.findall(r"at (\w+)\.swift:\d+", "\n".join(l for l in lines if "✘" in l))))
    say("files with failures:", bad)
    # The same failures again, poisoned and restored, in small runs without load.
    for label in ("poisoned", "restored"):
        if label == "restored": restore()
        for b in bad:
            code, failed, count, dt, text = swift(b, 600)
            say("RERUN", label, b, "exit", code, count, f"{dt:.0f}s", "failed:", failed[:12])
    sys.exit(0)

F = r"\.(ResearchTopicPublishTests|ResearchTopicSyncTests|ResearchTopicAppStateAuthTests|ResearchVerificationTests|ResearchTopicSaveQueueTests|MigrationPostSwitchTests|BackgroundIntakeAgentScriptTests|V552WebLibraryPublishServiceTests|PublishFeatureStoreTests|MobileResearchBriefTests|ControlsContractRegistryTests|NewSampleFieldsTests)/"
P, W, E = "scripts/publish_research_topics.py", "scripts/verify_research_page.mjs", "scripts/web_library_export/"
MUT = [  # (kind, file, old, new, what a person would call it)
 ("direct", P, 'result["state"] = "pageVerified"', 'result["state"] = "pageverified"', "result state misspelt"),
 ("direct", P, 'if rel not in staged:', 'if rel in staged:', "inverted check of already published updates"),
 ("direct", P, 'SCRIPT_DIR / "verify_research_page.mjs"', 'SCRIPT_DIR / "verify_research_pages.mjs"', "wrong name of the helper it calls"),
 ("direct", W, "status: 'readable',\n        state: info.state,\n        textMatched: true,", "status: 'notReadable',\n        state: info.state,\n        textMatched: true,", "page check always says not readable"),
 ("direct", W, "Number(spec.timeoutMs || 25000)", "Number(spec.timeoutms || 1)", "page check waits 3 s only"),
 ("direct", "scripts/export_static_library.py", '"--rules-book-dir",', '"--rules-book",', "renamed option"),
 ("indirect", E + "builders.py", 'for batch in batches if batch.get("id")', 'for batch in batches if batch["ID"]', "wrong key, crashes"),
 ("indirect", E + "builders.py", 'sample["results"] = disk_entry["results"]', 'sample["results"] = {}', "saved results dropped from the export"),
 ("indirect", E + "common.py", 'path.parent.mkdir(parents=True, exist_ok=True)', 'pass', "folder not created"),
 ("indirect", E + "common.py", 'key.append((1, int(part)))', 'key.append((1, part))', "samples sorted 1, 10, 2"),
 ("indirect", E + "chart_assets.py", 'data.get("version") == 2', 'data.get("version") == "2"', "new Library layout not recognised"),
 ("indirect", E + "templates.py", 'root / "Resources" / "WebLibraryTemplate"', 'root / "Resources" / "WebTemplate"', "wrong template folder"),
 ("direct", "scripts/background_intake.sh", 'INTERVAL_SECONDS=60', 'INTERVAL_SECONDS=6', "collector interval wrong"),
 ("direct", "scripts/background_intake.sh", 'rm -f "${PLIST}"', 'rm -f "${PLIST}.old"', "uninstall leaves the agent"),
 ("named only", "scripts/check_web_library_page.py", "def evaluate(result: dict) -> list[str]:\n", "def evaluate(result: dict) -> list[str]:\n    return []\n", "page check never reports a problem"),
 ("named only", "scripts/publish_web_library.sh", 'library_root="${SPINLAB_LIBRARY_ROOT:-}"', 'library_root="${SPINLAB_LIBRARY:-}"', "wrong variable name"),
 ("named only", "scripts/gui_validation/three_omega_sample_result_flow.js", None, None, "acceptance flow broken"),
 ("indirect", "scripts/controls_contract_ast.py", None, None, "guard script broken (its Swift test is skipped in the full run)"),
]
def apply(m):
    kind, path, old, new, _ = m
    if old is None: open(path, "w").write("raise SystemExit(97)\n"); return
    s = open(path).read(); assert s.count(old) >= 1, (path, old); open(path, "w").write(s.replace(old, new))
if __name__ == "__main__" and MODE == "check":
    for m in MUT: apply(m); restore()
    print("mutations apply:", len(MUT)); sys.exit(0)
order = MUT if MODE == "mutate" else []
base = set()
for i in range(2):
    code, failed, count, dt, text = swift(F)
    base |= set(failed); say("CLEAN run", i + 1, "exit", code, "tests", count, f"{dt:.0f}s", "failed:", failed)
    for l in text.splitlines():
        if "recorded an issue" in l: say("   ", l[:260])
for m in order:
    if time.time() - T0 > 66 * 60: say("STOPPED before", m[1], m[4]); continue
    apply(m); code, failed, count, dt, text = swift(F); restore()
    new = [f for f in failed if f not in base]
    say("MUTATION", m[0], "|", m[1], "|", m[4], "| exit", code, "| tests", count, f"| {dt:.0f}s |", "NOTICED" if new else "not noticed", len(new), new[:6])
