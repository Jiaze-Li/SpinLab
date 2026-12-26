// Researcher sample flags (starred, paused, needAngles). SpinLab keeps them in the Library so every device sees the
// same values; each toggle goes through the site's one queue for edits (mobile-store.js) independently per (uid, flag).
(function () {
  const store = window.SpinLabMobileStore, KIND = "starSet", CHECK_MS = 10000;
  const FLAGS = ["starred", "paused", "needAngles"];
  const LABELS = {
    starred: ["Star", "Star off"],
    paused: ["Pause", "Resume"],
    needAngles: ["Add angles", "Clear Add angles"],
  };
  const published = new Set(), waiting = new Map(), refused = new Map();
  let libraryId = null, started = false, changed = () => {}, timer = null;

  const keyOf = (uid, flag) => `${uid}:${flag}`;
  const hasFlag = (uid, flag, fallback) => {
    const k = keyOf(uid, flag);
    if (waiting.has(k)) return waiting.get(k);
    if (started) return published.has(k);
    return Boolean(fallback);
  };
  const has = (uid) => hasFlag(uid, "starred");
  const isPaused = (uid, fallback) => hasFlag(uid, "paused", fallback);
  const needsAngles = (uid, fallback) => hasFlag(uid, "needAngles", fallback);
  const open = (item) => ["local_confirmed", "accepted", "held"].includes(item.status) || (item.status === "applied" && !item.published_at);

  function snapshotSample(uid) {
    return FLAGS.map((flag) => `${hasFlag(uid, flag)}|${refused.get(keyOf(uid, flag)) ?? ""}`).join(";");
  }

  /** Tracks the newest op per (sample_uid, flag) independently so consecutive single-flag edits never clobber each other. */
  function read(items) {
    const touched = new Set([...waiting.keys(), ...refused.keys()].map((k) => k.slice(0, k.lastIndexOf(":"))));
    const before = new Map([...touched].map((uid) => [uid, snapshotSample(uid)]));
    const newest = new Map();
    items.filter((item) => item.kind === KIND && item.target_library_id === libraryId).forEach((item) => {
      const uid = item.target?.sample_uid;
      const payload = item.payload ?? {};
      if (!uid) return;
      FLAGS.forEach((flag) => {
        if (typeof payload[flag] === "boolean") {
          const k = keyOf(uid, flag);
          if (!newest.has(k)) newest.set(k, { item, uid, flag, value: payload[flag] }); // outbox lists newest first
        }
      });
    });
    const notify = new Set();
    newest.forEach(({ item, uid, flag, value }, k) => {
      if (open(item)) {
        waiting.set(k, value);
        refused.delete(k);
      } else {
        if (waiting.has(k) && item.status === "applied") {
          published[value ? "add" : "delete"](k);
        }
        waiting.delete(k);
        if (["rejected", "conflict", "discarded"].includes(item.status)) {
          refused.set(k, item.receipt?.message || "SpinLab did not take it.");
          void store.removeOutboxRecord(item.operation_id);
        }
      }
      if ((before.get(uid) ?? "") !== snapshotSample(uid)) notify.add(uid);
    });
    notify.forEach((uid) => changed(uid));
  }

  async function check() {
    try {
      const items = await store.pollStatuses();
      read(items);
      if (!items.some((item) => item.kind === KIND && store.needsPolling(item))) {
        clearInterval(timer);
        timer = null;
      }
    } catch { /* asked again at the next check */ }
  }
  const watch = () => { timer ??= setInterval(() => void check(), CHECK_MS); };

  async function send(record) {
    try { await store.postOperation(record); } catch { return; }
    read(await store.listOutbox());
    watch();
  }

  async function toggleFlag(sample, flag) {
    if (!FLAGS.includes(flag) || !libraryId || !sample?.uid) return;
    const k = keyOf(sample.uid, flag);
    const next = !hasFlag(sample.uid, flag);
    const [onLabel, offLabel] = LABELS[flag];
    try {
      const record = await store.confirmToOutbox({
        operation_id: crypto.randomUUID(), kind: KIND, schema_version: 1, target_library_id: libraryId,
        target: { sample_uid: sample.uid }, baseline: {}, payload: { [flag]: next },
      }, null, `${next ? onLabel : offLabel}: ${sample.name}`);
      waiting.set(k, next);
      refused.delete(k);
      changed(sample.uid);
      await send(record);
    } catch (error) {
      refused.set(k, `This browser could not keep it (${error.message}).`);
      changed(sample.uid);
    }
  }

  const toggle = (sample) => toggleFlag(sample, "starred");

  function start({ libraryId: libId, samples = [], librarySamples = [] }, onChange) {
    libraryId = libId ?? null;
    started = true;
    published.clear();
    // Seed from both library.json (includes unmeasured samples) and overview.json.
    librarySamples.forEach((sample) => {
      const uid = sample.sampleUID ?? sample.id;
      if (!uid) return;
      FLAGS.forEach((flag) => { if (sample[flag]) published.add(keyOf(uid, flag)); });
    });
    samples.forEach((sample) => {
      const uid = sample.uid ?? sample.sampleUID ?? sample.id;
      if (!uid) return;
      FLAGS.forEach((flag) => { if (sample[flag]) published.add(keyOf(uid, flag)); });
    });
    changed = onChange;
    if (libraryId) void resume();
  }

  async function resume() {
    try {
      const items = await store.listOutbox();
      read(items);
      items.filter((item) => item.kind === KIND && item.status === "local_confirmed").reverse().reduce((last, item) => last.then(() => send(item)), Promise.resolve());
      if (items.some((item) => item.kind === KIND && store.needsPolling(item))) {
        watch();
        void check();
      }
    } catch { /* without the browser's storage the published flags still show */ }
  }

  const html = (uid) => (libraryId ? `<button type="button" class="ov-star" aria-pressed="${has(uid)}" aria-label="Star">${has(uid) ? "★" : "☆"}</button>` : "");
  const escape = (text) => String(text).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const problemHtml = (uid) => {
    const msgs = FLAGS.filter((flag) => refused.has(keyOf(uid, flag))).map((flag) => `${LABELS[flag][0]} not saved: ${escape(refused.get(keyOf(uid, flag)))}`);
    return msgs.length ? `<p class="ov-failed ov-star-failed">${msgs.join(" · ")}</p>` : "";
  };

  window.SpinLabOverviewStars = { start, toggle, toggleFlag, has, hasFlag, isPaused, needsAngles, html, problemHtml };
})();
