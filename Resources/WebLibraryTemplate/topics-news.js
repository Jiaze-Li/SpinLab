// News: the home page. Every update of every topic is one entry, newest first, read from the same Contract v1
// files the Research pages read (research/index.json for the list, one update.json for the Samples and the key
// figure). Read state is kept in this browser only, per topic and update id, so publishing an update again
// (same id) never makes it new. Only the key figure's image of each shown entry is requested, lazily.
(function () {
  const R = (window.Research = window.Research || {});
  const { esc } = R;
  const KEY = "spinlab.news.read.v1";
  const PAGE = 20;

  const readSet = () => {
    try { return new Set(JSON.parse(localStorage.getItem(KEY) || "[]")); } catch { return new Set(); }
  };
  const writeSet = (set) => { try { localStorage.setItem(KEY, JSON.stringify([...set])); } catch { /* private mode: not kept */ } };
  const id = (topicId, updateId) => `${topicId}/${updateId}`;
  R.newsMarkRead = (topicId, updateId) => { const set = readSet(); set.add(id(topicId, updateId)); writeSet(set); };

  function card(entry, data, isRead) {
    const { topic, update } = entry;
    const batch = data?.figures?.some(f => f.origin?.parameters?.harmonicReport === "v1" && f.view === "processed");
    // The standard second-harmonic thumbnail is X. Only the report has the Y trace.
    const fig = R.leadFigure(batch ? { ...data, figures: data.figures.filter(f => f.harmonic !== 2) } : data);
    const copy = R.readingCopy(update);
    const samples = (data?.samples || []);
    const corrected = (data?.claims || []).flatMap((c) => c.against || []).find((r) => r.updateID !== update.id);
    return `<li class="rs-card rs-news${isRead ? "" : " rs-news-unread"}" data-update="${esc(id(topic.id, update.id))}" data-read="${isRead ? "1" : "0"}">
      <div class="rs-copy"><div class="rs-card-meta">${isRead ? "" : `<span class="rs-dot" aria-label="Unread"></span> `}<a href="${esc(R.href({ topic: topic.id }))}">${esc(topic.title)}</a> · ${esc(R.date(update.createdAt))} ${R.chip("change", R.KIND[update.kind] || update.kind || "Update")}</div>
      <h3><a data-news="1" href="${esc(R.updateHref(topic.id, update.id))}">${esc(copy.headline)}</a></h3>
      <p>${esc(copy.body)}</p>
      ${corrected ? `<p class="rs-card-meta">Corrects an earlier judgement: <a href="${esc(R.updateHref(topic.id, corrected.updateID) + `#claim-${corrected.claimID}`)}">see the original</a></p>` : ""}
      ${data ? "" : `<p class="rs-note rs-note-warn">The details of this update could not be read; its page explains why.</p>`}
      ${batch && samples.length > 3 ? `<p class="rs-card-meta">${samples.length} samples · Harmonic report</p>` : samples.length ? `<p class="rs-card-meta">Samples: ${samples.map((s) => R.sampleChip(s)).join(", ")}</p>` : ""}
      <a class="rs-read" data-news="1" href="${esc(R.updateHref(topic.id, update.id))}">Read report <span aria-hidden="true">→</span></a></div>
      ${fig ? `<figure class="rs-news-fig"><a data-news="1" href="${esc(batch ? R.updateHref(topic.id, update.id) : R.figureHref(topic.id, update.id, fig))}"><img loading="lazy" src="./research/${esc(topic.id)}/updates/${esc(update.id)}/${esc(fig.image)}" alt="${esc(fig.caption)}"${fig.width ? ` width="${esc(fig.width)}" height="${esc(fig.height)}"` : ""} /></a><figcaption class="rs-card-meta">${esc(R.plotLabel(fig))}</figcaption></figure>` : ""}
      </li>`;
  }

  // d: { root, state, header, alertBox, setTitle, rerender }
  R.renderNews = async (d) => {
    d.setTitle("News");
    const head = d.header("News", [["News", null]]);
    const index = await R.store.index();
    if (index.status !== "ok") {
      d.root.innerHTML = `${head}${index.status === "missing" ? `<p class="rs-empty">Nothing has been published yet.</p>` : d.alertBox(index.message)}`;
      return d.state(index.status === "missing" ? "empty" : "error");
    }
    const topics = (Array.isArray(index.data.topics) ? index.data.topics : []).filter((t) => R.safeId(t?.id));
    const all = topics.flatMap((t) => (t.updates || []).filter((u) => R.safeId(u?.id)).map((u) => ({ topic: t, update: u })))
      .sort((a, b) => String(b.update.createdAt).localeCompare(String(a.update.createdAt)) || a.update.id.localeCompare(b.update.id));
    if (!all.length) {
      d.root.innerHTML = `${head}<p class="rs-empty">Nothing has been published yet.</p>`;
      return d.state("empty");
    }
    const p = R.params();
    const unreadOnly = p.get("show") === "unread";
    const limit = Math.max(PAGE, Number(p.get("n")) || PAGE);
    const read = readSet();
    const pool = unreadOnly ? all.filter((e) => !read.has(id(e.topic.id, e.update.id))) : all;
    const shown = pool.slice(0, limit);
    const details = await Promise.all(shown.map((e) => R.store.update(e.topic.id, e.update.id)));
    const unreadCount = all.filter((e) => !read.has(id(e.topic.id, e.update.id))).length;
    const tab = (name, label, on) => `<a class="rs-tab" role="tab" aria-selected="${on}" data-show="${name}" href="${esc(R.href({ show: name === "all" ? null : name, n: null }, location.search))}">${label}</a>`;
    d.root.innerHTML = `${head}
      <div class="rs-tabs" role="tablist" aria-label="Which updates">${tab("all", `All (${all.length})`, !unreadOnly)}${tab("unread", `Unread (${unreadCount})`, unreadOnly)}
        ${unreadCount ? `<button type="button" class="rs-btn" data-mark-all>Mark all read</button>` : ""}</div>
      ${shown.length ? `<ol class="rs-cards rs-news-list">${shown.map((e, i) => card(e, details[i].status === "ok" ? details[i].data : null, read.has(id(e.topic.id, e.update.id)))).join("")}</ol>`
        : `<p class="rs-empty" data-empty="unread">Nothing unread.</p>`}
      ${pool.length > shown.length ? `<p><a class="rs-btn" data-more href="${esc(R.href({ n: limit + PAGE }, location.search))}">Show older (${pool.length - shown.length} more)</a></p>` : ""}`;
    d.state("ready");
    // Following an entry marks it read; the tabs and "show older" change only the address and redraw in place.
    d.root.querySelectorAll("a[data-news]").forEach((a) => a.addEventListener("click", () => {
      const li = a.closest("[data-update]");
      const [t, u] = li.dataset.update.split("/");
      R.newsMarkRead(t, u);
    }));
    d.root.querySelectorAll("a.rs-tab, a[data-more]").forEach((a) => a.addEventListener("click", (event) => {
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.button) return;
      event.preventDefault();
      history.pushState({ scroll: 0 }, "", a.getAttribute("href"));
      d.rerender();
    }));
    d.root.querySelector("[data-mark-all]")?.addEventListener("click", () => {
      const set = readSet();
      all.forEach((e) => set.add(id(e.topic.id, e.update.id)));
      writeSet(set);
      d.rerender();
    });
  };
})();
