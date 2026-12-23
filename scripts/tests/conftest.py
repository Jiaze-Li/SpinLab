"""Coordinate direct browser test selections with builds and full runs."""
import os
import sys
from pathlib import Path

import pytest

BROWSER_SUITES = {
    "test_publish_research_topics.py", "test_research_topics_page.py",
    "test_web_library_publish_guards.py",
    "test_mobile_browser_e2e.py", "test_mobile_new_sample_persistence.py",
    "test_mobile_note_e2e.py", "test_mobile_result_e2e.py",
}


@pytest.hookimpl(hookwrapper=True)
def pytest_runtestloop(session):
    # After -k and --deselect, before test timeouts or browser launches.
    if (session.config.option.collectonly or os.environ.get("SPINLAB_MACHINE_GUARDED") == "1"
            or not any(item.path.name in BROWSER_SUITES for item in session.items)):
        yield
        return

    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    from test_machine_guard import machine_slot

    with machine_slot("browser-pytest") as result:
        outcome = yield
        if not outcome.excinfo:
            result["exit"] = int(bool(session.testsfailed))
