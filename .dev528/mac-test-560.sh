#!/bin/bash
# #528 phase 3 PR: full tests, then a confirmed run of one real batch folder into a test archive and an
# instant copy of the Library, then the batch 3ω plots into that copy (twice). The batch folder is only read; the real Library and archive are not touched.
# Only counts and PASS/FAIL go to the PR.
set -u
PR="${1:?usage: bash this-script <PR number>}"
if pgrep -f 'swift-test|swiftpm-testing-helper|SpinLabPackageTests' >/dev/null; then echo "STOP: another SpinLab test run is going. Wait for it, then run this again."; exit 1; fi
R=""; for p in $(find ~ -maxdepth 5 \( -path ~/Library -o -path ~/spinlab-test-main -o -path ~/spinlab-test-pr -o -path ~/spinlab-rehearsal -o -path ~/spinlab-528-check \) -prune -o -name Package.swift -not -path '*/.build/*' -print 2>/dev/null); do d=$(dirname "$p"); git -C "$d" config --get remote.origin.url 2>/dev/null | grep -qiE '[/:]Jiaze-Li/SpinLab(\.git)?$' && { R="$d"; break; }; done
[ -n "$R" ] || { echo "STOP: no SpinLab checkout found."; exit 1; }
W=~/spinlab-test-pr; b=feat/528-batch-plots; T0=$SECONDS; D=~/spinlab-528-check
mkdir -p "$D"; rm -rf "$D/SpinLab.app" "$D/library" "$D/archive" "$D/plots" "$D"/plan.json "$D"/run1.json "$D"/run2.json "$D"/plot1.json "$D"/plot2.json
L="$D/tests.log"
git -C "$R" fetch -q origin "$b"; [ -d "$W" ] || git -C "$R" worktree add -q --detach "$W" "origin/$b"

echo "== 1/2 full tests, about 12 min ..."
( git -C "$W" fetch -q origin "$b" && git -C "$W" checkout -q --detach "origin/$b" && git -C "$W" log -1 --format='testing %h %s' && cd "$W" && ./scripts/run_full_tests.sh ) > "$L" 2>&1; s=$?
[ $s -eq 0 ] && res=PASS || res="FAIL (exit $s)"; echo "   tests: $res"

echo "== 2/2 confirmed run of one real batch, into a test archive and a copy of your Library"
echo "   A window opens: pick one batch folder (for example the 123w batch). Nothing in it is changed."
IN="${SPINLAB_528_INPUT:-}"
[ -n "$IN" ] || IN=$(osascript -e 'POSIX path of (choose folder with prompt "SpinLab #528: pick one batch folder (only read)")' 2>/dev/null)
run="not run"; zw="not run"; rerun="not run"; summary=""; plot="not run"; replot="not run"; plotsum=""
if [ -z "$IN" ]; then run="skipped (no folder picked)"; else
  ( cd "$W" && SPINLAB_APP_BUNDLE_PATH="$D/SpinLab.app" ./scripts/build_desktop_app.sh debug ) > "$D/build.log" 2>&1
  BIN="$D/SpinLab.app/Contents/MacOS/SpinLab"
  if [ ! -x "$BIN" ]; then run="FAIL (test app did not build, see $D/build.log)"; else
    S=$(find ~/Library/"Application Support"/SpinLab -maxdepth 3 -name library_settings.json 2>/dev/null | head -1)
    LIB=$( [ -n "$S" ] && python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("rootPath") or "")' "$S" 2>/dev/null)
    if [ -z "$LIB" ] || ! cp -c -R "$LIB" "$D/library" 2>/dev/null; then run="FAIL (could not make an instant copy of your Library)"; else
      mkdir -p "$D/archive"
      snap() { find "$1" -print0 2>/dev/null | xargs -0 stat -f '%N|%z|%m|%f' 2>/dev/null | grep -v -e '-wal|' -e '-shm|' | LC_ALL=C sort; }
      snap "$IN" > "$D/before.txt"
      A=(--input "$IN" --library "$D/library" --archive-root "$D/archive")
      "$BIN" --inbox-agent preview "${A[@]}" --out "$D/plan.json" 2> "$D/run.err"
      "$BIN" --inbox-agent apply --plan "$D/plan.json" "${A[@]}" --out "$D/run1.json" 2>> "$D/run.err"; e1=$?
      snap "$D/archive" > "$D/archive1.txt"; snap "$D/library" > "$D/library1.txt"
      "$BIN" --inbox-agent apply --plan "$D/plan.json" "${A[@]}" --out "$D/run2.json" 2>> "$D/run.err"; e2=$?
      snap "$D/archive" > "$D/archive2.txt"; snap "$D/library" > "$D/library2.txt"
      "$BIN" --inbox-agent plot --result "$D/run1.json" --library "$D/library" --out "$D/plot1.json" 2>> "$D/run.err"; p1=$?
      snap "$D/library" > "$D/library3.txt"
      "$BIN" --inbox-agent plot --result "$D/run1.json" --library "$D/library" --out "$D/plot2.json" 2>> "$D/run.err"; p2=$?
      snap "$D/library" > "$D/library4.txt"
      if [ -s "$D/plot1.json" ] && [ -s "$D/plot2.json" ]; then
        plot=$(python3 -c 'import json,sys;r=json.load(open(sys.argv[1]));print("PASS" if r["state"]=="done" else r["state"]+": "+(r.get("detail") or ""))' "$D/plot1.json")
        replot=$(python3 - "$D/plot1.json" "$D/plot2.json" "$D/library3.txt" "$D/library4.txt" <<'PY2'
import json,sys
a,b=(json.load(open(p)) for p in sys.argv[1:3])
l3=set(l.split("|")[0] for l in open(sys.argv[3])); l4=set(l.split("|")[0] for l in open(sys.argv[4]))
ok=b["counts"]["published"]==0 and not (l4-l3) and b["state"] in ("done","needsPreset")
print("PASS" if ok else f'FAIL (published {b["counts"]["published"]}, new Library files {len(l4-l3)})')
PY2
)
        mkdir -p "$D/plots"; LC_ALL=C comm -13 "$D/library2.txt" "$D/library3.txt" | cut -d'|' -f1 | grep -iE '\.png$' | while read -r f; do cp "$f" "$D/plots/$(basename "$(dirname "$f")")_$(basename "$f")"; done
        python3 - "$D/plot1.json" <<'PY2'
