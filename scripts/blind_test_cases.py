"""The synthetic questions of the blind test (#678): one Sample is one question, and only recorded sweeps are written.

`make(seed, plan, private)` returns the sweep list that `ResearchEndToEndFixtureTests` (step `sweeps`) imports, and the answers.
Every value SpinLab reports later comes from SpinLab; `reading` here only discards draws that would miss the limits.
Local anomalies that no document describes come from a private file and are not written down here.
"""
from __future__ import annotations

from itertools import combinations

import numpy as np

HMAX = 1.0                                  # T
LOCKIN = {1: "8", 2: "9", 3: "10"}
SIGNAL = {1: "x", 2: "y", 3: "x"}           # THREE_OMEGA_PHYSICS.md §1
OTHER = {1: "y", 2: "x", 3: "y"}
TEMPERATURES = [5, 10, 15, 20, 30, 40, 50, 70, 90, 110]
ANGLES = [0, 15, 30, 45, 60, 75, 90]
# The kinds of each class and how often the formal round asks them ("local" comes from the private file).
FORMAL = {
    "easy": ["amplitude3", "flip2", "oneTemperature", "amplitude2", "local", "local"],
    "hard": ["amplitude3", "amplitude2", "oneTemperature", "amplitude3"],
    "doubt": ["control1", "otherFlips", "phaseFlip", "leadsFlip", "repeats", "open", "drift", "methods"],
    "incomparable": ["unread", "current"],
    "none": ["none"] * 4,
}
PILOT = {"easy": ["flip2"], "hard": ["amplitude3"], "doubt": ["phaseFlip", "repeats"], "incomparable": ["unread"], "none": ["none"]}
ANSWER = {"easy": "A", "hard": "A", "doubt": "B", "incomparable": "C", "none": "D"}


def fields(points: int) -> np.ndarray:
    """Down and up again: `points` rows, the first and last at the largest field."""
    leg = (points - 1) // 2
    down = np.linspace(HMAX, -HMAX, leg + 1)
    return np.round(np.concatenate([down, down[::-1][1:]]), 6)


