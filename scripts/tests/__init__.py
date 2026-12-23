"""Every Python test runs in a private temporary folder that is deleted afterwards (scripts/test_files.py)."""
import importlib.util as _util
from pathlib import Path as _Path

_spec = _util.spec_from_file_location("spinlab_test_files", _Path(__file__).resolve().parents[1] / "test_files.py")
_module = _util.module_from_spec(_spec)
_spec.loader.exec_module(_module)
_module.enter()
