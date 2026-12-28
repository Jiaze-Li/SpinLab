#!/usr/bin/env python3
"""One research topic continued over several rounds that share nothing but the Library (#1018).

The second part of scripts/research_e2e.py; it also runs alone. It has its own synthetic Library and no publish target, and
every draft is `localOnly`. Each round starts from `topics show`, as docs/SCIENCE_OPERATIONS.md › Continuing a Topic says,
and after each save the topic is read back. The drafts are scripted: this shows what the commands keep and report, not how
well an agent judges.

    python3 scripts/research_e2e_handoff.py [--out DIR] [--skip-build] [--world DIR]

`--world DIR` only builds that Library in a new folder (`DIR/iso`) and stops, to hand it to a real session without history.
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import sys
from pathlib import Path

import research_e2e as e2e
import test_files

ITEM = re.compile(r"^(?P<id>[MG]\d{2,}) \[(?P<kind>measure|grow), (?P<status>proposed|approved|partly done|done|cancelled)\] (?P<text>.+)$", re.S)
CLOSED = {"done", "cancelled"}


def items(update: dict) -> tuple[dict[str, dict], list[str]]:
    """The experiments of an update by ID, and what is wrong with how they are written."""
    found: dict[str, dict] = {}
    problems = []
    for line in update["synthesis"]["next"]:
        match = ITEM.match(line)
        if not match:
            problems.append(f"not an experiment item: {line[:80]}")
            continue
        item = match.groupdict()
        needed = ["Closed: "] if item["status"] in CLOSED else ["Why: ", "Remaining: ", "Changes the judgment if: "]
        problems += [f"{item['id']} has no \"{word.strip()}\"" for word in needed if word not in item["text"]]
        if (item["id"][0] == "G") != (item["kind"] == "grow"):
            problems.append(f"{item['id']} does not fit the kind {item['kind']}")
        if item["id"] in found:
            problems.append(f"{item['id']} is listed twice")
        found[item["id"]] = item
    return found, problems


def lost_items(updates: list[dict]) -> list[str]:
    """What the chain of updates dropped or reused: every open experiment must appear in the next update."""
    problems = []
    closed: set[str] = set()
    before: dict[str, dict] = {}
    for update in updates:
        now, wrong = items(update)
        problems += [f"{update['id']}: {p}" for p in wrong]
        problems += [f"{update['id']}: {i} was open and is gone" for i, item in before.items() if item["status"] not in CLOSED and i not in now]
        problems += [f"{update['id']}: {i} was closed before" for i in now if i in closed]
        closed |= {i for i, item in now.items() if item["status"] in CLOSED}
        before = now
    return problems


def item(number: str, status: str, text: str, **parts: str) -> str:
    kind = "grow" if number.startswith("G") else "measure"
    words = {"why": "Why", "remaining": "Remaining", "changes": "Changes the judgment if", "closed": "Closed"}
    return f"{number} [{kind}, {status}] {text}." + "".join(f" {words[key]}: {value}." for key, value in parts.items())


class Round:
    """What one session does with the topic: read, save, read back."""

    def __init__(self, world: e2e.World) -> None:
        self.w = world
        self.count = 0

    def show(self, topic: str) -> dict:
        self.count += 1
        out = self.w.cfg / f"topic-{self.count}.json"   # an isolated command writes only inside its own folders
        rc, _, _ = self.w.spin("handoff-show", "topics", "show", "--topic", topic, "--library", str(self.w.lib), "--out", str(out))
        assert rc == 0, "topics show failed"
        return json.loads(out.read_text())

    def submit(self, name: str, draft: dict, *selection: str) -> dict:
        path = self.w.tmp / f"{name}.json"
        path.write_text(json.dumps({**draft, "localOnly": True}, ensure_ascii=False))
        _, result, _ = self.w.spin(f"handoff-{name}", "topics", "submit", "--draft", str(path), *selection, "--library", str(self.w.lib))
        return result or {}


def build(world: e2e.World) -> dict:
    """The synthetic Library with an empty configuration beside it: no Web Repository, no authorization."""
    world.build_product()
    world.iso.mkdir(parents=True)
    world.fixture("library")
    world.seed_config()
    settings = world.cfg / "library_settings.json"
    kept = {k: v for k, v in json.loads(settings.read_text()).items() if k != "webLibraryRepoPath"}
    settings.write_text(json.dumps(kept))
    return json.loads((world.iso / "fixture.json").read_text())


def run(world: e2e.World) -> None:
    check, lib = e2e.check, str(world.lib)
    fx = build(world)
    code, said = world.selftest()
    check("handoff: the isolated launch check passes before anything else runs", code == 0, said)
    rc, scope, _ = world.spin("handoff-scope", "topics", "publish-scope", "show", "--library", lib)
    check("handoff: there is no publish authorization", rc == 0 and scope and scope["state"] == "none", json.dumps(scope)[:200])
    film = fx["samples"][-1]
    uid, name = film["uid"], film["name"]
    at70 = {d["device"]: d["datasetID"] for d in fx["datasets"] if d["uid"] == uid and round(d["temperatureK"]) == 70}
    before = e2e.tree_hashes(world.lib)
    session = Round(world)
    views = ["--views", "raw,processed"]

    def reading(eid: str, dataset: str) -> dict:
        return {"id": eid, "sampleUID": uid, "harmonic": 3, "datasets": [{"id": dataset}], "quantity": "R_AHE", "method": "HFE"}

    def draft(topic: dict, kind: str, title: str, summary: str, claims: list, synthesis: dict, evidence: list) -> dict:
        return e2e.Agent.draft(topic, kind, title, summary, claims, synthesis, evidence)

    def pair_at_70(update: dict) -> tuple[dict, dict | None]:
        """The processed 1ω figure at 70 K and its recorded check of 0° against 60°."""
        figure = next(f for f in update["figures"] if f["harmonic"] == 1 and f["view"] == "processed" and round(f["temperatureK"]) == 70)
        base = world.lib / "records/research" / update["topicID"] / "updates" / update["id"]
        report = json.loads((base / figure["data"]).read_text())["harmonicReport"]
        return report, next((p for p in report["pairs"] if p["devices"] == ["0deg", "60deg"]), None)

    m01 = f"{name} 0° and 60°, 3ω X at 70 K, 2 mA rms, 317 Hz"
    m02 = f"{name} 0° at 90 K, 2 mA rms, 317 Hz"
    why1, why2 = "the 1ω loops pass the recorded check but the 3ω loops differ", "there is no 0° sweep at 90 K, so the other devices have no reference there"
    changes1, changes2 = "the difference does not come back", "the 3ω difference has another sign at 90 K"
    open_m02 = item("M02", "proposed", m02, why=why2, remaining="the whole sweep", changes=changes2)

    # ---- round 1: a screening with a counterexample ------------------------------------------------------------------------
    first = session.submit("round1", draft(
        {"title": f"3ω difference between devices of {name}", "question": f"Does the 3ω signal of {name} depend on the device direction where 1ω does not?"},
        "newMeasurement", "60° has half the 3ω loop of 0° at 70 K", "At 70 K the 1ω loops of 0° and 60° pass the recorded check and the 3ω R_AHE differs; at 30 K the 1ω loops differ too.",
        [{"id": "c1", "text": "At 70 K the 3ω R_AHE of the 60° device is smaller than that of 0°, each swept once.", "state": "supported", "change": "new",
          "scope": "70 K, 2 mA, HFE", "limits": ["one sweep per device", "crystal axes not recorded"], "evidence": ["e1", "e2"]},
         {"id": "c2", "text": "Whether this is a device difference that comes back is open.", "state": "uncertain", "change": "new", "limits": ["no repeat"]},
         {"id": "c3", "text": "At 30 K the 1ω loops of 0° and 60° fail the recorded check, so 30 K does not support c1.", "state": "uncertain", "change": "new",
          "limits": ["the reason for the larger 1ω loop is not known"]}],
        {"known": [{"claimID": "c1"}], "uncertain": [{"claimID": "c2"}], "conflicts": [{"text": "30 K does not show the same 1ω control.", "claims": [{"claimID": "c3"}, {"claimID": "c1"}]}],
         "next": [item("M01", "proposed", m01, why=why1, remaining="one more sweep of each device", changes=changes1), open_m02]},
        [reading("e1", at70["0deg"]), reading("e2", at70["60deg"])]), "--sample", uid, *views)
    topic, u1 = first.get("topicID", ""), first.get("updateID", "")
    check("handoff round 1: saved here and nothing sent", first.get("state") == "localOnly" and first["save"]["state"] == "saved", json.dumps(first)[:400])
    shown = session.show(topic)
    one = shown["updates"][-1]
    report, pair = pair_at_70(one)
    check("handoff round 1: no parent, and the recorded 1ω check names the pair, its limits and the Datasets",
          one.get("previousUpdateID") is None and pair and pair["passes"] is True and report["screening"] == {"minimumCorrelation": 0.99, "maximumMismatch": 0.05}
          and {(t["device"], t["datasetID"], t["revision"]) for t in report["traces"]} >= {("0deg", at70["0deg"], 1), ("60deg", at70["60deg"], 1)}, json.dumps(pair))
    check("handoff round 1: both views of the deciding loops are stored", {f["view"] for f in one["figures"] if f["harmonic"] == 3 and round(f["temperatureK"]) == 70} == {"raw", "processed"})
    old = {e["id"]: e["value"] for e in one["evidence"]}

    # ---- round 2: M01 is approved, nothing was measured ----------------------------------------------------------------------
    carried = {"known": [{"updateID": u1, "claimID": "c1"}], "conflicts": one["synthesis"]["conflicts"]}
    approved = item("M01", "approved", m01, why=why1, remaining="one more sweep of each device", changes=changes1)
    second = session.submit("round2-approval", draft(
        {"id": topic}, "correction", "M01 approved", "No new measurement; only M01 was approved.",
        [{"id": "c1", "text": "Whether the 3ω difference at 70 K comes back is still open.", "state": "uncertain", "change": "supports",
          "against": [{"updateID": u1, "claimID": "c2"}], "limits": ["no new measurement; only M01 was approved"]}],
        {**carried, "uncertain": [{"claimID": "c1"}], "next": [approved, open_m02]}, []))
    u2 = second.get("updateID", "")
    two = session.show(topic)["updates"][-1]
    check("handoff round 2: an approval alone follows round 1 and holds no evidence and no figure", two["id"] == u2 and two["previousUpdateID"] == u1
          and not two["evidence"] and not two["figures"] and items(two)[0]["M01"]["status"] == "approved", json.dumps(second)[:300])
    _, empty, _ = world.spin("handoff-recompute-approval", "analyze", "recompute", "--topic", topic, "--update", u2, "--library", lib)
    _, full, _ = world.spin("handoff-recompute-round1", "analyze", "recompute", "--topic", topic, "--update", u1, "--library", lib)
    check("handoff: recompute of the approval compares nothing, so it verifies nothing; round 1's two readings are compared",
          sum(empty["checked"].values()) == 0 and full["checked"]["evidence"] == 2 and not full["changes"] and not full["mismatches"], json.dumps([empty["checked"], full["checked"]]))

    # ---- round 3: only the 60° device is repeated, and somebody else saves in between --------------------------------------------
    world.fixture("repeat")
    again = (world.iso / "repeat-dataset.txt").read_text().strip()
    base = session.show(topic)["updates"][-1]["id"]
    g01 = item("G01", "proposed", "a second film grown under the same conditions", why="one film cannot separate device and film", remaining="the growth", changes="a second film shows no difference")
    other = session.submit("round3-other-writer", draft(
        {"id": topic}, "correction", "A second film is proposed", "Nothing was measured; a growth was proposed.",
        [{"id": "c1", "text": "Whether the difference belongs to this film only is open.", "state": "uncertain", "change": "new", "limits": ["one film"]}],
        {**carried, "uncertain": [{"updateID": u2, "claimID": "c1"}, {"claimID": "c1"}], "next": [approved, open_m02, g01]}, []))
    u3 = other.get("updateID", "")
    partly = item("M01", "partly done", m01, why=why1, remaining="the 0° repeat", changes=changes1)
    readings = [reading("e1", at70["0deg"]), reading("e2", at70["60deg"]), reading("e3", again)]
    repeat_draft = draft(
        {"id": topic}, "newMeasurement", "The repeated 60° sweep does not show the smaller 3ω loop", "The new 60° sweep is close to 0°; the earlier 60° sweep is kept beside it.",
        [{"id": "c1", "text": "The two 60° sweeps at 70 K disagree, so the device difference is not established.", "state": "conflicting", "change": "revises",
          "against": [{"updateID": u1, "claimID": "c1"}], "scope": "70 K, 2 mA, HFE", "limits": ["0° was not repeated"], "evidence": ["e1", "e2", "e3"], "counterEvidence": ["e3"]}],
        {"uncertain": [{"updateID": u2, "claimID": "c1"}], "conflicts": [*one["synthesis"]["conflicts"], {"text": "The 60° sweeps disagree.", "claims": [{"claimID": "c1"}, {"updateID": u1, "claimID": "c1"}]}],
         "next": [partly, open_m02]}, readings)
    third = session.submit("round3-repeat", repeat_draft, "--sample", uid, *views)
    u4 = third.get("updateID", "")
    after = session.show(topic)
    four = after["updates"][-1]
    check("handoff round 3: the update that came in between shows in the parent of the saved one", base == u2 and four["id"] == u4
          and four["previousUpdateID"] == u3 != base, str(four["previousUpdateID"]))
    check("handoff round 3: the item the other writer added is reported as lost", any("G01 was open and is gone" in p for p in lost_items(after["updates"])))
    values = {e["id"]: e["value"] for e in four["evidence"]}
    check("handoff round 3: old and new 60° readings stand side by side, the old ones unchanged", values["e1"] == old["e1"] and values["e2"] == old["e2"]
          and abs(values["e3"] - values["e1"]) < abs(values["e2"] - values["e1"]) / 5, json.dumps(values))
    check("handoff round 3: with a repeated sweep there is no 1ω pair, and round 1 keeps its own", pair_at_70(four)[1] is None and pair_at_70(after["updates"][0])[1] == pair)

    # ---- the correction that merges both sides, and the same save again --------------------------------------------------------
    merged = {**four["synthesis"], "uncertain": [*four["synthesis"]["uncertain"], {"updateID": u3, "claimID": "c1"}, {"claimID": "c1"}], "next": [partly, open_m02, g01]}
    fourth = session.submit("round3-merge", draft(
        {"id": topic}, "correction", "Both open lists merged", "No new measurement; the update before left out G01, which was saved in between.",
        [{"id": "c1", "text": "Whether the difference belongs to this film only is still open.", "state": "uncertain", "change": "supports",
          "against": [{"updateID": u3, "claimID": "c1"}], "limits": ["no new measurement; G01 restored"]}], merged, []))
    u5 = fourth.get("updateID", "")
    final = session.show(topic)["updates"]
    check("handoff merge: one correction carries the open items of both sides", final[-1]["id"] == u5 and final[-1]["previousUpdateID"] == u4
          and {k: v["status"] for k, v in items(final[-1])[0].items()} == {"M01": "partly done", "M02": "proposed", "G01": "proposed"})
    check("handoff merge: the only omission in the chain is the one that was found and repaired", lost_items(final) == [f"{u4}: G01 was open and is gone"], str(lost_items(final)))
    retry = session.submit("round3-repeat", repeat_draft, "--sample", uid, *views)
    now = session.show(topic)["updates"]
    check("handoff retry: the same save again returns the stored update and adds none", retry["save"]["state"] == "alreadyStored" and retry["updateID"] == u4
          and [u["id"] for u in now] == [u1, u2, u3, u4, u5], json.dumps(retry.get("save"))[:300])

    # ---- a lost figure: the topic stops, a restored copy continues -------------------------------------------------------------
    folder = world.lib / "records/research" / topic / "updates" / u1
    lost = folder / next(f["image"] for f in one["figures"] if f["harmonic"] == 3)
    backup = world.tmp / lost.name
    shutil.move(lost, backup)
    broken = e2e.tree_hashes(world.lib, skip_research=False)
    rc_show, _, _ = world.spin("handoff-show-lost-figure", "topics", "show", "--topic", topic, "--library", lib)
    rc_list, _, _ = world.spin("handoff-list-lost-figure", "topics", "list", "--library", lib)
    stopped = session.submit("lost-figure", draft({"id": topic}, "correction", "x", "x", [{"id": "c1", "text": "x", "state": "uncertain", "change": "new", "limits": ["x"]}],
                                                  {"uncertain": [{"claimID": "c1"}]}, []))
    check("handoff lost figure: reading and saving both fail and nothing is written", rc_show != 0 and rc_list != 0 and (stopped.get("save") or {}).get("state") != "saved"
          and e2e.tree_hashes(world.lib, skip_research=False) == broken, json.dumps(stopped)[:300])
    shutil.move(backup, lost)
    check("handoff lost figure: with the file back the topic reads as before", session.show(topic)["updates"] == now)

    # ---- nothing else changed, nothing was sent ----------------------------------------------------------------------------------
    grown = e2e.tree_hashes(world.lib)
    check("handoff: no Sample record, Note or earlier measurement changed", all(grown.get(k) == v for k, v in before.items() if not k.startswith("index/") and "_spinlab" not in k),
          str([k for k, v in before.items() if grown.get(k) != v][:6]))
    check("handoff: every update stayed on this Mac", all(u.get("localOnly") is True for u in now) and not (world.cfg / "web").exists())
    (world.out / "handoff-topic.json").write_text(json.dumps(now, indent=2, ensure_ascii=False))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", type=Path, default=e2e.ROOT / ".build" / "research-e2e-handoff", help="where the evidence is written (not committed)")
    parser.add_argument("--skip-build", action="store_true", help="use the product and test builds that exist")
    parser.add_argument("--world", type=Path, help="only build the Library in this new folder")
    args = parser.parse_args()
    from test_machine_guard import machine_slot
    with machine_slot("research-e2e-handoff") as result:
        if args.world:
            test_files.enter()
            args.world.mkdir(parents=True)
            build(e2e.World(args.out.resolve(), args.skip_build, use_app=False, folder=args.world))
            result["exit"] = 0
            return 0
        out = args.out.resolve()
        shutil.rmtree(out, ignore_errors=True)
        out.mkdir(parents=True)
        test_files.enter()
        run(e2e.World(out, args.skip_build, use_app=False))
        failed = [c for c in e2e.CHECKS if not c[1]]
        print(f"\n{len(e2e.CHECKS) - len(failed)}/{len(e2e.CHECKS)} checks passed; evidence in {out}", flush=True)
        result["exit"] = 1 if failed else 0
        return result["exit"]


if __name__ == "__main__":
    sys.exit(main())
