"""Raw-value plots on the web: sorted lists, pictures sent once, and what the Sample page shows of them (#604)."""
from __future__ import annotations

import functools
import hashlib
import json
import shutil
import sys
import threading
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_web_library_page as page_check  # noqa: E402
from test_export_static_library_chart_assets import _run_export, _write_json  # noqa: E402
from web_library_export.raw_plots import FAIL_RAW_PLOT_COUNT, raw_plot_limits, temperature_group  # noqa: E402

UID = "smp_one"
# A 1x1 PNG; the text after it makes each picture its own.
PNG = bytes.fromhex(
    "89504e470d0a1a0a0000000d49484452000000010000000108060000001f15c4890000000d49444154789c6360000002000001e221bc330000000049454e44ae426082"
)


def add_record(library: Path, source: str, plots: list[dict], *, uid: str = UID, **facts) -> Path:
    root = library / "_spinlab" / "raw_plots"
    entries = []
    for number, plot in enumerate(plots):
        data = PNG + f"{source}{number}".encode()
        image = f"{number}.png"
        picture = root / "images" / uid / source / image
        picture.parent.mkdir(parents=True, exist_ok=True)
        picture.write_bytes(data)
        entries.append({"id": str(number), "image": image, "sha256": hashlib.sha256(data).hexdigest(), "segment": 1, "segments": 1, "review": [], **plot})
    record = {"schema": "spinlab.raw-plots/v1", "sourceID": source, "sampleUID": uid, "fileName": f"{source}.lvm", "plots": entries, "notDrawn": [], **facts}
    _write_json(root / "index" / uid / f"{source}.json", record)
    return root / "index" / uid / f"{source}.json"


@pytest.fixture
def library(tmp_path: Path) -> Path:
    root = tmp_path / "library"
    _write_json(root / "index" / "library_index.json", {
        "version": 1, "createdAt": "2026-01-01T00:00:00Z", "updatedAt": "2026-01-01T00:00:00Z", "metadataColumnOrder": [],
        "batches": [{"id": "PN900", "displayName": "PN900", "sampleKeys": ["S1", "S2"]}],
        "samples": [{"id": "S1", "batchId": "PN900", "displayName": "PN900 - STO(001)", "sampleUID": UID},
                    {"id": "S2", "batchId": "PN900", "displayName": "PN900 - STO(111)", "sampleUID": "smp_two"}],
    })
    x, y = {"signal": "2nd X", "harmonic": 3}, {"signal": "1st X", "harmonic": 1}
    add_record(root, "src_warm", [{**x, "temperatureK": 80.01}, {**y, "temperatureK": 80.01}], method="3w", device="120deg")
    add_record(root, "src_cold", [{**y, "temperatureK": 10.02, "review": ["only <3 points"]}], method="3w", device="30deg")
    add_record(root, "src_cool", [{**y, "temperatureK": None, "segment": 2, "segments": 2}], method="3w", device="30deg", temperatureK=10)
    add_record(root, "src_rt", [{"signal": "R", "temperatureK": None}], method="RT", device="wafer")
    add_record(root, "src_gone", [y], uid="smp_unknown", method="3w")
    return root


def export(library: Path, output: Path) -> str:
    result = _run_export(library, output)
    assert result.returncode == 0, result.stdout + result.stderr
    return result.stdout


def pictures(output: Path) -> dict[str, int]:
    return {path.stem: path.stat().st_mtime_ns for path in (output / "raw-plots" / "images").rglob("*.png")}


def test_lists_are_sorted_and_only_published_samples_have_one(library: Path, tmp_path: Path) -> None:
    output = tmp_path / "public"
    export(library, output)
    assert [path.name for path in (output / "raw-plots" / "samples").iterdir()] == [f"{UID}.json"]
    plots = json.loads((output / "raw-plots" / "samples" / f"{UID}.json").read_text())["plots"]
    assert [(p["method"], p["temperatureK"], p["device"], p["harmonic"], p["signal"]) for p in plots] == [
        ("3w", 10.0, "30deg", 1, "1st X"), ("3w", 10.0, "30deg", 1, "1st X"),
        ("3w", 80.0, "120deg", 1, "1st X"), ("3w", 80.0, "120deg", 3, "2nd X"), ("RT", None, "wafer", None, "R"),
    ]
    assert plots[0]["review"] == ["only <3 points"] and plots[1]["part"] == [2, 2]
    assert all((output / "raw-plots" / p["image"]).is_file() for p in plots) and len(pictures(output)) == 5
    counts = [s.get("rawPlotCount") for s in json.loads((output / "data" / "library.json").read_text())["samples"]]
    assert counts == [5, None]