import json,sys,collections
r=json.load(open(sys.argv[1]))
print(f'\n   Plots: {r["state"]}' + (f' - {r["detail"]}' if r.get("detail") else ""))
p=r.get("preset")
if p: print(f'   Settings used: device plot {p["devicePlot"]}, harmonic {p["harmonic"]}, comparison {p["comparisonQuantity"]} by {p["comparisonMethod"]}, automatic plotting {"on" if p["automaticPlotting"] else "off"}')
for s in r["samples"]:
    print(f'   - sample {s["sampleUID"][:8]}: harmonics {s["harmonics"]}, devices {s["devices"]}, {len(s["datasetIDs"])} Datasets')
    for f in s["figures"]:
        print(f'       {f["kind"]} {f.get("device") or ""} {f["harmonic"]}w: {f["state"]}' + (f' - {f["detail"]}' if f.get("detail") and f["state"]!="alreadyPublished" else ""))
    for c in s["comparisons"]:
        print(f'       comparison {c["harmonic"]}w: {c["comparableGroups"]} comparable, {c["notComparableGroups"]} not comparable, {c["missingFits"]} missing fits')
    for w in s["warnings"]: print(f'       warning: {w}')
PY2
        plotsum=$(python3 - "$D/plot1.json" "$D/plot2.json" <<'PY2'
import json,sys,collections
a,b=(json.load(open(p)) for p in sys.argv[1:3])
def line(r,name):
    c=r["counts"]; kinds=collections.Counter(f'{f["kind"]} {f["harmonic"]}w {f["state"]}' for s in r["samples"] for f in s["figures"])
    return f'- {name}: state {r["state"]}; figures {c["figures"]}, published {c["published"]}, already {c["alreadyPublished"]}, skipped {c["skipped"]}, failed {c["failed"]}, cancelled {c["cancelled"]}; ' + ", ".join(f"{k} x{v}" for k,v in sorted(kinds.items()))
print(line(a,"First plot run")); print(line(b,"Second plot run"))
PY2
)
      else plot="FAIL (no plot result, exit $p1/$p2)"; fi
      snap "$IN" > "$D/after.txt"
      cmp -s "$D/before.txt" "$D/after.txt" && zw=PASS || zw="FAIL ($(diff "$D/before.txt" "$D/after.txt" | grep -c '^[<>]') entries changed)"
      if [ -s "$D/run1.json" ] && [ -s "$D/run2.json" ]; then
        run="exit $e1"; [ $e1 -eq 0 ] && run=PASS
        verdict=$(python3 - "$D/run1.json" "$D/run2.json" "$D/archive1.txt" "$D/archive2.txt" "$D/library1.txt" "$D/library2.txt" <<'PY'
import json,sys
a,b=(json.load(open(p)) for p in sys.argv[1:3])
arch_same=open(sys.argv[3]).read()==open(sys.argv[4]).read()
lib1=set(l.split("|")[0] for l in open(sys.argv[5])); lib2=set(l.split("|")[0] for l in open(sys.argv[6]))
ids=lambda r:{m["id"]:m["library"]["sourceIDs"] for m in r["measurements"]}
same_sources=all(ids(b).get(k)==v for k,v in ids(a).items() if v)
ok=b["archive"]["added"]==0 and arch_same and not (lib2-lib1) and same_sources
print("PASS" if ok else f'FAIL (added {b["archive"]["added"]}, archive same {arch_same}, new Library files {len(lib2-lib1)}, same Sources {same_sources})')
PY
)
        rerun="$verdict"
        python3 - "$D/run1.json" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]))
