"""Phone Edit page: a batch without any Growth record must answer Submit with a message, not throw."""
import shutil
import subprocess
import textwrap
from pathlib import Path

import pytest

GROWTH_JS = Path(__file__).resolve().parents[2] / "Resources" / "WebLibraryTemplate" / "growth.js"

pytestmark = pytest.mark.skipif(shutil.which("node") is None, reason="node is required")


def test_edit_without_a_growth_reports_why() -> None:
    harness = textwrap.dedent(
        """
        const fs = require("fs"), vm = require("vm");
        const values = {batch: "PN1", growth: ""};
        const ctx = {
          window: {GrowthForm: {read: () => ({growth: {}, missing: []})}},
          document: {getElementById: (id) => ({value: values[id] ?? ""}), querySelectorAll: () => [{value: "u1"}]},
        };
        vm.createContext(ctx);
        const source = fs.readFileSync(process.argv[1], "utf8").replace(/\\nmain\\(\\);\\s*$/, "\\n");
        vm.runInContext(source + `state.mode = "edit"; state.forms = [{growthType: "pld"}]; this.result = collect();`, ctx);
        console.log(ctx.result.error);
        """
    )
    out = subprocess.run(["node", "-e", harness, str(GROWTH_JS)], capture_output=True, text=True, check=True)
    assert out.stdout.strip() == "This batch has no growth to edit."
