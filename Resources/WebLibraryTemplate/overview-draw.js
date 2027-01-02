// Adapts the Library overview and large-plot dialogs to the single combined-figures renderer
// (specs/05_PLOT_RULES.md#combined-figures), plus angle highlighting and quantity formatting.
(function () {
  const WIDTH = 200, HEIGHT = 140;
  const SIGNAL = { 1: "X", 2: "Y", 3: "X" };
  const CF = () => window.SpinLabCombinedFigures;
  const largest = (values) => values.reduce((most, value) => Math.max(most, Math.abs(value)), 0) || 1;

  const PREFIXES = [[1, ""], [1e-3, "m"], [1e-6, "µ"], [1e-9, "n"]];
  /** 0.0123 Ω → "12.3 mΩ" */
  function quantity(value, unit) {
    if (!Number.isFinite(value)) return "–";
    const [size, prefix] = PREFIXES.find(([step]) => Math.abs(value) >= step * 0.9995) ?? (value === 0 ? PREFIXES[0] : PREFIXES[3]);
    return `${Number((value / size).toPrecision(3))} ${prefix}${unit}`;
  }

  function unitInfo(shown) {
    const allHaveCurrent = shown.length > 0 && shown.every(({ loop }) => Number.isFinite(loop.currentMA) && loop.currentMA !== 0);
    return {
      allHaveCurrent,
      unit: allHaveCurrent ? "Ω" : "V",
      factor: (loop) => (allHaveCurrent ? 1 / (Math.abs(loop.currentMA) * 1e-3) : 1),
    };
  }

  function harmonicNumber(harmonic) {
    return Number.isFinite(harmonic?.harmonic) && SIGNAL[harmonic.harmonic] ? harmonic.harmonic : 1;
  }

  /** The newest loop of every angle, rendered through SpinLabCombinedFigures.harmonicsByAngle. */
  function loops(harmonic, curves, _stacked) {
    const shown = harmonic.angles
      .map(({ angle, loops: [loop] }) => ({ angle, loop, curve: curves[loop.id] }))
      .filter(({ curve }) => curve);
    if (!shown.length) return { svg: "", note: "" };
    const h = harmonicNumber(harmonic);
    const { allHaveCurrent, unit, factor } = unitInfo(shown);
    const fieldRange = largest(shown.flatMap(({ curve }) => curve.x));
    const range = largest(shown.flatMap(({ curve, loop }) => curve.y.map((y) => (y - loop.centre) * factor(loop))));
    const allDevices = shown.map(({ angle }) => `${angle}deg`);
    const entries = shown.map(({ angle, loop }) => ({
      id: loop.id,
      device: `${angle}deg`,
      harmonic: h,
      component: SIGNAL[h].toLowerCase(),
      centre: loop.centre,
      currentMA: allHaveCurrent ? loop.currentMA : null,
      repeat: 1,
    }));
    const fig = CF().harmonicsByAngle(entries, curves, {
      harmonics: [h],
      allDevices,
      size: "small",
      panelWidth: WIDTH,
      height: HEIGHT,
      interactiveAngles: true,
    });
    return { svg: fig.svg, note: `±${quantity(range, unit)} · ±${Number(fieldRange.toPrecision(2))} T` };
  }

  /** The large plot: every measurement of the harmonic, rendered through SpinLabCombinedFigures.harmonicsByAngle. */
  function large(harmonic, curves, asRecorded, width, height) {
    const shown = harmonic.angles
      .flatMap(({ angle, loops: same }) => same.map((loop, at) => ({ angle, loop, at, curve: curves[loop.id] })))
      .filter(({ curve }) => curve);
    if (!shown.length) return { svg: "", points: [], unit: "V" };
    const h = harmonicNumber(harmonic);
    const { allHaveCurrent } = unitInfo(shown);
    const allDevices = [...new Set(shown.map(({ angle }) => `${angle}deg`))];
    const entries = shown.map(({ angle, loop, at }) => ({
      id: loop.id,
      device: `${angle}deg`,
      harmonic: h,
      component: SIGNAL[h].toLowerCase(),
      centre: asRecorded ? 0 : loop.centre,
      currentMA: allHaveCurrent ? loop.currentMA : null,
      repeat: at + 1,
    }));
    const fig = CF().harmonicsByAngle(entries, curves, {
      harmonics: [h],
      allDevices,
      size: "full",
      panelWidth: width,
      height,
      interactiveAngles: true,
      returnPoints: true,
    });
    return { svg: fig.svg, points: fig.points ?? [], unit: fig.baseUnit ?? (allHaveCurrent ? "Ω" : "V") };
  }

  const current = (value) => `${Number(value.toPrecision(2))} mA`;
  const conditions = (block) => `${block.temperatureK} K · ${current(block.currentMA)}${Number.isFinite(block.frequencyHz) ? ` · ${Number(block.frequencyHz.toPrecision(3))} Hz` : ""}`;

  /** A button for every angle of these harmonics; swatch color comes from SpinLabCombinedFigures.deviceColor. */
  function keyHtml(harmonics) {
    const most = new Map();
    harmonics.forEach(({ angles }) => angles.forEach(({ angle, loops: same }) => most.set(angle, Math.max(most.get(angle) ?? 0, same.length))));
    const sorted = [...most].sort(([a], [b]) => a - b);
    const allDevices = sorted.map(([angle]) => `${angle}deg`);
    return `<div class="ov-key" role="group" aria-label="Angles">${sorted.map(([angle, times]) => {
      const color = CF().deviceColor(`${angle}deg`, allDevices);
      return `<button type="button" data-angle="${angle}" aria-pressed="false"><i style="background:${color}"></i>${angle}°${times > 1 ? ` <span title="Measured ${times} times; the newest is shown">×${times}</span>` : ""}</button>`;
    }).join("")}</div>`;
  }
  /** Makes one angle stand out in everything drawn below `root`; without one, all look alike. */
  function pointOut(root, angle) {
    if (angle === undefined) delete root.dataset.angle;
    else root.dataset.angle = angle;
    root.querySelectorAll(".ov-line[data-angle]").forEach((item) => item.classList.toggle("ov-dim", angle !== undefined && item.dataset.angle !== angle));
    root.querySelectorAll(".ov-key button").forEach((item) => item.setAttribute("aria-pressed", item.dataset.angle === angle));
  }
  /** True when the click was on an angle. */
  function pointedOut(event, root) {
    const item = event.target.closest("[data-angle]");
    if (!item || item === root) return false;
    pointOut(root, root.dataset.angle === item.dataset.angle ? undefined : item.dataset.angle);
    return true;
  }

  window.SpinLabOverviewDraw = { loops, large, quantity, current, conditions, keyHtml, pointOut, pointedOut, SIGNAL };
})();
