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

  var tracking = false;
  var stopped = false;
  var touchArmed = false;
  var observer = null;
  var capTimer = 0;

  function fragmentId() {
    var raw = (location.hash || "").replace(/^#/, "");
    if (!raw) return "";
    try { return decodeURIComponent(raw); } catch (e) { return raw; }
  }

  function headingEl() {
    var id = fragmentId();
    if (!id) return null;
    return document.getElementById(id);
  }

  function selectDay(id) {
    var days = document.querySelectorAll("a.twilog-cal-day");
    days.forEach(function (day) {
      var href = (day.getAttribute("href") || "").replace(/^#/, "");
      var target = href;
      try { target = decodeURIComponent(href); } catch (e) {}
      var on = !!id && (target === id || href === id);
      day.classList.toggle("is-selected", on);
      if (on) day.setAttribute("aria-current", "date");
      else day.removeAttribute("aria-current");
    });
  }

  function align() {
    if (stopped) return;
    var node = headingEl();
    if (!node) return;
    selectDay(node.id);
    var gap = parseFloat(getComputedStyle(node).scrollMarginTop);
    if (!isFinite(gap)) gap = 0;
    var top = node.getBoundingClientRect().top;
    if (Math.abs(top - gap) <= 2) return;
    var y = top + window.scrollY - gap;
    if (y < 0) y = 0;
    window.scrollTo({ top: y, left: 0, behavior: "auto" });
  }

  function stop() {
    stopped = true;
    tracking = false;
    if (observer) observer.disconnect();
    observer = null;
    if (capTimer) clearTimeout(capTimer);
    capTimer = 0;
    document.documentElement.style.scrollBehavior = "";
  }

  function arm() {
    if (!headingEl()) return;
    stopped = false;
    tracking = true;
    touchArmed = false;
    document.documentElement.style.scrollBehavior = "auto";
    align();
    var root = document.querySelector(".twilog-timeline") || document.body;
    if (observer) observer.disconnect();
    if (window.ResizeObserver) {
      observer = new ResizeObserver(function () { align(); });
      observer.observe(root);
    }
    root.querySelectorAll("img").forEach(function (img) {
      if (img.complete || img.getAttribute("data-twilog-wait") === "1") return;
      img.setAttribute("data-twilog-wait", "1");
      img.addEventListener("load", align);
      img.addEventListener("error", align);
    });
    if (capTimer) clearTimeout(capTimer);
    capTimer = setTimeout(stop, 15000);
  }

  window.addEventListener("touchstart", function () { touchArmed = true; }, { passive: true });
  window.addEventListener("touchmove", function () { if (touchArmed && tracking) stop(); }, { passive: true });
  window.addEventListener("wheel", function () { if (tracking) stop(); }, { passive: true });
  window.addEventListener("keydown", function (event) {
    if (!tracking) return;
    if (event.key === "ArrowDown" || event.key === "ArrowUp" || event.key === "PageDown" || event.key === "PageUp" || event.key === "Home" || event.key === "End" || event.key === " ") stop();
  });
  document.addEventListener("click", function (event) {
    if (event.target.closest("[data-twilog-cal-open]")) setTimeout(function () { selectDay(fragmentId()); }, 0);
  }, true);

  window.addEventListener("hashchange", arm);
  window.addEventListener("pageshow", arm);
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", arm);
  else arm();
  window.addEventListener("load", function () { if (!stopped) align(); });
})();

