// The three browsing sections of the site, one navigation on every page that loads this file: News, Research and Library.
// Sample creation/editing lives under Library (its own flow); on a phone it is a bar at the bottom, on a wide screen a row at the top.
(function () {
  // The host removes .html and canonicalizes index.html to /. Identify the
  // rendered document instead. A report belongs to News even with a topic ID.
  let here = "library";
  if (document.getElementById("news-root")) {
    here = "news";
  } else if (document.getElementById("topics-root")) {
    const route = window.Research.route(window.Research.params());
    here = route === "report" || route === "news" ? "news" : "research";
  } else if (document.getElementById("sample-form") || document.getElementById("growth-page-form")) {
    here = "";
  }
  const items = [["news", "News", "./news.html"], ["research", "Research", "./topics.html?view=research"],
    ["library", "Library", "./index.html?view=library"]];
  const nav = document.createElement("nav");
  nav.className = "site-nav";
  nav.setAttribute("aria-label", "Sections");
  nav.innerHTML = items.map(([key, label, href]) => `<a href="${href}"${key === here ? ' aria-current="page"' : ""}>${label}</a>`).join("");
  const brand = document.createElement("span");
  brand.className = "site-brand";
  brand.textContent = "SpinLab";
  nav.prepend(brand);
  document.body.appendChild(nav);
  document.body.classList.add("has-site-nav");
})();
