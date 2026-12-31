(function () {
  if (window.__twilogVideo) return;
  window.__twilogVideo = true;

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
      var video = document.createElement("video");
      video.className = "twilog-player";
      video.controls = true;
      video.playsInline = true;
      video.setAttribute("playsinline", "");
      video.preload = "none";
      if (button.dataset.videoPoster) video.poster = button.dataset.videoPoster;
      video.src = button.dataset.videoSrc;
      button.replaceWith(video);
      var fallback = button.dataset.videoFallback;
      var played = video.play();
      if (played && typeof played.catch === "function") {
        played.catch(function () {
          if (!fallback || video.nextElementSibling) return;
          var link = document.createElement("a");
          link.href = fallback;
          link.className = "twilog-video-fallback";
          link.textContent = "動画を開く";
          video.after(link);
        });
      }
    },
    true
  );
})();
