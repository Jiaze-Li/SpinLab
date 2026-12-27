// News: pure-white short-message feed (#936). Merges SpinLab-exported data/news.json (`new-data` and `analysis-note`)
// with legacy Research updates folded as single-line links to the unchanged Research report.
// Read state stays in localStorage (`spinlab.news.read.v1`) per stable item ID.
(function () {
  const R = (window.Research = window.Research || {});
  const { esc } = R;
  const KEY = "spinlab.news.read.v1";
  const PAGE = 20;
  const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
  const CATEGORY_LABEL = {
    "new-data": "New data",
    "analysis-note": "Analysis note",
    "research-report": "Research report",
  };

  const readSet = () => {
    try { return new Set(JSON.parse(localStorage.getItem(KEY) || "[]")); } catch { return new Set(); }
  };
  const writeSet = (set) => { try { localStorage.setItem(KEY, JSON.stringify([...set])); } catch { /* private mode */ } };
  const researchId = (topicId, updateId) => `${topicId}/${updateId}`;
  R.newsMarkRead = (topicId, updateId) => {
    const set = readSet();
    set.add(researchId(topicId, updateId));
    writeSet(set);
  };
  const markIdRead = (itemId) => {
    if (!itemId) return;
    const set = readSet();
    set.add(itemId);
    writeSet(set);
  };

  function formatWhen(iso) {
    if (!iso) return "";
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return String(iso).slice(0, 10);
    const now = new Date();
    const hm = `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;
    const dayKey = (x) => `${x.getFullYear()}-${x.getMonth()}-${x.getDate()}`;
    if (dayKey(d) === dayKey(now)) return `Today ${hm}`;
    const yest = new Date(now.getTime() - 86400000);
    if (dayKey(d) === dayKey(yest)) return `Yesterday ${hm}`;
    if (d.getFullYear() === now.getFullYear()) return `${MONTHS[d.getMonth()]} ${d.getDate()}`;
    return d.toISOString().slice(0, 10);
  }

  function safeThumbSrc(src) {
    if (typeof src !== "string") return "";
    const trimmed = src.trim();
    if (!trimmed || /^(\/|[A-Za-z]+:|\\)/.test(trimmed) || trimmed.split("/").includes("..")) return "";
    return trimmed.startsWith("./raw-plots/") || trimmed.startsWith("./research/") ? trimmed : "";
  }

  function sampleLinksHtml(samples, maxShown = 2) {
    if (!Array.isArray(samples) || !samples.length) return "";
    const head = samples.slice(0, maxShown).map((s) => {
      const id = s.id || s.webSampleID || "";
      const name = s.name || id;
      if (id && R.isPublished(id)) {
        return `<a class="rs-news-sample" data-news="1" href="${esc(R.libraryHref(id))}">${esc(name)}</a>`;
      }
      return `<span>${esc(name)}</span>`;
    }).join(", ");
    const rest = samples.length > maxShown ? `<span> +${samples.length - maxShown} sample${samples.length - maxShown === 1 ? "" : "s"}</span>` : "";
    return head + rest;
  }

  function renderItem(entry, isRead, reportData) {
    const { id, category, createdAt } = entry;
    const dot = isRead ? "" : `<span class="rs-dot" aria-label="Unread"></span>`;
    const metaTop = `<div class="rs-news-meta">${dot}<span>${esc(CATEGORY_LABEL[category] || category)} · ${esc(formatWhen(createdAt))}</span></div>`;

    if (category === "research-report") {
      const { topic, update } = entry;
      const batch = reportData?.figures?.some((f) => f.origin?.parameters?.harmonicReport === "v1" && f.view === "processed");
      const fig = R.leadFigure(batch ? { ...reportData, figures: reportData.figures.filter((f) => f.harmonic !== 2) } : reportData);
      const copy = R.readingCopy(update);
      const samples = Array.isArray(reportData?.samples) ? reportData.samples : [];
      const href = R.href({ topic: topic.id, update: update.id });
      const thumbSrc = fig && R.safeRel(fig.image) ? `./research/${topic.id}/updates/${update.id}/${fig.image}` : "";
      const subParts = [];
      const sHtml = sampleLinksHtml(samples, 2);
      if (sHtml) subParts.push(sHtml);
      subParts.push(`<a class="rs-news-topic" href="${esc(R.href({ topic: topic.id }))}">${esc(topic.title)}</a>`);
      return `<li class="rs-news-item" data-news-id="${esc(id)}" data-category="research-report" data-read="${isRead ? "1" : "0"}">
        <div class="rs-news-body">
          ${metaTop}
          <h3 class="rs-news-msg"><a data-news="1" href="${esc(href)}">${esc(copy.headline)}</a></h3>
          <div class="rs-news-sub">${subParts.join(" · ")}</div>
          ${reportData ? "" : `<p class="rs-news-warn">The details of this update could not be read; its page explains why.</p>`}
        </div>
        ${thumbSrc ? `<a class="rs-news-thumb" data-news="1" href="${esc(href)}" aria-label="${esc(fig.caption || copy.headline)}"><img loading="lazy" src="${esc(thumbSrc)}" alt="${esc(fig.caption || copy.headline)}" /></a>` : ""}
      </li>`;
    }

    const samples = Array.isArray(entry.samples) ? entry.samples : [];
    const subParts = [];
    const sHtml = sampleLinksHtml(samples, 2);
    if (sHtml) subParts.push(sHtml);
    if (category === "new-data" && samples.some((s) => s.paused)) subParts.push("<span>Paused</span>");
    if (category === "analysis-note") {
      if (entry.author) subParts.push(`<span>${esc(entry.author)}</span>`);
      if (entry.basis) subParts.push(`<span>Basis: ${esc(entry.basis)}</span>`);
    }
    const thumbSrc = safeThumbSrc(entry.thumbnail?.src);
    const thumbAlt = entry.thumbnail?.alt || entry.message;
    const primarySample = samples.find((s) => s.id && R.isPublished(s.id));
    const thumbHref = primarySample ? R.libraryHref(primarySample.id) : "";

    return `<li class="rs-news-item" data-news-id="${esc(id)}" data-category="${esc(category)}" data-read="${isRead ? "1" : "0"}">
      <div class="rs-news-body">
        ${metaTop}
        <p class="rs-news-msg">${esc(entry.message)}</p>
        ${subParts.length ? `<div class="rs-news-sub">${subParts.join(" · ")}</div>` : ""}
      </div>
      ${thumbSrc ? (thumbHref
        ? `<a class="rs-news-thumb" data-news="1" href="${esc(thumbHref)}" aria-label="${esc(thumbAlt)}"><img loading="lazy" src="${esc(thumbSrc)}" alt="${esc(thumbAlt)}" /></a>`
        : `<div class="rs-news-thumb"><img loading="lazy" src="${esc(thumbSrc)}" alt="${esc(thumbAlt)}" /></div>`) : ""}
    </li>`;
  }

  const newsHref = (patch, base) => {
    const p = new URLSearchParams(base ?? "");
    for (const [key, value] of Object.entries(patch)) {
      if (value === null || value === undefined || value === "") p.delete(key);
      else p.set(key, String(value));
    }
    const text = p.toString();
    const page = typeof document !== "undefined" && document.getElementById("news-root") ? "./news.html" : "./topics.html";
    return `${page}${text ? `?${text}` : ""}`;
  };

  // d: { root, state, header, alertBox, setTitle, rerender }
  R.renderNews = async (d) => {
    d.setTitle("News");
    const [newsRes, indexRes] = await Promise.all([R.store.news(), R.store.index()]);
    const errors = [];
    if (newsRes.status === "error") errors.push(newsRes.message);
    if (indexRes.status === "error") errors.push(indexRes.message);

    const feedItems = [];
    if (newsRes.status === "ok" && Array.isArray(newsRes.data.items)) {
      newsRes.data.items.forEach((item) => {
        if (!item || typeof item !== "object" || !item.id || !item.message) return;
        if (item.category !== "new-data" && item.category !== "analysis-note") return;
        feedItems.push(item);
      });
    }
    if (indexRes.status === "ok" && Array.isArray(indexRes.data.topics)) {
      indexRes.data.topics.filter((t) => R.safeId(t?.id)).forEach((t) => {
        (t.updates || []).filter((u) => R.safeId(u?.id)).forEach((u) => {
          feedItems.push({
            id: researchId(t.id, u.id),
            category: "research-report",
            createdAt: String(u.createdAt || ""),
            topic: t,
            update: u,
          });
        });
      });
    }

    feedItems.sort((a, b) => String(b.createdAt).localeCompare(String(a.createdAt)) || String(a.id).localeCompare(String(b.id)));

    if (!feedItems.length) {
      const shell = `<section class="rs-news-shell"><header class="rs-news-head"><h1>News</h1></header>${
        errors.length ? errors.map((m) => d.alertBox(m)).join("") : `<p class="rs-empty">Nothing has been published yet.</p>`
      }</section>`;
      d.root.innerHTML = shell;
      return d.state(errors.length ? "error" : "empty");
    }

    const p = R.params();
    const cat = p.get("cat") === "new-data" || p.get("cat") === "analysis-note" ? p.get("cat") : "all";
    const unreadOnly = p.get("show") === "unread";
    const limit = Math.max(PAGE, Number(p.get("n")) || PAGE);
    const read = readSet();

    const catFiltered = cat === "all" ? feedItems : feedItems.filter((it) => it.category === cat);
    const unreadCount = feedItems.filter((it) => !read.has(it.id)).length;
    const pool = unreadOnly ? catFiltered.filter((it) => !read.has(it.id)) : catFiltered;
    const shown = pool.slice(0, limit);

    const reportDetails = new Map();
    const reportEntries = shown.filter((it) => it.category === "research-report");
    if (reportEntries.length) {
      const results = await Promise.all(reportEntries.map((it) => R.store.update(it.topic.id, it.update.id)));
      reportEntries.forEach((it, i) => {
        reportDetails.set(it.id, results[i].status === "ok" ? results[i].data : null);
      });
    }

    const readTab = (name, label, on) =>
      `<a class="rs-tab" role="tab" aria-selected="${on}" data-show="${name}" href="${esc(newsHref({ show: name === "all" ? null : name, n: null }, location.search))}">${label}</a>`;
    const catTab = (name, label, on) =>
      `<a class="rs-news-cat" role="tab" aria-selected="${on}" data-cat="${name}" href="${esc(newsHref({ cat: name === "all" ? null : name, n: null }, location.search))}">${label}</a>`;

    d.root.innerHTML = `<section class="rs-news-shell">
      <header class="rs-news-head">
        <div class="rs-news-head-left">
          <h1>News</h1>
          <div class="rs-news-read-tabs" role="tablist" aria-label="Read state">
            ${readTab("all", `All (${feedItems.length})`, !unreadOnly)}
            ${readTab("unread", `Unread (${unreadCount})`, unreadOnly)}
          </div>
        </div>
        ${unreadCount ? `<button type="button" class="rs-news-mark-all" data-mark-all>Mark all read</button>` : ""}
      </header>
      <div class="rs-news-cats" role="tablist" aria-label="Message categories">
        ${catTab("all", "All", cat === "all")}
        ${catTab("new-data", "New data", cat === "new-data")}
        ${catTab("analysis-note", "Analysis notes", cat === "analysis-note")}
      </div>
      ${errors.map((m) => d.alertBox(m)).join("")}
      ${shown.length
        ? `<ol class="rs-news-list">${shown.map((it) => renderItem(it, read.has(it.id), reportDetails.get(it.id) || null)).join("")}</ol>`
        : `<p class="rs-empty" data-empty="unread">${unreadOnly ? "Nothing unread." : "No messages in this category."}</p>`}
      ${pool.length > shown.length ? `<p class="rs-news-more"><a class="rs-news-more-btn" data-more href="${esc(newsHref({ n: limit + PAGE }, location.search))}">Show older (${pool.length - shown.length} more)</a></p>` : ""}
    </section>`;
    d.state("ready");

    d.root.querySelectorAll("a[data-news]").forEach((a) => a.addEventListener("click", () => {
      const li = a.closest("[data-news-id]");
      if (li) markIdRead(li.dataset.newsId);
    }));
    d.root.querySelectorAll("a.rs-tab, a.rs-news-cat, a[data-more]").forEach((a) => a.addEventListener("click", (event) => {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.button) return;
      event.preventDefault();
      history.pushState({ scroll: 0 }, "", a.getAttribute("href"));
      d.rerender();
    }));
    d.root.querySelector("[data-mark-all]")?.addEventListener("click", () => {
      const set = readSet();
      feedItems.forEach((it) => set.add(it.id));
      writeSet(set);
      d.rerender();
    });
  };

  // Standalone Layer 1 bootstrap when served from news.html (without topics.html or research/).
  const standaloneRoot = typeof document !== "undefined" ? document.getElementById("news-root") : null;
  if (standaloneRoot) {
    const state = (name) => { standaloneRoot.dataset.state = name; };
    const alertBox = (text) => `<div class="rs-error" role="alert">${esc(text)}</div>`;
    const setTitle = (text) => { document.title = `${text} - SpinLab`; };
    const render = async () => {
      state("loading");
      await R.loadPublished?.();
      try {
        await R.renderNews({ root: standaloneRoot, state, alertBox, setTitle, rerender: render });
      } catch (error) {
        standaloneRoot.innerHTML = alertBox(`This page could not be drawn: ${error.message || error}`);
        state("error");
      }
    };
    window.addEventListener("pageshow", (event) => { if (event.persisted) void render(); });
    window.addEventListener("popstate", () => { void render(); });
    const follow = window.SpinLabMobileStore;
    if (follow) {
      follow.onRefresh?.(async () => {
        if (standaloneRoot.dataset.state === "loading" || !(await R.dataChanged?.())) return;
        const top = window.scrollY;
        await render();
        window.scrollTo(0, top);
      });
    }
    void render();
  }
})();
