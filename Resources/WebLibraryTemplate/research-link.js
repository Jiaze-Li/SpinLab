// Library page: each Sample links to the research that mentions it (topics.html?sample=<id>);
// the research pages link back with ./?sample=<id>. Extends the page through registerFeature(), nothing is replaced.
registerFeature({
  renderMetadataPanel(base, sample) {
    return `${base(sample)}
      <div class="detail-section">
        <div class="section-title">Research</div>
        <a href="./topics.html?sample=${encodeURIComponent(sample.id)}">Research on ${escapeHtml(sample.displayName || sample.id)}</a>
      </div>`;
  },
});