def test_a_second_export_adds_only_new_pictures_and_drops_unused_ones(library: Path, tmp_path: Path) -> None:
    output = tmp_path / "public"
    export(library, output)
    before = pictures(output)
    add_record(library, "src_new", [{"signal": "1st X", "harmonic": 1, "temperatureK": 5}], method="2w", device="0deg")
    (library / "_spinlab" / "raw_plots" / "index" / UID / "src_rt.json").unlink()
    assert "5 pictures, 1 new" in export(library, output)
    after = pictures(output)
    assert len(set(after) - set(before)) == 1 and len(set(before) - set(after)) == 1
    assert all(after[name] == before[name] for name in set(after) & set(before)), "a known picture is not written again"
    shutil.rmtree(library / "_spinlab" / "raw_plots")
    export(library, output)
    assert not (output / "raw-plots").exists()


def test_damage_is_reported_and_a_wrong_picture_stops_the_export(library: Path, tmp_path: Path) -> None:
    output = tmp_path / "public"
    root = library / "_spinlab" / "raw_plots"
    (root / "index" / UID / "src_cold.json").write_text("{")
    (root / "images" / UID / "src_rt" / "0.png").unlink()
    printed = export(library, output)
    assert "raw_plot_record_unreadable" in printed and "raw_plot_picture_missing" in printed
    (root / "images" / UID / "src_warm" / "0.png").write_bytes(b"other")
    shutil.rmtree(output)
    assert _run_export(library, output).returncode != 0


def test_limits_and_temperatures() -> None:
    assert raw_plot_limits(FAIL_RAW_PLOT_COUNT) [1] == [] and raw_plot_limits(FAIL_RAW_PLOT_COUNT + 1)[1]
    assert [temperature_group(v) for v in (10.02, 2.5, 1.9, 299.4, None)] == [10.0, 2.5, 1.9, 299.0, None]


PAGE_SCRIPT = """
<script>
window.addEventListener("load", async () => {
  const until = async (test) => { for (let i = 0; i < 200 && !test(); i += 1) await new Promise((r) => setTimeout(r, 25)); };
  const texts = (selector) => [...document.querySelectorAll(selector)].map((n) => n.textContent.trim().replace(/\\s+/g, " "));
  const seen = () => ({ methods: texts(".raw-plot-method"), temperatures: texts(".raw-plot-temperature summary"), angles: texts(".raw-plot-temperature h3"), signals: texts(".raw-plot-signal"), review: texts(".raw-plot-review") });
  const out = {};
  await until(() => document.querySelector(".raw-plot-card"));
  out.first = seen();
  out.empty = texts("#charts-body > .muted");
  out.row = texts(".sample-row.selected .sample-row-charts");
  document.querySelector("[data-raw-plot='1']").click();
  out.lightbox = document.querySelector("#lightbox-image").getAttribute("src");
  document.querySelector("#lightbox-close").click();
  document.querySelector("[data-raw-review]").click();
  out.review = seen();
  document.querySelector("[data-raw-method='RT']").click();
  out.rt = seen();
  document.querySelector("[data-sample-key='S2']").click();
  await new Promise((r) => setTimeout(r, 300));
  out.other = { sections: document.querySelectorAll(".raw-plots").length, text: texts("#charts-body > .muted") };
  const pre = document.createElement("pre");
  pre.id = "check-result";
  pre.textContent = JSON.stringify(out);
  document.body.append(pre);
});
</script>
"""


def test_the_sample_page_sorts_the_plots_and_opens_them(library: Path, tmp_path: Path) -> None:
    chrome = page_check.find_chrome()
    if chrome is None:
        pytest.skip("no headless browser")
    output = tmp_path / "public"
    export(library, output)
    page = (output / "index.html").read_text().replace("</body>", PAGE_SCRIPT + "</body>")
    (output / "page.html").write_text(page)
    server = page_check._PageCheckServer(("127.0.0.1", 0), functools.partial(page_check._QuietHandler, directory=str(output)))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        dom = page_check.load_page(chrome, f"http://127.0.0.1:{server.server_address[1]}/page.html?view=library&sample=S1", "the Sample page", tmp_path)
    finally:
        server.shutdown()
    seen = page_check.extract_result(dom)
    assert seen, "the page script did not finish"
    assert seen["first"]["methods"] == ["3ω 4", "RT 1"]
    assert seen["first"]["temperatures"] == ["10 K 30°", "80 K 120°"] and seen["first"]["angles"] == ["30°", "120°"]
    assert seen["first"]["signals"] == ["1ω · 1st X", "1ω · 1st X · part 2 of 2", "1ω · 1st X", "3ω · 2nd X"]
    assert seen["first"]["review"] == ["To review: only <3 points"]
    assert seen["empty"] == [] and seen["row"] == ["5"]
    assert seen["lightbox"].startswith("./raw-plots/images/")
    assert seen["review"]["temperatures"] == ["10 K 30°"] and len(seen["review"]["signals"]) == 1
    assert seen["rt"]["temperatures"] == ["No fixed temperature Wafer"] and seen["rt"]["signals"] == ["R"]
    assert seen["other"] == {"sections": 0, "text": ["No chart images were exported for this sample."]}
