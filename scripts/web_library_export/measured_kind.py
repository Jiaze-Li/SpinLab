"""Says which test a recorded plot belongs to: RT, rotation, IV, AHE, MR, AFM or RSM. The one place with this rule.

What was swept decides. A field sweep is AHE (transverse, every harmonic) or MR (longitudinal) by its explicit labels or
channel geometry. Curve shape is never used to judge or override a label (#936).
"""
from __future__ import annotations

import re
from typing import Any

_BY_SWEEP = {"temperature": "RT", "angle": "rotation", "current": "IV", "position": "AFM", "reciprocal": "RSM"}
_BY_METHOD = {"rt": "RT", "xy": "rotation", "yz": "rotation", "xz": "rotation", "iv": "IV", "ahe": "AHE", "3w": "AHE", "2w": "AHE", "mr": "MR", "afm": "AFM", "rsm": "RSM"}
_GEOMETRY = {"rxy": "AHE", "rxx": "MR"}
_WORD = re.compile(r"(?<![a-z0-9])(rxx|rxy)(?![a-z0-9])", re.IGNORECASE)
_CHANNEL = re.compile(r"(?<![a-z0-9])ch(\d)(?![0-9])", re.IGNORECASE)
_PLANE = re.compile(r"(?<![a-z0-9])(xy|yz|xz)(?![a-z0-9])", re.IGNORECASE)


def rotation_plane(method: str | None, file_name: str | None) -> str | None:
    """Explicit rotation plane (`XY`, `YZ`, `XZ`) from method or file name; None when absent."""
    for source in (method, file_name):
        text = str(source or "").replace("_", " ")
        match = _PLANE.search(text)
        if match:
            return match.group(1).upper()
    return None


def channel_geometry(file_name: str, signal: str) -> str | None:
    """`rxx` or `rxy` written for the channel of this signal, or once for the whole file; None when absent or ambiguous."""
    text = file_name.replace("_", " ")
    words = list(_WORD.finditer(text))
    channels = list(_CHANNEL.finditer(text))
    if len(words) == 1 and not any(not text[c.end():words[0].start()].strip(" -") for c in channels if c.end() <= words[0].start()):
        return words[0].group(1).lower()
    bridge = re.fullmatch(r"Bridge (\d)", signal)
    if not bridge:
        return None
    own: set[str] = set()
    for number, channel in enumerate(channels):
        if channel.group(1) == bridge.group(1):
            end = channels[number + 1].start() if number + 1 < len(channels) else len(text)
            own.update(w.group(1).lower() for w in words if channel.end() <= w.start() < end)
    return own.pop() if len(own) == 1 else None


def _named_in_file(file_name: str, signal: str) -> str | None:
    """Rxx or Rxy mapped to AHE or MR for the channel of this signal, or once for the whole file."""
    geometry = channel_geometry(file_name, signal)
    return _GEOMETRY[geometry] if geometry else None


def measured_kind(record: dict[str, Any], plot: dict[str, Any]) -> str | None:
    """The test name determined solely by the sweep axis and explicit labels; None when unknown or ambiguous."""
    method, swept = record.get("method"), plot.get("xQuantity")
    if swept in _BY_SWEEP:
        return _BY_SWEEP[swept]
    if swept != "field":
        return None
    labelled = _BY_METHOD.get(str(method or "").lower())
    stated = {name for name in (labelled, _named_in_file(str(record.get("fileName") or ""), str(plot.get("signal") or ""))) if name in ("AHE", "MR")}
    return stated.pop() if len(stated) == 1 else None
