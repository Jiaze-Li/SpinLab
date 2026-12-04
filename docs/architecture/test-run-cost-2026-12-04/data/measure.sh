#!/bin/bash
M="$1"; L="$M/logs"; R="$L/results.txt"
cd "$M/src" || exit 1
others() { pgrep -f "swiftpm-testing-helper|/swift-test|/swift-build" >/dev/null; }
quiet() { local n=0; while [ $n -lt 3 ]; do if others; then n=0; else n=$((n+1)); fi; sleep 10; done; }
step() { # name timeout cmd...
  local name="$1" t="$2"; shift 2; quiet
  local l0; l0=$(sysctl -n vm.loadavg)
  local s; s=$(python3 -c 'import time;print(time.time())')
  timeout "$t" "$@" > "$L/$name.log" 2>&1; local rc=$?
  local d; d=$(python3 -c "import time;print(round(time.time()-$s,1))")
  local c=no; others && c=yes
  echo "$name rc=$rc secs=$d load_before=$l0 load_after=$(sysctl -n vm.loadavg) competitor_at_end=$c" >> "$R"
}
FILTER=$(sed -n 's/.*swift test --filter "\(.*\)"/\1/p' .github/workflows/controls-contract-guard.yml)
rm -rf .build
step cold_build 900 swift build --build-tests
step noop_build 300 swift build --build-tests
step full_test_1 900 swift test --skip-build
step full_test_2 900 swift test --skip-build
step controls_filter 900 swift test --skip-build --filter "$FILTER"
find Sources Tests -name '*.swift' -exec touch {} +
step touch_all_rebuild 900 swift build --build-tests
printf '\nprivate func zzMeasureProbe() {}\n' >> Tests/SpinLabAppTests/LibraryWriteLeaseTests.swift
step edit_one_test_file 900 swift build --build-tests
printf '\nprivate func zzMeasureProbe() {}\n' >> Sources/SpinLabApp/Storage/LibraryWriteLease.swift
step edit_one_source_file 900 swift build --build-tests
step guard_scan 600 ./scripts/check_controls_contract.sh
step guard_selftest 600 ./scripts/test_controls_contract.sh
rm -rf "$M/clone"; mkdir -p "$M/clone"; (cd "$M/src" && tar --exclude .build -cf - . ) | tar -xf - -C "$M/clone"
step clone_copy 600 cp -Rc "$M/src/.build" "$M/clone/.build"
step clone_build 900 swift build --build-tests --package-path "$M/clone"
# instrument the Rules global-state gate in the throwaway copy
python3 - <<'PY'
p="Tests/SpinLabAppTests/Support/RulesGlobalStateTrait.swift"
s=open(p).read()
s=s.replace("        await RulesGlobalStateGate.shared.acquire()\n","""        let clock = ContinuousClock()
        let t0 = clock.now
        await RulesGlobalStateGate.shared.acquire()
        let t1 = clock.now
        defer {
            let line = "\\(t0.duration(to: t1))\\t\\(t1.duration(to: clock.now))\\t\\(test.id)\\n"
            if let path = ProcessInfo.processInfo.environment["GATE_LOG"] {
                if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
                if let h = FileHandle(forWritingAtPath: path) { _ = try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close() }
            }
        }
""")
open(p,"w").write(s)
PY
step gate_build 900 swift build --build-tests
GATE_LOG="$L/gate.tsv" step full_test_gate 900 swift test --skip-build
step serial_test 1500 swift test --skip-build --no-parallel
step hotspot_build 900 swift build --build-tests --scratch-path "$M/hot" -Xswiftc -Xfrontend -Xswiftc -warn-long-function-bodies=500 -Xswiftc -Xfrontend -Xswiftc -warn-long-expression-type-checking=500
echo DONE >> "$R"