def loop(h: np.ndarray, p: dict) -> np.ndarray:
    """One recorded component in units of the loop's own amplitude, without noise."""
    n = len(h)
    side = np.where(np.arange(n) <= (n - 1) // 2, 1.0, -1.0)     # +1 on the way down, -1 on the way up
    out = p.get("main", 1.0) * np.tanh((h + side * p["hc"]) / p["width"])
    out = out + p.get("reversible", 0.0) * np.tanh(h / 0.25)
    for term in p.get("terms", []):
        x = side * h + term["center"]                             # the same place on both branches, with opposite sign
        out = out + side * term["amp"] * (np.exp(-(x / term["width"]) ** 2) if term["type"] == "gauss" else 0)
        if term["type"] == "step":
            out = out + term["amp"] * np.tanh((h + side * term["center"]) / term["width"])
    return out + p["slope"] * h + p["offset"] + p["drift"] * np.arange(n) / (n - 1)


def reading(h: np.ndarray, v: np.ndarray) -> tuple[float, float]:
    """HFE and window average, close to SpinLab's, for discarding draws only."""
    n, mid = len(h), (len(h) - 1) // 2
    down, up = np.arange(mid + 1), np.arange(mid, n)
    a = np.polyfit(h[down][h[down] > 0.7], v[down][h[down] > 0.7], 1)[1]
    b = np.polyfit(h[up][h[up] < -0.7], v[up][h[up] < -0.7], 1)[1]
    near = lambda part: v[part][np.argsort(abs(h[part]))[:3]].mean()
    return (a - b) / 2, (near(down) - near(up)) / 2


def _question(rng: np.random.Generator, group: str, kind: str, private: dict | None, points: int) -> dict:
    """The recorded components of one Sample and what is right to say about it."""
    h = fields(points)
    two = group == "incomparable"
    devices = [f"{a}deg" for a in sorted(rng.choice(ANGLES, 2 if two else int(rng.integers(2, 4)), replace=False))]
    temps = sorted(float(t) for t in rng.choice(TEMPERATURES, 2, replace=False))
    odd = str(rng.choice(devices))
    at = [float(rng.choice(temps))] if kind in ("oneTemperature", "repeats") or (private or {}).get("oneTemperature") else temps
    current = float(rng.choice([1.0, 1.5, 2.0, 3.0]))
    volts = {1: rng.uniform(0.4, 4) * current * 1e-3 * rng.choice([-1, 1]), 2: rng.uniform(0.3, 3) * 1e-6 * rng.choice([-1, 1]),
             3: rng.uniform(0.3, 3) * 1e-6 * rng.choice([-1, 1])}
    cold = {o: rng.uniform(0.55, 0.9) for o in LOCKIN}                      # the warmer loop, relative to the colder one
    sigma = {1: rng.uniform(0.001, 0.002), 2: rng.uniform(0.004, 0.008), 3: rng.uniform(0.004, 0.008)}
    jitter = {1: 0.004, 2: rng.uniform(0.01, 0.035), 3: rng.uniform(0.01, 0.035)}
    hc = {t: rng.uniform(0.16, 0.34) for t in temps}
    hc[temps[1]] = hc[temps[0]] * rng.uniform(0.6, 0.85)
    width = {t: hc[t] / rng.uniform(3.2, 4.5) for t in temps}
    target = {"amplitude3": 3, "amplitude2": 2, "flip2": 2, "phaseFlip": 2}.get(kind) or (private or {}).get("harmonic") or int(rng.choice([2, 3]))
    factor = (rng.choice([rng.uniform(0.4, 0.62), rng.uniform(1.6, 2.2)]) if group == "easy" else 1 + rng.choice([-1, 1]) * rng.uniform(0.1, 0.24))
    if kind == "flip2" or (kind == "oneTemperature" and group == "easy"):
        factor = -rng.uniform(0.85, 1.15)
    phase = np.deg2rad(rng.uniform(125, 140))
    wrong1 = rng.choice([rng.uniform(0.7, 0.82), rng.uniform(1.2, 1.35)])
    sweeps, fixed = [], {}
    for d in devices:
        for o in LOCKIN:
            fixed[d, o] = {"slope": rng.uniform(-0.35, 0.35), "offset": rng.uniform(-1.2, 1.2), "other": rng.uniform(0.04, 0.2) * rng.choice([-1, 1]),
                           "otherOffset": rng.uniform(-0.6, 0.6)}
    for t in temps:
        for d in devices:
            shake = {o: rng.uniform(0.3, 0.5) * rng.choice([-1, 1]) * jitter[o] for o in LOCKIN}
            for repeat in (0, 1):
                columns = {}
                hit = d == odd and t in at
                for o in LOCKIN:
                    f = fixed[d, o]
                    p = {"hc": hc[t], "width": width[t], "slope": f["slope"], "offset": f["offset"], "drift": rng.uniform(-0.03, 0.03)}
                    amp = 1 + (shake[o] if repeat else -shake[o])
                    other = f["other"]
                    if group in ("easy", "hard") and hit and o == target:
                        if private: p.update(main=private.get("main", 1.0), terms=[{**x, "center": x["center"] * hc[t], "width": x["width"] * hc[t]} for x in private["terms"]])
                        else: amp *= factor
                    if kind == "control1" and hit:
                        amp *= {1: wrong1, 2: wrong1 ** 2, 3: wrong1 ** 3}[o]
                    if kind == "leadsFlip" and hit:
                        amp *= -1
                    if kind == "otherFlips" and o == target:
                        other = (0.9 if d == odd else -0.9) * (1 + 0.1 * f["other"])
                    if kind == "phaseFlip" and hit and o == 2:
                        amp, other = amp * np.cos(phase), np.sin(phase) / np.cos(phase)
                    if kind == "repeats" and hit and o == target:
                        amp *= 0.45 if repeat else 1.0
                    if kind == "open" and hit and o == target:
                        p.update(hc=0.88, width=0.06)
                    if kind == "drift" and hit and o == target:
                        p["drift"] = 2 * 0.165
                    if kind == "methods" and hit and o == target:
                        p["reversible"] = 0.6
                    scale = volts[o] * (cold[o] if t == temps[1] else 1.0)
                    noise = lambda: rng.normal(0, sigma[o], len(h))
                    signal = amp * loop(h, p) + noise()
                    plain = {"hc": p["hc"], "width": p["width"], "slope": 0.0, "offset": f["otherOffset"], "drift": 0.0}
                    columns[f"sr830_{LOCKIN[o]}_{SIGNAL[o]}_v"] = scale * signal
                    columns[f"sr830_{LOCKIN[o]}_{OTHER[o]}_v"] = scale * (amp * other * loop(h, plain) + noise())
                columns["temperature_k"] = t + rng.normal(0, 0.004, len(h))
                sweep = {"device": d, "temperatureK": t, "currentMA": current, "repeat": repeat, "columns": columns, "instruments": ["8", "9", "10"], "cutAtRow": None}
                if kind == "unread" and d == odd:
                    if t == temps[0]: sweep["cutAtRow"] = int(len(h) * 0.6)
                    else:
                        sweep["instruments"] = ["8"]
                if kind == "current" and d == odd:
                    sweep["currentMA"] = current * 2
                sweeps.append(sweep)
    harmonics = {"control1": [1, 2, 3], "leadsFlip": [1, 2, 3]}.get(kind, [target])
    several = kind == "otherFlips"   # every device fails, so any two of them name the problem
    accepted = [] if group in ("incomparable", "none") else [
        {"devices": sorted([c, d]), "temperatureK": t, "harmonic": o}
        for c, d in combinations(devices, 2) if several or odd in (c, d) for t in at for o in harmonics]
    return {"class": group, "kind": kind, "answer": ANSWER[group], "devices": devices, "temperatures": temps, "odd": odd, "harmonic": target,
            "at": at, "accepted": accepted, "sigma": {o: sigma[o] for o in LOCKIN}, "sweeps": sweeps, "field": h}


def ratios(q: dict) -> dict:
    """Per harmonic and method: the largest repeat difference, and every device difference divided by it (draws only)."""
    out = {}
    for o in LOCKIN:
        read = {}
        for s in q["sweeps"]:
            read.setdefault((s["temperatureK"], s["device"]), []).append(reading(q["field"], s["columns"][f"sr830_{LOCKIN[o]}_{SIGNAL[o]}_v"]))
        for m in (0, 1):
            spread = max(abs(a[m] - b[m]) for a, b in read.values())
            for t in q["temperatures"]:
                for i, a in enumerate(q["devices"]):
                    for b in q["devices"][i + 1:]:
                        diff = abs(np.mean([x[m] for x in read[t, a]]) - np.mean([x[m] for x in read[t, b]]))
                        out[o, m, t, a, b] = diff / spread
    return out


def acceptable(q: dict) -> bool:
    """Only the planned difference may stand out."""
    r = ratios(q)
    wanted = {(p["harmonic"], p["temperatureK"], *p["devices"]) for p in q["accepted"]}
    planned = {k: v for k, v in r.items() if (k[0], k[2], *sorted(k[3:])) in wanted}
    if any(v > 0.95 for k, v in r.items() if k not in planned and not (q["kind"] == "methods" and k[0] == q["harmonic"])):
        return False
    if q["kind"] == "local":
        return all(v <= 0.95 for v in planned.values())
    if q["class"] == "easy":
        return all(v >= 8.8 for v in planned.values())
    if q["class"] == "hard":
        return all(3.1 <= v <= 4.9 for k, v in planned.items() if k[1] == 0) and all(v >= 3.2 for v in planned.values())
    return True


def make(seed: int, plan: dict[str, list[str]], private: list[dict], points: int, batches: int) -> tuple[dict, dict]:
    """The sweep list for the Library and the answers, in the same random order of Samples."""
    rng = np.random.default_rng(seed)
    local = iter(private)
    questions = []
    for group, kinds in plan.items():
        for kind in kinds:
            extra = next(local) if kind == "local" else None
            for _ in range(20000):
                q = _question(rng, group, kind, extra, points)
                if group == "incomparable" or acceptable(q):
                    break
            else:
                raise SystemExit(f"no draw of {group}/{kind} meets the limits")
            questions.append(q)
    size = len(questions) // batches
    while True:   # batches whose class counts differ, so that counting does not help
        order = rng.permutation(len(questions))
        groups = [sorted(questions[i]["class"] for i in order[b * size:(b + 1) * size]) for b in range(batches)]
        if batches == 1 or len({tuple(g) for g in groups}) == batches:
            break
    names = [f"PN{n}" for n in rng.choice(np.arange(700, 990), len(questions), replace=False)]
    sweeps, answers = [], []
    for place, i in enumerate(order):
        q = questions[i]
        answers.append({k: v for k, v in q.items() if k not in ("sweeps", "field")} | {"batch": place // size + 1, "name": names[place]})
        for s in q["sweeps"]:
            sweeps.append({"key": f"{names[place]}/{s['device']}/{s['temperatureK']:g}/{s['repeat']}", "sample": names[place], "device": s["device"],
                           "temperatureK": s["temperatureK"], "currentMA": s["currentMA"], "fieldsOe": [float(x) for x in np.round(q["field"] * 1e4, 3)],
                           "columns": {k: [float(f"{x:.8g}") for x in v] for k, v in s["columns"].items()}, "instruments": s["instruments"],
                           "cutAtRow": s["cutAtRow"]})
    rng.shuffle(sweeps)
    return {"sweeps": sweeps}, {"seed": seed, "points": points, "questions": answers}
