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

  R.safeId = (id) => typeof id === "string" && SAFE_ID.test(id);
  // A path from a JSON file is only used when it stays inside the folder it was written for.
  R.safeRel = (path) => typeof path === "string" && path !== "" && !/^(\/|[A-Za-z]+:|\\)/.test(path) && !path.split("/").includes("..");

  R.date = (iso) => {
    const d = new Date(iso);
    return Number.isNaN(d.getTime()) ? "" : d.toISOString().slice(0, 10);
  };

  R.num = (value, unit) => (value === null || value === undefined ? "—" : `${Number(Number(value).toPrecision(3))}${unit ? ` ${unit}` : ""}`);

  R.STATE = { supported: "Supported", uncertain: "Uncertain", conflicting: "Conflicting", withdrawn: "Withdrawn" };
  R.CHANGE = { new: "New", supports: "Supports earlier claim", revises: "Revises earlier claim", overturns: "Overturns earlier claim" };
  R.KIND = { newMeasurement: "New measurement", recomputation: "Recomputation", correction: "Correction" };
  R.COVERAGE = {
    drawn: "Drawn", missingReference: "No reference", missingHarmonic: "No harmonic", readFailure: "Read failed",
    fitFailure: "Fit failed", notComparable: "Not comparable", ambiguous: "Ambiguous",
  };
  R.FIGURE_KIND = { loopOverlay: "Loops", raheVsT: "R_AHE vs T", hcVsT: "Hc vs T" };
  R.VIEW = { raw: "Raw", processed: "Processed", fit: "Fit" };

  // ---- loading: every failure is a message the reader can see -------------------------------------
  const cache = new Map();
  R.getJson = (rel, schemaPrefix) => {
    if (!cache.has(rel)) cache.set(rel, loadJson(rel, schemaPrefix));
    return cache.get(rel);
  };
  async function loadJson(rel, schemaPrefix) {
    let response;
    try {
      response = await fetch(ROOT + rel, { cache: "no-cache" });
    } catch (error) {
      return { status: "error", rel, message: `Could not load research/${rel}: ${error.message || "network error"}.` };
    }
    if (response.status === 404) return { status: "missing", rel };
    if (!response.ok) return { status: "error", rel, message: `Could not load research/${rel}: server answered ${response.status}.` };
    const text = await response.text();
    // Some hosts answer an unknown path with the home page; that is "not published", not damage.
    if (text.trimStart().startsWith("<")) return { status: "missing", rel };
    let data;
    try {
      data = JSON.parse(text);
    } catch {
      return { status: "error", rel, message: `research/${rel} is damaged (not valid JSON).` };
    }
    if (!data || typeof data !== "object" || Array.isArray(data) || (schemaPrefix && !String(data.schema || "").startsWith(schemaPrefix))) {
      return { status: "error", rel, message: `research/${rel} is not in the expected format.` };
    }
    return { status: "ok", rel, data };
  }

  const problem = (result, what) =>
    result.status === "missing" ? `${what} was not found (research/${result.rel}).` : result.message;
  R.problem = problem;

  R.store = {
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
  R.href = (patch, base) => {
    const p = new URLSearchParams(base ?? "");
    for (const [key, value] of Object.entries(patch)) {
      if (value === null || value === undefined || value === "") p.delete(key);
      else p.set(key, String(value));
    }
    const text = p.toString();
    return `./topics.html${text ? `?${text}` : ""}`;
  };
  R.libraryHref = (sample) => `./?sample=${encodeURIComponent(sample)}`;

  R.saveScroll = () => history.replaceState({ ...(history.state || {}), scroll: window.scrollY }, "");
  // Change the address without redrawing the page (figure switching, zoom): Back returns to the previous selection.
  R.setParams = (patch, { push = true, state = {} } = {}) => {
    const url = R.href(patch, location.search);
    R.saveScroll();
    if (push) history.pushState({ scroll: window.scrollY, ...state }, "", url);
    else history.replaceState({ scroll: window.scrollY, ...state }, "", url);
  };
})();
