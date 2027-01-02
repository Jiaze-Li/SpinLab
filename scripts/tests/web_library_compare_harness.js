// Test-only page script (never shipped). check_web_library_page.py injects it into a copy of the exported
// index.html, after the template scripts, so it exercises the same code the phone loads. It records what the
// page really showed into #check-result as JSON.
(function () {
  const result = { stage: "start", errors: [] };
  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  const q = (selector) => document.querySelector(selector);
  const count = (selector) => document.querySelectorAll(selector).length;

  function waitForReady(timeoutMs = 12000) {
    const isReady = () => Boolean(q("#ov-list .ov-card") && q("#library-mode-tabs [data-view]"));
    const isFailed = () => (q("#status")?.textContent || "").includes("Load failed");
    if (isReady() || isFailed()) return Promise.resolve();
    return new Promise((resolve) => {
      let settled = false;
      const observer = new MutationObserver(() => {
        if (isReady() || isFailed()) done(false);
      });
      const timer = setTimeout(() => done(true), timeoutMs);
      function done(timedOut) {
        if (settled) return;
        settled = true;
        observer.disconnect();
        clearTimeout(timer);
        if (timedOut) {
          result.errors.push(`waitForReady timed out after ${timeoutMs}ms`);
        }
        resolve();
      }
      observer.observe(document.body, { childList: true, subtree: true, characterData: true });
    });
  }

  function snapshot() {
    const scanBar = q("#ov-scan-bar");
    return {
      cards: count("#ov-list .ov-card"),
      modeTabs: count("#library-mode-tabs [data-view]"),
      activeView: (q('#library-mode-tabs [aria-pressed="true"]') || {}).dataset?.view ?? null,
      hasCompareTab: Boolean(q('#library-mode-tabs [data-view="compare"]')),
      hasWorkspace: Boolean(q(".workspace")),
      scanBarHidden: scanBar ? scanBar.hidden : null,
      syncText: (q("#sync-info") || {}).textContent ?? null,
      syncHidden: q("#sync-info") ? q("#sync-info").hidden : null,
      newSampleHref: (q("a.new-sample-link") || {}).getAttribute?.("href") ?? null,
      growthHref: (q("a.growth-link") || {}).getAttribute?.("href") ?? null,
    };
  }

  async function run() {
    window.addEventListener("error", (event) => result.errors.push(String(event.message)));
    await waitForReady();
    result.stage = "loaded";
    result.samples = snapshot();
    const plotsTab = q('#library-mode-tabs [data-view="scan"]');
    if (plotsTab) {
      plotsTab.click();
      await sleep(100);
    }
    result.stage = "plots";
    result.plots = snapshot();
    const listTab = q('#library-mode-tabs [data-view="list"]');
    if (listTab) {
      listTab.click();
      await sleep(100);
    }
    result.stage = "restored";
    result.restored = snapshot();
    result.stage = "done";
  }

  function start() {
    run()
      .catch((error) => result.errors.push(String(error && error.stack || error)))
      .finally(() => {
        const out = document.createElement("pre");
        out.id = "check-result";
        out.textContent = JSON.stringify(result);
        document.body.appendChild(out);
      });
  }

  if (document.readyState === "complete") {
    start();
  } else {
    window.addEventListener("load", start, { once: true });
  }
})();
