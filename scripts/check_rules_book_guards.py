#!/usr/bin/env python3
"""CI guards for single Rules Book source of truth and migration chain version coverage."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

ALLOWED_CONFIG_PATH_FILES = {
    "Sources/SpinLabApp/Publish/Logic/WebLibraryPublishService.swift",
    "Sources/SpinLabApp/Rules/Logic/BundleResources.swift",
    "Sources/SpinLabApp/Rules/Storage/RulesBookSeeding.swift",
}

ALLOWED_BUNDLE_CONFIG_FILES = {
    "Sources/SpinLabApp/Rules/Logic/BundleResources.swift",
    "Sources/SpinLabApp/Rules/Storage/RulesBookSeeding.swift",
    "Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+LibraryRegistrySeed.swift",
    "Sources/SpinLabApp/Library/Logic/NewSampleFormSchema.swift",
}

RULE_JSON_STEMS = (
    "import_filters",
    "filename_tokenization",
    "sample_identification",
    "workflow",
    "library_import_rules",
)


def check_no_direct_bundle_config_reads(root: Path) -> list[str]:
    errors: list[str] = []
    for base in ("Sources", "Tests"):
        base_dir = root / base
        if not base_dir.exists():
            continue
        for swift_file in sorted(base_dir.rglob("*.swift")):
            rel = swift_file.relative_to(root).as_posix()
            text = swift_file.read_text(encoding="utf-8")

            if "loadFromBundleOnly" in text:
                errors.append(
                    f"{rel}: forbidden reference to 'loadFromBundleOnly'; read rules only through RuleLoader + user Rules Book."
                )

            if "Sources/SpinLabApp/config" in text and rel not in ALLOWED_CONFIG_PATH_FILES:
                errors.append(
                    f"{rel}: forbidden direct reference to 'Sources/SpinLabApp/config'; seed a Rules Book directory via RulesBookSeeding and load via RuleLoader."
                )

            if rel not in ALLOWED_BUNDLE_CONFIG_FILES:
                if "Bundle.spinLabConfig" in text:
                    errors.append(
                        f"{rel}: forbidden use of 'Bundle.spinLabConfig' outside RulesBookSeeding."
                    )
                if "Bundle.module" in text:
                    for stem in RULE_JSON_STEMS:
                        if re.search(rf'Bundle\.module\.url\([^)]*"{stem}"', text):
                            errors.append(
                                f"{rel}: forbidden use of 'Bundle.module' for rule file '{stem}' outside RulesBookSeeding."
                            )
    return errors


def parse_migration_target_versions(seeding_swift: Path) -> dict[str, int]:
    text = seeding_swift.read_text(encoding="utf-8")
    m = re.search(
        r"enum\s+RulesBookMigrationVersions\s*\{.*?targetVersions\s*:\s*\[String:\s*Int\]\s*=\s*\[(.*?)\]",
        text,
        re.DOTALL,
    )
    if not m:
        raise ValueError(f"Could not find RulesBookMigrationVersions.targetVersions in {seeding_swift}")
    body = m.group(1)
    entries = re.findall(r'"([^"]+\.json)"\s*:\s*(\d+)', body)
    return {name: int(ver) for name, ver in entries}


def check_migration_chain_versions(root: Path) -> list[str]:
    errors: list[str] = []
    config_dir = root / "Sources/SpinLabApp/config"
    seeding_swift = root / "Sources/SpinLabApp/Rules/Storage/RulesBookSeeding.swift"
    orchestration_swift = root / "Sources/SpinLabApp/Rules/Logic/RulesBootstrapper+MigrationOrchestration.swift"

    if not config_dir.exists():
        return [f"Missing bundled config directory: {config_dir}"]
    if not seeding_swift.exists():
        return [f"Missing RulesBookSeeding.swift: {seeding_swift}"]

    try:
        targets = parse_migration_target_versions(seeding_swift)
    except ValueError as exc:
        return [str(exc)]

    for json_file in sorted(config_dir.glob("*.json")):
        name = json_file.name
        try:
            data = json.loads(json_file.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"Sources/SpinLabApp/config/{name}: invalid JSON ({exc})")
            continue

        version = data.get("version")
        if not isinstance(version, int):
            errors.append(f"Sources/SpinLabApp/config/{name}: missing integer 'version' field")
            continue

        if name not in targets:
            errors.append(
                f"Sources/SpinLabApp/config/{name}: version={version} has no entry in RulesBookMigrationVersions.targetVersions"
            )
            continue

        target_ver = targets[name]
        if version > target_ver:
            errors.append(
                f"Sources/SpinLabApp/config/{name}: bundled template version ({version}) exceeds migration chain target version ({target_ver}); add a migration step and update RulesBookMigrationVersions.targetVersions."
            )

    if orchestration_swift.exists():
        orch_text = orchestration_swift.read_text(encoding="utf-8")
        wf_target = targets.get("workflow.json", 0)
        sample_target = targets.get("sample_identification.json", 0)
        if wf_target >= 4 and f"workflowVersion >= {wf_target}" not in orch_text:
            errors.append(
                f"RulesBootstrapper+MigrationOrchestration.swift: missing 'workflowVersion >= {wf_target}' check for workflow.json target v{wf_target}."
            )
        if sample_target >= 5 and f"sampleVersion >= {sample_target}" not in orch_text:
            errors.append(
                f"RulesBootstrapper+MigrationOrchestration.swift: missing 'sampleVersion >= {sample_target}' check for sample_identification.json target v{sample_target}."
            )

    return errors


def run_all_checks(root: Path = ROOT) -> list[str]:
    return check_no_direct_bundle_config_reads(root) + check_migration_chain_versions(root)


def main() -> int:
    errors = run_all_checks(ROOT)
    if errors:
        print("Rules Book Guard FAILED:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1
    print("Rules Book Guard OK: single user Rules Book source of truth and migration chain versions verified.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
