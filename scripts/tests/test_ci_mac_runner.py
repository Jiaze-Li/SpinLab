"""scripts/ci_mac_runner.sh: which Mac runs the macOS jobs of Controls Contract Guard."""
import json
import pathlib
import subprocess
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
OWN = ["self-hosted", "spinlab-mac"]
GITHUB = "macos-latest"


def choose(*args):
    result = subprocess.run(["bash", ROOT / "scripts" / "ci_mac_runner.sh", *args],
                            check=True, capture_output=True, text=True)
    return json.loads(result.stdout)


class MacRunnerTests(unittest.TestCase):
    def test_own_pull_request_runs_on_own_mac(self):
        self.assertEqual(choose("pull_request", "Jiaze-Li/SpinLab", ""), OWN)
        self.assertEqual(choose("pull_request", "Jiaze-Li/SpinLab", "no-release\nnot-github-mac"), OWN)

    def test_fork_never_runs_on_own_mac(self):
        for repo in ("someone/SpinLab", "Jiaze-Li/SpinLab-fork", "x/Jiaze-Li/SpinLab", ""):
            with self.subTest(repo=repo):
                self.assertEqual(choose("pull_request", repo, ""), GITHUB)

    def test_label_moves_a_pull_request_to_github(self):
        self.assertEqual(choose("pull_request", "Jiaze-Li/SpinLab", "no-release\ngithub-mac"), GITHUB)

    def test_every_other_event_uses_a_clean_mac(self):
        for event in ("push", "schedule", "workflow_dispatch", "pull_request_target", ""):
            with self.subTest(event=event):
                self.assertEqual(choose(event, "Jiaze-Li/SpinLab", ""), GITHUB)
        self.assertEqual(choose(), GITHUB)


if __name__ == "__main__":
    unittest.main()
