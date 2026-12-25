// The overview page: one card per Sample, closed at one temperature, opened in place with all of them. The boxes of all
// plots exist from the start, so nothing moves while scrolling; only those near the screen are drawn, and the curves of
// a Sample load when it comes near. What belongs where is decided in overview-model.js.
(function () {
  const { build, blockAt, order, petals } = window.SpinLabOverview;
  const draw = window.SpinLabOverviewDraw, stars = window.SpinLabOverviewStars;
  const ROOT = "./raw-plots/", KEPT = "spinlab.overview", SEEN = "spinlab.overview.seen";
  const SIGNAL = { 1: "X", 2: "Y", 3: "X" };
  const $ = (id) => document.getElementById(id);
  const list = $("ov-list"), large = $("ov-large");
  const escape = (value) => String(value ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);

  const read = (key) => { try { return JSON.parse(localStorage.getItem(key)); } catch { return null; } };
  const keep = (key, value) => { try { localStorage.setItem(key, JSON.stringify(value)); } catch { /* a private window keeps nothing */ } };
  const choice = { sort: "difference", temperature: "", infer: false, stack: false, starred: false, ...read(KEPT) };
  let seen = read(SEEN);
  let samples = [], cards = new Map(), blocks = new WeakMap();

  async function readJSON(path) {
    const response = await fetch(ROOT + path);
    // A host that answers a missing file with the home page has not published it.
    if (!response.ok || !(response.headers.get("content-type") ?? "").includes("json")) throw new Error(`${path} is not there`);
    return response.json();
  }

  const loaded = new Map();
  /** Kept once it is there; a failed one is asked for again the next time. */
  function once(path) {
    if (!loaded.has(path)) {
      const answer = readJSON(path);
      loaded.set(path, answer);
      answer.catch(() => loaded.delete(path));
    }
    return loaded.get(path);
  }
  const curvesOf = async (sample) => (await once(`curves/${encodeURIComponent(sample.uid)}.json`)).curves;

  /** Short, so that several hundred Samples fit in what a browser keeps. */
  function mark(text) {
    let a = 5381, b = 52711;
    for (let i = 0; i < text.length; i += 1) {
      a = (a * 33) ^ text.charCodeAt(i);
      b = (b * 31) ^ text.charCodeAt(i);
    }
    return (a >>> 0).toString(36) + (b >>> 0).toString(36);
  }

  const conditions = (block) => `${block.temperatureK} K · ${Number(block.currentMA.toPrecision(2))} mA`;
  const numbers = (block) => Object.keys(block.harmonics).map(Number);
  const anglesOf = (shown) => {
    const most = new Map();
    shown.forEach((block) => Object.values(block.harmonics).forEach(({ angles }) => angles.forEach(({ angle, loops }) => most.set(angle, Math.max(most.get(angle) ?? 0, loops.length)))));
    return [...most].sort(([a], [b]) => a - b);
  };

  function petalNote(harmonic) {
    if (!harmonic.hasPetals) return harmonic.directions ? `${harmonic.directions} direction${harmonic.directions === 1 ? "" : "s"} only` : "ΔR not available";
    return [`max ${draw.quantity(harmonic.largest, harmonic.unit)}`, harmonic.oppositeDiffers ? "opposite directions differ" : "",
      harmonic.onlySixty ? "60° steps only: a 60° repeat cannot show yet" : ""].filter(Boolean).join("<br>");
  }

  /** Says that a shown loop has something a person has not confirmed yet; the large plot tells which one. */
  function reviewHtml(harmonic) {
    const reasons = [...new Set(harmonic.angles.flatMap(({ loops: [loop] }) => loop.review))];
    return reasons.length ? ` <b class="ov-review" title="${escape(reasons.join("; "))}">to review</b>` : "";
  }

  function blockHtml(sample, block, opened) {
    const panel = (number, inside) => `<div class="ov-panel" data-harmonic="${number}">${inside}</div>`;
    const others = opened ? [] : sample.blocks.filter((other) => other !== block && other.temperatureK === block.temperatureK);
    const stacked = opened && choice.stack;
    return `<section class="ov-block${stacked ? " ov-stacked" : ""}" data-temperature="${block.temperatureK}" data-current="${block.currentMA}">
      <h3>${conditions(block)}${others.length ? ` <span>also ${others.map((other) => `${Number(other.currentMA.toPrecision(2))} mA`).join(", ")}</span>` : ""}
        ${block.standsOut ? `<b class="ov-tag ov-stands-out">1ω alike, higher harmonics differ</b>` : ""}${block.noControl ? `<b class="ov-tag">No 1ω comparison</b>` : ""}</h3>
      <div class="ov-loops">${[1, 2, 3].map((number) => panel(number, `<h4>${number}ω <span>${SIGNAL[number]}</span>${block.harmonics[number] ? reviewHtml(block.harmonics[number]) : ""}</h4>${block.harmonics[number]
        ? `<button type="button" class="ov-enlarge" aria-label="Enlarge ${number}ω at ${conditions(block)}">⤢</button><div class="ov-box"></div><p class="ov-scale">&nbsp;</p>`
        : `<div class="ov-box ov-none">not measured</div><p class="ov-scale">&nbsp;</p>`}`)).join("")}</div>
      ${Object.values(block.harmonics).some((harmonic) => harmonic.hasPetals) ? `<div class="ov-petals">${[1, 2, 3].map((number) => panel(number, block.harmonics[number]
        ? `${block.harmonics[number].hasPetals ? `<div class="ov-dial"></div>` : ""}<p>${petalNote(block.harmonics[number])}</p>` : "")).join("")}</div>` : ""}
    </section>`;
  }

  /** Makes one angle stand out in everything drawn below `root`; without one, all look alike. */
  function pointOut(root, angle) {
    if (angle === undefined) delete root.dataset.angle;
    else root.dataset.angle = angle;
    root.querySelectorAll(".ov-line, .ov-petal").forEach((item) => item.classList.toggle("ov-dim", angle !== undefined && item.dataset.angle !== angle));
    root.querySelectorAll(".ov-key button").forEach((item) => item.setAttribute("aria-pressed", item.dataset.angle === angle));
  }
  const keyHtml = (shown) => anglesOf(shown).map(([angle, times]) => `<button type="button" data-angle="${angle}" aria-pressed="false"><i class="${draw.slot(angle)}"></i>${angle}°${times > 1 ? ` <span title="Measured ${times} times; the newest is shown">×${times}</span>` : ""}</button>`).join("");
  /** True when the click was on an angle. */
  function pointedOut(event, root) {
    const item = event.target.closest("[data-angle]");
    if (!item || item === root) return false;
    pointOut(root, root.dataset.angle === item.dataset.angle ? undefined : item.dataset.angle);
    return true;
  }

  async function fill(element) {
    const { sample, block, card, opened } = blocks.get(element);
    element.dataset.near = "";
    element.querySelectorAll(".ov-dial").forEach((box) => {
      box.innerHTML = draw.dial(petals(block.harmonics[box.closest(".ov-panel").dataset.harmonic], choice.infer));
    });
    let curves = null;
    try { curves = await curvesOf(sample); } catch { /* said below */ }
    // It may have been scrolled away or drawn anew while the curves were loading.
    if (!element.isConnected || element.dataset.near === undefined) return;
    element.querySelectorAll(".ov-box:not(.ov-none)").forEach((box) => {
      if (!curves) { box.innerHTML = `<span class="ov-failed">The curves could not be loaded.</span>`; return; }
      const { svg, note } = draw.loops(block.harmonics[box.closest(".ov-panel").dataset.harmonic], curves, opened && choice.stack);
      box.innerHTML = svg;
      box.nextElementSibling.textContent = note;
    });
    pointOut(card, card.dataset.angle);
  }

  function clear(element) {
    delete element.dataset.near;
    element.querySelectorAll(".ov-dial, .ov-box:not(.ov-none)").forEach((box) => { box.textContent = ""; });
  }

  const near = new IntersectionObserver((changes) => changes.forEach(({ target, isIntersecting }) => {
    if (isIntersecting) void fill(target);
    else if (target.dataset.near !== undefined) clear(target);
  }), { rootMargin: "700px 0px" });

  const shownBlock = (sample) => (choice.temperature === "" ? sample.main : blockAt(sample, Number(choice.temperature)));

  const reasonsHtml = (items) => items.map(({ loop, reasons }) => `<li>${escape(loop.file)}: ${escape(reasons.join(", "))}</li>`).join("");

  function renderCard(sample) {
    const card = cards.get(sample.uid), opened = card.dataset.open !== undefined;
    card.querySelectorAll(".ov-block").forEach((element) => near.unobserve(element));
    const one = shownBlock(sample), shown = opened ? sample.blocks : [one].filter(Boolean);
    const temperatures = new Set(sample.blocks.map((block) => block.temperatureK)).size;
    card.innerHTML = `
      <header>${stars.html(sample.uid)}<h2><a href="./index.html?view=library&amp;sample=${encodeURIComponent(sample.id)}">${escape(sample.name)}</a>${seen && sample.mark !== seen[sample.uid] ? `<b class="ov-tag ov-new">New data</b>` : ""}</h2>
        ${opened ? `<button type="button" class="ov-stack" aria-pressed="${choice.stack}">Stack</button>` : ""}
        <button type="button" class="ov-toggle" aria-expanded="${opened}">${opened ? "Close" : `${temperatures} temperature${temperatures === 1 ? "" : "s"}`}</button></header>
      ${stars.problemHtml(sample.uid)}
      ${shown.length ? `<div class="ov-key" role="group" aria-label="Angles">${keyHtml(shown)}</div>` : `<p class="ov-missing">${sample.blocks.length ? `Not measured at ${escape(choice.temperature)} K.` : "Nothing could be placed; see the list below."}</p>`}
      ${shown.map((block) => blockHtml(sample, block, opened)).join("")}
      ${opened && sample.unplaced.length ? `<details class="ov-lost"><summary>${sample.unplaced.length} not placed</summary><ul>${reasonsHtml(sample.unplaced)}</ul></details>` : ""}`;
    card.querySelectorAll(".ov-block").forEach((element, at) => {
      blocks.set(element, { sample, block: shown[at], card, opened });
      near.observe(element);
    });
  }

  function arrange() {
    if (!samples.length) return; // still loading
    const wanted = $("ov-search").value.toLowerCase().split(/\s+/).filter(Boolean);
    const any = samples.some(({ uid }) => stars.has(uid)), only = any && choice.starred;
    $("ov-starred").disabled = !any;
    $("ov-starred").setAttribute("aria-pressed", String(only));
    let found = 0;
    order(samples.map((sample) => ({ ...sample, main: shownBlock(sample) })), choice.sort).forEach(({ uid, id, name, batch }) => {
      const text = `${id} ${name} ${batch}`.toLowerCase(), card = cards.get(uid);
      card.hidden = !wanted.every((word) => text.includes(word)) || (only && !stars.has(uid));
      if (!card.hidden) found += 1;
      list.append(card);
    });
    $("ov-count").textContent = found === samples.length ? `${found} samples` : `${found} of ${samples.length} samples`;
  }

  function markSeen(which) {
    seen = { ...seen, ...Object.fromEntries(which.map((sample) => [sample.uid, sample.mark])) };
    keep(SEEN, seen);
    showNew();
  }
  function showNew() {
    const fresh = samples.filter((sample) => sample.mark !== seen[sample.uid]).length;
    $("ov-seen").hidden = !fresh;
    $("ov-seen").textContent = `${fresh} with new data · mark as seen`;
  }

  function toggle(sample, card) {
    const header = card.querySelector("header"), before = header.getBoundingClientRect().top;
    if (card.dataset.open === undefined) card.dataset.open = "";
    else delete card.dataset.open;
    markSeen([sample]);
    renderCard(sample);
    // The header stays under the pointer: opening happens below it, closing takes away what was scrolled past.
    window.scrollBy(0, card.querySelector("header").getBoundingClientRect().top - before);
    card.querySelector(".ov-toggle").focus({ preventScroll: true });
  }

  // The large plot of one harmonic, its values and every picture SpinLab recorded of the same measurements.
  async function openLarge(sample, block, number) {
    let asRecorded = false, points = [];
    const harmonic = block.harmonics[number];
    const every = harmonic.angles.flatMap(({ angle, loops }) => loops.map((loop, at) => ({ angle, loop, at })));
    large.innerHTML = `
      <header><h2 id="ov-large-title"><span>${escape(sample.name)}</span> ${conditions(block)} · ${number}ω ${SIGNAL[number]}</h2><button type="button" class="ov-close" aria-label="Close">✕</button></header>
      <div class="ov-large-bar">${numbers(block).map((other) => `<button type="button" class="ov-harmonic" data-number="${other}" aria-pressed="${other === number}">${other}ω</button>`).join("")}
        <label class="ov-check"><input type="checkbox" class="ov-offset" /> Recorded offset</label></div>
      <div class="ov-key" role="group" aria-label="Angles">${anglesOf([{ harmonics: { [number]: harmonic } }]).map(([angle, times]) => `<button type="button" data-angle="${angle}" aria-pressed="false"><i class="${draw.slot(angle)}"></i>${angle}°${times > 1 ? ` ×${times}` : ""}</button>`).join("")}</div>
      <div class="ov-plot"></div><p class="ov-readout" role="status">&nbsp;</p>
      <div class="ov-table"><table><thead><tr><th>Angle</th><th>ΔR</th><th>Loop ÷ scatter</th><th>Measured</th><th>File</th></tr></thead><tbody>${every.map(({ angle, loop, at }) => `
        <tr><td>${angle}°${at ? " (earlier)" : ""}</td><td title="${escape(loop.absent)}">${Number.isFinite(loop.deltaR) ? draw.quantity(loop.deltaR, loop.unit) : "none"}</td><td>${Number.isFinite(loop.ratio) ? Number(loop.ratio.toPrecision(2)) : "–"}</td>
          <td>${loop.measuredAt ? escape(loop.measuredAt.slice(0, 10)) : "not known"}</td><td>${escape(loop.file)}${loop.review.length ? `<br><b class="ov-tag">To review: ${escape(loop.review.join("; "))}</b>` : ""}</td></tr>`).join("")}</tbody></table></div>
      <h3>Recorded plots</h3><div class="ov-pictures"><p>Loading…</p></div>`;
    if (!large.open) large.showModal();
    large.scrollTop = 0;
    const plot = large.querySelector(".ov-plot"), current = large.querySelector(".ov-large-bar");
    const curves = await curvesOf(sample).catch(() => null);
    // Another harmonic may have been chosen meanwhile.
    if (!current.isConnected) return;
    const redraw = () => {
      const width = Math.max(280, plot.clientWidth), drawn = draw.large(harmonic, curves ?? {}, asRecorded, width, Math.min(460, Math.round(width * 0.72)));
      plot.innerHTML = drawn.svg || `<span class="ov-failed">The curves could not be loaded.</span>`;
      points = drawn.points;
      pointOut(large, large.dataset.angle);
    };
    delete large.dataset.angle;
    redraw();
    large.querySelector(".ov-offset").addEventListener("change", (event) => { asRecorded = event.target.checked; redraw(); });
    plot.addEventListener("pointermove", (event) => {
      const box = plot.getBoundingClientRect(), x = event.clientX - box.left, y = event.clientY - box.top;
      const point = points.reduce((best, item) => { const far = Math.hypot(item.x - x, item.y - y); return far < best.far ? { far, item } : best; }, { far: 40 }).item;
      large.querySelector(".ov-readout").textContent = point ? `${point.angle}° · ${Number(point.field.toPrecision(4))} T · ${draw.quantity(point.signal, "V")}` : "\u00a0";
    });
    large.querySelectorAll(".ov-harmonic").forEach((button) => button.addEventListener("click", () => void openLarge(sample, block, Number(button.dataset.number))));
    const pictures = large.querySelector(".ov-pictures"), files = new Map(every.map(({ loop, angle }) => [loop.id.split("/")[0], angle]));
    try {
      const { plots } = await once(`samples/${encodeURIComponent(sample.uid)}.json`);
      pictures.innerHTML = plots.filter((item) => files.has(item.id.split("/")[0])).map((item) => {
        const name = `${files.get(item.id.split("/")[0])}° · ${item.harmonic ? `${item.harmonic}ω · ` : ""}${item.signal ?? ""}`;
        return `<a href="${escape(ROOT + item.image)}" target="_blank" rel="noopener"><img loading="lazy" src="${escape(ROOT + item.image)}" alt="${escape(name)}" /><span>${escape(name)}</span></a>`;
      }).join("");
    } catch { pictures.innerHTML = "<p>The recorded plots could not be loaded.</p>"; }
  }

  function listUnplaced() {
    const all = samples.flatMap((sample) => sample.unplaced.map((item) => ({ ...item, sample })));
    if (!all.length) return;
    const reasons = Map.groupBy ? Map.groupBy(all, (item) => item.reasons.join(", ")) : all.reduce((groups, item) => {
      const key = item.reasons.join(", ");
      return groups.set(key, [...(groups.get(key) ?? []), item]);
    }, new Map());
    // A file with an unread label gives an X and a Y loop; it is one line here.
    const filesOf = (items) => [...new Map(items.map((item) => [item.loop.id.split("/")[0], item])).values()];
    $("ov-unplaced").hidden = false;
    $("ov-unplaced").innerHTML = `<h2>${all.length} not placed, from ${filesOf(all).length} files</h2><p>A label of these loops could not be read. They are not in any plot above; their own plots are on the page of the sample.</p>${
      [...reasons].map(([reason, items]) => `<details><summary>${escape(reason)} <span>${filesOf(items).length}</span></summary><ul>${filesOf(items).map(({ sample, loop }) => `<li><a href="./index.html?view=library&amp;sample=${encodeURIComponent(sample.id)}">${escape(sample.name)}</a> ${escape(loop.file)}</li>`).join("")}</ul></details>`).join("")}`;
  }

  list.addEventListener("click", (event) => {
    const card = event.target.closest(".ov-card");
    if (!card) return;
    const sample = samples.find(({ uid }) => uid === card.dataset.uid);
    if (event.target.closest(".ov-star")) return void stars.toggle(sample);
    if (event.target.closest(".ov-toggle")) return toggle(sample, card);
    if (event.target.closest(".ov-stack")) {
      choice.stack = !choice.stack;
      keep(KEPT, choice);
      return document.querySelectorAll(".ov-card[data-open]").forEach((item) => renderCard(samples.find(({ uid }) => uid === item.dataset.uid)));
    }
    if (pointedOut(event, card)) return;
    const box = event.target.closest(".ov-enlarge, .ov-loops .ov-box:not(.ov-none)");
    if (box) void openLarge(sample, blocks.get(box.closest(".ov-block")).block, Number(box.closest(".ov-panel").dataset.harmonic));
  });
  large.addEventListener("click", (event) => {
    // The dialog itself is only hit beside its content.
    if (event.target === large || event.target.closest(".ov-close")) large.close();
    else pointedOut(event, large);
  });
  $("ov-starred").addEventListener("click", () => { choice.starred = !choice.starred; keep(KEPT, choice); arrange(); });
  $("ov-search").addEventListener("input", arrange);
  $("ov-sort").addEventListener("change", (event) => { choice.sort = event.target.value; keep(KEPT, choice); arrange(); });
  $("ov-temperature").addEventListener("change", (event) => {
    choice.temperature = event.target.value;
    keep(KEPT, choice);
    samples.forEach((sample) => { if (cards.get(sample.uid).dataset.open === undefined) renderCard(sample); });
    arrange();
  });
  $("ov-infer").addEventListener("change", (event) => {
    choice.infer = event.target.checked;
    keep(KEPT, choice);
    document.querySelectorAll(".ov-block[data-near]").forEach((element) => void fill(element));
  });
  $("ov-seen").addEventListener("click", () => {
    markSeen(samples);
    document.querySelectorAll(".ov-new").forEach((tag) => tag.remove());
  });

  async function start() {
    let overview;
    try {
      overview = await readJSON("overview.json");
      samples = build(overview.samples).map((sample) => ({ ...sample, mark: mark(sample.stamp) }));
    } catch {
      $("ov-count").textContent = "The recorded loops could not be loaded.";
      return;
    }
    const temperatures = [...new Set(samples.flatMap((sample) => sample.blocks.map((block) => block.temperatureK)))].sort((a, b) => a - b);
    $("ov-temperature").insertAdjacentHTML("beforeend", temperatures.map((value) => `<option value="${value}">${value} K</option>`).join(""));
    if (!temperatures.includes(Number(choice.temperature)) || choice.temperature === "") choice.temperature = "";
    $("ov-temperature").value = choice.temperature;
    $("ov-sort").value = choice.sort;
    $("ov-infer").checked = choice.infer;
    // On the first visit everything is new, so nothing is marked.
    if (!seen) markSeen(samples);
    cards = new Map(samples.map((sample) => {
      const card = document.createElement("article");
      card.className = "ov-card";
      card.dataset.uid = sample.uid;
      return [sample.uid, card];
    }));
    stars.start(overview, (uid) => {
      const card = cards.get(uid);
      if (!card) return; // a Sample that has no loops any more
      card.querySelector(".ov-star").replaceWith(document.createRange().createContextualFragment(stars.html(uid)));
      card.querySelector(".ov-star-failed")?.remove();
      card.querySelector("header").insertAdjacentHTML("afterend", stars.problemHtml(uid));
      arrange();
    });
    samples.forEach(renderCard);
    arrange();
    showNew();
    listUnplaced();
    document.querySelector(".ov-foot").hidden = false;
  }
  void start();
})();
