// Research topic pages: shared helpers (escaping, JSON loading, URL state, labels, data store).
// Contract v1 files live under ./research/ (see docs/WEB_LIBRARY.md). Every piece of text that comes from
// those files goes through R.esc() before it is put into the page.
(function () {
  const R = (window.Research = window.Research || {});
  const ROOT = "./research/";
  const SAFE_ID = /^[A-Za-z0-9_.-]+$/;

  R.esc = (value) =>
    String(value ?? "")
      .replaceAll("&", "&amp;")
      .replaceAll("<", "&lt;")
      .replaceAll(">", "&gt;")
      .replaceAll('"', "&quot;")
      .replaceAll("'", "&#39;");

  // A topic or update ID becomes part of a file path.
  R.safeId = (id) => typeof id === "string" && SAFE_ID.test(id);
  // A Sample ID never does: it is compared with the Library's list, escaped as text or encoded in a query. Older ones
  // look like "PN1||STO|111".
  R.sampleId = (id) => typeof id === "string" && id.trim() !== "" && id.length <= 200;
  // A path from a JSON file is only used when it stays inside the folder it was written for.
  R.safeRel = (path) => typeof path === "string" && path !== "" && !/^(\/|[A-Za-z]+:|\\)/.test(path) && !path.split("/").includes("..");

  R.date = (iso) => {
    const d = new Date(iso);
    return Number.isNaN(d.getTime()) ? "" : d.toISOString().slice(0, 10);
  };

  // A current is shown in mA (the files hold amperes).
  R.mA = (amps) => (amps === null || amps === undefined || Number.isNaN(Number(amps)) ? "—" : `${Number((Number(amps) * 1000).toPrecision(3))} mA rms`);

  R.num = (value, unit) => (value === null || value === undefined ? "—" : `${Number(Number(value).toPrecision(3))}${unit ? ` ${unit}` : ""}`);

  R.STATE = { supported: "Supported", uncertain: "Uncertain", conflicting: "Conflicting", withdrawn: "Withdrawn" };
  R.CHANGE = { new: "New", supports: "Supports earlier claim", revises: "Revises earlier claim", overturns: "Overturns earlier claim" };
  R.KIND = { newMeasurement: "New measurement", recomputation: "Recomputation", correction: "Correction" };
  R.COVERAGE = {
    drawn: "Drawn", missingReference: "No reference", missingHarmonic: "No harmonic", readFailure: "Read failed",
    fitFailure: "Fit failed", notComparable: "Not comparable", ambiguous: "Ambiguous",
  };
  // The devices of a figure or coverage row: every device of a batch figure, or the one device of the old form.
  R.devices = (x) => (x.devices && x.devices.length ? x.devices.join(" + ") : x.device);
  R.FIGURE_KIND = { loopOverlay: "Loops", raheVsT: "R_AHE vs T", hcVsT: "Hc vs T" };
  R.VIEW = { raw: "Raw", processed: "Processed", fit: "Fit" };

  // Preserve a single editorial choice. For older batches with many featured
  // plots, only narrow by evidence for the lead finding and a unique temperature.
  // Never infer a trend or choose a winner by signal size.
  R.leadFigure = (data) => {
    const featured = (data?.figures || []).filter((f) => f.featured && R.safeRel(f.image));
    if (featured.length < 2) return featured[0];
    const ref = data.synthesis?.known?.[0];
    const lead = ref?.updateID === data.id && data.claims?.find((c) => c.id === ref.claimID);
    if (!lead) return featured[0];
    const ids = new Set((data.evidence || []).filter((e) => lead.evidence?.includes(e.id)).flatMap((e) => e.figures || []));
    const linked = featured.filter((f) => ids.has(f.id));
    const temperatures = new Set(Array.from(String(data.summary).matchAll(/\b(\d+(?:\.\d+)?)\s*K\b/g), (m) => Number(m[1])));
    const matches = linked.filter((f) => temperatures.has(f.temperatureK));
    return temperatures.size === 1 && matches.length === 1 ? matches[0] : linked[0] || featured[0];
  };

  // Legacy batch titles often enumerate the entire measurement matrix.
  // Promote one complete opening sentence verbatim and keep its qualification.
  R.readingCopy = ({ title, summary }) => {
    const inventory = new Set(String(title).match(/\d+\s*ω/g)).size > 1;
    const parts = inventory && String(summary || "").match(/^(.{12,110}?(?:[。！？]|[.!?](?=\s)))\s*(.+)$/su);
    return parts ? { headline: parts[1], body: parts[2], original: title } : { headline: title, body: summary };
  };

  R.plotLabel = (f) => [R.FIGURE_KIND[f.kind] || f.kind, f.temperatureK != null ? `${f.temperatureK} K` : "",
    f.harmonic ? `${f.harmonic}ω` : "", R.VIEW[f.view] || f.view].filter(Boolean).join(" · ");

  // ---- loading: every failure is a message the reader can see -------------------------------------
  let cache = new Map();
  let dataCache = new Map();
  R.getJson = (rel, schemaPrefix) => {
    if (!cache.has(rel)) cache.set(rel, loadJson(ROOT, rel, schemaPrefix));
    return cache.get(rel);
  };
  R.getJsonData = (rel, schemaPrefix) => {
    if (!dataCache.has(rel)) dataCache.set(rel, loadJson("./", rel, schemaPrefix));
    return dataCache.get(rel);
  };
  // Has anything that can change since the page was drawn (the index, a topic's list of updates, a status, or data/news.json) changed
  // on the site? Updates and figures never change once published, so only these small files are read again. Returns
  // true after forgetting what was loaded, so the next draw reads the site afresh.
  R.dataChanged = async () => {
    const live = [...cache.keys()].filter((rel) => /(^|\/)(index|topic|status)\.json$/.test(rel));
    if (!live.includes("index.json")) live.push("index.json");
    let changed = false;
    for (const rel of live) {
      const before = await cache.get(rel)?.catch?.(() => null);
      const prefix = rel === "index.json" ? "spinlab.research-index/" : rel.endsWith("topic.json") ? "spinlab.research-topic/" : "spinlab.research-status/";
      const now = await loadJson(ROOT, rel, prefix);
      if (!before || before.status !== now.status || JSON.stringify(before.data ?? before.message ?? null) !== JSON.stringify(now.data ?? now.message ?? null)) changed = true;
    }
    if (dataCache.has("data/news.json")) {
      const before = await dataCache.get("data/news.json")?.catch?.(() => null);
      const now = await loadJson("./", "data/news.json", "spinlab.news/");
      if (!before || before.status !== now.status || JSON.stringify(before.data ?? before.message ?? null) !== JSON.stringify(now.data ?? now.message ?? null)) changed = true;
    }
    if (changed) {
      cache = new Map();
      dataCache = new Map();
    }
    return changed;
  };
  async function loadJson(rootPrefix, rel, schemaPrefix) {
    let response, text;
    // A connection dropped before or during the answer (a phone changing network) is tried again before it is reported.
    for (let attempt = 0; text === undefined; attempt += 1) {
      try {
        response = await fetch(rootPrefix + rel, { cache: "no-cache" });
        text = await response.text();
      } catch (error) {
        if (attempt >= 2) return { status: "error", rel, message: `Could not load ${rootPrefix}${rel}: ${error.message || "network error"}.` };
        await new Promise((done) => setTimeout(done, 300 * (attempt + 1)));
      }
    }
    if (response.status === 404) return { status: "missing", rel };
    if (!response.ok) return { status: "error", rel, message: `Could not load ${rootPrefix}${rel}: server answered ${response.status}.` };
    // Some hosts answer an unknown path with the home page; that is "not published", not damage.
    if (text.trimStart().startsWith("<")) return { status: "missing", rel };
    let data;
    try {
      data = JSON.parse(text);
    } catch {
      return { status: "error", rel, message: `${rootPrefix}${rel} is damaged (not valid JSON).` };
    }
    if (!data || typeof data !== "object" || Array.isArray(data) || (schemaPrefix && !String(data.schema || "").startsWith(schemaPrefix))) {
      return { status: "error", rel, message: `${rootPrefix}${rel} is not in the expected format.` };
    }
    return { status: "ok", rel, data };
  }

  const problem = (result, what) =>
    result.status === "missing" ? `${what} was not found (research/${result.rel}).` : result.message;
  R.problem = problem;

  R.store = {
    news: () => R.getJsonData("data/news.json", "spinlab.news/"),
    index: () => R.getJson("index.json", "spinlab.research-index/"),
    topic: (id) => R.getJson(`${id}/topic.json`, "spinlab.research-topic/"),
    update: (topicId, id) => R.getJson(`${topicId}/updates/${id}/update.json`, "spinlab.research-update/"),
    status: (topicId) => R.getJson(`${topicId}/status.json`, "spinlab.research-status/"),
  };

  // The whole topic: its updates in order, each one either loaded or a visible problem.
  R.loadTopic = async (topicId) => {
    const topic = await R.store.topic(topicId);
    if (topic.status !== "ok") return { problem: problem(topic, `Topic ${topicId}`) };
    const ids = Array.isArray(topic.data.updateIDs) ? topic.data.updateIDs.filter(R.safeId) : [];
    const results = await Promise.all(ids.map((id) => R.store.update(topicId, id)));
    const updates = ids.map((id, i) => ({ id, result: results[i], data: results[i].status === "ok" ? results[i].data : null,
      problem: results[i].status === "ok" ? null : problem(results[i], `Update ${id}`) }));
    return { topic: topic.data, updates, status: await R.store.status(topicId) };
  };

  // ---- Dataset status: revised or missing Datasets are marked wherever they are used ---------------
  R.datasetMark = (statusResult, dataset) => {
    if (!statusResult || statusResult.status !== "ok") return null;
    const entry = (statusResult.data.datasets || {})[dataset.id];
    if (!entry) return null;
    if (entry.state === "missing") return { kind: "missing", text: "Dataset missing" };
    if (entry.state === "revised") {
      const now = entry.currentRevision === null || entry.currentRevision === undefined ? "" : ` (now r${entry.currentRevision})`;
      return { kind: "revised", text: `Dataset revised since${now}` };
    }
    return null;
  };

  // ---- URL state ----------------------------------------------------------------------------------
  R.params = () => new URLSearchParams(location.search);
  // Rendering and global navigation consume this same route, including old bookmarks.
  R.route = (p) => {
    if (p.get("sample")) return "sample";
    if (p.get("topic")) return p.get("update") ? "report" : "topic";
    return p.get("view") === "research" ? "research" : "news";
  };
  R.href = (patch, base) => {
    const p = new URLSearchParams(base ?? "");
    for (const [key, value] of Object.entries(patch)) {
      if (value === null || value === undefined || value === "") p.delete(key);
      else p.set(key, String(value));
    }
    const text = p.toString();
    return `./topics.html${text ? `?${text}` : ""}`;
  };
  R.libraryHref = (sample) => `./index.html?sample=${encodeURIComponent(sample)}`;
  R.LIBRARY = "./index.html?view=library";

  // The Samples this site publishes (the Library's own list). Null when it cannot be read: then nothing is claimed about
  // any Sample. The export is never widened for a Sample the Library does not hold.
  R.publishedSet = null;
  R.loadPublished = () => (R.publishedPromise ||= fetch("./data/library.json")
    .then((r) => (r.ok ? r.json() : null))
    .then((d) => {
      R.libraryId = d?.layoutVersion === 2 && typeof d.libraryId === "string" ? d.libraryId : null;
      R.publishedSet = d && Array.isArray(d.samples) ? new Set(d.samples.filter((x) => !x.deletedAt).map((x) => x.id)) : null;
      return R.publishedSet;
    })
    .catch(() => null));
  R.isPublished = (id) => R.sampleId(id) && (!R.publishedSet || R.publishedSet.has(id));

  R.saveScroll = () => history.replaceState({ ...(history.state || {}), scroll: window.scrollY }, "");
  // Change the address without redrawing the page (figure switching, zoom): Back returns to the previous selection.
  R.setParams = (patch, { push = true, state = {} } = {}) => {
    const url = R.href(patch, location.search);
    R.saveScroll();
    if (push) history.pushState({ scroll: window.scrollY, ...state }, "", url);
    else history.replaceState({ scroll: window.scrollY, ...state }, "", url);
  };
  // ---- figures and coverage of one update, or of the whole topic -----------------------------------
  // Every figure and coverage row is tagged with the update it comes from (_u), newest update first, so a
  // later failure never hides an earlier figure and nothing is merged. `update` null means the whole topic.
  R.figureScope = (ctx, update) => {
    const readable = ctx.updates.filter((u) => u.data).reverse();
    const tag = (u, list) => (u.data[list] || []).map((x) => ({ ...x, _u: u.id }));
    const scoped = update ? [update] : readable;
    const names = {};
    const substrates = {};
    readable.forEach((u) => (u.data.samples || []).forEach((s) => { if (!names[s.uid]) names[s.uid] = s.name; if (!substrates[s.uid] && s.substrate) substrates[s.uid] = s.substrate; }));
    const coverage = scoped.flatMap((u) => tag(u, "coverage"));
    const key = (r) => [r.sampleUID, r.temperatureK, r.harmonic, R.devices(r), r.referenceDevice].join("|");
    const latest = readable[0];
    // "Added" is counted for the newest update that has coverage (a correction adds none).
    const at = readable.findIndex((u) => (u.data.coverage || []).length);
    const older = at < 0 ? [] : readable.slice(at + 1);
    const earlier = new Set(older.flatMap((u) => (u.data.coverage || []).map(key)));
    const earlierSamples = new Set(older.flatMap((u) => (u.data.coverage || []).map((r) => r.sampleUID)));
    const latestRows = at < 0 ? [] : readable[at].data.coverage;
    return {
      readable, figs: scoped.flatMap((u) => tag(u, "figures")), allFigs: readable.flatMap((u) => tag(u, "figures")), coverage, names, substrates,
      unreadable: ctx.updates.filter((u) => !u.data),
      total: { samples: new Set(coverage.map((r) => r.sampleUID)).size, combinations: new Set(coverage.map(key)).size, updates: scoped.length },
      added: { samples: new Set(latestRows.filter((r) => !earlierSamples.has(r.sampleUID)).map((r) => r.sampleUID)).size,
        combinations: new Set(latestRows.filter((r) => !earlier.has(key(r))).map(key)).size },
      latest, key, addedBy: at < 0 ? null : readable[at],
    };
  };
})();