print(f'\n   Run: {r["state"]}')
for m in r["measurements"]:
    l=m["library"]
    print(f'   - {m["analysisInput"]}\n       archive {m["archive"]["state"]}, Source {l["source"]}, Dataset {l["dataset"]}' + (f', plot {l["plot"]}' if l.get("plot") else ""))
a=r["archive"]; L=r["library"]
print(f'\n   Archive: {a["added"]} added, {a["alreadyPresent"]} already there, {a["conflicts"]} conflicts, {a["failed"]} failed')
print(f'   Library copy: {L["state"]}, {L["stored"]} stored, {L["alreadyStored"]} already stored, {L["standardized"]} with Dataset')
PY
        summary=$(python3 - "$D/run1.json" "$D/run2.json" <<'PY'
import json,sys,collections
a,b=(json.load(open(p)) for p in sys.argv[1:3])
def line(r,name):
    A=r["archive"]; L=r["library"]
    src=collections.Counter(m["library"]["source"] for m in r["measurements"])
    ds=collections.Counter(m["library"]["dataset"] for m in r["measurements"] if m["decision"]=="apply")
    return (f'- {name}: state {r["state"]}; archive added {A["added"]}, already there {A["alreadyPresent"]}, conflicts {A["conflicts"]}, failed {A["failed"]}, not downloaded {A["notDownloaded"]}; '
            f'Library {L["state"]}, Source ' + ", ".join(f"{k} {v}" for k,v in sorted(src.items())) + "; Dataset " + (", ".join(f"{k} {v}" for k,v in sorted(ds.items())) or "none"))
print(line(a,"First run")); print(line(b,"Second run"))
print("- Decisions: " + ", ".join(f"{k} {v}" for k,v in sorted(collections.Counter(m["decision"] for m in a["measurements"]).items())))
PY
)
      else run="FAIL (no result, exit $e1/$e2)"; fi
    fi
  fi
  rm -rf "$D/SpinLab.app" "$D/library"
fi
B=$(mktemp); { echo "### #528 phase 3 local test on Mac: tests $res, confirmed run $run, second run adds nothing $rerun, batch folder unchanged $zw, batch plots $plot, second plot run adds nothing $replot"; echo; echo "- Commit: $(grep -m1 '^testing ' "$L" | cut -c9-120)"; echo "- Full suite: $(grep -E 'Test run with [0-9]+ tests' "$L" | tail -1 | cut -c1-160)"; echo "- Time: $(grep -E '^\[run_full_tests\] build took .*tests took' "$L" | tail -1)"; [ -n "$summary" ] && { echo; echo "Real-folder run into a test archive and a Library copy (counts only, no names or paths):"; echo "$summary"; }; [ -n "$plotsum" ] && echo "$plotsum"; [ -s "$D/run.err" ] && { echo; echo "- stderr lines: $(wc -l < "$D/run.err" | tr -d ' ')"; }; echo; echo "<details><summary>Failing lines</summary>"; echo; echo '~~~~'; grep -E '✘|FAIL|error:|Fatal error|crashed' "$L" | sed "s#$HOME#~#g" | cut -c1-300 | head -60; echo '~~~~'; echo; echo '</details>'; echo; echo "<details><summary>Last 60 lines</summary>"; echo; echo '~~~~'; tail -60 "$L" | sed "s#$HOME#~#g" | cut -c1-300; echo '~~~~'; echo; echo '</details>'; echo; echo '---'; echo '_Generated by [Claude Code](https://claude.ai/code)_'; } > "$B"
gh pr comment "$PR" -R Jiaze-Li/SpinLab --body-file "$B" >/dev/null && echo "   posted to #$PR"
echo "RESULT: tests $res, confirmed run $run, second run adds nothing $rerun, batch folder unchanged $zw, batch plots $plot, second plot run adds nothing $replot"
echo "Time: $(( (SECONDS-T0)/60 )) min. Test archive: ~/spinlab-528-check/archive, plot pictures: ~/spinlab-528-check/plots (delete them whenever you like)."
