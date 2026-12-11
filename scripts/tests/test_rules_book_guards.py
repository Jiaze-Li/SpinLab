import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import check_rules_book_guards as guard


class RulesBookGuardsTests(unittest.TestCase):
    def test_repo_passes_all_guards(self):
        errors = guard.run_all_checks(guard.ROOT)
        self.assertEqual(errors, [])

    def test_rejects_direct_bundle_config_read_in_new_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad_file = root / "Sources/SpinLabApp/Library/Logic/BadReader.swift"
            bad_file.parent.mkdir(parents=True)
            bad_file.write_text(
                'let u = URL(fileURLWithPath: "Sources/SpinLabApp/config/workflow.json")\n',
                encoding="utf-8",
            )
            errors = guard.check_no_direct_bundle_config_reads(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("BadReader.swift", errors[0])

    def test_rejects_load_from_bundle_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            bad_test = root / "Tests/SpinLabAppTests/BadTests.swift"
            bad_test.parent.mkdir(parents=True)
            bad_test.write_text("let r = RuleLoader.shared.loadFromBundleOnly()\n", encoding="utf-8")
            errors = guard.check_no_direct_bundle_config_reads(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("loadFromBundleOnly", errors[0])

    def test_rejects_bundled_template_version_ahead_of_migration_chain(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cfg = root / "Sources/SpinLabApp/config"
            cfg.mkdir(parents=True)
            (cfg / "workflow.json").write_text(json.dumps({"version": 5}), encoding="utf-8")

            seeding = root / "Sources/SpinLabApp/Rules/Storage/RulesBookSeeding.swift"
            seeding.parent.mkdir(parents=True)
            seeding.write_text(
                'enum RulesBookMigrationVersions {\n'
                '    static let targetVersions: [String: Int] = ["workflow.json": 4]\n'
                '}\n',
                encoding="utf-8",
            )

            errors = guard.check_migration_chain_versions(root)
            self.assertEqual(len(errors), 1)
            self.assertIn("exceeds migration chain target version (4)", errors[0])


if __name__ == "__main__":
    unittest.main()
