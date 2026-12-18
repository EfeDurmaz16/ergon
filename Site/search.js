// Search over the site's own pages. No network: the index is a file of this site, loaded the
// first time the box is used. Without JavaScript the box is not shown and the contents list
// on every page still works.
(function () {
  var form = document.querySelector(".search");
  if (!form) return;
  var input = form.querySelector("input");
  var list = form.querySelector("ul");
  var status = form.querySelector(".search-status");
  var loading = null;
  form.hidden = false;

  function load() {
    if (window.ERGON_SEARCH) return Promise.resolve();
    if (!loading) {
      loading = new Promise(function (resolve) {
        var script = document.createElement("script");
        script.src = "search-index.js";
        script.onload = resolve;
        script.onerror = resolve;
        document.head.appendChild(script);
      });
    }
    return loading;
  }

  // Every word must be in the entry. A word in the heading or page title counts for more.
  function find(query) {
    var words = query.toLowerCase().split(/\s+/).filter(Boolean);
    if (!words.length) return [];
    var hits = [];
    (window.ERGON_SEARCH || []).forEach(function (entry) {
      var head = (entry.h + " " + entry.t).toLowerCase();
      var body = entry.x.toLowerCase();
      var score = 0;
      for (var i = 0; i < words.length; i++) {
        if (head.indexOf(words[i]) >= 0) score += 3;
        else if (body.indexOf(words[i]) >= 0) score += 1;
        else return;
      }
      hits.push({ entry: entry, score: score });
    });
    hits.sort(function (a, b) { return b.score - a.score; });
    return hits.slice(0, 8).map(function (hit) { return hit.entry; });
  }

  function close() {
    list.hidden = true;
    input.setAttribute("aria-expanded", "false");
  }

  function show() {
    var query = input.value.trim();
    list.textContent = "";
    if (!query) { status.textContent = ""; return close(); }
    var hits = find(query);
    hits.forEach(function (entry) {
      var item = document.createElement("li");
      var link = document.createElement("a");
      var where = document.createElement("span");
      link.href = entry.u;
      link.textContent = entry.h;
      where.textContent = entry.t;
      link.appendChild(where);
      item.appendChild(link);
      list.appendChild(item);
    });
    if (!hits.length) {
      var none = document.createElement("li");
      none.className = "search-none";
      none.textContent = "Nothing found.";
      list.appendChild(none);
    }
    status.textContent = hits.length === 1 ? "1 result." : hits.length + " results.";
    list.hidden = false;
    input.setAttribute("aria-expanded", "true");
  }

  input.addEventListener("focus", load);
  input.addEventListener("input", function () { load().then(show); });
  form.addEventListener("submit", function (event) {
    event.preventDefault();
    var first = list.querySelector("a");
    if (first) window.location.href = first.href;
  });
  form.addEventListener("keydown", function (event) {
    if (event.key === "Escape") { close(); input.focus(); return; }
    if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
    var links = Array.prototype.slice.call(list.querySelectorAll("a"));
    if (!links.length) return;
    event.preventDefault();
    var at = links.indexOf(document.activeElement);
    var next = event.key === "ArrowDown" ? at + 1 : at - 1;
    if (next < 0) input.focus();
    else links[Math.min(next, links.length - 1)].focus();
  });
  document.addEventListener("click", function (event) {
    if (!form.contains(event.target)) close();
  });
})();
