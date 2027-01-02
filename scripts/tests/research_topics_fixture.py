#!/usr/bin/env python3
"""Synthetic two-week research-topic fixture for the Web Library topic pages (Contract v1, issue #666).

Everything here is generated: no real Library, Sample or measurement is read. It writes
``<out>/research/index.json`` and the per-topic folders in the layout the pages consume:

  research/<topicID>/topic.json, status.json
  research/<topicID>/updates/<updateID>/update.json, figures/<figureID>.png + .json

Shape (so layout problems show): topic A has three updates (Samples 1-10, then 11-20, then a correction with no
figures), a counterexample that a later update overturns, a condition mismatch, and drawn / missing / failed
combinations. Topic B shares Sample PN3 with topic A. One Dataset of topic A was revised after use and one is missing.

  python3 scripts/tests/research_topics_fixture.py <out public dir> [--no-images]
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import random
import sys
from pathlib import Path

SCHEMA_TOPIC = "spinlab.research-topic/v1"
SCHEMA_UPDATE = "spinlab.research-update/v1"
TEMPS = (30, 60)
HARMONICS = (1, 3)
VIEWS = ("raw", "processed", "fit")
TOPIC_A, TOPIC_B = "top_harmonic_ahe", "top_hc_vs_t"
UPD_A1, UPD_A2, UPD_A3, UPD_B1 = "upd_a1_first_ten", "upd_a2_next_ten", "upd_a3_hc_unit", "upd_b1_hc_t"
UPD_R2 = "upd_r2_remeasure"


def sample(n: int) -> dict:
    # PN20 sits on another substrate, so a Sample comparison must not offer it against the STO(111) Samples.
    # PN4 has a Library ID of the older form.
    return {"uid": f"smp_pn{n:02d}", "name": f"PN{n}-a", "batch": "PN", "substrate": "LAO(001)" if n == 20 else "STO(111)", "webSampleID": "PN4||STO|111" if n == 4 else f"PN{n}-a"}


def dataset_id(n: int, harmonic: int, temp: int) -> str:
    return f"dst_pn{n:02d}_h{harmonic}_{temp}k"


def tool_result(n: int, temp: int) -> dict:
    """A result of `tool symmetry` as SpinLab stores it, with every field the result of an analysis can have."""
    ids = [f"dst_pn{n:02d}_h3_{temp}k_{a}" for a in range(0, 360, 30)]
    rows = [f"{a}.0,{round(0.002 + 0.0005 * math.cos(math.radians(3 * a)), 7)},{a}deg,3.0,{temp}.0,0.002,17.0,{uid}" for a, uid in zip(range(0, 360, 30), ids)]
    s = sample(n)
    return {"id": "sym-1a2b3c4d", "tool": "symmetry", "title": "对称性", "toolVersion": 4, "sampleUID": s["uid"], "sample": s["name"], "quantity": "R_AHE", "method": "HFE",
            "conditions": ["harmonic 3", f"temperature {temp} K", "current 0.002 A", "frequency 17 Hz"], "state": "conclusion",
            "summary": ["结论：3 重，可信度 99%", "3 重成分：幅度 0.0005，第一个峰在 0°"], "sources": ["R(θ) = a₀ + Σ（Liang et al. (2008)，doi:10.1198/016214507000001337）"],
            "table": "\n".join(["angle_deg,value_ohm,device,harmonic,temperature_K,current_A,frequency_Hz,source", *rows]) + "\n",
            "datasets": [{"id": uid, "revision": 1} for uid in ids]}


def compare_tool_result(n1: int, n2: int, temp: int) -> dict:
    """A result of `analyze compare` as SpinLab stores it, comparing two Samples across frontEnergy."""
    samples = [sample(n1), sample(n2)]
    ids = [f"dst_pn{n:02d}_h3_{temp}k_0" for n in (n1, n2)]
    rows = [f"{x},{s['name']},{y},0deg,{temp}.0,{uid}" for x, s, y, uid in zip((1.5, 2.5), samples, (0.002, 0.0032), ids)]
    return {"id": "cmp-1a2b3c4d", "tool": "compare", "title": "对比", "toolVersion": 1, "sampleUID": samples[0]["uid"], "sampleUIDs": [s["uid"] for s in samples],
            "sample": ", ".join(s["name"] for s in samples), "quantity": "R_AHE", "method": "HFE",
            "conditions": ["by frontEnergy", "STO(111)", "harmonic 3", f"temperature {temp} K", "current 0.002 A", "frequency 17 Hz"], "state": "compared",
            "summary": ["R_AHE(3ω) HFE vs frontEnergy (mJ): increasing across 2 groups (span Δ = 0.0012 Ω, slope = 0.0012 Ω/mJ).",
                        "Groups: 1.5 mJ: 0.002 Ω (n=1); 2.5 mJ: 0.0032 Ω (n=1)."],
            "table": "\n".join(["frontEnergy_mJ,sample,R_AHE_Ω,device,temperature_K,source", *rows]),
            "datasets": [{"id": uid, "revision": 1} for uid in ids]}


def digest(payload: dict) -> str:
    body = json.dumps({k: v for k, v in payload.items() if k != "contentDigest"}, sort_keys=True)
    return "sha256:" + hashlib.sha256(body.encode()).hexdigest()[:24]


def loop(rng: random.Random, harmonic: int, temp: int, device_scale: float, view: str):
    """A believable harmonic Hall loop: hysteretic tanh for 1w, odd-harmonic shape for 3w."""
    field = [(-1.0 + i * 2.0 / 79) for i in range(80)]
    hc = 0.25 - 0.0012 * (temp - 30)
    amp = 0.0020 * device_scale * (1.0 if harmonic == 1 else 0.12)
    up, down = [], []
    for h in field:
        core = math.tanh((h - hc) * 9) if harmonic == 1 else math.tanh((h - hc) * 9) * (1 - 0.6 * math.tanh(h * 3) ** 2)
        core2 = math.tanh((h + hc) * 9) if harmonic == 1 else math.tanh((h + hc) * 9) * (1 - 0.6 * math.tanh(h * 3) ** 2)
        up.append(amp * core)
        down.append(amp * core2)
    noise = amp * (0.06 if view == "raw" else 0.02)
    offset = amp * 0.35 if view == "raw" else 0.0
    sweep_up = [v + offset + rng.gauss(0, noise) for v in up]
    sweep_down = [v + offset + rng.gauss(0, noise) for v in down]
    return field, sweep_up, sweep_down


def draw_png(path: Path, fig: dict, rng: random.Random) -> dict:
    import matplotlib

    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    path.parent.mkdir(parents=True, exist_ok=True)
    plt.rcParams.update({"font.size": 11, "font.family": "DejaVu Sans"})
    fig_obj, ax = plt.subplots(figsize=(6.4, 4.4), dpi=100)
    series = []
    if fig["kind"] == "loopOverlay":
        if fig.get("devices"):
            # A batch figure: every device of the Sample at this temperature, one colour and one solid line each.
            palette = ["#6b7280", "#2563eb", "#dc2626", "#16a34a"]
            scales = fig.get("scales") or [1.0 - 0.07 * i for i in range(len(fig["devices"]))]
            drawn = [(label, scales[i], palette[i % len(palette)]) for i, label in enumerate(fig["devices"])]
        else:
            drawn = [(fig["referenceDevice"], 1.0, "#6b7280"), (fig["device"], 0.93, "#2563eb")]
        for label, scale, color in drawn:
            field, up, down = loop(rng, fig["harmonic"], fig["temperatureK"], scale, fig["view"])
            if fig.get("devices"):
                ax.plot(field + field[::-1], up + down[::-1], color=color, lw=1.6, label=label)
            else:
                ax.plot(field, up, color=color, lw=1.6, label=f"{label} up")
                ax.plot(field, down, color=color, lw=1.6, ls="--", label=f"{label} down")
            series.append({"name": label, "x": [round(v, 4) for v in field[::4]], "y": [round(v, 7) for v in up[::4]]})
        if fig["view"] == "fit":
            field, up, _ = loop(rng, fig["harmonic"], fig["temperatureK"], 0.93, "processed")
            ax.plot(field, [v * 1.01 for v in up], color="#dc2626", lw=1.0, label="fit")
        ax.set_xlabel("µ₀H (T)")
        ax.set_ylabel(f"R{fig['harmonic']}ω (Ω)")
        ax.set_title(f"{fig['sampleName']}  {fig['temperatureK']} K  {fig['harmonic']}ω  {fig['view']}")
    else:
        temps = [30, 40, 50, 60]
        base = 0.0020 if fig["kind"] == "raheVsT" else 0.25
        y = [base * (1 - 0.004 * (t - 30)) + rng.gauss(0, base * 0.02) for t in temps]
        ax.errorbar(temps, y, yerr=base * 0.03, fmt="o-", color="#2563eb", capsize=3)
        ax.set_xlabel("T (K)")
        ax.set_ylabel("R_AHE (Ω)" if fig["kind"] == "raheVsT" else "Hc (T)")
        ax.set_title(fig["caption"])
        series.append({"name": fig["kind"], "x": temps, "y": [round(v, 6) for v in y]})
    ax.grid(alpha=0.25)
    if ax.get_legend_handles_labels()[0]:
        ax.legend(loc="lower right", fontsize=9, frameon=False)
    fig_obj.tight_layout()
    fig_obj.savefig(path, facecolor="white")
    plt.close(fig_obj)
    return {"schema": "spinlab.research-figure-data/v1", "xLabel": ax.get_xlabel(), "yLabel": ax.get_ylabel(), "series": series}


class UpdateBuilder:
    def __init__(self, topic: str, update_id: str, previous: str | None, created: str, kind: str, title: str, summary: str):
        self.u = {"schema": SCHEMA_UPDATE, "id": update_id, "topicID": topic, "previousUpdateID": previous, "createdAt": created,
                  "kind": kind, "title": title, "summary": summary, "author": {"kind": "agent", "name": "research-agent (synthetic)"},
                  "appVersion": "7.24.0", "claims": [], "synthesis": {"known": [], "uncertain": [], "conflicts": [], "next": []},
                  "evidence": [], "samples": [], "inputs": {"selected": 0, "analyzed": 0, "excluded": 0, "failed": 0, "items": []},
                  "figures": [], "coverage": []}
        self.n_evidence = 0

    def evidence(self, n: int, harmonic: int, temp: int, quantity: str, value: float, unit: str, *, current=0.002, freq=17.0,
                 rev=1, method="HFE", figures=(), device="30deg", computed=False) -> str:
        self.n_evidence += 1
        eid = f"e{self.n_evidence}"
        s = sample(n)
        self.u["evidence"].append({"id": eid, "sampleUID": s["uid"], "sample": s["name"], "device": device, "harmonic": harmonic,
                                   "temperatureK": temp, "currentRmsA": current, "frequencyHz": freq,
                                   "datasets": [{"id": dataset_id(n, harmonic, temp), "revision": rev}], "quantity": quantity,
                                   "method": method, "value": value, "unit": unit,
                                   "parameters": {"fit window": "±0.6 T", "offset removed": "yes", "averages": "4"}, "figures": list(figures)})
        if computed:  # written by SpinLab only, for a number it computed itself
            self.u["evidence"][-1]["computed"] = {"signal": f"{harmonic}ω {'Y' if harmonic == 2 else 'X'}", "algorithm": 1}
        return eid

    def claim(self, cid: str, text: str, state: str, change: str, scope: str, *, against=(), limits=(), counter=(), evidence=()):
        self.u["claims"].append({"id": cid, "text": text, "state": state, "change": change, "against": [{"updateID": a, "claimID": c} for a, c in against],
                                 "scope": scope, "limits": list(limits), "counterEvidence": list(counter), "evidence": list(evidence)})

    def ref(self, which: str, update_id: str, claim_id: str):
        self.u["synthesis"][which].append({"updateID": update_id, "claimID": claim_id})


def standard_figures(b: UpdateBuilder, numbers, rng: random.Random, topic_folder: Path, images: bool, odd: dict, conditions: dict | None = None):
    """Coverage rows for every Sample x temperature x harmonic and the figures behind the drawn ones."""
    for n in numbers:
        s = sample(n)
        if s["uid"] not in [x["uid"] for x in b.u["samples"]]:
            b.u["samples"].append(s)
        for temp in TEMPS:
            for harmonic in HARMONICS:
                state = odd.get((n, temp, harmonic), "drawn")
                row = {"sampleUID": s["uid"], "temperatureK": temp, "harmonic": harmonic, "device": "30deg", "referenceDevice": "0deg",
                       "state": state, "reason": None, "figures": []}
                reasons = {
                    "missingReference": "No 0deg reference loop at this temperature.",
                    "missingHarmonic": f"The file has no {harmonic}ω column.",
                    "readFailure": "The measurement file could not be read (truncated at line 412).",
                    "fitFailure": "The loop fit did not converge; raw and processed figures are kept.",
                    "notComparable": "Excitation frequency 33 Hz differs from the reference at 17 Hz.",
                    "ambiguous": "Two Datasets match this condition; none was chosen.",
                }
                status = "analyzed" if state in ("drawn", "fitFailure") else ("failed" if state == "readFailure" else "excluded")
                if state != "drawn":
                    row["reason"] = reasons[state]
                current = (conditions or {}).get((n, temp, harmonic), 0.002)
                if state in ("drawn", "fitFailure"):
                    for view in VIEWS:
                        if view == "fit" and state == "fitFailure":
                            continue
                        fid = f"fig_{b.u['id'][4:6]}_{n:02d}_{temp}k_h{harmonic}_{view}"
                        fig = {"id": fid, "kind": "loopOverlay", "view": view, "sampleUID": s["uid"], "harmonic": harmonic, "temperatureK": temp,
                               "referenceDevice": "0deg", "device": "30deg",
                               "conditions": {"currentRmsA": current, "frequencyHz": 17.0, "method": "HFE"},
                               "datasets": [{"id": dataset_id(n, harmonic, temp), "revision": 1}], "repeats": 4, "unit": "Ω",
                               "caption": f"{s['name']} at {temp} K, {harmonic}ω, {view}: 30deg against the 0deg reference",
                               "image": f"figures/{fid}.png", "data": f"figures/{fid}.json", "width": 640, "height": 440,
                               "featured": view == "processed" and harmonic == 3 and temp == 30 and n in (1, 4, 11, 14)}
                        if images:
                            data = draw_png(topic_folder / fig["image"], {**fig, "sampleName": s["name"]}, rng)
                            (topic_folder / fig["data"]).write_text(json.dumps(data), encoding="utf-8")
                        b.u["figures"].append(fig)
                        row["figures"].append(fid)
                b.u["coverage"].append(row)
                b.u["inputs"]["selected"] += 1
                b.u["inputs"]["analyzed"] += status == "analyzed"
                b.u["inputs"]["excluded"] += status == "excluded"
                b.u["inputs"]["failed"] += status == "failed"
                b.u["inputs"]["items"].append({"datasetID": dataset_id(n, harmonic, temp), "sourceID": f"src_pn{n:02d}", "sampleUID": s["uid"],
                                               "status": status, "reasons": [row["reason"]] if row["reason"] else []})
    for kind, caption in (("raheVsT", "R_AHE against temperature, all Samples in this update"), ("hcVsT", "Hc against temperature, all Samples in this update")):
        fid = f"fig_{b.u['id'][4:6]}_{kind}"
        fig = {"id": fid, "kind": kind, "view": "processed", "sampleUID": None, "harmonic": 3, "temperatureK": None, "referenceDevice": "0deg",
               "device": "30deg", "conditions": {"currentRmsA": 0.002, "frequencyHz": 17.0, "method": "HFE"}, "datasets": [], "repeats": 1,
               "unit": "Ω" if kind == "raheVsT" else "T", "caption": caption, "image": f"figures/{fid}.png", "data": f"figures/{fid}.json",
               "width": 640, "height": 440, "featured": True}
        if images:
            (topic_folder / fig["data"]).write_text(json.dumps(draw_png(topic_folder / fig["image"], fig, rng)), encoding="utf-8")
        b.u["figures"].append(fig)


def write_update(topic_dir: Path, b: UpdateBuilder) -> dict:
    b.u["contentDigest"] = digest(b.u)
    path = topic_dir / "updates" / b.u["id"] / "update.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(b.u, indent=1, ensure_ascii=False), encoding="utf-8")
    return b.u


def build(out: Path, images: bool = True) -> None:
    rng = random.Random(666)
    root = out / "research"
    a_dir, b_dir = root / TOPIC_A, root / TOPIC_B
    a_updates: list[dict] = []

    # ---- topic A, update 1: Samples 1-10 ----
    b = UpdateBuilder(TOPIC_A, UPD_A1, None, "2026-12-01T09:30:00Z", "newMeasurement", "First ten PN Samples at 30° against 0°",
                      "On PN1 to PN10 the 30° device reproduces the 0° reference R_AHE to within 8% at both temperatures. PN7 is the exception.")
    folder = a_dir / "updates" / UPD_A1
    standard_figures(b, range(1, 11), rng, folder, images,
                     {(4, 60, 3): "missingHarmonic", (6, 30, 1): "missingReference", (9, 60, 3): "readFailure", (2, 60, 3): "fitFailure",
                      (5, 30, 1): "ambiguous"})
    es = [b.evidence(n, 3, 30, "R_AHE", round(0.0020 + (n % 3) * 0.00004, 5), "Ω", figures=[f"fig_a1_{n:02d}_30k_h3_processed"]) for n in range(1, 11) if n != 7]
    e_pn7 = b.evidence(7, 3, 30, "R_AHE", 0.0031, "Ω", figures=["fig_a1_07_30k_h3_processed"])
    e_hc = [b.evidence(n, 1, t, "Hc", hc, "T", method="WA", figures=[f"fig_a1_{n:02d}_{t}k_h1_processed"]) for n, t, hc in
            ((1, 30, 0.25), (1, 60, 0.20), (3, 30, 0.26), (3, 60, 0.21), (8, 30, 0.24), (8, 60, 0.19))]
    b.claim("c1", "R_AHE at 30° matches the 0° reference to within 8% on PN1–PN10, except PN7.", "supported", "new",
            "Third harmonic, 30 K, 2 mA rms at 17 Hz, HFE method.", limits=["Nine Samples agree; one disagrees (c3).", "One temperature only."], evidence=es)
    b.claim("c2", "Hc is about 20% lower at 60 K than at 30 K.", "uncertain", "new", "First harmonic, three Samples with both temperatures.",
            limits=["Two temperatures cannot show the shape of the trend.", "Only PN1, PN3 and PN8 have both temperatures analysed."], evidence=e_hc)
    b.claim("c3", "PN7 does not follow the 0° reference: its R_AHE is 55% larger.", "conflicting", "new", "PN7 only, 30 K, third harmonic.",
            limits=["Cause not identified."], counter=es[:2], evidence=[e_pn7])
    for c in ("c1", "c2"):
        b.ref("known" if c == "c1" else "uncertain", UPD_A1, c)
    b.u["synthesis"]["conflicts"].append({"text": "PN7 disagrees with the other nine Samples.", "claims": [{"updateID": UPD_A1, "claimID": "c3"}]})
    b.u["synthesis"]["next"] = ["Measure PN11 to PN20 under the same conditions.", "Check the excitation current used for PN7."]
    a_updates.append(write_update(a_dir, b))

    # ---- update 2a (a re-measurement before update 2): PN3 and PN5 measured again. PN3 at 30 K third harmonic now uses 4 mA instead of 2 mA (a
    # combination present in both weeks under different current); PN5 at 60 K first harmonic was drawn in week 1 and fails to
    # read now, so the topic page must keep week 1's figure and show the failure.
    b = UpdateBuilder(TOPIC_A, UPD_R2, UPD_A1, "2026-12-10T10:00:00Z", "newMeasurement", "PN3 and PN5 measured again",
                      "PN3 and PN5 were measured a second time. PN3 at 30 K now uses 4 mA; PN5 at 60 K first harmonic could not be read.")
    folder = a_dir / "updates" / UPD_R2
    standard_figures(b, [3, 5], rng, folder, images, {(5, 60, 1): "readFailure"}, {(3, 30, 3): 0.004})
    b.claim("c1", "PN3 at 4 mA gives the same R_AHE as at 2 mA to within 3%.", "supported", "new", "PN3, 30 K, third harmonic.",
            limits=["One Sample."], evidence=[b.evidence(3, 3, 30, "R_AHE", 0.00203, "Ω", current=0.004, figures=["fig_r2_03_30k_h3_processed"])])
    b.ref("known", UPD_R2, "c1")
    b.u["synthesis"]["next"] = ["Re-read the PN5 file at 60 K."]
    a_updates.append(write_update(a_dir, b))

    # ---- update 2: Samples 11-20, overturns c3, revises c2 ----
    b = UpdateBuilder(TOPIC_A, UPD_A2, UPD_R2, "2026-12-12T14:05:00Z", "newMeasurement", "PN11–PN20 and the PN7 current mismatch",
                      "PN11 to PN20 agree with the reference as well. PN7 was measured at 4 mA, not 2 mA, which explains its excess. Hc falls less than first thought.")
    folder = a_dir / "updates" / UPD_A2
    standard_figures(b, range(11, 21), rng, folder, images,
                     {(13, 30, 1): "notComparable", (13, 30, 3): "notComparable", (13, 60, 1): "notComparable", (13, 60, 3): "notComparable",
                      (18, 30, 3): "missingReference", (16, 60, 1): "fitFailure", (20, 60, 3): "readFailure"})
    es2 = [b.evidence(n, 3, 30, "R_AHE", round(0.0021 + (n % 4) * 0.00003, 5), "Ω", rev=2 if n == 12 else 1, computed=True,
                      figures=[f"fig_a2_{n:02d}_30k_h3_processed"]) for n in range(11, 21) if n not in (13, 18)]
    e7 = b.evidence(7, 3, 30, "R_AHE", 0.0020, "Ω", current=0.004, figures=[], method="HFE")
    b.u["samples"].append(sample(7))
    e_hc2 = [b.evidence(n, 1, t, "Hc", hc, "T", method="WA", figures=[f"fig_a2_{n:02d}_{t}k_h1_processed"]) for n, t, hc in
             ((11, 30, 0.27), (11, 60, 0.23), (14, 30, 0.25), (14, 60, 0.22), (17, 30, 0.26), (17, 60, 0.22))]
    b.claim("c1", "The 30° device matches the 0° reference on PN11–PN20 as well; 18 of 20 Samples now agree.", "supported", "supports",
            "Third harmonic, 30 K, 2 mA rms at 17 Hz.", against=[(UPD_A1, "c1")], limits=["PN13 was measured at 33 Hz and is not compared.", "PN18 has no 30 K reference."],
            evidence=es2)
    b.claim("c2", "Hc is about 12% lower at 60 K than at 30 K.", "uncertain", "revises", "First harmonic, six Samples with both temperatures.",
            against=[(UPD_A1, "c2")], limits=["Still two temperatures only."], evidence=e_hc2)
    b.claim("c3", "PN7 is not an outlier: at the same 2 mA scale its R_AHE matches the reference.", "supported", "overturns",
            "PN7, 30 K, third harmonic, 4 mA rms rescaled to 2 mA.", against=[(UPD_A1, "c3")],
            limits=["Rescaling assumes linear response up to 4 mA, which is untested."], evidence=[e7])
    b.claim("c4", "PN15 may reverse the sign of its third-harmonic loop at 60 K.", "uncertain", "new", "PN15 only.",
            limits=["One Sample, one loop."], evidence=[b.evidence(15, 3, 60, "loop", None, "Ω", figures=["fig_a2_15_60k_h3_processed"])])
    b.u["toolResults"] = [tool_result(11, 30), compare_tool_result(11, 12, 30)]
    b.u["claims"][0]["evidence"].append("sym-1a2b3c4d")
    b.ref("known", UPD_A2, "c1")
    b.ref("known", UPD_A2, "c3")
    b.ref("uncertain", UPD_A2, "c2")
    b.ref("uncertain", UPD_A2, "c4")
    b.u["synthesis"]["next"] = ["Add 45 K and 75 K to fix the shape of the Hc trend.", "Repeat PN15 at 60 K."]
    a_updates.append(write_update(a_dir, b))

    # ---- update 3: correction, no figures ----
    b = UpdateBuilder(TOPIC_A, UPD_A3, UPD_A2, "2026-12-16T08:10:00Z", "correction", "Hc unit corrected, no new figures",
                      "The Hc values of update 2 were labelled in mT but are in T. The 12% change is unaffected; nothing was redrawn.")
    es3 = [b.evidence(11, 1, 30, "Hc", 0.27, "T", method="WA"), b.evidence(11, 1, 60, "Hc", 0.23, "T", method="WA")]
    b.claim("c1", "Hc is about 12% lower at 60 K than at 30 K, with Hc in tesla (update 2 labelled it millitesla).", "uncertain", "revises", "First harmonic, six Samples with both temperatures.",
            against=[(UPD_A2, "c2")], limits=["Only the unit label changed.", "Still two temperatures only."], evidence=es3)
    for cid in ("c1", "c3"):
        b.ref("known", UPD_A2, cid)
    b.ref("uncertain", UPD_A3, "c1")
    b.ref("uncertain", UPD_A2, "c4")
    b.u["synthesis"]["next"] = ["Add 45 K and 75 K to fix the shape of the Hc trend."]
    b.u["samples"] = [sample(11)]
    a_updates.append(write_update(a_dir, b))

    topic_a = {"schema": SCHEMA_TOPIC, "id": TOPIC_A, "title": "Harmonic Hall loops: 30° device against the 0° reference",
               "question": "Does the 30° device reproduce the 0° reference in the third-harmonic anomalous Hall loop, and how do R_AHE and Hc change between 30 K and 60 K?",
               "createdAt": "2026-12-01T09:30:00Z", "updateIDs": [u["id"] for u in a_updates]}
    (a_dir / "topic.json").write_text(json.dumps(topic_a, indent=1, ensure_ascii=False), encoding="utf-8")

    # status: PN12's dataset was revised after update 2 used it; PN9's dataset is gone
    status_a = {"schema": "spinlab.research-status/v1", "checkedAt": "2026-12-18T07:00:00Z",
                "datasets": {dataset_id(12, 3, 30): {"usedRevisions": [2], "currentRevision": 3, "state": "revised"},
                             dataset_id(8, 1, 60): {"usedRevisions": [1], "currentRevision": None, "state": "missing"},
                             dataset_id(1, 3, 30): {"usedRevisions": [1], "currentRevision": 1, "state": "current"}}}
    (a_dir / "status.json").write_text(json.dumps(status_a, indent=1), encoding="utf-8")

    # ---- topic B: shares PN3 ----
    b = UpdateBuilder(TOPIC_B, UPD_B1, None, "2026-12-09T11:20:00Z", "newMeasurement", "Hc at 30 K and 60 K for PN3 and PN8",
                      "Hc of PN3 and PN8 drops by 18–21% from 30 K to 60 K.")
    folder = b_dir / "updates" / UPD_B1
    b.u["samples"] = [sample(3), sample(8)]
    fig_ids = []
    for n in (3, 8):
        for temp in TEMPS:
            fid = f"fig_b1_{n:02d}_{temp}k_h1_processed"
            # The batch form: one figure with every device of the Sample at this temperature (PN8 also has a 60° device).
            devices = ["0deg", "30deg"] + (["60deg"] if n == 8 else [])
            fig = {"id": fid, "kind": "loopOverlay", "view": "processed", "sampleUID": sample(n)["uid"], "harmonic": 1, "temperatureK": temp,
                   "referenceDevice": None, "device": None, "devices": devices, "conditions": {"currentRmsA": 0.002, "frequencyHz": 17.0, "method": None},
                   "datasets": [{"id": dataset_id(n, 1, temp), "revision": 1}], "repeats": 2, "unit": "mΩ",
                   "caption": f"PN{n}-a: R(1ω) of {', '.join(devices)} at {temp} K, centred, linear background removed. Both field directions are drawn.", "image": f"figures/{fid}.png", "data": f"figures/{fid}.json",
                   "width": 640, "height": 440, "featured": temp == 30}
            if images:
                (folder / fig["data"]).parent.mkdir(parents=True, exist_ok=True)
                (folder / fig["data"]).write_text(json.dumps(draw_png(folder / fig["image"], {**fig, "sampleName": f"PN{n}-a"}, rng)), encoding="utf-8")
            b.u["figures"].append(fig)
            fig_ids.append(fid)
            b.u["coverage"].append({"sampleUID": sample(n)["uid"], "temperatureK": temp, "harmonic": 1, "device": None, "referenceDevice": None,
                                    "devices": devices, "state": "drawn", "reason": None, "figures": [fid]})
            b.u["inputs"]["items"].append({"datasetID": dataset_id(n, 1, temp), "sourceID": f"src_pn{n:02d}", "sampleUID": sample(n)["uid"], "status": "analyzed", "reasons": []})
    b.u["inputs"].update({"selected": 4, "analyzed": 4})
    ev = [b.evidence(n, 1, t, "Hc", hc, "T", method="WA", figures=[f"fig_b1_{n:02d}_{t}k_h1_processed"]) for n, t, hc in
          ((3, 30, 0.26), (3, 60, 0.21), (8, 30, 0.24), (8, 60, 0.19))]
    b.claim("c1", "Hc drops by 18–21% from 30 K to 60 K on PN3 and PN8.", "supported", "new", "First harmonic, 2 mA rms at 17 Hz.",
            limits=["Two Samples, two temperatures."], evidence=ev)
    b.ref("known", UPD_B1, "c1")
    b.u["synthesis"]["next"] = ["Add 45 K."]
    updates_b = [write_update(b_dir, b)]
    (b_dir / "topic.json").write_text(json.dumps({"schema": SCHEMA_TOPIC, "id": TOPIC_B, "title": "Coercivity against temperature",
                                                  "question": "How fast does Hc fall between 30 K and 60 K?", "createdAt": "2026-12-09T11:20:00Z",
                                                  "updateIDs": [UPD_B1]}, indent=1), encoding="utf-8")
    (b_dir / "status.json").write_text(json.dumps({"schema": "spinlab.research-status/v1", "checkedAt": "2026-12-18T07:00:00Z", "datasets": {}}), encoding="utf-8")

    def entry(topic: dict, ups: list[dict]) -> dict:
        return {"id": topic["id"], "title": topic["title"], "question": topic["question"], "latestUpdateID": ups[-1]["id"],
                "updates": [{"id": u["id"], "title": u["title"], "kind": u["kind"], "createdAt": u["createdAt"], "summary": u["summary"]} for u in ups]}
    index = {"schema": "spinlab.research-index/v1", "topics": [entry(topic_a, a_updates), entry({"id": TOPIC_B, "title": "Coercivity against temperature",
             "question": "How fast does Hc fall between 30 K and 60 K?"}, updates_b)]}
    (root / "index.json").write_text(json.dumps(index, indent=1, ensure_ascii=False), encoding="utf-8")


SCREENING_QUESTION = "一阶各角度近似相同，二阶或三阶随角度变"
UPD_S0, UPD_S1, UPD_S2 = "upd_s0_screening", "upd_s1_screening", "upd_s2_screening"
UPD_R1 = "upd_r1_results"


def build_screening(out: Path, images: bool = True) -> None:
    """Adds published results of screening task A to topic A of a built fixture, as `topics submit --approve` stores them: one
    for an earlier question under the same label, then two for today's. The first of these is out of date; the second took
    three rounds. All numbers are invented."""
    rng = random.Random(1113)
    folder = out / "research" / TOPIC_A
    topic = json.loads((folder / "topic.json").read_text(encoding="utf-8"))
    latest = json.loads((folder / "updates" / topic["updateIDs"][-1] / "update.json").read_text(encoding="utf-8"))
    devices = ["0deg", "30deg", "60deg"]
    scales = {4: {1: [1, 1.01, 0.98], 2: [1, 1.04, 0.97], 3: [1, 0.62, 0.41]},
              9: {1: [1, 0.97, 1.02], 2: [1, 0.55, 0.3], 3: [1, 0.72, 0.5]},
              16: {1: [1, 1.03, 1.01], 2: [1, 0.96, 1.05], 3: [1, 1.5, 1.9]}}
    ohm = {1: 3.0, 2: 0.0011, 3: 0.0021}

    def write(update_id: str, previous: str, created: str, samples: list[int], rounds: list[dict], cannot: list[dict],
              question: str = SCREENING_QUESTION, rule: str | None = None) -> None:
        b = UpdateBuilder(TOPIC_A, update_id, previous, created, "recomputation", f"Screening A: {question}",
                          f"{len(samples)} of 20 Samples match: {', '.join(sample(n)['name'] for n in samples)}. {len(cannot)} cannot be judged. "
                          "An AI checked this result; the researcher has not.")
        b.u["author"] = {"kind": "spinlab", "name": "SpinLab screening, approved by an AI"}
        b.u["synthesis"] = latest["synthesis"]
        b.u["planRevision"] = 3
        matches = []
        for n in samples:
            s = sample(n)
            b.u["samples"].append(s)
            figures = []
            for harmonic in (1, 2, 3):
                fid = f"fig_{update_id[4:6]}_{n:02d}_h{harmonic}"
                fig = {"id": fid, "kind": "loopOverlay", "view": "processed", "sampleUID": s["uid"], "harmonic": harmonic, "temperatureK": 30,
                       "referenceDevice": None, "device": None, "devices": devices, "conditions": {"currentRmsA": 0.002, "frequencyHz": 17.0, "method": None},
                       "datasets": [{"id": dataset_id(n, harmonic, 30), "revision": 1}], "repeats": 1, "unit": "Ω",
                       "caption": f"{s['name']}: R({harmonic}ω) of {', '.join(devices)} at 30 K", "image": f"figures/{fid}.png",
                       "data": f"figures/{fid}.json", "width": 640, "height": 440, "featured": harmonic == 3}
                if images:
                    target = folder / "updates" / update_id
                    data = draw_png(target / fig["image"], {**fig, "sampleName": s["name"], "scales": scales[n][harmonic]}, rng)
                    (target / fig["data"]).write_text(json.dumps(data), encoding="utf-8")
                b.u["figures"].append(fig)
                figures.append(fid)
            cells = [[f"{ohm[h] * scales[n][h][i]:.3g}" for h in (1, 2, 3)] for i in range(3)]
            spread = {h: 1 - min(scales[n][h]) / max(scales[n][h]) for h in (1, 2, 3)}
            matches.append({
                "sampleUID": s["uid"], "sample": s["name"], "substrate": s["substrate"], "angles": 3, "anglesRepeated": 0,
                **({"caveats": ["one temperature only"]} if n == 9 else {}),
                "measurements": [{"at": "30 K, 2 mA, 17 Hz", "columns": [f"R_AHE {h}ω (Ω)" for h in (1, 2, 3)],
                                  "rows": [{"angle": a, "cells": c} for a, c in zip(("0°", "30°", "60°"), cells)], "figures": figures,
                                  "because": [f"flat(1w, 10%, HFE): yes, 1ω differs by {spread[1]:.1%} between angles"]
                                  + [f"varies({h}w, 30%, HFE): {'yes' if spread[h] >= 0.3 else 'no'}, {h}ω differs by {spread[h]:.1%} between angles" for h in (2, 3)]}]})
        b.u["screening"] = {
            "task": "A", "question": question, **({"rule": rule} if rule else {}), "conditions": ["flat(1w, 10%, HFE)", "varies(2w, 30%, HFE)", "varies(3w, 30%, HFE)"],
            "comparedWithin": "0.5 K, 2% of the current, 2% of the frequency", "rounds": rounds, "matches": matches, "cannotJudge": cannot,
            "nonMatches": 20 - len(samples) - len(cannot), "measured": [{"id": dataset_id(4, 3, 30), "revision": 1}],
            "notes": ["A difference between angles that were measured once each can also be a difference between devices."]}
        write_update(folder, b)
        topic["updateIDs"].append(update_id)

    def one(where: str, samples: list[int], cannot: int, at: str, reason: str | None = None) -> dict:
        names = [sample(n)["name"] for n in samples]
        return {"conditions": where, "at": at, "matches": names, "cannotJudge": cannot, "nonMatches": 20 - len(names) - cannot, **({"reason": reason} if reason else {})}

    unsure = [{"sampleUID": sample(n)["uid"], "sample": sample(n)["name"], "because": [why]} for n, why in
              ((11, "1ω was measured at one angle only"), (13, "2ω is not recorded at 30°"), (18, "could not be read: one measurement file"))]
    final = "flat(1w, 10%) and (varies(2w, 30%) or varies(3w, 30%))"
    write(UPD_S0, latest["id"], "2026-12-18T09:00:00Z", [16], [one("varies(3w, 40%)", [16], 3, "2026-12-18T08:50:00Z")], unsure, "三阶随角度变化最大的样品", "varies(3w, 30%)")
    write(UPD_S1, UPD_S0, "2026-12-20T09:00:00Z", [4, 9], [one(final, [4, 9], 3, "2026-12-20T08:50:00Z")], unsure)
    write(UPD_S2, UPD_S1, "2026-12-28T09:00:00Z", [4, 9, 16], [
        one("flat(1w, 10%) and varies(3w, 10%)", [1, 2, 4, 5, 8, 9, 16], 3, "2026-12-28T08:40:00Z"),
        one("flat(1w, 10%) and varies(3w, 30%)", [4, 9, 16], 3, "2026-12-28T08:45:00Z", "10% lets in Samples whose 3ω differs no more than repeated sweeps of one device do."),
        one(final, [4, 9, 16], 3, "2026-12-28T08:50:00Z", "The question also asks for 2ω; the last round looked at 3ω only.")], unsure, rule=final)
    (folder / "topic.json").write_text(json.dumps(topic, indent=1, ensure_ascii=False), encoding="utf-8")
    status = json.loads((folder / "status.json").read_text(encoding="utf-8"))
    status["screenings"] = {UPD_S1: {"updateID": UPD_S1, "state": "changed", "added": 4, "revised": 0, "gone": 0},
                            UPD_S2: {"updateID": UPD_S2, "state": "current", "added": 0, "revised": 0, "gone": 0}}
    (folder / "status.json").write_text(json.dumps(status, indent=1), encoding="utf-8")


def build_results(out: Path) -> None:
    """Adds a result of `tool symmetry` alone to topic A, as `topics submit --tool-result` stores it: one that cannot be judged,
    with the judgement of the topic taken over as it stands."""
    folder = out / "research" / TOPIC_A
    topic = json.loads((folder / "topic.json").read_text(encoding="utf-8"))
    latest = json.loads((folder / "updates" / topic["updateIDs"][-1] / "update.json").read_text(encoding="utf-8"))
    b = UpdateBuilder(TOPIC_A, UPD_R1, latest["id"], "2026-12-29T09:00:00Z", "recomputation", "Symmetry: PN9-a, R_AHE, harmonic 3, temperature 30 K",
                      "1 result calculated by SpinLab and added as it is. No judgement was written and none was changed.")
    b.u["author"] = {"kind": "spinlab", "name": "SpinLab, added by an AI"}
    b.u["synthesis"] = latest["synthesis"]
    b.u["samples"] = [sample(9)]
    result = tool_result(9, 30)
    b.u["toolResults"] = [{**result, "id": "sym-5e6f7a8b", "state": "cannotJudge", "table": "\n".join(result["table"].split("\n")[:4]) + "\n", "datasets": result["datasets"][:3],
                           "summary": ["判断不了几重对称。最像 2 重（可信度 41%），不能当结论。", "先补测这几个角度：90°、120°、150°。"]}]
    write_update(folder, b)
    topic["updateIDs"].append(UPD_R1)
    (folder / "topic.json").write_text(json.dumps(topic, indent=1, ensure_ascii=False), encoding="utf-8")


HOSTILE = '<img src=x onerror="window.__xss=1">'


def build_hostile(out: Path) -> None:
    """Escaping and damage: markup in every text field, an unsafe image path, a damaged topic, a missing topic,
    a topic with one damaged and one missing update, and a damaged status file."""
    root = out / "research"

    def write(path: Path, payload: object, raw: str | None = None) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(raw if raw is not None else json.dumps(payload), encoding="utf-8")

    b = UpdateBuilder("top_xss", "upd_x1", None, "2026-12-02T00:00:00Z", "newMeasurement", HOSTILE + "Title", "<script>window.__xss=2</script> summary")
    b.u["samples"] = [{**sample(1), "name": HOSTILE + "PN1"}]
    e = b.evidence(1, 3, 30, "R_AHE", 0.002, "Ω")
    b.u["evidence"][0]["parameters"] = {HOSTILE: '"><svg onload=window.__xss=3>'}
    b.claim("c1", '"><svg onload=window.__xss=4> claim', "supported", "new", "<b>scope</b>", limits=[HOSTILE], evidence=[e])
    b.u["toolResults"] = [{**tool_result(1, 30), "id": HOSTILE, "sample": HOSTILE, "summary": [HOSTILE, HOSTILE], "notes": [HOSTILE], "state": HOSTILE}]
    b.ref("known", "upd_x1", "c1")
    b.u["figures"] = [{"id": "fig_bad", "kind": "loopOverlay", "view": "processed", "sampleUID": "smp_pn01", "harmonic": 3, "temperatureK": 30,
                       "referenceDevice": "0deg", "device": "30deg", "conditions": {}, "datasets": [], "repeats": 1, "unit": "Ω",
                       "caption": HOSTILE + "caption", "image": "../../../etc/passwd", "data": "figures/none.json", "width": 1, "height": 1, "featured": True}]
    b.u["contentDigest"] = digest(b.u)
    write(root / "top_xss" / "updates" / "upd_x1" / "update.json", b.u)
    write(root / "top_xss" / "topic.json", {"schema": SCHEMA_TOPIC, "id": "top_xss", "title": HOSTILE + "Topic", "question": "<script>window.__xss=5</script>?",
                                            "createdAt": "2026-12-02T00:00:00Z", "updateIDs": ["upd_x1"]})
    write(root / "top_xss" / "status.json", None, raw="{not json")
    write(root / "top_damaged" / "topic.json", None, raw='{"schema": "spinlab.research-topic/v1", "id": ')
    topic = {"schema": SCHEMA_TOPIC, "id": "top_partial", "title": "Two updates, one damaged, one missing", "question": "Does the page survive?",
             "createdAt": "2026-12-03T00:00:00Z", "updateIDs": ["upd_p1", "upd_p2", "upd_p3"]}
    write(root / "top_partial" / "topic.json", topic)
    write(root / "top_partial" / "updates" / "upd_p1" / "update.json", None, raw="[1, 2")
    ok = UpdateBuilder("top_partial", "upd_p3", "upd_p2", "2026-12-05T00:00:00Z", "correction", "The readable update", "Only this one can be read.")
    ok.claim("c1", "A claim that can be read.", "uncertain", "new", "here")
    ok.ref("uncertain", "upd_p3", "c1")
    ok.ref("known", "upd_p1", "c1")
    write(root / "top_partial" / "updates" / "upd_p3" / "update.json", ok.u)
    entries = [{"id": t, "title": t, "question": "q", "latestUpdateID": "u", "updates": [{"id": "u", "title": "u", "kind": "newMeasurement", "createdAt": "2026-12-02T00:00:00Z", "summary": HOSTILE}]}
               for t in ("top_xss", "top_damaged", "top_gone", "top_partial")]
    write(root / "index.json", {"schema": "spinlab.research-index/v1", "topics": entries})


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("out", type=Path, help="a fresh directory (the public/ folder of a test site)")
    parser.add_argument("--no-images", action="store_true", help="write JSON only")
    parser.add_argument("--hostile", action="store_true", help="write the escaping / damage fixture instead")
    args = parser.parse_args()
    if args.hostile:
        build_hostile(args.out)
    else:
        build(args.out, images=not args.no_images)
    print(f"wrote {args.out / 'research'}", file=sys.stderr)
