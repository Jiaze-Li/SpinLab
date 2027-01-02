// Minimal App Shell Service Worker for SpinLab Mobile offline loading.
const CACHE_NAME = "spinlab-shell-__ASSET_VERSION__";
const SHELL_URLS = [
  "./",
  "./index.html",
  "./news.html",
  "./new-sample.html",
  "./growth.html",
  "./topics.html",
  "./styles.css?v=__ASSET_VERSION__",
  "./new-sample.css?v=__ASSET_VERSION__",
  "./app-search.js?v=__ASSET_VERSION__",
  "./app-notes-report.js?v=__ASSET_VERSION__",
  "./app.js?v=__ASSET_VERSION__",
  "./app-results.js?v=__ASSET_VERSION__",
  "./photo-upload.js?v=__ASSET_VERSION__",
  "./app-photos.js?v=__ASSET_VERSION__",
  "./raw-plots.js?v=__ASSET_VERSION__",
  "./raw-plots.css?v=__ASSET_VERSION__",
  "./compare.js?v=__ASSET_VERSION__",
  "./growth-form.js?v=__ASSET_VERSION__",
  "./op-crypto.js?v=__ASSET_VERSION__",
  "./mobile-store.js?v=__ASSET_VERSION__",
  "./new-sample.js?v=__ASSET_VERSION__",
  "./growth.js?v=__ASSET_VERSION__",
  "./topics.css?v=__ASSET_VERSION__",
  "./topics-core.js?v=__ASSET_VERSION__",
  "./topics-claims.js?v=__ASSET_VERSION__",
  "./topics-screening.js?v=__ASSET_VERSION__",
  "./topics-tools.js?v=__ASSET_VERSION__",
  "./topics-harmonics.js?v=__ASSET_VERSION__",
  "./topics-harmonics.css?v=__ASSET_VERSION__",
  "./topics-figures.js?v=__ASSET_VERSION__",
  "./research-plan.js?v=__ASSET_VERSION__",
  "./topics.js?v=__ASSET_VERSION__",
  "./research-link.js?v=__ASSET_VERSION__",
  "./topics-news.js?v=__ASSET_VERSION__",
  "./site-nav.js?v=__ASSET_VERSION__",
  "./overview.css?v=__ASSET_VERSION__",
  "./overview-model.js?v=__ASSET_VERSION__",
  "./overview-draw.js?v=__ASSET_VERSION__",
  "./combined-figures.js?v=__ASSET_VERSION__",
  "./overview-large.js?v=__ASSET_VERSION__",
  "./overview-stars.js?v=__ASSET_VERSION__",
  "./overview.js?v=__ASSET_VERSION__",
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME).then((cache) => cache.addAll(SHELL_URLS)).then(() => self.skipWaiting()),
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches
      .keys()
      .then((keys) => Promise.all(keys.filter((k) => k !== CACHE_NAME).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET") return;
  if (url.pathname.includes("/api/")) return;

  // Network-first with cache fallback so online sessions get fresh data/templates,
  // while offline reopen/refresh still loads the App Shell and cached form/library JSON.
  event.respondWith(
    fetch(event.request)
      .then((response) => {
        if (response && response.ok) {
          const copy = response.clone();
          caches.open(CACHE_NAME).then((cache) => cache.put(event.request, copy)).catch(() => {});
        }
        return response;
      })
      .catch(() => caches.match(event.request, { ignoreSearch: false }).then((cached) => cached || caches.match(url.pathname))),
  );
});
