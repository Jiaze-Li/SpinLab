// One Markdown document for the current Library. Saving uses only the existing mobile outbox.
(() => {
  const kind = "researchPlanSet";
  const endpoint = "./api/research-plan";
  const bytes = (s) => new TextEncoder().encode(s).length;
  const store = window.SpinLabMobileStore;

  window.Research.addPlanButton = (head, library) => {
    if (!head || !library || !store || !window.SpinLabOpCrypto) return;
    const open = document.createElement("button");
    open.className = "rs-plan-open";
    open.textContent = "Research Plan";
    open.onclick = () => edit(library);
    head.append(open);
  };

  function edit(library) {
    const dialog = document.createElement("dialog");
    dialog.className = "rs-plan";
    dialog.setAttribute("aria-labelledby", "plan-title");
    dialog.innerHTML = `
      <header><h2 id="plan-title">Research Plan</h2><button data-close>Close</button></header>
      <p>One plan for this Library. Saving does not run analysis or publish a report.</p>
      <p role="status">Loading…</p>
      <section hidden>
        <label>Markdown<textarea data-editor rows="12" placeholder="# Research question&#10;&#10;What do you want to compare?"></textarea></label>
        <details data-import><summary>Import Markdown</summary><input type="file" accept=".md,text/markdown,text/plain" aria-label="Choose Markdown"></details>
        <details data-ai hidden><summary>Draft with AI</summary>
          <label>What would you like to study or change?<textarea data-request rows="2" maxlength="2000"></textarea></label>
          <p>Send only this request and the text above to Cloudflare Workers AI.</p>
          <button data-ask>Suggest a draft</button>
        </details>
        <div data-review hidden>
          <label><span></span><textarea rows="6" readonly></textarea></label>
          <button data-use>Use in editor</button><button data-dismiss>Dismiss</button>
        </div>
      </section>
      <footer><button data-refresh>Check status</button><button data-retry hidden>Retry send</button>
        <button data-save disabled>Confirm and save</button></footer>`;
    document.body.append(dialog);
    const find = (selector) => dialog.querySelector(selector);
    const editor = find("[data-editor]");
    const status = find("[role=status]");
    const review = find("[data-review]");
    const save = find("[data-save]");
    const refresh = find("[data-refresh]");
    const retry = find("[data-retry]");
    let current, pending, busy = false, rejected, reviewingRejected = false, timer;
    const dirty = () => current && !pending && editor.value !== current.markdown;
    function controls() {
      const locked = busy || !current || !!pending;
      editor.readOnly = locked;
      save.disabled = locked || !dirty() || !editor.value.trim() || bytes(editor.value) > 12288;
      refresh.disabled = busy || !!dirty();
      retry.hidden = pending?.status !== "local_confirmed";
      retry.disabled = busy;
      find("[data-import]").hidden = locked;
      find("[data-ai]").hidden = !current?.canDraft || !!pending;
      find("[data-ask]").disabled = locked;
      find("[data-request]").readOnly = locked;
      find("[data-use]").disabled = locked;
      find("[data-dismiss]").disabled = busy;
    }
    function suggest(text, title, failed = false) {
      reviewingRejected = failed;
      find("[data-review] span").textContent = title;
      find("[data-review] textarea").value = text;
      review.hidden = false;
    }
    async function work(action) {
      if (busy) return;
      busy = true;
      controls();
      try { await action(); }
      catch (error) {
        status.textContent = pending?.status === "local_confirmed"
          ? "Delivery unconfirmed. Retry the same edit."
          : error.message || "Could not reach SpinLab. Try again.";
      } finally { busy = false; controls(); watch(); }
    }
    // While an edit waits for SpinLab, the window asks again by itself, like the other sections.
    function watch() {
      clearTimeout(timer);
      if (!dialog.isConnected || !["accepted", "held"].includes(pending?.status)) return;
      timer = setTimeout(async () => {
        const now = busy ? null : (await store.pollStatuses().catch(() => [])).find((x) => x.operation_id === pending.operation_id);
        if (now && now.status !== pending.status && dialog.isConnected) await work(load);
        else watch();
      }, 5000);
    }
    async function load() {
      await store.pollStatuses();
      const items = (await store.listOutbox()).filter((x) => x.kind === kind && x.target_library_id === library);
      const url = endpoint + "?library=" + encodeURIComponent(library);
      const response = await fetch(url, { cache: "no-store", signal: AbortSignal.timeout(15000) });
      if (!response.ok) throw new Error("Research Plan unavailable. Check your connection and site version.");
      // A site without the matching function answers with its home page, not with JSON.
      const plan = await response.json().catch(() => null);
      if (!plan || !Number.isSafeInteger(plan.revision) || plan.revision < 0 || typeof plan.markdown !== "string") {
        throw new Error("Could not verify the current plan.");
      }
      pending = items.find((x) => ["local_confirmed", "accepted", "held"].includes(x.status));
      rejected = items.find((x) => ["conflict", "rejected", "discarded"].includes(x.status));
      current = plan;
      find("section").hidden = false;
      editor.value = pending?.payload.markdown ?? plan.markdown;
      status.textContent = pending ? (pending.status === "local_confirmed" ? "In this browser only. Retry to send."
        : pending.status === "held" ? "On hold. " + (pending.receipt?.message || "Check SpinLab.") : "Waiting for SpinLab to save this edit.")
        : plan.revision ? `Saved in SpinLab · v${plan.revision}` : "No plan yet. Write or import a draft below.";
      review.hidden = true;
      if (!pending && rejected) suggest(rejected.payload.markdown, "Unsaved edit · " + (rejected.receipt?.message || "Compare with the current plan above."), true);
    }
    async function send() {
      const sent = await store.postOperation(pending);
      pending.status = sent.conflict ? "conflict" : sent.status;
      status.textContent = "Sent. Check status to verify the saved plan.";
      await load();
    }
    save.onclick = () => work(async () => {
      pending = await store.confirmToOutbox({
        kind, schema_version: 1, operation_id: crypto.randomUUID(), target_library_id: library,
        target: {}, baseline: { revision: String(current.revision) }, payload: { markdown: editor.value },
      }, null, "Research Plan");
      await send();
    });
    retry.onclick = () => work(send);
    refresh.onclick = () => work(load);
    editor.oninput = () => {
      status.textContent = bytes(editor.value) > 12288 ? "Too long. Keep the plan within 12 KiB."
        : dirty() ? "Unsaved changes" : "No changes";
      controls();
    };
    find("input").onchange = (event) => work(async () => {
      const file = event.target.files[0];
      if (!file) return;
      event.target.value = "";
      if (file.size > 12288) throw new Error("Choose Markdown within 12 KiB.");
      suggest(await file.text(), "Imported draft");
    });
    find("[data-ask]").onclick = () => work(async () => {
      const instruction = find("[data-request]").value.trim();
      if (!instruction) throw new Error("Enter a research question or an edit first.");
      status.textContent = "Drafting…";
      const response = await fetch(endpoint, {
        method: "POST", signal: AbortSignal.timeout(45000), headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ instruction, markdown: editor.value }),
      });
      const result = await response.json().catch(() => null);
      if (!response.ok || typeof result?.markdown !== "string") throw new Error("Draft unavailable. Your plan is unchanged.");
      suggest(result.markdown, "AI suggestion");
      status.textContent = "Review before using. Nothing saved.";
    });
    find("[data-use]").onclick = () => {
      editor.value = find("[data-review] textarea").value;
      review.hidden = true;
      editor.oninput();
      editor.focus();
    };
    find("[data-dismiss]").onclick = () => work(async () => {
      if (rejected && reviewingRejected) {
        await store.removeOutboxRecord(rejected.operation_id);
        rejected = null;
      }
      review.hidden = true;
    });
    const canClose = () => !dirty() || window.confirm("Discard unsaved changes?");
    find("[data-close]").onclick = () => { if (canClose()) dialog.close(); };
    dialog.oncancel = (event) => { if (!canClose()) event.preventDefault(); };
    dialog.onclose = () => { clearTimeout(timer); dialog.remove(); };
    dialog.showModal();
    work(load);
  }
})();
