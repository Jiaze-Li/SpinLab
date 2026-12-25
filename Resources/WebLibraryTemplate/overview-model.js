// The rules of the sample list without any drawing: the tests of a Sample, which loops belong together, which one is shown, what is compared
// and in which order the Samples come. Everything follows from the labels SpinLab stored with each loop, so a new
// temperature, angle or current appears by itself. A loop without a usable label is listed with the reason, never guessed.
(function () {
  // One colour per device angle on the whole site; the rest is drawn neutral and labelled.
  const COLORED_ANGLES = [0, 30, 60, 90, 120, 150, 180, 330];
  // Readings of one current setting differ by less than this fraction.
  const SAME_CURRENT = 0.03;
  // A loop this many times larger than the scatter counts fully when Samples are sorted; a smaller one counts less.
  const CLEAR_RATIO = 10;
  const HARMONICS = [1, 2, 3];
  // Every kind of test with what was swept, in the order the page shows them. SpinLab says which one a plot is.
  const TESTS = [
    { key: "AHE", name: "AHE", sweep: "field sweep, Rxy" }, { key: "MR", name: "MR", sweep: "field sweep, Rxx" },
    { key: "RT", name: "RT", sweep: "temperature sweep" }, { key: "rotation", name: "Rotation", sweep: "angle sweep" },
    { key: "IV", name: "IV", sweep: "current sweep" }, { key: "AFM", name: "AFM", sweep: "surface image" },
    { key: "RSM", name: "RSM", sweep: "reciprocal space map" }, { key: "unknown", name: "Not known", sweep: "the file does not say which test this is" },
  ];

  const angleOf = (device) => {
    const match = /^(-?\d+(?:\.\d+)?)deg$/.exec(device ?? "");
    return match ? Number(match[1]) : null;
  };
  const colorSlot = (angle) => COLORED_ANGLES.indexOf(angle) + 1;
  const direction = (angle) => ((angle % 180) + 180) % 180;
  const turned = (angle) => (angle + 180) % 360;
  const mean = (values) => values.reduce((sum, value) => sum + value, 0) / values.length;
  const names = new Intl.Collator("en", { numeric: true });

  function missingLabels(loop) {
    return [
      [!HARMONICS.includes(loop.harmonic), "harmonic not known"],
      [angleOf(loop.device) === null, "no device angle"],
      [!Number.isFinite(loop.temperatureK), "temperature not known"],
      [!Number.isFinite(loop.currentMA) || loop.currentMA === 0, "current not known"],
    ].filter(([missing]) => missing).map(([, reason]) => reason);
  }

  /** The current settings of a Sample: each reading goes to the setting it is within a few percent of. */
  function settings(loops) {
    const groups = [];
    [...new Set(loops.map((loop) => Math.abs(loop.currentMA)))].sort((a, b) => a - b).forEach((value) => {
      const last = groups[groups.length - 1];
      if (last && value - last[0] <= SAME_CURRENT * last[0]) last.push(value);
      else groups.push([value]);
    });
    return new Map(groups.flatMap((group) => group.map((value) => [value, mean(group)])));
  }

  function harmonic(number, loops) {
    const byAngle = new Map();
    loops.forEach((loop) => {
      const angle = angleOf(loop.device);
      if (!byAngle.has(angle)) byAngle.set(angle, []);
      byAngle.get(angle).push(loop);
    });
    const angles = [...byAngle].sort(([a], [b]) => a - b).map(([angle, same]) => ({
      angle,
      // The newest first; one without a date is never preferred.
      loops: same.sort((a, b) => (b.measuredAt ?? "").localeCompare(a.measuredAt ?? "") || names.compare(b.id, a.id)),
    }));
    // A stray reading changes ΔR, so a loop with one is drawn but takes part in no comparison.
    const measured = angles.filter(({ loops: [loop] }) => Number.isFinite(loop.deltaR) && !loop.stray);
    // ΔR in volt and in ohm are not one quantity.
    const comparable = new Set(measured.map(({ loops: [loop] }) => loop.unit)).size === 1 ? measured : [];
    const values = comparable.map(({ loops: [loop] }) => loop.deltaR);
    const largest = Math.max(0, ...values.map(Math.abs));
    const directions = [...new Set(comparable.map(({ angle }) => direction(angle)))];
    const at = new Map(comparable.map(({ angle, loops: [loop] }) => [((angle % 360) + 360) % 360, loop.deltaR]));
    // The largest value decides the comparison, so its own clearness counts.
    const clearness = comparable.find(({ loops: [loop] }) => Math.abs(loop.deltaR) === largest)?.loops[0].ratio ?? 0;
    return {
      harmonic: number, angles, largest, directions: directions.length,
      stray: angles.filter(({ loops: [loop] }) => loop.stray).map(({ angle }) => angle),
      unit: comparable[0]?.loops[0].unit ?? null,
      // 0 = every angle the same; 1 = one angle has none of it; 2 = equal and opposite.
      spread: values.length > 1 && largest > 0 ? (Math.max(...values) - Math.min(...values)) / largest : null,
      weight: Math.min(1, clearness / CLEAR_RATIO),
      hasPetals: directions.length >= 3 && largest > 0,
      onlySixty: directions.length > 1 && directions.every((value) => Math.abs((value - directions[0]) % 60) < 0.5),
      oppositeDiffers: number === 3 && [...at].some(([angle, value]) => at.has(turned(angle)) && Math.abs(value - at.get(turned(angle))) > 0.2 * largest),
    };
  }

  function block(temperatureK, currentMA, loops) {
    const harmonics = {};
    HARMONICS.forEach((number) => {
      const own = loops.filter((loop) => loop.harmonic === number);
      if (own.length) harmonics[number] = harmonic(number, own);
    });
    const control = harmonics[1]?.spread ?? null;
    const differing = Math.max(0, ...[2, 3].map((number) => (harmonics[number]?.spread ?? 0) * (harmonics[number]?.weight ?? 0)));
    const noControl = control === null;
    return {
      temperatureK, currentMA, harmonics, noControl,
      // 1ω alike and 2ω or 3ω different is worth most; without a 1ω comparison it counts half.
      score: differing * (noControl ? 0.5 : Math.max(0, 1 - control)),
      standsOut: !noControl && control <= 0.15 && differing >= 0.5,
      complete: HARMONICS.every((number) => harmonics[number]),
      size: Object.values(harmonics).reduce((sum, item) => sum + item.angles.length, 0),
    };
  }

  const first = (items, compare) => [...items].sort(compare)[0] ?? null;

  /** The block a Sample shows when it is closed: all three harmonics and the largest difference, or else the most complete. */
  function mainBlock(blocks) {
    const complete = blocks.filter((item) => item.complete);
    return complete.length
      ? first(complete, (a, b) => b.score - a.score || b.size - a.size || a.temperatureK - b.temperatureK)
      : first(blocks, (a, b) => Object.keys(b.harmonics).length - Object.keys(a.harmonics).length || b.size - a.size || b.score - a.score || a.temperatureK - b.temperatureK);
  }

  function build(samples) {
    return samples.map((sample) => {
      const unplaced = [], groups = new Map();
      const usable = sample.loops.filter((loop) => {
        const reasons = missingLabels(loop);
        if (reasons.length) unplaced.push({ loop, reasons });
        return !reasons.length;
      });
      const setting = settings(usable);
      usable.forEach((loop) => {
        const current = setting.get(Math.abs(loop.currentMA)), key = `${loop.temperatureK}|${current}`;
        if (!groups.has(key)) groups.set(key, { temperatureK: loop.temperatureK, current, loops: [] });
        groups.get(key).loops.push(loop);
      });
      const blocks = [...groups.values()].sort((a, b) => a.temperatureK - b.temperatureK || a.current - b.current)
        .map((group) => block(group.temperatureK, group.current, group.loops));
      return { ...sample, blocks, unplaced, main: mainBlock(blocks) };
    });
  }

  /** The block of one temperature, the most telling current first; null when the Sample was not measured there. */
  const blockAt = (sample, temperatureK) => mainBlock(sample.blocks.filter((item) => item.temperatureK === temperatureK));

  function order(samples, by) {
    const name = (a, b) => names.compare(a.name, b.name);
    const compare = {
      difference: (a, b) => (b.main?.score ?? -1) - (a.main?.score ?? -1) || name(a, b),
      newest: (a, b) => b.newest.localeCompare(a.newest) || name(a, b),
      name,
    }[by];
    return [...samples].sort(compare);
  }

  /** One petal per measured angle: its length is |ΔR| over the largest of the harmonic. With `infer`, the opposite
      directions nobody measured are added: turning both current and voltage contacts leaves 1ω and 3ω and turns the sign of 2ω. */
  function petals(item, infer) {
    const measured = item.angles.filter(({ loops: [loop] }) => Number.isFinite(loop.deltaR) && !loop.stray).map(({ angle, loops: [loop] }) => ({
      angle, length: item.largest ? Math.abs(loop.deltaR) / item.largest : 0, negative: loop.deltaR < 0, inferred: false,
    }));
    if (!infer) return measured;
    const known = new Set(measured.map(({ angle }) => ((angle % 360) + 360) % 360));
    return measured.concat(measured.map((petal) => ({ ...petal, angle: turned(petal.angle), negative: item.harmonic === 2 ? !petal.negative : petal.negative, inferred: true }))
      .filter(({ angle }) => !known.has(angle)));
  }

  const testOf = (key) => TESTS.find((test) => test.key === key) ?? { key, name: key, sweep: "" };
  /** The tests a Sample has, in the fixed order, each with its number of files. */
  function testsOf(sample) {
    const at = (key) => { const found = TESTS.findIndex((test) => test.key === key); return found < 0 ? TESTS.length : found; };
    return Object.entries(sample.tests ?? {}).sort(([a], [b]) => at(a) - at(b)).map(([key, files]) => ({ ...testOf(key), files }));
  }

  /** One plot of every file of a test: the first signal that is not the Y of a lock-in, and the height of an AFM image. */
  function onePerFile(plots, test) {
    const rank = ({ signal }) => (/^height/i.test(signal ?? "") ? 0 : /(^|\s)Y$/.test(signal ?? "") ? 2 : 1);
    const files = new Map();
    plots.filter((plot) => (plot.test ?? "unknown") === test).forEach((plot) => {
      const file = plot.id.split("/")[0], kept = files.get(file);
      if (!kept || rank(plot) < rank(kept)) files.set(file, plot);
    });
    return [...files.values()];
  }

  window.SpinLabOverview = { angleOf, colorSlot, build, blockAt, order, petals, testOf, testsOf, onePerFile };
})();
