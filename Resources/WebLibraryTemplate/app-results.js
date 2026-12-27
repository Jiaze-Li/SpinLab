// Mobile Sample Result entry, IndexedDB draft/outbox persistence, and explicit receipt UI.
(function () {
  const draftCache = new Map(); // draftKey -> { text, loaded }
  const slotErrors = new Map(); // draftKey -> string
  const slotBusy = new Set(); // draftKey
  let outboxItems = [];
  let pollTimer = null;
  let storageRescuePayload = null;

  function resultDraftKey(libraryId, sampleUID, definitionID) {
    return `result:${libraryId || ""}:${sampleUID || ""}:${definitionID || ""}`;
  }

  function formatDefinitionLabel(def) {
    let label = def.name || def.definitionID;
    if (def.qualifier) label += ` @ ${def.qualifier}`;
    if (def.unit) label += ` (${def.unit})`;
    return label;
  }

  function currentResultValue(sample, definitionID) {
    const slot = sample?.results?.[definitionID];
    if (!slot || typeof slot.value !== "number" || !Number.isFinite(slot.value)) {
      return null;
    }
    return slot.value;
  }

  function formatDisplayValue(value) {
    if (value === null || value === undefined) return "";
    return String(value);
  }

  function storeApi() {
    return window.SpinLabMobileStore || null;
  }

  function resultOutboxForSlot(libraryId, sampleUID, definitionID) {
    return outboxItems.filter(
      (item) =>
        item.kind === "resultSet" &&
        item.target_library_id === libraryId &&
        item.target?.sample_uid === sampleUID &&
        item.target?.definition_id === definitionID,
    );
  }

  function allResultOutbox() {
    return outboxItems.filter((item) => item.kind === "resultSet");
  }

  function captureBaseline(lib, sample, def) {
    return {
      publish_version: lib.publishVersion || null,
      expected_value: currentResultValue(sample, def.definitionID),
      expected_name: def.name || "",
      expected_unit: def.unit || "",
      expected_qualifier: def.qualifier || "",
    };
  }

  function baselineMatchesCurrent(baseline, lib, sample, def) {
    if (!baseline) return true;
    const currentVal = currentResultValue(sample, def.definitionID);
    return (
      baseline.expected_value === currentVal &&
      (baseline.expected_name ?? "") === (def.name || "") &&
      (baseline.expected_unit ?? "") === (def.unit || "") &&
      (baseline.expected_qualifier ?? "") === (def.qualifier || "")
    );
  }

  async function hydrateDraftsForSample(sample) {
    const store = storeApi();
    const lib = state.library;
    if (!store || !lib || lib.layoutVersion !== 2 || !sample?.sampleUID || !lib.libraryId) return;
    const defs = lib.resultCatalog?.definitions || [];
    let changed = false;
    for (const def of defs) {
      const key = resultDraftKey(lib.libraryId, sample.sampleUID, def.definitionID);
      if (draftCache.has(key)) continue;
      try {
        const saved = await store.loadDraft(key);
        // Typed or confirmed while the saved draft was being read: that is newer, keep it.
        if (draftCache.has(key)) continue;
        const savedBaseline = saved?.baseline && typeof saved.baseline === "object" ? saved.baseline : null;
        draftCache.set(key, {
          text: typeof saved?.text === "string" ? saved.text : null,
          baseline: savedBaseline,
          loaded: true,
        });
        if (typeof saved?.text === "string") changed = true;
      } catch {
        if (!draftCache.has(key)) draftCache.set(key, { text: null, baseline: null, loaded: true });
      }
    }
    if (changed && selectedSample()?.sampleUID === sample.sampleUID) {
      renderMetadata();
    }
  }

  async function refreshOutboxAndPoll() {
    const store = storeApi();
    if (!store) return;
    try {
      outboxItems = await store.pollStatuses();
    } catch {
      try {
        outboxItems = await store.listOutbox();
      } catch {
        outboxItems = [];
      }
    }
    if (outboxItems.some((item) => item.kind === "resultSet" && store.needsPolling?.(item))) ensurePolling();
    renderMetadata();
  }

  function ensurePolling() {
    if (pollTimer) return;
    pollTimer = setInterval(() => {
      const hasInFlight = outboxItems.some((item) => item.kind === "resultSet" && storeApi()?.needsPolling?.(item));
      if (hasInFlight && navigator.onLine !== false) {
        void refreshOutboxAndPoll();
      }
    }, 5000);
  }

  function parseInputValue(rawText) {
    const trimmed = String(rawText ?? "").trim();
    if (trimmed.length === 0) {
      return { ok: true, value: null };
    }
    const parsed = Number(trimmed);
    if (!Number.isFinite(parsed)) {
      return { ok: false, error: "Enter a finite number (or leave empty to clear)." };
    }
    return { ok: true, value: parsed };
  }

  function renderOutboxItemRow(item) {
    const store = storeApi();
    const label = store.statusLabel(item);
    const { retry: canRetry, exportJson: needsRescue, dismiss: canDismiss } = store.rowActions(item);
    return `
      <div class="result-outbox-item result-status-${escapeHtml(item.status)}" data-result-op-id="${escapeHtml(item.operation_id)}">
        <div class="result-outbox-summary">${escapeHtml(item.summary || "Result update")}</div>
        <div class="result-outbox-status">${escapeHtml(label)}</div>
        <div class="result-outbox-actions">
          ${canRetry ? `<button type="button" class="action-button action-button-secondary" data-result-retry="${escapeHtml(item.operation_id)}">Retry</button>` : ""}
          ${needsRescue ? `<button type="button" class="action-button action-button-secondary" data-result-export="${escapeHtml(item.operation_id)}">Export JSON</button>` : ""}
          ${canDismiss ? `<button type="button" class="action-button action-button-secondary" data-result-dismiss="${escapeHtml(item.operation_id)}">Dismiss</button>` : ""}
        </div>
      </div>
    `;
  }

  function renderResultProvenance(slot) {
    if (!slot || typeof slot.value !== "number" || !Number.isFinite(slot.value)) {
      return "";
    }
    const method = slot.method;
    let methodText = "Method unknown (not recorded)";
    if (method && method.handEntered === true) {
      methodText = "Entered by hand";
    } else if (method && (method.extraction || method.signal || method.algorithm != null)) {
      methodText = [
        method.extraction,
        method.signal,
        method.algorithm != null ? `algorithm ${method.algorithm}` : "",
      ].filter(Boolean).join(" · ");
    }
    const lines = [`<div>${escapeHtml(methodText)}</div>`];
    if (Array.isArray(slot.sources) && slot.sources.length) {
      const sourceList = slot.sources.map((src) => `${src.datasetID} r${src.revision}`).join(", ");
      lines.push(`<div>Sources (${slot.sources.length}): ${escapeHtml(sourceList)}</div>`);
    }
    if (Array.isArray(slot.confirmations) && slot.confirmations.length) {
      const confirmed = slot.confirmations.map((item) => {
        if (typeof item === "string") return item.trim();
        if (item && typeof item === "object") {
          const when = item.confirmedAt ? formatReadableTimestamp(item.confirmedAt) : "";
          return [item.actor || "Confirmed", when].filter(Boolean).join(" · ");
        }
        return "";
      }).filter(Boolean).join("; ");
      if (confirmed) lines.push(`<div>Confirmed: ${escapeHtml(confirmed)}</div>`);
    }
    if (slot.staleness && typeof slot.staleness === "object") {
      const status = slot.staleness.status;
      const reasonText = Array.isArray(slot.staleness.reasons)
        ? slot.staleness.reasons.filter((r) => typeof r === "string" && r.trim()).join("; ")
        : "";
      if (status === "stale") {
        lines.push(`<div class="result-slot-staleness result-slot-stale">Outdated${reasonText ? `: ${escapeHtml(reasonText)}` : ""}</div>`);
      } else if (status === "unverified") {
        lines.push(`<div class="result-slot-staleness result-slot-unverified">Unverified provenance${reasonText ? `: ${escapeHtml(reasonText)}` : ""}</div>`);
      }
    }
    return `<div class="result-slot-provenance">${lines.join("")}</div>`;
  }

  function renderResultsSection(sample) {
    const lib = state.library;
    const storageReason = storeApi()?.getStorageBlockedReason?.();

    const rescueBanner = storageRescuePayload
      ? `
        <div class="result-error-banner" role="alert">
          <div>Cannot save locally (${escapeHtml(storageReason || "IndexedDB unavailable")}). Export JSON to keep your record.</div>
          <button type="button" class="action-button action-button-secondary" data-result-export-rescue="true">Export JSON</button>
        </div>
      `
      : "";

    if (!lib || lib.layoutVersion !== 2 || !sample.sampleUID) {
      return `
        <div class="detail-section results-section">
          <div class="section-title">Results</div>
          ${rescueBanner}
          <div class="muted">Mobile Result entry requires a V2 Library with a stable Sample UID (migration needed).</div>
        </div>
      `;
    }
    if (!lib.libraryId) {
      return `
        <div class="detail-section results-section">
          <div class="section-title">Results</div>
          ${rescueBanner}
          <div class="muted">Result write-back requires a Library identity (re-publish from SpinLab).</div>
        </div>
      `;
    }

    const definitions = lib.resultCatalog?.definitions || [];
    if (definitions.length === 0) {
      return `
        <div class="detail-section results-section">
          <div class="section-title">Results</div>
          ${rescueBanner}
          <div class="muted">No Result Definitions configured in this Library yet.</div>
        </div>
      `;
    }

    const rowsHtml = definitions
      .map((def) => {
        const defId = def.definitionID;
        const key = resultDraftKey(lib.libraryId, sample.sampleUID, defId);
        const currentSlot = sample?.results?.[defId] ?? null;
        const currentVal = currentResultValue(sample, defId);
        const provenanceHtml = renderResultProvenance(currentSlot);
        const cached = draftCache.get(key);
        const inputText = cached?.text !== null && cached?.text !== undefined ? cached.text : formatDisplayValue(currentVal);
        const isBusy = slotBusy.has(key);
        const errMsg = slotErrors.get(key) || "";
        const slotOps = resultOutboxForSlot(lib.libraryId, sample.sampleUID, defId);
        const unsentOp = slotOps.find((op) => op.status === "local_confirmed");
        const inFlightOp = slotOps.find((op) => op.status === "accepted" || op.status === "held");
        const draftChangedSinceStart = cached?.text !== null && cached?.text !== undefined && !baselineMatchesCurrent(cached?.baseline, lib, sample, def);
        const visibleSlotOps = slotOps.filter((op) => op.status === "local_confirmed" || op.status === "accepted" || op.status === "held" || op.status === "conflict");
        const opsToShow = visibleSlotOps.length > 0 ? visibleSlotOps : slotOps.slice(0, 1);

        return `
          <div class="result-slot" data-result-slot="${escapeHtml(defId)}">
            <div class="result-slot-head">
              <div class="result-slot-label">${escapeHtml(formatDefinitionLabel(def))}</div>
              <div class="result-slot-current muted">Current: ${currentVal !== null ? escapeHtml(String(currentVal)) : "—"}</div>
            </div>
            ${provenanceHtml}
            <div class="result-slot-controls">
              <input
                type="text"
                inputmode="decimal"
                class="result-input"
                data-result-input="${escapeHtml(defId)}"
                value="${escapeHtml(inputText)}"
                placeholder="${currentVal === null ? "Empty" : ""}"
                aria-label="${escapeHtml(formatDefinitionLabel(def))}"
                ${isBusy ? "disabled" : ""}
              />
              <button type="button" class="action-button" data-result-confirm="${escapeHtml(defId)}" ${isBusy ? "disabled" : ""}>Confirm</button>
              <button type="button" class="action-button action-button-secondary" data-result-clear="${escapeHtml(defId)}" ${isBusy ? "disabled" : ""}>Clear</button>
            </div>
            ${draftChangedSinceStart ? `<div class="result-slot-hint">Catalog or value changed since draft started; Confirm submits against your original baseline.</div>` : ""}
            ${unsentOp || inFlightOp ? `<div class="result-slot-hint">Pending update already queued for this slot; a new edit is queued separately.</div>` : ""}
            ${errMsg ? `<div class="result-slot-error">${escapeHtml(errMsg)}</div>` : ""}
            ${opsToShow.map(renderOutboxItemRow).join("")}
          </div>
        `;
      })
      .join("");

    const otherOps = allResultOutbox().filter(
      (item) => !(item.target_library_id === lib.libraryId && item.target?.sample_uid === sample.sampleUID),
    );
    const queueHtml = otherOps.length
      ? `
        <div class="result-other-queue">
          <div class="muted">Other Result updates (${otherOps.length})</div>
          ${otherOps.map(renderOutboxItemRow).join("")}
        </div>
      `
      : "";

    return `
      <div class="detail-section results-section">
        <div class="detail-section-head">
          <div class="section-title">Results</div>
          <button type="button" class="action-button action-button-secondary" data-result-refresh-status="true">Refresh status</button>
        </div>
        ${rescueBanner}
        <div class="result-slots-list">${rowsHtml}</div>
        ${queueHtml}
      </div>
    `;
  }

  async function submitResultSlot(sample, def, newValue) {
    const lib = state.library;
    const store = storeApi();
    if (!lib?.libraryId || !sample?.sampleUID || !store) return;

    const key = resultDraftKey(lib.libraryId, sample.sampleUID, def.definitionID);
    slotErrors.delete(key);
    slotBusy.add(key);
    renderMetadata();

    const cached = draftCache.get(key);
    const preservedBaseline = cached?.baseline || captureBaseline(lib, sample, def);
    const summary = `${sample.displayName || sample.sampleUID} · ${formatDefinitionLabel(def)} = ${newValue === null ? "(clear)" : String(newValue)}`;
    const envelope = {
      operation_id: crypto.randomUUID(),
      kind: "resultSet",
      schema_version: 1,
      target_library_id: lib.libraryId,
      target: {
        sample_uid: sample.sampleUID,
        definition_id: def.definitionID,
      },
      baseline: {
        publish_version: preservedBaseline.publish_version ?? null,
        expected_value: preservedBaseline.expected_value ?? null,
        expected_name: preservedBaseline.expected_name ?? "",
        expected_unit: preservedBaseline.expected_unit ?? "",
        expected_qualifier: preservedBaseline.expected_qualifier ?? "",
      },
      payload: {
        value: newValue,
      },
      client_created_at: new Date().toISOString(),
    };

    try {
      // Never delete or overwrite existing local_confirmed outbox records; keep them intact and queue
      // any new correction as an independent operation so no confirmed record can be lost.
      const record = await store.confirmToOutbox(envelope, key, summary);
      storageRescuePayload = null;
      draftCache.set(key, { text: null, baseline: null, loaded: true });
      outboxItems = await store.listOutbox();
      renderMetadata();

      try {
        await store.postOperation(record);
      } catch {
        // Offline or transient network failure: record remains safely in IndexedDB outbox.
      }
      outboxItems = await store.listOutbox();
      ensurePolling();
    } catch (error) {
      storageRescuePayload = envelope;
      slotErrors.set(key, error?.message || "Could not save locally; export JSON to keep your record.");
    } finally {
      slotBusy.delete(key);
      renderMetadata();
    }
  }

  registerFeature({
    renderMetadataPanel(base, sample) {
      void hydrateDraftsForSample(sample);
      return `${base(sample)}${renderResultsSection(sample)}`;
    },

    reRender(base) {
      base();
      void refreshOutboxAndPoll();
    },

    attachEvents(base) {
      base();

      els.metadataBody.addEventListener("input", (event) => {
        const input = event.target.closest("[data-result-input]");
        if (!input) return;
        const sample = selectedSample();
        const lib = state.library;
        if (!sample?.sampleUID || !lib?.libraryId) return;
        const defId = input.dataset.resultInput;
        const def = (lib.resultCatalog?.definitions || []).find((d) => d.definitionID === defId);
        if (!def) return;
        const key = resultDraftKey(lib.libraryId, sample.sampleUID, defId);
        const existing = draftCache.get(key);
        const preservedBaseline = existing?.baseline || captureBaseline(lib, sample, def);
        draftCache.set(key, { text: input.value, baseline: preservedBaseline, loaded: true });
        slotErrors.delete(key);
        const store = storeApi();
        if (store) {
          void store.saveDraft(key, {
            text: input.value,
            target_library_id: lib.libraryId,
            sample_uid: sample.sampleUID,
            definition_id: defId,
            baseline: preservedBaseline,
          }).catch((err) => {
            slotErrors.set(key, err?.message || "Could not save local draft.");
          });
        }
      });

      els.metadataBody.addEventListener("click", async (event) => {
        const store = storeApi();
        const sample = selectedSample();
        const lib = state.library;

        const confirmBtn = event.target.closest("[data-result-confirm]");
        if (confirmBtn && sample && lib) {
          const defId = confirmBtn.dataset.resultConfirm;
          const def = (lib.resultCatalog?.definitions || []).find((d) => d.definitionID === defId);
          if (!def) return;
          const input = els.metadataBody.querySelector(`[data-result-input="${CSS.escape(defId)}"]`);
          const parsed = parseInputValue(input ? input.value : "");
          const key = resultDraftKey(lib.libraryId, sample.sampleUID, defId);
          if (!parsed.ok) {
            slotErrors.set(key, parsed.error);
            renderMetadata();
            return;
          }
          await submitResultSlot(sample, def, parsed.value);
          return;
        }

        const clearBtn = event.target.closest("[data-result-clear]");
        if (clearBtn && sample && lib) {
          const defId = clearBtn.dataset.resultClear;
          const def = (lib.resultCatalog?.definitions || []).find((d) => d.definitionID === defId);
          if (!def) return;
          const key = resultDraftKey(lib.libraryId, sample.sampleUID, defId);
          const existing = draftCache.get(key);
          const preservedBaseline = existing?.baseline || captureBaseline(lib, sample, def);
          draftCache.set(key, { text: "", baseline: preservedBaseline, loaded: true });
          await submitResultSlot(sample, def, null);
          return;
        }

        const retryBtn = event.target.closest("[data-result-retry]");
        if (retryBtn && store) {
          const opId = retryBtn.dataset.resultRetry;
          const record = outboxItems.find((item) => item.operation_id === opId);
          if (!record) return;
          try {
            await store.postOperation(record);
          } catch {
            // Keep local_confirmed in outbox.
          }
          outboxItems = await store.listOutbox();
          renderMetadata();
          return;
        }

        const exportBtn = event.target.closest("[data-result-export]");
        if (exportBtn && store) {
          const opId = exportBtn.dataset.resultExport;
          const record = outboxItems.find((item) => item.operation_id === opId);
          if (record) {
            store.exportJsonBlob(record, `spinlab-result-${opId}.json`);
          }
          return;
        }

        const dismissBtn = event.target.closest("[data-result-dismiss]");
        if (dismissBtn && store) {
          const opId = dismissBtn.dataset.resultDismiss;
          await store.removeOutboxRecord(opId);
          outboxItems = await store.listOutbox();
          renderMetadata();
          return;
        }

        if (event.target.closest("[data-result-refresh-status]")) {
          await refreshOutboxAndPoll();
          return;
        }

        if (event.target.closest("[data-result-export-rescue]") && store && storageRescuePayload) {
          store.exportJsonBlob(storageRescuePayload, `spinlab-result-rescue-${Date.now()}.json`);
        }
      });

      window.addEventListener("online", () => {
        void refreshOutboxAndPoll();
      });

      void refreshOutboxAndPoll();
      ensurePolling();
    },
  });
})();
