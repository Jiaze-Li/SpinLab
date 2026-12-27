// Objective rules of the Library sample list without any drawing: grouping loops by harmonic, angle, temperature
// and current, picking the most-covered default temperature, ordering by newest or name, normalizing substrates for
// orientation grouping, and extracting structured growth summary fields. No scoring, clarity weighting, or verdicts.
(function () {
  // One colour per device angle on the whole site; the rest is drawn neutral and labelled.
  const COLORED_ANGLES = [0, 30, 60, 90, 120, 150, 180, 330];
  const HARMONICS = [1, 2, 3];
  // Every kind of test with what was swept, in the order the page shows them. SpinLab says which one a plot is.
  const TESTS = [
    { key: "AHE", name: "AHE", sweep: "field sweep, Rxy" }, { key: "RT", name: "R–T", sweep: "temperature sweep" },
    { key: "MR", name: "MR", sweep: "field sweep, Rxx" }, { key: "rotation", name: "Rotation", sweep: "angle sweep" },
    { key: "IV", name: "I–V", sweep: "current sweep" }, { key: "AFM", name: "AFM", sweep: "surface image" },
    { key: "RSM", name: "RSM", sweep: "reciprocal space map" }, { key: "unknown", name: "Not known", sweep: "the file does not say which test this is" },
  ];

  const angleOf = (device) => {
    const match = /^(-?\d+(?:\.\d+)?)deg$/.exec(device ?? "");
    return match ? Number(match[1]) : null;
  };
  const colorSlot = (angle) => COLORED_ANGLES.indexOf(angle) + 1;
  const direction = (angle) => ((angle % 180) + 180) % 180;
  const turned = (angle) => (angle + 180) % 360;
  const names = new Intl.Collator("en", { numeric: true });
  const cmpDesc = (a, b) => (a === b ? 0 : a > b ? -1 : 1);
  // Matches Swift's `($0.measuredAt, $0.plotID) > ($1.measuredAt, $1.plotID)` lexicographical order.
  const newestFirst = (a, b) =>
    cmpDesc(a.measuredAt ?? "", b.measuredAt ?? "") ||
    cmpDesc(String(a.id ?? ""), String(b.id ?? ""));

  function missingLabels(loop) {
    return [
      [!HARMONICS.includes(loop.harmonic), "harmonic not known"],
      [angleOf(loop.device) === null, "no device angle"],
      [!Number.isFinite(loop.temperatureK), "temperature not known"],
      [!Number.isFinite(loop.currentMA) || loop.currentMA === 0, "current not known"],
    ].filter(([missing]) => missing).map(([, reason]) => reason);
  }

  function harmonic(number, loops, swiftSummary) {
    const byAngle = new Map();
    loops.forEach((loop) => {
      const angle = angleOf(loop.device);
      if (!byAngle.has(angle)) byAngle.set(angle, []);
      byAngle.get(angle).push(loop);
    });
    const angles = [...byAngle].sort(([a], [b]) => a - b).map(([angle, same]) => ({
      angle,
      // The newest first; one without a date is never preferred. Matches Swift string order.
      loops: same.sort(newestFirst),
    }));
    const measured = angles.filter(({ loops: [loop] }) => Number.isFinite(loop.deltaR));
    // ΔR in volt and in ohm are not one quantity.
    const comparable = new Set(measured.map(({ loops: [loop] }) => loop.unit)).size === 1 ? measured : [];
    const values = comparable.map(({ loops: [loop] }) => loop.deltaR);
    const largest = Math.max(0, ...values.map(Math.abs));
    const directions = [...new Set(comparable.map(({ angle }) => direction(angle)))];
    return {
      harmonic: number, angles, largest, directions: directions.length,
      unit: swiftSummary?.unit ?? comparable[0]?.loops[0].unit ?? null,
      // Spread comes strictly from Swift (RawPlotConditionGrouping); JS never recomputes it.
      spread: Number.isFinite(swiftSummary?.spread) ? swiftSummary.spread : null,
      hasPetals: directions.length >= 3 && largest > 0,
    };
  }

  function block(groupMeta, loops) {
    const harmonics = {};
    HARMONICS.forEach((number) => {
      const own = loops.filter((loop) => loop.harmonic === number);
      if (own.length) harmonics[number] = harmonic(number, own, groupMeta.harmonics?.[String(number)] ?? null);
    });
    const noControl = harmonics[1]?.spread == null;
    return {
      groupID: groupMeta.groupID ?? null,
      excitationGroupID: groupMeta.excitationGroupID ?? null,
      temperatureK: groupMeta.temperatureK,
      currentMA: groupMeta.currentMA,
      frequencyHz: Number.isFinite(groupMeta.frequencyHz) ? groupMeta.frequencyHz : null,
      harmonics, noControl,
      complete: HARMONICS.every((number) => harmonics[number]),
      size: Object.values(harmonics).reduce((sum, item) => sum + item.angles.length, 0),
    };
  }

  const first = (items, compare) => [...items].sort(compare)[0] ?? null;

  /** Deterministic fallback block when no explicit temperature is selected: most complete, most angles, lowest T/I/f. */
  function mainBlock(blocks) {
    const complete = blocks.filter((item) => item.complete);
    const byPriority = (a, b) =>
      b.size - a.size ||
      a.temperatureK - b.temperatureK ||
      a.currentMA - b.currentMA ||
      (a.frequencyHz ?? Infinity) - (b.frequencyHz ?? Infinity) ||
      cmpDesc(String(b.groupID ?? ""), String(a.groupID ?? ""));
    return complete.length
      ? first(complete, byPriority)
      : first(blocks, (a, b) => Object.keys(b.harmonics).length - Object.keys(a.harmonics).length || byPriority(a, b));
  }

  /** Temperature covering the most distinct samples (tie-break ascending); null when none have AHE blocks. */
  function defaultTemperature(samples) {
    const counts = new Map();
    samples.forEach((sample) => {
      const temps = new Set((sample.blocks ?? []).map((b) => b.temperatureK));
      temps.forEach((t) => counts.set(t, (counts.get(t) ?? 0) + 1));
    });
    if (!counts.size) return null;
    return [...counts.entries()].sort((a, b) => b[1] - a[1] || a[0] - b[0])[0][0];
  }

  function build(samples) {
    return samples.map((sample) => {
      const unplaced = [], groups = new Map();
      const swiftGroups = new Map((sample.conditionGroups ?? []).map((g) => [g.groupID, g]));
      const usable = sample.loops.filter((loop) => {
        const reasons = missingLabels(loop);
        if (reasons.length) unplaced.push({ loop, reasons });
        return !reasons.length;
      });
      usable.forEach((loop) => {
        const sg = loop.conditionGroupID ? swiftGroups.get(loop.conditionGroupID) : null;
        const freq = Number.isFinite(loop.frequencyHz) ? loop.frequencyHz : null;
        const key = sg
          ? `swift:${sg.groupID}`
          : `exact:${loop.temperatureK}|${Math.abs(loop.currentMA)}|${freq === null ? "unknown" : freq}`;
        if (!groups.has(key)) {
          groups.set(key, {
            groupID: sg?.groupID ?? null,
            excitationGroupID: sg?.excitationGroupID ?? loop.excitationGroupID ?? null,
            temperatureK: sg?.temperatureK ?? loop.groupTemperatureK ?? loop.temperatureK,
            currentMA: sg?.currentMA ?? loop.groupCurrentMA ?? Math.abs(loop.currentMA),
            frequencyHz: sg?.frequencyHz ?? loop.groupFrequencyHz ?? freq,
            harmonics: sg?.harmonics ?? null,
            loops: [],
          });
        }
        groups.get(key).loops.push(loop);
      });
      const blocks = [...groups.values()]
        .sort((a, b) => a.temperatureK - b.temperatureK || a.currentMA - b.currentMA || (a.frequencyHz ?? Infinity) - (b.frequencyHz ?? Infinity))
        .map((group) => block(group, group.loops));
      return { ...sample, blocks, unplaced, main: mainBlock(blocks) };
    });
  }

  /** The block at one temperature; null when the Sample was not measured there. */
  const blockAt = (sample, temperatureK) => mainBlock((sample.blocks ?? []).filter((item) => item.temperatureK === temperatureK));

  /** Only newest (undated last) and sample name. Legacy "difference" falls back to newest. */
  function order(samples, by) {
    const name = (a, b) => names.compare(a.name, b.name);
    const newest = (a, b) => {
      const ad = a.newest || "";
      const bd = b.newest || "";
      if (ad && !bd) return -1;
      if (!ad && bd) return 1;
      return bd.localeCompare(ad) || name(a, b);
    };
    const compare = by === "name" ? name : newest;
    return [...samples].sort(compare);
  }

  /** One petal per measured angle: its length is |ΔR| over the largest of the harmonic. With `infer`, opposite
      directions nobody measured are added (1ω/3ω keep sign, 2ω turns sign). */
  function petals(item, infer) {
    const measured = item.angles.filter(({ loops: [loop] }) => Number.isFinite(loop.deltaR)).map(({ angle, loops: [loop] }) => ({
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

  /** Strip leading surface treatment prefix (o, b, HF, HF b) for orientation grouping; missing treatment defaults to "o" (#936). */
  function substrateInfo(sample) {
    const raw = String(sample?.substrateDisplay ?? "").trim().replace(/\s+/g, " ");
    if (!raw) return { orientation: "", treatment: "", raw: "" };
    const match = /^((?:(?:HF|b|o)\s+)+)(.+)$/i.exec(raw);
    if (match) {
      const treatment = match[1].trim().split(/\s+/).map((tok) => (tok.toLowerCase() === "hf" ? "HF" : tok.toLowerCase())).join(" ");
      return { orientation: match[2].trim(), treatment, raw };
    }
    return { orientation: raw, treatment: "o", raw };
  }

  function compactNum(value, suffix, fullUnit) {
    const num = Number(value);
    if (!Number.isFinite(num)) return null;
    const text = Number.isInteger(num) ? String(num) : String(Number(num.toFixed(2)));
    return { value: num, display: `${text} ${suffix}`.trim(), fullDisplay: `${num.toLocaleString()} ${fullUnit}`.trim() };
  }

  function compactPulses(value) {
    const num = Number(value);
    if (!Number.isFinite(num)) return null;
    const display = num >= 1000 ? `${Number((num / 1000).toFixed(num % 1000 === 0 ? 0 : 1))}k p` : `${num} p`;
    return { value: num, display, fullDisplay: `${num.toLocaleString()} pulses` };
  }

  /** Extracts material, T, P_O2, E, and Pulses from V2 growth projection (or legacy numeric fields when batch has no Growth records). */
  function extractGrowthFields(sample, growth) {
    const empty = { material: null, temperature: null, oxygen: null, energy: null, pulses: null };
    if (!sample) return empty;
    const growths = Array.isArray(growth?.growths) ? growth.growths : [];
    const adopted = growths.some((g) => g.batchId === sample.batchId);
    if (adopted) {
      const uid = sample.sampleUID || sample.id;
      const layers = growths.filter((g) => g.batchId === sample.batchId && (g.participants ?? []).some((p) => p.uid === uid))
        .sort((a, b) => a.order - b.order);
      const uniqueFor = (tag) => {
        const vals = new Map();
        layers.forEach((layer) => (layer.parameters ?? []).forEach((p) => {
          if (p.tag === tag && p.value !== null && p.value !== undefined && p.value !== "unknown" && p.value !== "") {
            vals.set(JSON.stringify(p.value), p.value);
          }
        }));
        return [...vals.values()];
      };
      const mats = uniqueFor("material");
      const temps = uniqueFor("growthTemperature");
      const oxys = uniqueFor("oxygenPressure");
      const engs = uniqueFor("frontEnergy");
      const pls = uniqueFor("growthPulseCount");
      return {
        material: mats.length ? { value: mats.join("/"), display: mats.map(String).join("/"), fullDisplay: mats.map(String).join(" / ") } : null,
        temperature: temps.length === 1 ? compactNum(temps[0], "°C", "°C") : null,
        oxygen: oxys.length === 1 ? compactNum(oxys[0], "mT", "mTorr") : null,
        energy: engs.length === 1 ? compactNum(engs[0], "mJ", "mJ") : null,
        pulses: pls.length === 1 ? compactPulses(pls[0]) : null,
      };
    }
    const rawMat = String(sample.metadata?.["靶"] ?? sample.metadata?.target ?? sample.metadata?.material ?? "").trim();
    const numTag = (keys) => {
      for (const k of keys) {
        const v = sample.numericTags?.[k];
        if (v !== undefined && v !== null && Number.isFinite(Number(v))) return Number(v);
      }
      return null;
    };
    const tVal = numTag(["温度", "生长温度"]);
    const oVal = numTag(["氧压"]);
    const eVal = numTag(["能量", "镜前能量"]);
    const pVal = numTag(["厚度", "生长次数"]);
    return {
      material: rawMat ? { value: rawMat, display: rawMat, fullDisplay: rawMat } : null,
      temperature: tVal !== null ? compactNum(tVal, "°C", "°C") : null,
      oxygen: oVal !== null ? compactNum(oVal, "mT", "mTorr") : null,
      energy: eVal !== null ? compactNum(eVal, "mJ", "mJ") : null,
      pulses: pVal !== null ? compactPulses(pVal) : null,
    };
  }

  window.SpinLabOverview = {
    angleOf, colorSlot, build, blockAt, defaultTemperature, newestFirst, order, petals,
    testOf, testsOf, onePerFile, substrateInfo, extractGrowthFields,
  };
})();
