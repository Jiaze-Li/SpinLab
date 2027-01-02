// News and Research pages: News (topics.html, the default home), the topic list (?view=research), topic home, update page and
// per-Sample view. Links: topics.html, topics.html?view=research, topics.html?topic=<id>, topics.html?topic=<id>&update=<id>,
// topics.html?sample=<id>. A bookmark of the old Research list (topics.html) now opens News, which links to the topic list.
// Each page opens with the answer; every page says the text is an AI draft that has not been adopted.
(function () {
  const R = window.Research;
  const { esc } = R;
  const root = document.getElementById("topics-root");
  const state = (name) => { root.dataset.state = name; };
  const alertBox = (text) => `<div class="rs-error" role="alert">${esc(text)}</div>`;
  const chip = R.chip;
  const RESEARCH_HREF = "./topics.html?view=research";

  const crumbs = (items) => `<nav class="rs-nav" aria-label="Where you are"><a href="./topics.html">News</a>${items.filter(([text]) => text !== "News").map(([text, href]) =>
    ` <span aria-hidden="true">›</span> ${href ? `<a href="${esc(href)}">${esc(text)}</a>` : `<span>${esc(text)}</span>`}`).join("")}</nav>`;
  const header = (title, items, extra = "", badge = "AI draft · not adopted") => `<header class="rs-head">${items.some(([, link]) => link) ? crumbs(items) : ""}<h1>${esc(title)}</h1>${extra}<p class="rs-draftline"><span class="rs-badge">${esc(badge)}</span></p></header>`;

  function setTitle(text) { document.title = `${text} - SpinLab Research`; }

  // ---- Research: one card per physical question, with the judgement it stands at -------------------
  async function renderResearchList() {
    setTitle("Research");
    const head = header("Research", [["Research", null]]);
    const index = await R.store.index();
    if (index.status !== "ok") {
      root.innerHTML = `${head}${index.status === "missing" ? `<p class="rs-empty">No research topics have been published yet.</p>` : alertBox(index.message)}`;
      return state(index.status === "missing" ? "empty" : "error");
    }
    const topics = (Array.isArray(index.data.topics) ? index.data.topics : []).filter((t) => R.safeId(t?.id));
    if (!topics.length) { root.innerHTML = `${head}<p class="rs-empty">No research topics have been published yet.</p>`; return state("empty"); }
    const loaded = await Promise.all(topics.map((t) => R.loadTopic(t.id)));
    root.innerHTML = `${head}
      <ul class="rs-cards rs-topics">${topics.map((t, i) => {
        const l = loaded[i];
        const { latest, known } = currentJudgement(l);
        const lead = known[0]?.claim;
        return `<li class="rs-card"><h3><a href="${esc(R.href({ topic: t.id }))}">${esc(t.title)}</a></h3><p>${esc(t.question)}</p>
          ${lead ? `<p><span class="rs-label">Now</span> ${chip(lead.state, R.STATE[lead.state] || lead.state)} ${esc(lead.text)}</p>` : latest ? `<p class="rs-muted">No established judgement yet.</p>` : l.problem ? alertBox(l.problem) : ""}
          <div class="rs-card-meta">${(t.updates || []).length} update${(t.updates || []).length === 1 ? "" : "s"}${latest ? ` · last ${esc(R.date(latest.data.createdAt))}` : ""}</div></li>`;
      }).join("")}</ul>`;
    state("ready");
  }

  // ---- shared pieces ------------------------------------------------------------------------------
  // Published screening results and added tool results stand in sections of their own; the rest of the topic reads as if they were
  // not there, because they judge nothing.
  const judgements = (loaded) => ({ ...loaded, updates: (loaded.updates || []).filter((u) => !u.data?.screening && !R.onlyAddsResults(u.data)) });
  const topicContext = (loaded) => ({ topicId: loaded.topic.id, updates: loaded.updates, status: loaded.status });

  // One rule for "Current judgement" on both the Research list and the topic page.
  function currentJudgement(loaded) {
    const readable = judgements(loaded).updates.filter((u) => u.data);
    const latest = readable[readable.length - 1] || null;
    if (!latest) return { readable, latest: null, syn: {}, known: [] };
    const syn = latest.data.synthesis || {};
    const known = (syn.known || []).map((r) => ({ ref: r, ...R.findClaim({ updates: loaded.updates }, r) })).filter((f) => f.claim);
    return { readable, latest, syn, known };
  }

  function statusNotice(loaded) {
    if (loaded.status.status === "error") return alertBox(`Dataset status could not be checked. ${loaded.status.message}`);
    if (loaded.status.status === "missing") return `<p class="rs-note">Dataset status has not been published for this topic, so revised or missing Datasets are not marked.</p>`;
    return "";
  }
  function updateProblems(loaded) {
    return loaded.updates.filter((u) => u.problem).map((u) => alertBox(u.problem)).join("");
  }
  function changedCount(ctx, update) {
    return (update.data.evidence || []).filter((e) => R.evidenceMarks(ctx, e).length).length;
  }
  const refList = (ctx, refs, latestId, empty) => (refs?.length
    ? `<ul class="rs-refs">${refs.map((r) => R.renderRef(ctx, r, latestId)).join("")}</ul>` : `<p class="rs-muted">${esc(empty)}</p>`);

  function synthesisHtml(ctx, update) {
    const s = update.data.synthesis || {};
    const conflicts = (s.conflicts || []).map((c) => `<li class="rs-ref"><div>${chip("conflicting", "Conflict")} <span class="rs-ref-text">${esc(c.text)}</span></div>
      <ul class="rs-refs">${(c.claims || []).map((r) => R.renderRef(ctx, r, update.id)).join("")}</ul></li>`).join("");
    return `<div class="rs-synth">
      <h3>What is known</h3>${refList(ctx, s.known, update.id, "Nothing is established yet.")}
      ${s.uncertain?.length ? `<h3>What is uncertain</h3>${refList(ctx, s.uncertain, update.id, "")}` : ""}
      ${conflicts ? `<h3>Conflicts</h3><ul class="rs-refs">${conflicts}</ul>` : ""}
      ${s.next?.length ? `<h3>Next step</h3><ul class="rs-next">${s.next.map((n) => `<li>${esc(n)}</li>`).join("")}</ul>` : ""}</div>`;
  }

  const CHANGE_HEADS = [["new", "Added"], ["supports", "Supported"], ["revises", "Revised"], ["overturns", "Overturned"]];

  const FIGURE_PARAMS = ["k", "s", "t", "h", "d", "v", "u", "z", "cmp", "cv"];
  let topicSelectionHandler = null;
  function clearTopicSelectionHandler() {
    if (!topicSelectionHandler) return;
    window.removeEventListener("research:selection", topicSelectionHandler);
    topicSelectionHandler = null;
  }
  function activeTopicTab() {
    const p = R.params();
    const explicit = p.get("tab");
    if (explicit === "summary" || explicit === "analyses" || explicit === "figures") return explicit;
    if (FIGURE_PARAMS.some((k) => p.has(k)) || location.hash === "#figures") return "figures";
    return "summary";
  }

  // ---- topic home (3-tab layout: Summary, Analyses, Figures) ---------------------------------------
  async function renderTopic(topicId) {
    if (!R.safeId(topicId)) { root.innerHTML = `${header("Research", [["Research", RESEARCH_HREF]])}${alertBox("This topic link is not valid.")}`; return state("error"); }
    const all = await R.loadTopic(topicId);
    if (all.problem) {
      root.innerHTML = `${header("Research", [["Research", RESEARCH_HREF]])}${alertBox(all.problem)}`;
      return state("error");
    }
    const loaded = judgements(all);
    const ctx = topicContext(loaded);
    const { readable, latest, syn, known } = currentJudgement(loaded);
    setTitle(loaded.topic.title);
    const updateCount = loaded.updates.length;
    const quietMeta = `<p class="rs-draftline rs-meta-quiet"><span class="rs-badge">AI draft · not adopted</span>${latest ? ` · Updated ${esc(R.date(latest.data.createdAt))}` : ""} · ${updateCount} update${updateCount === 1 ? "" : "s"}</p>`;
    const title = `<header class="rs-head rs-topic-head"><div class="rs-topic-head-main">${crumbs([["Research", RESEARCH_HREF], [loaded.topic.title, null]])}<h1>${esc(loaded.topic.title)}</h1><p class="rs-question">${esc(loaded.topic.question)}</p>${quietMeta}</div></header>`;

    const initialTab = activeTopicTab();
    const tabsNav = `<nav class="rs-topic-tabs" role="tablist" aria-label="Topic sections">
      <button type="button" class="rs-topic-tab" role="tab" data-tab="summary" aria-selected="${initialTab === "summary"}">Summary</button>
      <button type="button" class="rs-topic-tab" role="tab" data-tab="analyses" aria-selected="${initialTab === "analyses"}">Analyses</button>
      <button type="button" class="rs-topic-tab" role="tab" data-tab="figures" aria-selected="${initialTab === "figures"}">Figures</button>
    </nav>`;

    const historyItems = [...loaded.updates].reverse().map((u) => {
      const d = u.data;
      return d ? `<li class="rs-analysis-row">
        <div class="rs-analysis-main">
          <div class="rs-analysis-row-title">
            <h3><a href="${esc(R.updateHref(ctx.topicId, u.id))}">${esc(d.title)}</a></h3>
            <span class="rs-prov rs-prov-ai" data-provenance="ai">AI Analysis</span>
          </div>
          <p class="rs-history-summary">${esc(d.summary)}</p>
          <div class="rs-analysis-row-meta">
            <span>${esc(R.KIND[d.kind] || d.kind)}</span>
            <span class="rs-sep" aria-hidden="true">·</span>
            <span>${esc(d.author?.name || "AI")}</span>
            <span class="rs-sep" aria-hidden="true">·</span>
            <span>${(d.claims || []).length} claims · ${(d.figures || []).length} figures</span>
          </div>
        </div>
        <div class="rs-analysis-aside"><span class="rs-analysis-date">${esc(R.date(d.createdAt))}</span></div>
      </li>` : `<li class="rs-analysis-row">${alertBox(u.problem)}</li>`;
    }).join("");

    const historySection = `<section class="rs-analysis-section rs-history-section" aria-labelledby="tl-h" data-section="history">
      <details class="rs-history-disclosure">
        <summary id="tl-h">History &amp; corrections (${loaded.updates.length} update${loaded.updates.length === 1 ? "" : "s"})</summary>
        ${loaded.updates.length ? `<ol class="rs-analysis-rows rs-history-rows">${historyItems}</ol>` : `<p class="rs-empty">No updates recorded yet.</p>`}
      </details>
    </section>`;

    const analysesPanel = `<div class="rs-tab-panel" data-panel="analyses"${initialTab === "analyses" ? "" : " hidden"}>
      <div class="rs-analysis-filters" id="rs-analysis-filters" role="group" aria-label="Filter analyses">
        <button type="button" class="rs-filter-pill is-active" data-filter="all">All</button>
        <button type="button" class="rs-filter-pill" data-filter="screening">Screening</button>
        <button type="button" class="rs-filter-pill" data-filter="symmetry">Symmetry</button>
        <button type="button" class="rs-filter-pill" data-filter="compare">Compare</button>
        <button type="button" class="rs-filter-pill" data-filter="history">History</button>
      </div>
      <div class="rs-analysis-list">
        ${R.screeningSection(all)}
        ${R.symmetrySection(ctx, all.updates)}
        <section class="rs-analysis-section" aria-labelledby="cmp-h" data-section="compare" data-empty="true" hidden>
          <div class="rs-analysis-head"><div class="rs-analysis-title"><h2 id="cmp-h">Compare</h2><span class="rs-prov rs-prov-spinlab" data-provenance="spinlab">SpinLab Computed</span></div><span class="rs-analysis-engine">Comparison Tool</span></div>
          <p class="rs-empty">No comparison analyses published for this topic yet.</p>
        </section>
        ${historySection}
      </div>
    </div>`;

    let summaryPanel;
    let withFigures = false;
    if (!latest) {
      summaryPanel = `<div class="rs-tab-panel" data-panel="summary"${initialTab === "summary" ? "" : " hidden"}>${updateProblems(loaded)}<p class="rs-empty">This topic has no readable update yet.</p></div>`;
    } else {
      const stale = latest !== loaded.updates[loaded.updates.length - 1];
      const flagged = changedCount(ctx, latest);
      const correction = (latest.data.claims || []).some((c) => ["revises", "overturns"].includes(c.change));
      const changes = CHANGE_HEADS.map(([change, name]) => {
        const claims = (latest.data.claims || []).filter((c) => (c.change || "new") === change);
        return claims.length ? `<h3>${name}</h3>${claims.map((c) => R.renderClaim(ctx, latest, c)).join("")}` : "";
      }).join("");
      withFigures = readable.some((u) => (u.data.figures || []).length || (u.data.coverage || []).length);
      const found = (refs) => (refs || []).map((r) => ({ ref: r, ...R.findClaim(ctx, r) })).filter((f) => f.claim);
      const uncertain = found(syn.uncertain);
      const limits = [...known, ...uncertain].filter((f) => (f.claim.limits || []).length || f.claim.state === "uncertain");
      const counter = known.concat(uncertain, found((syn.conflicts || []).flatMap((c) => c.claims || [])))
        .filter((f, i, arr) => (f.claim.counterEvidence || []).length && arr.findIndex((g) => g.claim === f.claim) === i);
      const conflicts = (syn.conflicts || []).map((c) => `<li class="rs-ref"><div>${chip("conflicting", "Conflict")} <span class="rs-ref-text">${esc(c.text)}</span></div>
        <ul class="rs-refs">${(c.claims || []).map((r) => R.renderRef(ctx, r, latest.id)).join("")}</ul></li>`).join("");

      const hero = R.leadFigure(latest.data);
      const heroHtml = hero && R.safeRel(hero.image)
        ? `<figure class="rs-hero-fig">
            <img loading="lazy" src="${esc(`./research/${ctx.topicId}/updates/${latest.id}/${hero.image}`)}" alt="${esc(hero.caption || R.plotLabel(hero))}" />
            <figcaption><span>${esc(R.plotLabel(hero))}</span><button type="button" class="rs-link-btn" data-open-tab="figures">View all figures →</button></figcaption>
          </figure>`
        : "";

      const leadClaim = known[0]?.claim;
      const statusChip = leadClaim ? chip(leadClaim.state, R.STATE[leadClaim.state] || leadClaim.state) : "";

      summaryPanel = `<div class="rs-tab-panel" data-panel="summary"${initialTab === "summary" ? "" : " hidden"}>
        ${statusNotice(loaded)}${updateProblems(loaded)}
        ${stale ? alertBox("The newest update could not be read; this is the synthesis of the newest readable one.") : ""}
        <section class="rs-summary-module" aria-labelledby="now-h" data-section="judgement">
          <div class="rs-summary-head">
            <div class="rs-summary-title-row"><h2 id="now-h">Current judgement</h2>${statusChip}</div>
            <p class="rs-asof"><a href="${esc(R.updateHref(ctx.topicId, latest.id))}">Read report · ${esc(R.date(latest.data.createdAt))} →</a>${flagged ? ` · ${chip("warn", `${flagged} evidence item${flagged === 1 ? "" : "s"} on changed Datasets`)}` : ""}</p>
          </div>
          ${R.aiMark(latest)}
          ${heroHtml}
          <div class="rs-summary-bullets">${refList(ctx, syn.known, latest.id, "Nothing is established yet.")}</div>
          ${latest.data.summary ? `<p class="rs-latest-note"><span class="rs-label">Latest update</span> ${esc(latest.data.summary)}</p>` : ""}
          ${changes ? `<details class="rs-details"${correction ? " open" : ""}><summary>Review changes</summary>${changes}</details>` : ""}
        </section>
        ${uncertain.length || limits.length || conflicts || counter.length ? `<section class="rs-summary-module rs-summary-open" aria-labelledby="open-h" data-section="open">
          <h2 id="open-h" class="rs-eyebrow">Open</h2>
          ${uncertain.length ? refList(ctx, syn.uncertain, latest.id, "") : ""}
          ${limits.length ? `<ul class="rs-open-list">${limits.flatMap((f) => (f.claim.limits || []).map((l) => `<li><span class="rs-open-dot" aria-hidden="true"></span><span>${esc(l)} <a class="rs-quiet-link" href="${esc(R.updateHref(ctx.topicId, f.update.id) + `#claim-${f.claim.id}`)}">Source</a></span></li>`)).join("")}</ul>` : ""}
          ${conflicts ? `<ul class="rs-refs">${conflicts}</ul>` : ""}
          ${counter.map((f) => R.evidenceBlock(ctx, f.update, f.claim.counterEvidence, `Counterexamples to “${f.claim.text.slice(0, 60)}${f.claim.text.length > 60 ? "…" : ""}”`, true)).join("")}
        </section>` : ""}
        ${syn.next?.length ? `<section class="rs-summary-module rs-summary-next" aria-labelledby="nx-h" data-section="next">
          <h2 id="nx-h" class="rs-eyebrow">Next</h2>
          <ul class="rs-next-list">${syn.next.map((n) => `<li><label class="rs-next-item"><input type="checkbox" class="rs-next-check" /><span>${esc(n)}</span></label></li>`).join("")}</ul>
        </section>` : ""}
      </div>`;
    }

    const figuresPanel = `<div class="rs-tab-panel" data-panel="figures"${initialTab === "figures" ? "" : " hidden"}>
      <section aria-labelledby="figures" data-section="figures">
        <h2 id="figures">All figures</h2>
        ${withFigures ? `<div id="rs-figures"></div>` : `<p class="rs-empty">No update of this topic has figures.</p>`}
      </section>
    </div>`;

    root.innerHTML = `${title}${tabsNav}${summaryPanel}${analysesPanel}${figuresPanel}`;

    let figuresMounted = false;
    const ensureFigures = () => {
      if (figuresMounted || !withFigures) return;
      const host = root.querySelector("#rs-figures");
      if (!host) return;
      figuresMounted = true;
      R.mountFigures(host, ctx, null);
    };

    const setTab = (tab, { push = true } = {}) => {
      root.querySelectorAll(".rs-topic-tab").forEach((btn) => {
        btn.setAttribute("aria-selected", String(btn.dataset.tab === tab));
      });
      root.querySelectorAll(".rs-tab-panel").forEach((panel) => {
        panel.hidden = panel.dataset.panel !== tab;
      });
      if (tab === "figures") ensureFigures();
      if (push) {
        const currentTab = R.params().get("tab") || (FIGURE_PARAMS.some((k) => R.params().has(k)) ? "figures" : "summary");
        if (currentTab !== tab) R.setParams({ tab: tab === "summary" ? null : tab });
      }
    };

    root.querySelectorAll(".rs-topic-tab").forEach((btn) => {
      btn.addEventListener("click", () => setTab(btn.dataset.tab));
    });
    root.querySelectorAll("[data-open-tab]").forEach((btn) => {
      btn.addEventListener("click", () => setTab(btn.dataset.openTab));
    });

    // Analyses tab filter pills (apply default "all" explicitly on mount)
    const filterButtons = root.querySelectorAll("#rs-analysis-filters [data-filter]");
    const analysisSections = root.querySelectorAll("[data-panel='analyses'] .rs-analysis-section");
    const applyAnalysisFilter = (target) => {
      filterButtons.forEach((b) => b.classList.toggle("is-active", b.dataset.filter === target));
      analysisSections.forEach((sec) => {
        const isEmpty = sec.dataset.empty === "true";
        sec.hidden = target === "all" ? isEmpty : sec.dataset.section !== target;
      });
      if (target === "history") {
        const details = root.querySelector(".rs-history-disclosure");
        if (details) details.open = true;
      }
    };
    filterButtons.forEach((btn) => {
      btn.addEventListener("click", () => applyAnalysisFilter(btn.dataset.filter));
    });
    applyAnalysisFilter("all");

    // Inline verify toggle for screening rows inside Analyses
    root.querySelectorAll("[data-verify-task]").forEach((btn) => {
      btn.addEventListener("click", () => {
        const upd = all.updates.find((u) => u.id === btn.dataset.verifyTask);
        if (!upd) return;
        R.screeningCheck(ctx, upd);
        const nowChecked = btn.getAttribute("aria-pressed") !== "true";
        btn.setAttribute("aria-pressed", String(nowChecked));
        btn.classList.toggle("is-verified", nowChecked);
        btn.textContent = R.screeningBadge(ctx, upd);
      });
    });

    // Next checklist strike-through toggle
    root.querySelectorAll(".rs-next-check").forEach((cb) => {
      cb.addEventListener("change", () => {
        cb.nextElementSibling?.classList.toggle("is-done", cb.checked);
      });
    });

    // Sync active tab on Back/Forward without leaking stale listeners across renders
    clearTopicSelectionHandler();
    const tabsEl = root.querySelector(".rs-topic-tabs");
    topicSelectionHandler = () => {
      if (!tabsEl?.isConnected) {
        clearTopicSelectionHandler();
        return;
      }
      setTab(activeTopicTab(), { push: false });
    };
    window.addEventListener("research:selection", topicSelectionHandler);

    if (initialTab === "figures") ensureFigures();
    state(latest ? "ready" : (loaded.updates.length ? "error" : "ready"));
  }

  // ---- one update ---------------------------------------------------------------------------------
  async function renderUpdate(topicId, updateId) {
    if (!R.safeId(topicId) || !R.safeId(updateId)) { root.innerHTML = `${header("Research", [["Research", RESEARCH_HREF]])}${alertBox("This update link is not valid.")}`; return state("error"); }
    const all = await R.loadTopic(topicId);
    if (all.problem) {
      root.innerHTML = `${header("Research", [["Research", RESEARCH_HREF]])}${alertBox(all.problem)}`;
      return state("error");
    }
    const screened = all.updates.find((u) => u.id === updateId && u.data?.screening);
    if (screened) return renderScreening(all, screened);
    const added = all.updates.find((u) => u.id === updateId && R.onlyAddsResults(u.data));
    if (added) return renderResults(all, added);
    const loaded = judgements(all);
    const ctx = topicContext(loaded);
    const position = loaded.updates.findIndex((u) => u.id === updateId);
    const crumbTopic = [loaded.topic.title, R.href({ topic: topicId })];
    if (position < 0) {
      root.innerHTML = `${header("Update not found", [["Research", RESEARCH_HREF], crumbTopic])}${alertBox(`Update ${updateId} is not part of this topic.`)}`;
      return state("error");
    }
    const update = loaded.updates[position];
    if (!update.data) {
      root.innerHTML = `${header("Update", [["Research", RESEARCH_HREF], crumbTopic])}${alertBox(update.problem)}`;
      return state("error");
    }
    const d = update.data;
    setTitle(d.title);
    const copy = R.readingCopy(d);
    const prev = loaded.updates[position - 1];
    const next = loaded.updates[position + 1];
    const flagged = changedCount(ctx, update);
    const notNew = (d.claims || []).filter((c) => c.change && c.change !== "new");
    const inputs = d.inputs || {};
    const skipped = (inputs.items || []).filter((i) => i.status !== "analyzed");
    const meta = `<p class="rs-card-meta">${esc(R.date(d.createdAt))} · ${esc(R.KIND[d.kind] || d.kind)}${Number.isSafeInteger(d.planRevision) && d.planRevision > 0 ? ` · Research Plan v${d.planRevision}` : ""}</p>`;
    const samples = (d.samples || []).map((x) => R.sampleChip(x)).join(", ");
    root.innerHTML = `<div class="rs-report">
      <div class="rs-copy">
        ${header(copy.headline, [["Research", RESEARCH_HREF], crumbTopic], meta)}
        ${statusNotice(loaded)}
        ${R.aiMark(update)}
        <p class="rs-summary">${esc(copy.body)}</p>
        ${copy.original ? `<p class="rs-card-meta rs-original">${esc(copy.original)}</p>` : ""}
        ${flagged ? `<p class="rs-note rs-note-warn">${flagged} evidence item${flagged === 1 ? " rests" : "s rest"} on Datasets that were revised or are missing since this update was written. They are marked below.</p>` : ""}
        ${next ? `<p class="rs-note rs-note-warn">Newer report: <a href="${esc(R.updateHref(topicId, next.id))}">${esc(next.data?.title || next.id)}</a></p>` : ""}
        ${samples ? `<p class="rs-card-meta" data-samples>Samples: ${samples}</p>` : ""}
        <div class="rs-jumps"><a href="#cl-h">Findings ↓</a><a href="${esc(crumbTopic[1])}">View research →</a></div>
      </div>
      <section class="rs-plot" aria-labelledby="figures"><h2 id="figures">Figures</h2><div id="rs-figures"></div></section>
    </div>
    ${prev ? `<section aria-labelledby="chg-h"><h2 id="chg-h">What changed</h2>
      <a href="${esc(R.updateHref(topicId, prev.id))}">Previous report · ${esc(prev.data?.title || prev.id)}</a>
      ${notNew.length ? `<ul class="rs-changes">${notNew.map((c) => `<li>${chip(c.state, R.CHANGE[c.change] || c.change)} <a href="#claim-${esc(c.id)}">${esc(c.text)}</a></li>`).join("")}</ul>` : ""}</section>` : ""}
    ${(d.toolResults || []).length ? R.symmetrySection(ctx, [update], { anchor: true }) : ""}
    <section aria-labelledby="cl-h"><h2 id="cl-h">Findings</h2>${R.aiMark(update)}
      ${(d.claims || []).length ? d.claims.map((c) => R.renderClaim(ctx, update, c, { openCounter: true })).join("") : `<p class="rs-empty">No findings recorded.</p>`}</section>
    <details class="rs-details rs-source"${skipped.length ? " open" : ""}><summary>Data and authorship</summary>
      <p>${esc(d.author?.name || "Unknown author")} · Update ${position + 1} of ${loaded.updates.length}</p>
        <p>${esc(inputs.selected ?? 0)} selected · ${esc(inputs.analyzed ?? 0)} analysed · ${esc(inputs.excluded ?? 0)} excluded · ${esc(inputs.failed ?? 0)} failed</p>
        ${skipped.length ? `<details class="rs-details"><summary>Not analysed (${skipped.length})</summary><ul class="rs-limits">${skipped.map((i) => `<li>${esc(i.datasetID)}: ${esc(i.status)}${(i.reasons || []).length ? ` — ${esc(i.reasons.join("; "))}` : ""}</li>`).join("")}</ul></details>` : ""}</details>
    ${d.synthesis ? `<details class="rs-details"><summary>Research at the time of this report</summary>${synthesisHtml(ctx, update)}</details>` : ""}`;
    R.mountFigures(root.querySelector("#rs-figures"), ctx, update);
    try {
      await R.mountHarmonics(root, ctx, update);
    } catch {
      root.querySelector(".rs-copy")?.insertAdjacentHTML("beforeend", alertBox("Could not load the harmonic report. Standard figures remain available."));
    }
    state("ready");
  }

  // ---- one published screening result ----------------------------------------------------------------
  function renderScreening(loaded, update) {
    const ctx = topicContext(loaded);
    const draw = () => {
      setTitle(update.data.screening.question);
      root.innerHTML = `${header(update.data.screening.question, [["Research", RESEARCH_HREF], [loaded.topic.title, R.href({ topic: ctx.topicId })]],
        R.screeningMeta(ctx, update), R.screeningBadge(ctx, update))}
        ${statusNotice(loaded)}${R.screeningReport(ctx, update)}
        ${(update.data.figures || []).length ? `<section class="rs-plot" aria-labelledby="figures"><h2 id="figures">Figures</h2><div id="rs-figures"></div></section>` : ""}`;
      root.querySelector("[data-checked]")?.addEventListener("click", () => { R.screeningCheck(ctx, update); draw(); });
      if ((update.data.figures || []).length) R.mountFigures(root.querySelector("#rs-figures"), ctx, update);
      state("ready");
    };
    draw();
  }

  // ---- results of analysis tools added without a judgement --------------------------------------------
  function renderResults(loaded, update) {
    const ctx = topicContext(loaded);
    const topicHref = R.href({ topic: ctx.topicId });
    setTitle(update.data.title);
    root.innerHTML = `${header(update.data.title, [["Research", RESEARCH_HREF], [loaded.topic.title, topicHref]], R.resultsMeta(update), "Calculated by SpinLab · no judgement")}
      ${statusNotice(loaded)}<p class="rs-summary">${esc(update.data.summary)}</p>
      ${R.symmetrySection(ctx, [update], { anchor: true })}
      <div class="rs-jumps"><a href="${esc(topicHref)}">View research →</a></div>`;
    state("ready");
  }

  // ---- one Sample: its topics and its updates, separately -------------------------------------------
  async function renderSample(sampleId) {
    if (!R.sampleId(sampleId)) { root.innerHTML = `${header("Research", [["Research", RESEARCH_HREF]])}${alertBox("This Sample link is not valid.")}`; return state("error"); }
    const index = await R.store.index();
    if (index.status !== "ok") {
      root.innerHTML = `${header(sampleId, [["Research", RESEARCH_HREF], [sampleId, null]])}${index.status === "missing" ? `<p class="rs-empty">No research topics have been published yet.</p>` : alertBox(index.message)}`;
      return state(index.status === "missing" ? "empty" : "error");
    }
    const topics = (index.data.topics || []).filter((t) => R.safeId(t?.id));
    const loaded = await Promise.all(topics.map((t) => R.loadTopic(t.id)));
    const library = R.publishedSet;
    let name = sampleId;
    const topicBlocks = [];
    const updateRows = [];
    const problems = [];
    loaded.forEach((l) => {
      if (l.problem) { problems.push(alertBox(l.problem)); return; }
      const mentions = (u) => (u.data?.samples || []).find((x) => x.webSampleID === sampleId);
      const mine = l.updates.filter(mentions);
      if (!mine.length) return;
      const latest = mine[mine.length - 1];
      name = mentions(latest).name || name;
      const known = (latest.data.synthesis?.known || [])[0];
      const found = known ? R.findClaim({ updates: l.updates }, known) : {};
      topicBlocks.push(`<li class="rs-card"><h3><a href="${esc(R.href({ topic: l.topic.id }))}">${esc(l.topic.title)}</a></h3>
        <p class="rs-card-meta">${mine.length} update${mine.length === 1 ? "" : "s"} with this Sample · latest ${esc(R.date(latest.data.createdAt))}</p>
        ${found.claim ? `<p><span class="rs-label">Judgement now</span> ${chip(found.claim.state, R.STATE[found.claim.state] || found.claim.state)} ${esc(found.claim.text)}</p>` : ""}</li>`);
      mine.forEach((u) => {
        const uid = mentions(u).uid;
        const claims = (u.data.claims || []).filter((c) => [...(c.evidence || []), ...(c.counterEvidence || [])]
          .some((id) => (u.data.evidence || []).find((e) => e.id === id)?.sampleUID === uid));
        updateRows.push({ at: String(u.data.createdAt), html: `<li class="rs-card"><div class="rs-card-meta"><a href="${esc(R.href({ topic: l.topic.id }))}">${esc(l.topic.title)}</a> · ${esc(R.date(u.data.createdAt))}</div>
          <h3><a href="${esc(R.updateHref(l.topic.id, u.id))}">${esc(u.data.title)}</a></h3>
          ${claims.length ? `<ul class="rs-refs">${claims.map((c) => `<li class="rs-ref"><div>${chip(c.state, R.STATE[c.state] || c.state)} <span class="rs-ref-text">${esc(c.text)}</span></div>
            <div class="rs-ref-meta"><a href="${esc(R.updateHref(l.topic.id, u.id) + `#claim-${c.id}`)}">claim, limits and evidence</a></div></li>`).join("")}</ul>`
            : `<p class="rs-muted">In this update's data, but no claim rests on it.</p>`}</li>` });
      });
    });
    updateRows.sort((x, y) => y.at.localeCompare(x.at));
    const unpublished = library && !library.has(sampleId);
    setTitle(`Research on ${name}`);
    root.innerHTML = `${header(`Research on ${name}`, [["Research", RESEARCH_HREF]],
      unpublished ? `<p class="rs-note rs-note-warn" data-sample-state="unpublished">This Sample is not published on this site, so it has no Library record here. Only its research updates are shown.</p>`
        : `<p><a href="${esc(R.libraryHref(sampleId))}">Open ${esc(name)} in the Library</a></p>`)}
      ${problems.join("")}
      <section aria-labelledby="st-h" data-section="topics"><h2 id="st-h">Topics</h2>${topicBlocks.length ? `<ul class="rs-cards">${topicBlocks.join("")}</ul>` : `<p class="rs-empty">No published topic mentions this Sample.</p>`}</section>
      <section aria-labelledby="su-h" data-section="updates"><h2 id="su-h">Updates</h2>${updateRows.length ? `<ol class="rs-cards">${updateRows.map((r) => r.html).join("")}</ol>` : `<p class="rs-empty">No published update mentions this Sample.</p>`}</section>`;
    state(topicBlocks.length ? "ready" : "empty");
  }

  // ---- start ----------------------------------------------------------------------------------------
  async function render() {
    state("loading");
    await R.loadPublished();
    const p = R.params();
    try {
      const route = R.route(p);
      if (route === "sample") await renderSample(p.get("sample"));
      else if (route === "report") await renderUpdate(p.get("topic"), p.get("update"));
      else if (route === "topic") await renderTopic(p.get("topic"));
      else if (route === "research") await renderResearchList();
      else await R.renderNews({ root, state, header, alertBox, setTitle, rerender: render });
      if (route === "research" || route === "topic") R.addPlanButton?.(root.querySelector(".rs-head"), R.libraryId);
    } catch (error) {
      root.innerHTML = alertBox(`This page could not be drawn: ${error.message || error}`);
      state("error");
    }
    if (location.hash) {
      const target = document.getElementById(decodeURIComponent(location.hash.slice(1)));
      for (let el = target; el; el = el.parentElement) if (el.tagName === "DETAILS") el.open = true;
      target?.scrollIntoView();
    }
    else if (history.state?.scroll) window.scrollTo(0, history.state.scroll);
    // A saved comparison link opens at the figures, not at the top of the topic page.
    else if (p.get("cmp") && p.get("topic")) document.getElementById("rs-viewer")?.scrollIntoView();
  }

  history.scrollRestoration = "manual";
  let scrollTimer = 0;
  window.addEventListener("scroll", () => { clearTimeout(scrollTimer); scrollTimer = setTimeout(R.saveScroll, 150); }, { passive: true });
  // A page restored from the back/forward cache is drawn again, so read marks made meanwhile show.
  window.addEventListener("pageshow", (event) => { if (event.persisted) render(); });
  // Back and Forward only move between selections of the same page (figure, zoom, comparison).
  window.addEventListener("popstate", () => {
    window.dispatchEvent(new Event("research:selection"));
    const q = R.params();
    if (!q.get("topic") && !q.get("sample")) { render(); return; }
    if (history.state?.scroll !== undefined) window.scrollTo(0, history.state.scroll);
  });
  // Follow SpinLab's publishes without a hard refresh (mobile-store.js checks about once a minute while the page is in
  // front): a new script reloads the page, a new update redraws it. Both keep the address (so the reader's selection)
  // and the place on the page.
  const follow = window.SpinLabMobileStore;
  if (follow) {
    follow.onBeforeReload?.(R.saveScroll);
    follow.onRefresh(async () => {
      if (root.dataset.state === "loading" || !(await R.dataChanged())) return;
      const top = window.scrollY;
      R.saveScroll();
      await render();
      window.scrollTo(0, top);
    });
  }
  render();
})();
