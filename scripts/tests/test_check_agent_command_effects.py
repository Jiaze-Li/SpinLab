"""Tests for scripts/check_agent_command_effects.py: a command missing from the table is reported."""
import importlib.util
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "check_agent_command_effects.py"
_spec = importlib.util.spec_from_file_location("check_agent_command_effects", SCRIPT)
effects = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(effects)

CLI = "```sh\nSpinLab --inbox-agent preview --input <f>\nSpinLab --inbox-agent topics list | save\n```\n"
SWIFT = (
    'guard ["list", "save"].contains(action) else {\n'
    '    throw AppError.validation((action.isEmpty ? "topics needs an action" : "Unknown") + ".")\n}\n'
)


def guide(*names):
    return "## Boundaries\n\n" + " ".join(f"`{n}`" for n in names) + "\n\n## Next\n"


class EffectsCheckTests(unittest.TestCase):
    def sources(self, directory):
        root = Path(directory)
        (root / "A.swift").write_text(SWIFT, encoding="utf-8")
        return root

    def test_complete_table_passes(self):
        with tempfile.TemporaryDirectory() as d:
            self.assertEqual(effects.check(guide("preview", "topics list", "topics save"), CLI, self.sources(d)), [])

    def test_missing_write_command_is_reported(self):
        with tempfile.TemporaryDirectory() as d:
            problems = effects.check(guide("preview", "topics list"), CLI, self.sources(d))
            self.assertEqual(len(problems), 1)
            self.assertIn("`topics save`", problems[0])

    def test_missing_top_level_command_is_reported(self):
        with tempfile.TemporaryDirectory() as d:
            problems = effects.check(guide("topics list", "topics save"), CLI, self.sources(d))
            self.assertIn("`preview`", problems[0])

    def test_real_repository_is_complete(self):
        self.assertEqual(
            effects.check(effects.GUIDE.read_text(encoding="utf-8"), effects.CLI_DOC.read_text(encoding="utf-8"), effects.SOURCES), []
        )


if __name__ == "__main__":
    unittest.main()
