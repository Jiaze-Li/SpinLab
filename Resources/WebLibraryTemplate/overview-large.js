// The large plot of one harmonic, opened from the sample list: its values and every picture SpinLab recorded of the same
// measurements.
(function () {
  const draw = window.SpinLabOverviewDraw, recorded = window.SpinLabRawPlots;
  const large = document.getElementById("ov-large");

  async function open(sample, block, number) {
    let asRecorded = false, points = [], unit = "V";
    const harmonic = block.harmonics[number];
    const every = harmonic.angles.flatMap(({ angle, loops }) => loops.map((loop, at) => ({ angle, loop, at })));
    large.innerHTML = `
      <header><h2 id="ov-large-title"><span>${escapeHtml(sample.name)}</span> AHE · ${draw.conditions(block)} · ${number}ω ${draw.SIGNAL[number]}</h2><button type="button" class="ov-close" aria-label="Close">✕</button></header>
      <div class="ov-large-bar">${Object.keys(block.harmonics).map((other) => `<button type="button" class="ov-harmonic" data-number="${other}" aria-pressed="${Number(other) === number}">${other}ω</button>`).join("")}
        <label class="ov-check"><input type="checkbox" class="ov-offset" /> Recorded offset</label></div>
      ${draw.keyHtml([harmonic])}
      <div class="ov-plot"></div><p class="ov-readout" role="status">&nbsp;</p>
      <div class="ov-table"><table><thead><tr><th>Angle</th><th>ΔR</th><th>Hc</th><th>Loop ÷ scatter</th><th>Measured</th><th>File</th></tr></thead><tbody>${every.map(({ angle, loop, at }) => `
        <tr><td>${angle}°${at ? " (earlier)" : ""}</td><td title="${escapeHtml(loop.absent ?? "")}">${Number.isFinite(loop.deltaR) ? draw.quantity(loop.deltaR, loop.unit) : "none"}</td><td>${Number.isFinite(loop.hcT) ? draw.quantity(loop.hcT, "T") : "–"}</td><td>${Number.isFinite(loop.ratio) ? Number(loop.ratio.toPrecision(2)) : "–"}</td>
          <td>${loop.measuredAt ? escapeHtml(loop.measuredAt.slice(0, 10)) : "not known"}</td><td>${escapeHtml(loop.file)}</td></tr>`).join("")}</tbody></table></div>
      <h3>Recorded plots</h3><div class="ov-pictures"><p>Loading…</p></div>`;
    if (!large.open) large.showModal();
    large.scrollTop = 0;
    const plot = large.querySelector(".ov-plot"), bar = large.querySelector(".ov-large-bar");
    const curves = await recorded.curvesOf(sample.uid).catch(() => null);
    // Another harmonic may have been chosen meanwhile.
    if (!bar.isConnected) return;
    const redraw = () => {
      const width = Math.max(280, plot.clientWidth), drawn = draw.large(harmonic, curves ?? {}, asRecorded, width, Math.min(460, Math.round(width * 0.72)));
      plot.innerHTML = drawn.svg || `<span class="ov-failed">The curves could not be loaded.</span>`;
      points = drawn.points;
      unit = drawn.unit || "V";
      draw.pointOut(large, large.dataset.angle);
    };
    delete large.dataset.angle;
    redraw();
    large.querySelector(".ov-offset").addEventListener("change", (event) => { asRecorded = event.target.checked; redraw(); });
    plot.addEventListener("pointermove", (event) => {
      const box = plot.getBoundingClientRect(), x = event.clientX - box.left, y = event.clientY - box.top;
      const point = points.reduce((best, item) => { const far = Math.hypot(item.x - x, item.y - y); return far < best.far ? { far, item } : best; }, { far: 40 }).item;
      large.querySelector(".ov-readout").textContent = point ? `${point.angle}° · ${Number(point.field.toPrecision(4))} T · ${draw.quantity(point.signal, unit)}` : "\u00a0";
    });
    large.querySelectorAll(".ov-harmonic").forEach((button) => button.addEventListener("click", () => void open(sample, block, Number(button.dataset.number))));
    const pictures = large.querySelector(".ov-pictures"), files = new Map(every.map(({ loop, angle }) => [loop.id.split("/")[0], angle]));
    try {
      const plots = await recorded.plotsOf(sample.uid);
      pictures.innerHTML = plots.filter((item) => files.has(item.id.split("/")[0])).map((item) => {
        const name = `${files.get(item.id.split("/")[0])}° · ${recorded.signalName(item)}`, url = escapeHtml(recorded.ROOT + item.image);
        return `<a href="${url}" target="_blank" rel="noopener"><img loading="lazy" src="${url}" alt="${escapeHtml(name)}" /><span>${escapeHtml(name)}</span></a>`;
      }).join("");
    } catch { pictures.innerHTML = "<p>The recorded plots could not be loaded.</p>"; }
  }

  large.addEventListener("click", (event) => {
    // The dialog itself is only hit beside its content.
    if (event.target === large || event.target.closest(".ov-close")) large.close();
    else draw.pointedOut(event, large);
  });

  window.SpinLabOverviewLarge = { open };
})();
