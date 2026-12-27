// Library page: each Sample shows the research it took part in, as two separate lists: the topics and the updates
// (newest first). Both are read from the same published research files as the News and Research pages; a Sample no
// published research mentions says so. Extends the page through registerFeature(), nothing is replaced.
registerFeature({
  renderMetadataPanel(base, sample) {
    if (!window.Research) return base(sample);
    queueMicrotask(() => fillResearch(sample));
    return `${base(sample)}
      <div class="detail-section" data-research-for="${escapeHtml(sample.id)}">
        <div class="section-title">Research</div>
        <p class="muted">Looking for research that mentions this Sample…</p>
      </div>`;
  },
});

async function fillResearch(sample) {
  const R = window.Research;
  const box = [...document.querySelectorAll("[data-research-for]")].find((el) => el.dataset.researchFor === sample.id);
  if (!box) return;
  if (!R) { box.remove(); return; }
  const more = `<p><a href="./topics.html?sample=${encodeURIComponent(sample.id)}">All research on ${escapeHtml(sample.displayName || sample.id)}</a></p>`;
  const index = await R.store.index();
  if (index.status !== "ok") {
    box.innerHTML = `<div class="section-title">Research</div><p class="muted">${index.status === "missing" ? "No research has been published yet." : escapeHtml(index.message)}</p>`;
    return;
  }
  const topics = (index.data.topics || []).filter((t) => R.safeId(t?.id));
  const loaded = await Promise.all(topics.map((t) => R.loadTopic(t.id)));
  const topicRows = [];
  const updateRows = [];
  loaded.forEach((l) => {
    if (l.problem) return;
    const mine = l.updates.filter((u) => (u.data?.samples || []).some((x) => x.webSampleID === sample.id));
    if (!mine.length) return;
    topicRows.push(`<li><a href="${escapeHtml(R.href({ topic: l.topic.id }))}">${escapeHtml(l.topic.title)}</a></li>`);
    mine.forEach((u) => updateRows.push({ at: String(u.data.createdAt), html: `<li><a href="${escapeHtml(R.href({ topic: l.topic.id, update: u.id }))}">${escapeHtml(u.data.title)}</a> <span class="muted">${escapeHtml(R.date(u.data.createdAt))} · ${escapeHtml(l.topic.title)}</span></li>` }));
  });
  updateRows.sort((a, b) => b.at.localeCompare(a.at));
  const current = [...document.querySelectorAll("[data-research-for]")].find((el) => el.dataset.researchFor === sample.id);
  if (!current) return;
  current.innerHTML = `<div class="section-title">Research</div>
    ${topicRows.length ? `<div class="muted">Topics</div><ul data-research-topics>${topicRows.join("")}</ul><div class="muted">Updates</div><ul data-research-updates>${updateRows.map((r) => r.html).join("")}</ul>${more}`
      : `<p class="muted" data-research-none>No published research mentions this Sample.</p>`}`;
}
