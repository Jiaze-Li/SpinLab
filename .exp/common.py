def heights(tag, variants, rounds, parallel, times, nice):
    run_many(tag, ["ExpFieldHeightTests"], {"EXP_VARIANTS": ",".join(variants), "EXP_ROUNDS": str(rounds)}, parallel, times, nice)
    import glob
    ok, off, ex = collections.Counter(), collections.Counter(), {}
    for f in glob.glob(f"explogs/{tag}-*.log"):
        for m in re.finditer(r"\[H\] (\S+) r(\d+) (ok|OFF) (.*)", open(f, errors="replace").read()):
            (ok if m[3] == "ok" else off)[m[1]] += 1
            if m[3] == "OFF": ex.setdefault(m[1], []).append(f"{f[-8:-4]} r{m[2]} {m[4]}")
    heal = collections.Counter(x for f in glob.glob(f"explogs/{tag}-*.log") for x in re.findall(r"\[HEAL\].*", open(f, errors="replace").read()))
    for x, n in heal.most_common(): print(f"  x{n} {x}", flush=True)
    for v in variants: print(f"  [HEIGHT] {tag} {v}: {off[v]} off of {ok[v]+off[v]}", *ex.get(v, [])[:5], sep="\n        ", flush=True)
V = ["app", "copy", "primary", "noFocus", "noTasks", "flexible", "label", "surface", "app/30", "surface/30"]
