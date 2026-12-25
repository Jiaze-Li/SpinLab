// Stars of the sample list. SpinLab keeps them in the Library, so they are the same on every device; a tap goes through
// the site's one queue for edits (mobile-store.js) and shows at once, also after a reload, until SpinLab has published it.
(function () {
  const store = window.SpinLabMobileStore, KIND = "starSet", CHECK_MS = 10000;
  const published = new Set(), waiting = new Map(), refused = new Map();
  let libraryId = null, changed = () => {}, timer = null;

  const has = (uid) => waiting.get(uid) ?? published.has(uid);
  const open = (item) => ["local_confirmed", "accepted", "held"].includes(item.status) || (item.status === "applied" && !item.published_at);

  /** The newest tap of every Sample that the page data does not show yet. */
  function read(items) {
    const before = new Map([...waiting, ...refused].map(([uid]) => [uid, [has(uid), refused.get(uid)].join()]));
    const newest = new Map();
    items.filter((item) => item.kind === KIND && item.target_library_id === libraryId).forEach((item) => {
      const uid = item.target.sample_uid;
      if (!newest.has(uid)) newest.set(uid, item); // the outbox lists the newest first
    });
    newest.forEach((item, uid) => {
      if (open(item)) {
        waiting.set(uid, item.payload.starred);
        refused.delete(uid);
      } else {
        // Published while this page is open: its data is older than the star.
        if (waiting.has(uid) && item.status === "applied") published[item.payload.starred ? "add" : "delete"](uid);
        waiting.delete(uid);
        if (["rejected", "conflict", "discarded"].includes(item.status)) {
          refused.set(uid, item.receipt?.message || "SpinLab did not take it.");
          void store.removeOutboxRecord(item.operation_id);
        }
      }
      if (before.get(uid) !== [has(uid), refused.get(uid)].join()) changed(uid);
    });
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
    // Offline it stays in the outbox and is sent the next time the page opens.
    try { await store.postOperation(record); } catch { return; }
    read(await store.listOutbox());
    watch();
  }

  async function toggle(sample) {
    try {
      const record = await store.confirmToOutbox({
        operation_id: crypto.randomUUID(), kind: KIND, schema_version: 1, target_library_id: libraryId,
        target: { sample_uid: sample.uid }, baseline: {}, payload: { starred: !has(sample.uid) },
      }, null, `${has(sample.uid) ? "Star off" : "Star"}: ${sample.name}`);
      waiting.set(sample.uid, record.payload.starred);
      refused.delete(sample.uid);
      changed(sample.uid);
      await send(record);
    } catch (error) {
      refused.set(sample.uid, `This browser could not keep it (${error.message}).`);
      changed(sample.uid);
    }
  }

  /** The stars of the page data are there at once; those still on their way follow, so the page never waits for the browser's storage. */
  function start(overview, onChange) {
    libraryId = overview.libraryId ?? null;
    published.clear();
    overview.samples.filter((sample) => sample.starred).forEach(({ uid }) => published.add(uid));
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
    } catch { /* without the browser's storage the published stars still show */ }
  }

  const html = (uid) => (libraryId ? `<button type="button" class="ov-star" aria-pressed="${has(uid)}" aria-label="Star">${has(uid) ? "★" : "☆"}</button>` : "");
  const escape = (text) => text.replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" })[c]);
  const problemHtml = (uid) => (refused.has(uid) ? `<p class="ov-failed ov-star-failed">Star not saved: ${escape(refused.get(uid))}</p>` : "");

  window.SpinLabOverviewStars = { start, toggle, has, html, problemHtml };
})();
