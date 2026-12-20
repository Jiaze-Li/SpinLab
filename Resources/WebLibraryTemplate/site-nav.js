// The four places of the site, one navigation on every page that loads this file: News, Research, Library and New sample.
// On a phone it is a bar at the bottom of the screen (one column everywhere); on a wide screen it is a row at the top.
(function () {
  const path = location.pathname;
  const p = new URLSearchParams(location.search);
  let here = "";
  if (path.endsWith("topics.html")) here = p.get("view") === "research" || p.get("topic") || p.get("sample") ? "research" : "news";
  else if (path.endsWith("new-sample.html")) here = "new";
  else here = "library";
  const items = [["news", "News", "./topics.html"], ["research", "Research", "./topics.html?view=research"],
    ["library", "Library", "./index.html"], ["new", "New sample", "./new-sample.html"]];
  const nav = document.createElement("nav");
  nav.className = "site-nav";
  nav.setAttribute("aria-label", "Sections");
  nav.innerHTML = items.map(([key, label, href]) => `<a href="${href}"${key === here ? ' aria-current="page"' : ""}>${label}</a>`).join("");
  document.body.appendChild(nav);
  document.body.classList.add("has-site-nav");
})();
