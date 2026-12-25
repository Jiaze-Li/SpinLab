// Durable IndexedDB drafts + transactional immutable outbox + explicit receipt polling for SpinLab Mobile.
(function () {
  const DB_NAME = "spinlab-mobile-v1";
  const DB_VERSION = 1;
  const DRAFTS_STORE = "drafts";
  const OUTBOX_STORE = "outbox";

  let dbPromise = null;
  let storageBlockedReason = null;

  function openDb() {
    if (dbPromise) return dbPromise;
    dbPromise = new Promise((resolve, reject) => {
      if (typeof indexedDB === "undefined") {
        reject(new Error("IndexedDB is not available in this browser."));
        return;
      }
      const req = indexedDB.open(DB_NAME, DB_VERSION);
      req.onupgradeneeded = (event) => {
        const db = event.target.result;
        if (!db.objectStoreNames.contains(DRAFTS_STORE)) {
          db.createObjectStore(DRAFTS_STORE, { keyPath: "pageKey" });
        }
        if (!db.objectStoreNames.contains(OUTBOX_STORE)) {
          const outbox = db.createObjectStore(OUTBOX_STORE, { keyPath: "operation_id" });
          outbox.createIndex("by_status", "status", { unique: false });
          outbox.createIndex("by_created", "client_created_at", { unique: false });
        }
      };
      req.onsuccess = () => resolve(req.result);
      req.onerror = () => reject(req.error || new Error("Failed to open IndexedDB."));
    }).catch((err) => {
      storageBlockedReason = err?.message || "Local storage unavailable.";
      dbPromise = null;
      throw err;
    });
    return dbPromise;
  }

  async function requestPersistence() {
    try {
      if (navigator.storage?.persist) {
        await navigator.storage.persist();
      }
    } catch {
      // Best-effort only.
    }
  }

  async function saveDraft(pageKey, data) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([DRAFTS_STORE], "readwrite");
      tx.objectStore(DRAFTS_STORE).put({ pageKey, data, updatedAt: new Date().toISOString() });
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error || new Error("Could not save local draft."));
      tx.onabort = () => reject(tx.error || new Error("Draft transaction aborted."));
    });
  }

  async function loadDraft(pageKey) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([DRAFTS_STORE], "readonly");
      const req = tx.objectStore(DRAFTS_STORE).get(pageKey);
      req.onsuccess = () => resolve(req.result?.data ?? null);
      req.onerror = () => reject(req.error || new Error("Could not read local draft."));
    });
  }

  async function deleteDraft(pageKey) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([DRAFTS_STORE], "readwrite");
      tx.objectStore(DRAFTS_STORE).delete(pageKey);
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error || new Error("Could not clear local draft."));
    });
  }

  async function listDrafts() {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([DRAFTS_STORE], "readonly");
      const req = tx.objectStore(DRAFTS_STORE).getAll();
      req.onsuccess = () => {
        const list = (req.result || []).slice().sort((a, b) => (b.updatedAt || "").localeCompare(a.updatedAt || ""));
        resolve(list);
      };
      req.onerror = () => reject(req.error || new Error("Could not list local drafts."));
    });
  }

  async function confirmToOutbox(envelope, pageKey, summary) {
    const hash = await window.SpinLabOpCrypto.computeOperationHash(envelope);
    const now = new Date().toISOString();
    const record = {
      operation_id: envelope.operation_id,
      kind: envelope.kind,
      schema_version: envelope.schema_version,
      target_library_id: envelope.target_library_id,
      target: envelope.target ?? {},
      baseline: envelope.baseline ?? {},
      payload: envelope.payload ?? {},
      operation_hash: hash,
      client_created_at: envelope.client_created_at || now,
      status: "local_confirmed",
      receipt: null,
      updated_at: now,
      summary: summary || envelope.kind,
    };

    const db = await openDb();
    await new Promise((resolve, reject) => {
      const tx = db.transaction([OUTBOX_STORE, DRAFTS_STORE], "readwrite");
      tx.objectStore(OUTBOX_STORE).put(record);
      if (pageKey) {
        tx.objectStore(DRAFTS_STORE).delete(pageKey);
      }
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error || new Error("Could not save confirmation locally."));
      tx.onabort = () => reject(tx.error || new Error("Confirmation transaction aborted."));
    });
    return record;
  }

  async function listOutbox() {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([OUTBOX_STORE], "readonly");
      const req = tx.objectStore(OUTBOX_STORE).getAll();
      req.onsuccess = () => {
        const list = (req.result || []).slice().sort((a, b) => (b.client_created_at || "").localeCompare(a.client_created_at || ""));
        resolve(list);
      };
      req.onerror = () => reject(req.error || new Error("Could not read outbox."));
    });
  }

  async function updateOutboxRecord(operationId, patch) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([OUTBOX_STORE], "readwrite");
      const store = tx.objectStore(OUTBOX_STORE);
      const getReq = store.get(operationId);
      getReq.onsuccess = () => {
        const existing = getReq.result;
        if (!existing) return;
        store.put({ ...existing, ...patch, updated_at: new Date().toISOString() });
      };
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error || new Error("Could not update outbox record."));
    });
  }

  async function removeOutboxRecord(operationId) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([OUTBOX_STORE], "readwrite");
      tx.objectStore(OUTBOX_STORE).delete(operationId);
      tx.oncomplete = () => resolve();
      tx.onerror = () => reject(tx.error || new Error("Could not remove outbox record."));
    });
  }

  async function pruneAppliedNewSampleReceipts(keepCount = 2) {
    const db = await openDb();
    return new Promise((resolve, reject) => {
      const tx = db.transaction([OUTBOX_STORE], "readwrite");
      const store = tx.objectStore(OUTBOX_STORE);
      const req = store.getAll();
      let deleted = 0;
      req.onsuccess = () => {
        const applied = (req.result || [])
          .filter((item) => item && item.kind === "newSample" && item.status === "applied")
          .sort((a, b) => (b.client_created_at || "").localeCompare(a.client_created_at || ""));
        for (const item of applied.slice(keepCount)) {
          const getReq = store.get(item.operation_id);
          getReq.onsuccess = () => {
            const current = getReq.result;
            if (current && current.kind === "newSample" && current.status === "applied") {
              store.delete(current.operation_id);
              deleted += 1;
            }
          };
        }
      };
      tx.oncomplete = () => resolve(deleted);
      tx.onerror = () => reject(tx.error || new Error("Could not prune applied receipts."));
      tx.onabort = () => reject(tx.error || new Error("Receipt prune transaction aborted."));
    });
  }

  async function postOperation(record) {
    const wireEnvelope = {
      operation_id: record.operation_id,
      kind: record.kind,
      schema_version: record.schema_version,
      target_library_id: record.target_library_id,
      target: record.target,
      baseline: record.baseline,
      payload: record.payload,
      operation_hash: record.operation_hash,
      client_created_at: record.client_created_at,
    };
    const response = await fetch("./api/ops", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(wireEnvelope),
    });
    if (response.status === 409) {
      const body = await response.json().catch(() => ({}));
      await updateOutboxRecord(record.operation_id, {
        status: "conflict",
        receipt: { reason_code: body.error || "operation_id_hash_mismatch", message: "Operation ID conflict on server. Export JSON or create a new submission." },
      });
      return { ok: false, conflict: true, status: 409 };
    }
    if (["researchPlanSet", "starSet"].includes(record.kind) && [400, 403, 413, 422].includes(response.status)) {
      await updateOutboxRecord(record.operation_id, {
        status: "rejected", receipt: { message: "The site refused this edit. Check the text and site version." },
      });
      return { ok: false, status: "rejected" };
    }
    if (!response.ok) {
      throw new Error(`Server answered ${response.status}`);
    }
    const body = await response.json();
    await updateOutboxRecord(record.operation_id, {
      status: body.status || "accepted",
      receipt: body.receipt || null,
    });
    return { ok: true, status: body.status || "accepted", body };
  }

  async function pollStatuses() {
    let items;
    try {
      items = await listOutbox();
    } catch {
      return [];
    }
    const pollable = items.filter((item) => item.status === "accepted" || item.status === "held");
    if (pollable.length === 0) return markPublished(items);

    for (let i = 0; i < pollable.length; i += 50) {
      const chunk = pollable.slice(i, i + 50);
      const ids = chunk.map((item) => encodeURIComponent(item.operation_id)).join(",");
      try {
        const res = await fetch(`./api/ops/status?ids=${ids}`, { cache: "no-store" });
        if (!res.ok) continue;
        const data = await res.json();
        for (const op of data.operations || []) {
          await updateOutboxRecord(op.operation_id, {
            status: op.status,
            receipt: op.receipt ?? null,
          });
        }
      } catch {
        // Offline or transient error: keep existing local state.
      }
    }
    return markPublished(await listOutbox());
  }

  // How long a saved operation keeps being checked for the page update before the page stops asking.
  const PAGE_WAIT_MS = 30 * 60 * 1000;

  // True while an operation still changes state on its own: waiting in the cloud or on the desktop, or saved in
  // SpinLab but not yet on the published page. Every phone section keeps polling while one of its rows is.
  function needsPolling(item) {
    if (!item) return false;
    if (item.status === "accepted" || item.status === "held") return true;
    if (item.kind === "researchPlanSet" || item.status !== "applied" || item.published_at) return false;
    const saved = Date.parse(item.receipt?.applied_at || "");
    return !Number.isNaN(saved) && Date.now() - saved < PAGE_WAIT_MS;
  }

  // Saved in SpinLab is not yet on the page: the page shows it once SpinLab has published at or after the
  // time it was saved (the published export_report.json's exportedAt), whoever published it.
  async function markPublished(items) {
    const waiting = items.filter((item) => item.kind !== "researchPlanSet" && item.status === "applied" && !item.published_at && item.receipt?.applied_at);
    if (waiting.length === 0) return items;
    let exportedAt;
    try {
      const res = await fetch("./data/export_report.json", { cache: "no-store" });
      if (!res.ok) return items;
      exportedAt = (await res.json())?.exportedAt;
    } catch {
      return items;
    }
    const published = Date.parse(exportedAt || "");
    if (Number.isNaN(published)) return items;
    let changed = false;
    for (const item of waiting) {
      const saved = Date.parse(item.receipt.applied_at);
      if (Number.isNaN(saved) || published < saved) continue;
      await updateOutboxRecord(item.operation_id, { published_at: exportedAt });
      changed = true;
    }
    return changed ? listOutbox() : items;
  }

  function exportJsonBlob(recordOrArray, filename) {
    const jsonText = JSON.stringify(recordOrArray, null, 2);
    const blob = new Blob([jsonText], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = filename || `spinlab-backup-${Date.now()}.json`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  }

  function shortTime(iso) {
    return iso.slice(0, 16).replace("T", " ");
  }

  function statusLabel(item) {
    switch (item.status) {
      case "local_confirmed":
        return "Saved on phone (not uploaded)";
      case "accepted":
        return "Received by cloud (waiting for SpinLab)";
      case "held":
        return `Needs desktop confirmation${item.receipt?.message ? `: ${item.receipt.message}` : ""}`;
      case "applied":
        if (item.kind === "researchPlanSet") return "Saved in SpinLab";
        return item.published_at
          ? `Saved in SpinLab and on this page${item.receipt?.applied_at ? ` (${shortTime(item.receipt.applied_at)})` : ""}`
          : `Saved in SpinLab${item.receipt?.applied_at ? ` (${shortTime(item.receipt.applied_at)})` : ""}; page updating`;
      case "rejected":
        return `Rejected${item.receipt?.message ? `: ${item.receipt.message}` : ""}`;
      case "discarded":
        return "Discarded on desktop";
      case "conflict":
        return `Conflict${item.receipt?.message ? `: ${item.receipt.message}` : ""}`;
      case "photo_sending":
        return `Not sent yet${item.receipt?.message ? `: ${item.receipt.message}` : ""}`;
      case "photo_waiting_space":
        return `Waiting for cloud space${item.receipt?.message ? `: ${item.receipt.message}` : ""}`;
      case "photo_not_sent":
        return "Not sent: this page closed before the cloud received the photo. Add it again.";
      default:
        return item.status;
    }
  }

  // One policy for what each outbox row offers, on every phone page. Photos keep their bytes only in
  // the page that picked them, so Retry and Export for a photo live in the photo section itself.
  function rowActions(item) {
    const photo = item.kind === "attachmentAdd";
    return {
      retry: !photo && item.status === "local_confirmed",
      exportJson: !photo && ["local_confirmed", "conflict", "held", "rejected"].includes(item.status),
      dismiss: ["applied", "rejected", "discarded", "conflict", "photo_not_sent"].includes(item.status),
    };
  }

  function registerServiceWorker() {
    if ("serviceWorker" in navigator) {
      navigator.serviceWorker.register("./sw.js").catch(() => {
        // SW registration failure does not block online form usage.
      });
    }
  }

  // Follow SpinLab's publishes without a manual reload. Every page that loads this file checks, about once a minute
  // while it is in front and at once when it comes back, whether the published page has newer scripts (the `?v=`
  // content hash of this file in the page's own HTML) and reloads itself when it has. It never reloads while the
  // person is typing, has just typed, or a photo is still on its way; it tries again at the next check. Pages also
  // register `onRefresh` callbacks to re-read their data at each check.
  const OWN_VERSION = (() => {
    const match = /[?&]v=([^&#]+)/.exec((typeof document !== "undefined" && document.currentScript?.src) || "");
    return match ? match[1] : null;
  })();
  const VERSION_CHECK_MS = 60 * 1000;
  const RECENT_INPUT_MS = 2 * 60 * 1000;
  const refreshCallbacks = [];
  const beforeReloadCallbacks = [];
  let lastInputAt = 0;
  let newVersionSeen = false;
  let checking = false;
  let recheckRequested = false;

  function onRefresh(callback) {
    if (typeof callback === "function") refreshCallbacks.push(callback);
  }

  // A page registers what must be kept across the reload it is about to get (for example where the reader is).
  function onBeforeReload(callback) {
    if (typeof callback === "function") beforeReloadCallbacks.push(callback);
  }

  async function personIsBusy() {
    if (document.querySelector?.("dialog[open]")) return true;
    const el = document.activeElement;
    if (el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName))) return true;
    if (Date.now() - lastInputAt < RECENT_INPUT_MS) return true;
    try {
      const items = await listOutbox();
      return items.some((item) => item.status === "photo_sending" || item.status === "photo_waiting_space");
    } catch {
      return false;
    }
  }

  async function publishedVersion() {
    const res = await fetch(location.pathname + location.search, { cache: "no-store" });
    if (!res.ok) return null;
    const match = /mobile-store\.js\?v=([^"'&\s]+)/.exec(await res.text());
    return match ? match[1] : null;
  }

  async function checkForUpdates() {
    if (document.visibilityState !== "visible" || navigator.onLine === false) return;
    if (checking) {
      // Do not silently drop a check requested while another check is in flight (e.g. visibilitychange + timer).
      recheckRequested = true;
      return;
    }
    checking = true;
    try {
      do {
        recheckRequested = false;
        if (!newVersionSeen && OWN_VERSION) {
          const live = await publishedVersion().catch(() => null);
          newVersionSeen = Boolean(live && live !== OWN_VERSION);
        }
        if (newVersionSeen) {
          if (!(await personIsBusy())) {
            for (const callback of beforeReloadCallbacks) {
              try { callback(); } catch { /* keeping the place is best effort */ }
            }
            location.reload();
            return;
          }
        }
        for (const callback of refreshCallbacks) {
          try {
            await callback();
          } catch {
            // A page's own refresh failing never stops the next check.
          }
        }
      } while (recheckRequested && document.visibilityState === "visible" && navigator.onLine !== false);
    } finally {
      checking = false;
    }
  }

  if (typeof document !== "undefined" && typeof document.addEventListener === "function") {
    document.addEventListener("input", () => { lastInputAt = Date.now(); }, true);
    document.addEventListener("keydown", () => { lastInputAt = Date.now(); }, true);
    document.addEventListener("visibilitychange", () => {
      if (document.visibilityState === "visible") void checkForUpdates();
    });
    setInterval(() => void checkForUpdates(), VERSION_CHECK_MS);
  }

  window.SpinLabMobileStore = {
    requestPersistence,
    saveDraft,
    loadDraft,
    deleteDraft,
    listDrafts,
    confirmToOutbox,
    listOutbox,
    updateOutboxRecord,
    removeOutboxRecord,
    pruneAppliedNewSampleReceipts,
    postOperation,
    pollStatuses,
    needsPolling,
    exportJsonBlob,
    statusLabel,
    rowActions,
    registerServiceWorker,
    onRefresh,
    onBeforeReload,
    checkForUpdates,
    getStorageBlockedReason: () => storageBlockedReason,
  };
})();
