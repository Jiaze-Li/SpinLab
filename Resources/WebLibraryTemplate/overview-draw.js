// The drawings of the overview page as SVG text: loops in one plot or stacked, petals, and the large plot with axes.
// It shows numbers SpinLab stored. Taking the middle off a loop, so that angles can be compared, is display only.
(function () {
  const WIDTH = 200, HEIGHT = 140, STACK_HEIGHT = 230, DIAL = 100;
  const { colorSlot } = window.SpinLabOverview;
  const slot = (angle) => `ov-a${colorSlot(angle)}`;
  const largest = (values) => values.reduce((most, value) => Math.max(most, Math.abs(value)), 0) || 1;

  const PREFIXES = [[1, ""], [1e-3, "m"], [1e-6, "µ"], [1e-9, "n"]];
  /** 0.0123 Ω → "12.3 mΩ" */
  function quantity(value, unit) {
    if (!Number.isFinite(value)) return "–";
    const [size, prefix] = PREFIXES.find(([step]) => Math.abs(value) >= step * 0.9995) ?? (value === 0 ? PREFIXES[0] : PREFIXES[3]);
    return `${Number((value / size).toPrecision(3))} ${prefix}${unit}`;
  }

  function path(curve, centre, toX, toY) {
    return curve.x.map((x, i) => `${i ? "L" : "M"}${toX(x).toFixed(1)} ${toY(curve.y[i] - centre).toFixed(1)}`).join("");
  }

  const line = (angle, d, extra = "") => `<path class="ov-line ${slot(angle)}${extra}" data-angle="${angle}" d="${d}"/><path class="ov-hit" data-angle="${angle}" d="${d}"/>`;

  /** The newest loop of every angle. `curves` holds the points by loop ID; one that is missing is not drawn. */
  function loops(harmonic, curves, stacked) {
    const shown = harmonic.angles.map(({ angle, loops: [loop] }) => ({ angle, loop, curve: curves[loop.id] })).filter(({ curve }) => curve);
    const fieldRange = largest(shown.flatMap(({ curve }) => curve.x));
    const range = largest(shown.flatMap(({ curve, loop }) => curve.y.map((y) => y - loop.centre)));
    const height = stacked ? STACK_HEIGHT : HEIGHT, lane = height / Math.max(1, shown.length);
    const scale = (stacked ? lane * 0.46 : height * 0.47) / range;
    const toX = (x) => WIDTH / 2 + (x / fieldRange) * WIDTH * 0.48;
    const middle = (at) => (stacked ? lane * (at + 0.5) : height / 2);
    const svg = `<svg viewBox="0 0 ${WIDTH} ${height}" aria-hidden="true"><path class="ov-zero" d="M${WIDTH / 2} 0V${height}${(stacked ? shown.map((_, at) => middle(at)) : [height / 2]).map((y) => `M0 ${y.toFixed(1)}H${WIDTH}`).join("")}"/>${
      shown.map(({ angle, loop, curve }, at) => line(angle, path(curve, loop.centre, toX, (y) => middle(at) - y * scale))).join("")}</svg>`;
    return { svg, note: shown.length ? `±${quantity(range, "V")} · ±${Number(fieldRange.toPrecision(2))} T` : "" };
  }

  function petal({ angle, length, negative, inferred }) {
    const at = (radius, degrees) => {
      const turn = (degrees * Math.PI) / 180;
      return `${(DIAL + radius * Math.cos(turn)).toFixed(1)} ${(DIAL - radius * Math.sin(turn)).toFixed(1)}`;
    };
    const reach = 84 * length, wide = 13;
    const shape = `M${DIAL} ${DIAL}C${at(reach * 0.55, angle - wide)} ${at(reach * 0.95, angle - wide)} ${at(reach, angle)}C${at(reach * 0.95, angle + wide)} ${at(reach * 0.55, angle + wide)} ${DIAL} ${DIAL}Z`;
    return `<path class="ov-petal ${slot(angle)}${negative ? " ov-negative" : ""}${inferred ? " ov-inferred" : ""}" data-angle="${angle}" d="${shape}"/>`;
  }

  /** A dot on the rim for every angle that was measured, so that a value near zero is not taken for a missing one. */
  function measured({ angle }) {
    const turn = (angle * Math.PI) / 180;
    return `<circle class="ov-measured ${slot(angle)}" cx="${(DIAL + 84 * Math.cos(turn)).toFixed(1)}" cy="${(DIAL - 84 * Math.sin(turn)).toFixed(1)}" r="4.5"/>`;
  }

  function dial(petals) {
    const spokes = Array.from({ length: 12 }, (_, i) => {
      const turn = (i * Math.PI) / 6, x = Math.cos(turn), y = Math.sin(turn);
      return `M${(DIAL + 84 * x).toFixed(1)} ${(DIAL - 84 * y).toFixed(1)}L${(DIAL + 90 * x).toFixed(1)} ${(DIAL - 90 * y).toFixed(1)}`;
    }).join("");
    return `<svg viewBox="0 0 200 200" aria-hidden="true"><circle class="ov-rim" cx="${DIAL}" cy="${DIAL}" r="84"/><circle class="ov-half" cx="${DIAL}" cy="${DIAL}" r="42"/><path class="ov-rim" d="${spokes}"/>${petals.map(petal).join("")}${petals.filter(({ inferred }) => !inferred).map(measured).join("")}</svg>`;
  }

  function ticks(low, high) {
    const rough = (high - low) / 5, power = 10 ** Math.floor(Math.log10(rough));
    const step = [1, 2, 5, 10].map((n) => n * power).find((n) => n >= rough);
    const first = Math.ceil(low / step);
    return Array.from({ length: Math.floor(high / step) - first + 1 }, (_, i) => Number(((first + i) * step).toPrecision(12)));
  }

  /** The large plot: every measurement of the harmonic, the repeats thinner, with axes. `asRecorded` leaves the offset in. */
  function large(harmonic, curves, asRecorded, width, height) {
    const left = 62, right = 10, top = 10, bottom = 40;
    const shown = harmonic.angles.flatMap(({ angle, loops: same }) => same.map((loop, at) => ({ angle, loop, repeat: at > 0, curve: curves[loop.id], centre: asRecorded ? 0 : loop.centre })))
      .filter(({ curve }) => curve).reverse();
    if (!shown.length) return { svg: "", points: [] };
    const values = shown.flatMap(({ curve, centre }) => curve.y.map((y) => y - centre)), fields = shown.flatMap(({ curve }) => curve.x);
    const bounds = (list) => {
      const low = list.reduce((a, b) => Math.min(a, b)), high = list.reduce((a, b) => Math.max(a, b)), edge = (high - low || Math.abs(high) || 1) * 0.04;
      return [low - edge, high + edge];
    };
    const [x0, x1] = bounds(fields), [y0, y1] = bounds(values);
    const toX = (x) => left + ((x - x0) / (x1 - x0)) * (width - left - right), toY = (y) => height - bottom - ((y - y0) / (y1 - y0)) * (height - top - bottom);
    const [size, prefix] = PREFIXES.find(([step]) => largest([y0, y1]) >= step) ?? PREFIXES[3];
    const xTicks = ticks(x0, x1), yTicks = ticks(y0 / size, y1 / size);
    const svg = `<svg viewBox="0 0 ${width} ${height}" width="${width}" height="${height}" role="img" aria-label="Signal against field">
      <path class="ov-grid" d="${xTicks.map((x) => `M${toX(x).toFixed(1)} ${top}V${height - bottom}`).join("")}${yTicks.map((y) => `M${left} ${toY(y * size).toFixed(1)}H${width - right}`).join("")}"/>
      ${xTicks.map((x) => `<text class="ov-x-tick" x="${toX(x).toFixed(1)}" y="${height - bottom + 17}">${x}</text>`).join("")}
      ${yTicks.map((y) => `<text class="ov-y-tick" x="${left - 6}" y="${(toY(y * size) + 4).toFixed(1)}">${y}</text>`).join("")}
      <text class="ov-x-tick" x="${(left + width - right) / 2}" y="${height - 5}">Field (T)</text>
      <text class="ov-x-tick" transform="translate(13 ${(height - bottom + top) / 2}) rotate(-90)">Signal (${prefix}V)</text>
      ${shown.map(({ angle, curve, centre, repeat }) => line(angle, path(curve, centre, toX, toY), repeat ? " ov-repeat" : "")).join("")}</svg>`;
    const points = shown.flatMap(({ angle, curve, centre }) => curve.x.map((x, i) => ({ angle, field: x, signal: curve.y[i] - centre, x: toX(x), y: toY(curve.y[i] - centre) })));
    return { svg, points };
  }

  window.SpinLabOverviewDraw = { loops, dial, large, quantity, slot };
})();
