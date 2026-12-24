import glob
def load(n): return [subprocess.Popen(["nice", "-n", "10", sys.executable, "-c", "while True: pass"]) for _ in range(n)]
ps = load(12)
try: run_many("strict", ["ExpStrictTests"], {"EXP_SECS": "100"}, 6, 2)
finally:
    for p in ps: p.kill()
t = "\n".join(open(f, errors="replace").read() for f in sorted(glob.glob("explogs/strict-*.log")))
for x in re.findall(r"\[(?:RAW|AFTERFAIL|STRICT)\].*", t): print(x[:300], flush=True)
v = [list(map(int, m)) for m in re.findall(r"surfaces=(\d+) misread=(\d+) differ-before=(\d+) differ-after=(\d+)", t)]
print("[TOTAL] surfaces, misread, differ before, differ after:", [sum(c) for c in zip(*v)], flush=True)
