(function () {
  if (window.__twilogVideo) return;
  window.__twilogVideo = true;

  // Chromium still sends the page Referer for <video referrerpolicy>, and
  // video.twimg.com answers 403. The document policy has to be no-referrer
  // before src is set. The element attribute is also set for other browsers.
  function allowVideoFetch() {
    var current = document.querySelector('meta[name="referrer"]');
    if (current && current.content === "no-referrer") return;
    var meta = document.createElement("meta");
    meta.setAttribute("name", "referrer");
    meta.setAttribute("content", "no-referrer");
    document.head.appendChild(meta);
  }

  document.addEventListener(
    "click",
    function (event) {
      var button = event.target.closest("button.twilog-video[data-video-src]");
      if (!button) return;
      event.preventDefault();
      event.stopPropagation();
      document.querySelectorAll("video.twilog-player").forEach(function (playing) {
        playing.pause();
      });
      allowVideoFetch();
      var video = document.createElement("video");
      video.className = "twilog-player";
      video.controls = true;
      video.playsInline = true;
      video.setAttribute("playsinline", "");
      video.preload = "none";
      video.setAttribute("referrerpolicy", "no-referrer");
      video.referrerPolicy = "no-referrer";
      var fallback = button.dataset.videoFallback;
      var showFallback = function () {
        var next = video.nextElementSibling;
        if (!fallback || (next && next.classList && next.classList.contains("twilog-video-fallback"))) return;
        var link = document.createElement("a");
        link.href = fallback;
        link.className = "twilog-video-fallback";
        link.textContent = "動画を開く";
        video.after(link);
      };
      video.addEventListener("error", showFallback);
      if (button.dataset.videoPoster) video.poster = button.dataset.videoPoster;
      video.src = button.dataset.videoSrc;
      button.replaceWith(video);
      var played = video.play();
      if (played && typeof played.catch === "function") played.catch(showFallback);
    },
    true
  );
})();

(function () {
  if (window.__twilogHash) return;
  window.__twilogHash = true;
  var userMoved = false;
  function note() { userMoved = true; }
  window.addEventListener("wheel", note, { passive: true });
  window.addEventListener("touchmove", note, { passive: true });
  window.addEventListener("keydown", function (event) {
    if (event.key === "ArrowDown" || event.key === "ArrowUp" || event.key === "PageDown" || event.key === "PageUp" || event.key === " ") note();
  });

  function revealHash() {
    if (userMoved) return;
    var raw = (location.hash || "").replace(/^#/, "");
    if (!raw) return;
    var id = raw;
    try { id = decodeURIComponent(raw); } catch (e) {}
    var heading = document.getElementById(id) || document.getElementById(raw);
    if (!heading) return;
    var root = document.documentElement;
    var previous = root.style.scrollBehavior;
    root.style.scrollBehavior = "auto";
    heading.scrollIntoView({ block: "start" });
    root.style.scrollBehavior = previous;
  }

  function arm() {
    revealHash();
    setTimeout(revealHash, 250);
    setTimeout(revealHash, 900);
  }
  window.addEventListener("hashchange", function () {
    userMoved = false;
    revealHash();
  });
  if (document.readyState === "complete") arm();
  else window.addEventListener("load", arm);
})();
