"""Says which test a recorded plot belongs to: RT, rotation, IV, AHE, MR, AFM or RSM. The one place with this rule.

What was swept decides. A field sweep is AHE (transverse, every harmonic) or MR (longitudinal) by its labels. The shape of
the loop only checks a label and never replaces one. What stays open has no name and gives its reason. `stray_readings`
finds the loops whose size cannot be trusted.
"""
from __future__ import annotations

import re
from bisect import bisect_left
from statistics import median
from typing import Any

_BY_SWEEP = {"temperature": "RT", "angle": "rotation", "current": "IV", "position": "AFM", "reciprocal": "RSM"}
_BY_METHOD = {"rt": "RT", "xy": "rotation", "iv": "IV", "ahe": "AHE", "3w": "AHE", "2w": "AHE", "mr": "MR", "afm": "AFM", "rsm": "RSM"}
_GEOMETRY = {"rxy": "AHE", "rxx": "MR"}
_WORD = re.compile(r"(?<![a-z0-9])(rxx|rxy)(?![a-z0-9])", re.IGNORECASE)
_CHANNEL = re.compile(r"(?<![a-z0-9])ch(\d)(?![0-9])", re.IGNORECASE)
_PARITY_SHARE = 0.8
_GRID = 60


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


def _at(points: list[tuple[float, float]], x: float) -> float | None:
    place = bisect_left(points, (x, float("-inf")))
    if place < len(points) and points[place][0] == x:
        return points[place][1]
    if place in (0, len(points)):
        return None
    (x0, y0), (x1, y1) = points[place - 1], points[place]
    return y0 + (y1 - y0) * (x - x0) / (x1 - x0)


def field_parity(x: list[float], y: list[float]) -> str | None:
    """`odd` when the loop changes sign with the field, `even` when it does not, nothing while both parts matter.

    The rising branch at +B is compared with the falling one at -B, so that hysteresis does not count as the other part.
    """
    rising: list[tuple[float, float]] = []
    falling: list[tuple[float, float]] = []
    for before, now, value in zip(x, x[1:], y[1:]):
        if now != before:
            (rising if now > before else falling).append((now, value))
    total = len(rising) + len(falling)
    if len(rising) < 0.2 * total:
        rising = falling
    if len(falling) < 0.2 * total:
        falling = rising
    if not total:
        return None
    rising, falling = sorted(rising), sorted(falling)
    reach = min(rising[-1][0], -rising[0][0], falling[-1][0], -falling[0][0])
    if reach <= 0:
        return None
    pairs = [(_at(rising, b), _at(falling, -b)) for b in (reach * (2 * i / _GRID - 1) for i in range(_GRID + 1))]
    known = [(a, b) for a, b in pairs if a is not None and b is not None]
    if len(known) < _GRID // 3:
        return None
    even, odd = [(a + b) / 2 for a, b in known], [(a - b) / 2 for a, b in known]
    middle = sum(even) / len(even)
    even_part, odd_part = sum((v - middle) ** 2 for v in even), sum(v * v for v in odd)
    if even_part + odd_part <= 1e-24 * len(known) * middle ** 2:
        return None
    share = odd_part / (even_part + odd_part)
    return "odd" if share > _PARITY_SHARE else "even" if share < 1 - _PARITY_SHARE else None


def stray_readings(x: list[float], y: list[float]) -> list[int]:
    """Readings of a field sweep that jump away from the rest by themselves, by at least 0.3 of the whole height.

    A switching or a peak of the loop appears again at the opposite field on the other branch, a stray reading does not. The
    turn at the largest field is left out. The numbers stay as they are; a person decides what a marked loop is worth.
    """
    count = len(y)
    if count < 9 or len(set(x)) < 5:
        return []
    scatter = 1.4826 * median(abs(y[i - 1] - 2 * y[i] + y[i + 1]) for i in range(1, count - 1)) / 6 ** 0.5
    limit = max(10 * scatter, 0.3 * (max(y) - min(y)))
    if limit <= 0:
        return []
    beyond = [0.0] * count
    for i in range(count):
        around = [y[j] for j in (i - 3, i - 2, i + 2, i + 3) if 0 <= j < count]
        if len(around) > 2:
            beyond[i] = max(y[i] - max(around), min(around) - y[i], 0.0)
    near = 2.5 * median(abs(b - a) for a, b in zip(x, x[1:]))
    largest = max(map(abs, x))
    rises = [x[min(i + 1, count - 1)] > x[max(i - 1, 0)] for i in range(count)]

    def answered(i: int) -> bool:
        return any(beyond[j] >= 0.3 * beyond[i] and abs(x[j] + x[i]) <= near and abs(j - i) > 2 and (rises[j] != rises[i] or abs(x[i]) <= near) for j in range(count))

    return [i for i in range(count) if beyond[i] > limit and abs(x[i]) <= largest - near and not answered(i)]


def measured_kind(record: dict[str, Any], plot: dict[str, Any], curve: dict[str, Any] | None) -> tuple[str | None, list[str]]:
    """(the test, why a person should look at it)."""
    method, swept = record.get("method"), plot.get("xQuantity")
    labelled = _BY_METHOD.get(str(method or "").lower())
    if swept in _BY_SWEEP:
        name = _BY_SWEEP[swept]
        return name, [f"The file is labelled {method}, but the {swept} was swept."] if labelled not in (None, name) else []
    if swept != "field":
        return None, ["What was measured could not be read."]
    stated = {name for name in (labelled, _named_in_file(str(record.get("fileName") or ""), str(plot.get("signal") or ""))) if name in ("AHE", "MR")}
    if len(stated) != 1:
        return None, ["The labels name both Rxx and Rxy." if stated else "A field sweep without a label for Rxx or Rxy."]
    name = stated.pop()
    # Only the linear signal has a known symmetry: a bridge reading, or the in-phase first harmonic of a lock-in.
    linear = plot.get("component") is None or (plot.get("harmonic"), plot.get("component")) == (1, "x")
    parity = field_parity(curve["x"], curve["y"]) if curve and linear else None
    if parity and parity != ("odd" if name == "AHE" else "even"):
        return name, [f"Labelled {name}, but the loop {'changes sign' if parity == 'odd' else 'is the same'} when the field is reversed."]
    return name, []
