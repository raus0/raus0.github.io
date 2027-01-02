# frozen_string_literal: true

require "date"

# Turn Twilog monthly posts into timeline cards at build time.
# The Markdown source is left untouched. Only slugs listed in
# site config `twilog_cards.only` are converted.
module TwilogCards
  TIME_RE = /\A\d{2}:\d{2}:\d{2}\z/
  DATE_RE = /\A#### (\d{4})年(\d{2})月(\d{2})日\((.)\)(\d+) tweets\z/
  IMAGE_RE = /\A!\[([^\]]*)\]\((https?:\/\/[^)\s]+)\)\s*\z/
  QUOTE_HEAD_RE = /\A(.+?)@([A-Za-z0-9_]+)（(.+?)）\z/
  RT_HEAD_RE = /\A(.+?)@([A-Za-z0-9_]+)\z/
  URL_RE = %r{https?://[^\s)>]+}
  STATUS_RE = %r{https?://(?:twitter\.com|x\.com)/([A-Za-z0-9_]+)/status/(\d+)(?:/video/\d+)?(?:\?[^\s)>]*)?}i
  YOUTUBE_RE = %r{https?://(?:www\.|m\.)?(?:youtube\.com/(?:watch\?|shorts/)|youtu\.be/)[^\s)>]+}i
  MD_LINK_RE = /\[([^\]]+)\]\((https?:\/\/[^)\s]+)\)/
  STAR_RE = /\A[*＊]+\z/
  RT_MARK = "リツイートしました"
  RT_DISPLAY = "ЯT"
  KRAMDOWN = { auto_ids: true, input: "GFM" }.freeze

  module_function

  def render(markdown, options = {})
    lines = markdown.to_s.gsub("\r\n", "\n").split("\n", -1)
    preamble = []
    blocks = []
    buffer = []
    date = nil
    seen_date = false

    flush_loose = lambda do
      return if buffer.all? { |line| line.strip.empty? || STAR_RE.match?(line.strip) }

      blocks << [:loose, buffer.dup, date]
      buffer = []
    end

    lines.each do |line|
      if (match = DATE_RE.match(line.strip))
        if seen_date
          flush_loose.call
        else
          preamble.concat(buffer)
          buffer = []
        end
        text = line.strip.sub(/\A####\s+/, "")
        date = {
          "text" => text,
          "iso" => format("%s-%s-%s", match[1], match[2], match[3]),
          "day" => match[3].to_i,
          "count" => match[5].to_i,
          "id" => heading_id(text)
        }
        blocks << [:date, date]
        seen_date = true
        next
      end

      unless seen_date
        preamble << line
        next
      end

      if TIME_RE.match?(line.strip)
        blocks << [:post, buffer.dup, line.strip, date]
        buffer = []
        next
      end

      buffer << line
    end

    if seen_date
      flush_loose.call
    else
      preamble.concat(buffer)
    end

    html = +""
    html << %(<link rel="stylesheet" href="#{escape_attr(options[:css])}">\n) if options[:css]
    html << %(<script src="#{escape_attr(options[:js])}" defer></script>\n) if options[:js]
    html << calendar_html(blocks, options) if options[:calendar]
    html << %(<div class="twilog-timeline">\n)
    body = +""
    blocks.each do |block|
      case block[0]
      when :date
        body << render_date(block[1])
      when :post
        body << render_post(block[1], block[2], block[3], options)
      when :loose
        body << render_loose(block[1], options)
      end
    end
    note = options[:metrics_note].to_s
    if !note.empty? && body.include?('class="twilog-count"')
      html << %(<p class="twilog-metrics-note">#{escape(note)}</p>\n)
    end
    html << body
    html << "</div>\n"
    html
  end

  def source_counts(markdown)
    lines = markdown.to_s.gsub("\r\n", "\n").split("\n")
    images = 0
    links = 0
    quotes = 0
    retweets = 0
    posts = 0
    in_quote = false
    lines.each do |line|
      stripped = line.strip
      posts += 1 if TIME_RE.match?(stripped)
      retweets += 1 if stripped == RT_MARK
      quote_line = stripped.start_with?(">")
      if quote_line
        quotes += 1 unless in_quote
        in_quote = true
        stripped = stripped.sub(/\A>\s?/, "")
      else
        in_quote = false
      end
      if (image = IMAGE_RE.match(stripped))
        images += 1
        stripped = stripped.sub(image[0], "")
      end
      links += link_count_for(stripped)
    end
    { posts: posts, images: images, links: links, quotes: quotes, retweets: retweets }
  end

  def html_counts(html)
    {
      posts: html.scan(/<article class="twilog-post"/).length,
      images: html.scan(/<img\b/).length,
      links: html.scan(/<a\b[^>]* href="https?:/).length,
      quotes: html.scan(/<blockquote class="twilog-quote"/).length,
      retweets: html.scan(/class="twilog-rt-label"/).length
    }
  end

  def verify!(markdown, html, stats, label)
    expected = source_counts(markdown)
    actual = html_counts(html)
    adjusted = {
      posts: expected[:posts],
      images: expected[:images] + stats[:added_images].to_i - stats[:skipped_images].to_i,
      links: expected[:links] - stats[:hidden_links].to_i + stats[:added_links].to_i,
      quotes: expected[:quotes] + stats[:added_quotes].to_i,
      retweets: expected[:retweets]
    }
    return { source: expected, html: actual } if adjusted == actual

    diffs = adjusted.keys.map { |key| "#{key}: expected #{adjusted[key]}, html #{actual[key]}" unless adjusted[key] == actual[key] }.compact
    raise Jekyll::Errors::FatalException, "Twilog count mismatch (#{label}): #{diffs.join('; ')}"
  end

  def index_text(markdown)
    timeline_source(markdown).map do |line|
      text = line.strip.sub(/\A#+\s*/, "").sub(/\A>\s?/, "")
      text = text.sub(IMAGE_RE, "")
      text = text.gsub(MD_LINK_RE) { "#{Regexp.last_match(1)} #{Regexp.last_match(2)}" }
      text.strip
    end.reject(&:empty?).join(" ")
  end

  def excerpt_text(markdown, title)
    count = source_counts(markdown)[:posts]
    "#{month_label(markdown, title)}分のTwilogアーカイブ（#{count}件）"
  end

  def month_label(markdown, title)
    label = title.to_s.strip
    return label if label.match?(/\A\d{4}年\d{1,2}月\z/)

    if (match = markdown.to_s.match(/#### (\d{4})年(\d{2})月/))
      return format("%s年%d月", match[1], match[2].to_i)
    end

    "Twilog"
  end

  def timeline_source(markdown)
    lines = markdown.to_s.gsub("\r\n", "\n").split("\n")
    start = lines.index { |line| DATE_RE.match?(line.strip) }
    start ? lines[start..] : []
  end

  def render_preamble(lines)
    text = lines.join("\n").strip
    return "" if text.empty?

    Kramdown::Document.new(text, KRAMDOWN).to_html
  end

  def render_date(date)
    id = date["id"] || heading_id(date["text"])
    %(<h4 id="#{escape_attr(id)}">#{escape(date["text"])}</h4>\n)
  end

  def timeline_img(src, alt, _lazy = nil)
    # Chirpy's default layout runs refactor-content, which already adds
    # loading="lazy" to every content image. Emitting it here duplicates it.
    %(<img src="#{escape_attr(src)}" alt="#{escape_attr(alt)}">)
  end

  def shift_month(year, month, delta)
    return [0, 0] if year < 2000 || month < 1

    index = year * 12 + (month - 1) + delta
    [index / 12, (index % 12) + 1]
  end

  def month_post_url(site, year, month)
    return "" if year < 2000 || month < 1

    slug = format("twilog%02d%02d", year % 100, month)
    doc = site.posts.docs.find { |item| item.data["slug"].to_s == slug }
    doc ? doc.url.to_s : ""
  end

  def calendar_nav(url, label, glyph)
    if url.to_s.empty?
      %(<span class="twilog-cal-nav is-disabled" aria-hidden="true">#{glyph}</span>)
    else
      %(<a class="twilog-cal-nav" href="#{escape_attr(url)}" aria-label="#{escape_attr(label)}">#{glyph}</a>)
    end
  end

  def calendar_html(blocks, options)
    year = options[:cal_year].to_i
    month = options[:cal_month].to_i
    return "" if year < 2000 || month < 1

    days = {}
    blocks.each do |block|
      next unless block[0] == :date

      date = block[1]
      days[date["day"]] ||= date
    end
    offset = (Date.new(year, month, 1).wday + 6) % 7
    last = Date.new(year, month, -1).day
    label = format("%d年%d月", year, month)
    cells = +""
    [%w[月], %w[火], %w[水], %w[木], %w[金], %w[土 is-sat], %w[日 is-sun]].each do |name, kind|
      cells << %(<span class="twilog-cal-wd#{kind ? " #{kind}" : ""}">#{name}</span>)
    end
    offset.times { cells << '<span class="twilog-cal-pad"></span>' }
    (1..last).each do |day|
      date = Date.new(year, month, day)
      weekend = date.wday == 6 ? " is-sat" : (date.wday.zero? ? " is-sun" : "")
      info = days[day]
      if info
        cells << %(<a class="twilog-cal-day#{weekend}" href="##{escape_attr(info["id"])}"><span class="twilog-cal-num">#{day}</span><small class="twilog-cal-count">#{info["count"].to_i}</small></a>)
      else
        cells << %(<span class="twilog-cal-day is-empty#{weekend}"><span class="twilog-cal-num">#{day}</span></span>)
      end
    end
    prev = calendar_nav(options[:cal_prev], "前の月", "‹")
    nxt = calendar_nav(options[:cal_next], "次の月", "›")
    <<~HTML
      <div class="twilog-cal-slot" data-twilog-cal-slot>
        <button type="button" class="twilog-cal-open" data-twilog-cal-open aria-expanded="false">日付を選ぶ</button>
        <nav class="twilog-cal" data-twilog-cal aria-label="#{escape_attr(label)}の日付">
          <div class="twilog-cal-bar">#{prev}<span class="twilog-cal-title">#{escape(label)}</span>#{nxt}</div>
          <div class="twilog-cal-grid">#{cells}</div>
        </nav>
      </div>
      <button type="button" class="twilog-cal-fab" data-twilog-cal-open aria-expanded="false">日付</button>
      <script>
      (function () {
        var slot = document.querySelector("[data-twilog-cal-slot]");
        if (!slot || slot.getAttribute("data-ready") === "1") return;
        slot.setAttribute("data-ready", "1");
        var cal = slot.querySelector("[data-twilog-cal]");
        var desktop = window.matchMedia("(min-width: 1200px)");
        function buttons() {
          return document.querySelectorAll("[data-twilog-cal-open]");
        }
        function place() {
          var panel = document.getElementById("panel-wrapper");
          if (desktop.matches && panel) {
            cal.style.bottom = "";
            cal.style.maxHeight = "";
            if (cal.parentElement !== panel) panel.insertBefore(cal, panel.firstChild);
            cal.classList.add("is-docked");
            cal.classList.remove("is-open");
            var toc = document.getElementById("toc-wrapper");
            if (toc) toc.hidden = true;
            buttons().forEach(function (button) { button.hidden = true; });
          } else if (!cal.classList.contains("is-open")) {
            if (cal.parentElement !== slot) slot.appendChild(cal);
            cal.classList.remove("is-docked");
            buttons().forEach(function (button) { button.hidden = false; });
          }
        }
        function fitSheet() {
          if (!cal.classList.contains("is-open")) return;
          var vv = window.visualViewport;
          var height = vv ? vv.height : window.innerHeight;
          var offsetTop = vv ? vv.offsetTop : 0;
          var hiddenBelow = window.innerHeight - (offsetTop + height);
          if (hiddenBelow < 0) hiddenBelow = 0;
          var bottomPx = 72 + hiddenBelow;
          cal.style.bottom = bottomPx + "px";
          var maxH = height - bottomPx - 12;
          if (maxH < 180) maxH = 180;
          cal.style.maxHeight = maxH + "px";
        }
        function setOpen(open) {
          if (desktop.matches) return;
          if (open) {
            document.body.appendChild(cal);
            cal.classList.add("is-open");
            cal.classList.remove("is-docked");
            var grid = cal.querySelector(".twilog-cal-grid");
            if (grid) grid.scrollTop = 0;
            fitSheet();
          } else {
            cal.classList.remove("is-open");
            cal.style.bottom = "";
            cal.style.maxHeight = "";
            if (cal.parentElement !== slot) slot.appendChild(cal);
          }
          buttons().forEach(function (button) {
            button.setAttribute("aria-expanded", open ? "true" : "false");
          });
        }
        document.addEventListener("click", function (event) {
          var button = event.target.closest("[data-twilog-cal-open]");
          if (!button) return;
          event.preventDefault();
          event.stopPropagation();
          setOpen(!cal.classList.contains("is-open"));
        }, true);
        cal.addEventListener("click", function (event) {
          var day = event.target.closest("a.twilog-cal-day");
          if (!day) return;
          event.preventDefault();
          var id = decodeURIComponent(day.getAttribute("href").replace(/^#/, ""));
          var heading = document.getElementById(id);
          setOpen(false);
          if (!heading) return;
          var root = document.documentElement;
          var previous = root.style.scrollBehavior;
          root.style.scrollBehavior = "auto";
          heading.scrollIntoView({ block: "start" });
          root.style.scrollBehavior = previous;
          if (history.replaceState) history.replaceState(null, "", "#" + id);
          markSelected();
        });
        function markSelected() {
          var raw = (location.hash || "").replace(/^#/, "");
          var id = raw;
          try { id = decodeURIComponent(raw); } catch (e) {}
          cal.querySelectorAll("a.twilog-cal-day").forEach(function (day) {
            var href = (day.getAttribute("href") || "").replace(/^#/, "");
            var target = href;
            try { target = decodeURIComponent(href); } catch (e) {}
            var on = id !== "" && (target === id || href === id || target === raw);
            day.classList.toggle("is-selected", on);
            if (on) day.setAttribute("aria-current", "date");
            else day.removeAttribute("aria-current");
          });
        }
        window.addEventListener("hashchange", markSelected);
        markSelected();
        document.addEventListener("keydown", function (event) {
          if (event.key === "Escape") setOpen(false);
        });
        if (window.visualViewport) {
          window.visualViewport.addEventListener("resize", fitSheet);
          window.visualViewport.addEventListener("scroll", fitSheet);
        }
        window.addEventListener("resize", fitSheet);
        if (typeof desktop.addEventListener === "function") desktop.addEventListener("change", place);
        if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", place);
        else place();
      })();
      </script>
    HTML
  end

  def render_post(lines, time, date, options)
    lines = lines.drop_while { |line| line.strip.empty? || STAR_RE.match?(line.strip) }
    nonblank = lines.map(&:strip).reject(&:empty?)
    if nonblank.first == RT_MARK
      head = nonblank[1]
      match = head && RT_HEAD_RE.match(head)
      if match && nonblank.length >= 2
        body = strip_leading_blanks(drop_nonblank(lines, 2))
        source_date = self_source_date(body, match[2])
        return article("rt", options, date, time, body, name: "", handle: match[2], label: true, source_date: source_date)
      end
    end

    if nonblank.first == RT_MARK
      return article_raw(lines, date, time, options)
    end

    article("post", options, date, time, lines, name: options[:name], handle: options[:handle], avatar: options[:avatar])
  end

  def render_loose(lines, options)
    render_blocks(group_blocks(lines), quote_context(lines, options))
  end

  def article(kind, options, date, time, lines, name:, handle:, avatar: nil, label: false, source_date: nil)
    info = reply_record(date, time, options)
    repost = kind == "post" ? repost_of(info) : nil
    classes = +"twilog-post"
    reply = nil
    note = ""
    mention = ""
    parent = reply_parent(info)
    if !parent.empty? && parent == options[:previous_id].to_s
      reply = "true"
    elsif !parent.empty?
      note = reply_note(info)
      mention = info["reply_to"].to_s
    end
    html = +%(<article class="#{classes}" data-kind="#{kind}")
    html << %( data-reply="true") if reply
    html << %( data-repost="true") if repost
    html << ">\n"
    html << %(<div class="twilog-main">\n)
    html << %(<p class="twilog-rt-label">#{escape(RT_DISPLAY)}</p>\n) if label
    if repost
      html << %(<p class="twilog-self-label">#{escape(RT_DISPLAY)}</p>\n)
      html << render_identity("", repost["handle"], repost["date"])
    end
    html << render_identity(name, handle, source_date) if kind == "rt"
    html << clock_markup(date, time)
    html << note
    options[:current_id] = info && info["id"].to_s
    html << %(<div class="twilog-body">\n)
    html << render_blocks(group_blocks(lines), quote_context(lines, options, mention: mention))
    html << "</div>\n"
    html << metrics_markup(info && info["id"], options)
    html << "</div>\n</article>\n"
    options[:previous_id] = info && info["id"].to_s
    html
  end

  def article_raw(lines, date, time, options)
    info = reply_record(date, time, options)
    html = +%(<article class="twilog-post" data-kind="raw">\n<div class="twilog-main">\n)
    html << clock_markup(date, time)
    options[:current_id] = info && info["id"].to_s
    html << %(<div class="twilog-body">\n)
    html << render_blocks(group_blocks(lines), quote_context(lines, options))
    html << "</div>\n"
    html << metrics_markup(info && info["id"], options)
    html << "</div>\n</article>\n"
    options[:previous_id] = info && info["id"].to_s
    html
  end

  def reply_record(date, time, options)
    return nil unless date && time

    (options[:replies_by_time] || {})["#{date["iso"]}T#{time}"]
  end

  def reply_parent(info)
    return "" unless info.is_a?(Hash) && info["self"] && info["status"] == "ok" && !info["repost"]

    info["reply_to_status"].to_s
  end

  def repost_of(info)
    return nil unless info.is_a?(Hash) && info["repost"].is_a?(Hash)

    info["repost"]
  end

  def reply_note(info)
    handle = info["reply_to"].to_s
    date = info["reply_to_date"].to_s
    date = snowflake_date(info["reply_to_status"]) if date.empty?
    html = +%(<p class="twilog-reply-to">返信先 @#{escape(handle)})
    html << %( · #{date_markup(date, handle, "reply")}) unless date.empty?
    html << "</p>\n"
    html
  end

  def render_identity(name, handle, source_date = nil)
    html = +%(<header class="twilog-head">)
    html << %(<span class="twilog-name">#{escape(name)}</span>) unless name.to_s.empty?
    html << %(<span class="twilog-handle">@#{escape(handle)}</span>) unless handle.to_s.empty?
    unless source_date.to_s.empty?
      html << %(<span class="twilog-dot" aria-hidden="true">·</span>)
      html << %(<span class="twilog-quote-date">#{date_markup(source_date, handle, "repost")}</span>)
    end
    html << "</header>\n"
    html
  end

  OWN_HANDLES = %w[rauszero raus9 rausfive].freeze
  JP_DATE_RE = /\A(\d{4})年(\d{1,2})月(\d{1,2})日(?:\([^)]{1,12}\))?\z/

  def own_handle?(handle)
    OWN_HANDLES.any? { |item| item.casecmp(handle.to_s).zero? }
  end

  def day_index
    @day_index ||= {}
  end

  def day_index=(index)
    @day_index = index
  end

  def link_stats
    @link_stats ||= Hash.new(0)
  end

  def reset_link_stats
    @link_stats = Hash.new(0)
  end

  def parse_jp_date(text)
    match = JP_DATE_RE.match(text.to_s.strip)
    return nil unless match

    Date.new(match[1].to_i, match[2].to_i, match[3].to_i)
  rescue ArgumentError
    nil
  end

  def day_target(date_text)
    date = parse_jp_date(date_text)
    return nil unless date

    day_index[date.strftime("%Y-%m-%d")]
  end

  # Own posts only. Other accounts stay plain text, with no outbound link.
  # A missing month page or date heading also stays plain text.
  def date_markup(date_text, handle, kind)
    text = date_text.to_s.strip
    escaped = escape(text)
    return escaped if text.empty? || !own_handle?(handle)
    unless parse_jp_date(text)
      link_stats["#{kind}_unparsed"] += 1
      return escaped
    end

    target = day_target(text)
    if target && !target["url"].to_s.empty? && !target["id"].to_s.empty? && target["id"] != "section"
      link_stats["#{kind}_linked"] += 1
      href = "#{target["url"]}##{target["id"]}"
      %(<a class="twilog-day-link" href="#{escape_attr(href)}">#{escaped}</a>)
    else
      link_stats["#{kind}_missing"] += 1
      escaped
    end
  end

  def self_source_date(lines, handle)
    return nil unless OWN_HANDLES.any? { |item| item.casecmp(handle.to_s).zero? }

    lines.each do |line|
      line.to_s.scan(STATUS_RE) do
        next unless Regexp.last_match(1).casecmp(handle.to_s).zero?

        return snowflake_date(Regexp.last_match(2))
      end
    end
    lines.each do |line|
      match = line.to_s.match(/（(\d{4}年\d{1,2}月\d{1,2}日)）/)
      return match[1] if match
    end
    nil
  end

  def snowflake_date(id)
    millis = (id.to_i >> 22) + 1_288_834_974_657
    time = Time.at(millis / 1000.0).getlocal("+09:00")
    format("%d年%d月%d日", time.year, time.month, time.day)
  end

  def clock_markup(date, time)
    %(<time class="twilog-clock" datetime="#{escape_attr(datetime_value(date, time))}">#{escape(time.to_s)}</time>\n)
  end

  def group_blocks(lines)
    blocks = []
    paragraph = []
    index = 0
    while index < lines.length
      line = lines[index]
      if line.strip.empty?
        blocks << [:p, paragraph] unless paragraph.empty?
        paragraph = []
        index += 1
        next
      end
      if line.strip.start_with?(">")
        blocks << [:p, paragraph] unless paragraph.empty?
        paragraph = []
        quote = []
        while index < lines.length && lines[index].strip.start_with?(">")
          quote << lines[index].strip.sub(/\A>\s?/, "")
          index += 1
        end
        blocks << [:quote, quote]
        next
      end
      if IMAGE_RE.match?(line.strip)
        blocks << [:p, paragraph] unless paragraph.empty?
        paragraph = []
        images = []
        while index < lines.length
          current = lines[index].strip
          if current.empty?
            lookahead = index + 1
            lookahead += 1 while lookahead < lines.length && lines[lookahead].strip.empty?
            break if lookahead >= lines.length || !IMAGE_RE.match?(lines[lookahead].strip)

            index = lookahead
            next
          end
          break unless IMAGE_RE.match?(current)

          images << IMAGE_RE.match(current)
          index += 1
        end
        blocks << [:images, images]
        next
      end
      if line.strip == RT_MARK
        blocks << [:p, paragraph] unless paragraph.empty?
        paragraph = []
        blocks << [:rt]
        index += 1
        next
      end
      paragraph << line.strip
      index += 1
    end
    blocks << [:p, paragraph] unless paragraph.empty?
    blocks
  end

  def render_blocks(blocks, ctx)
    blocks.map { |block| render_block(block, ctx) }.join
  end

  def render_block(block, ctx)
    case block[0]
    when :p
      render_paragraph(block[1], ctx)
    when :images
      imgs = []
      matches = video_thumb_matches(block[1], ctx)
      multi = matches.length >= 2 || video_entries(ctx[:pending_video], ctx).length >= 2
      used = {}
      block[1].each_with_index do |match, index|
        key = image_key(match[2])
        if ctx[:card_images][key] || ctx[:shown_images][key]
          ctx[:stats][:skipped_images] += 1
          next
        end
        ctx[:shown_images][key] = true
        alt = match[1].empty? ? "画像" : match[1]
        img = timeline_img(match[2], alt, ctx[:lazy])
        hit = matches[index]
        video = ctx[:pending_video]
        if hit && !used[video_use_key(hit)]
          used[video_use_key(hit)] = true
          link = hit["fallback"].to_s
          link = video.to_s if link.empty?
          imgs << video_control(link, img, ctx, match[2], hit)
        elsif video && !ctx[:video_linked] && match[2] =~ /video_thumb|amplify_video_thumb/ && !primary_video_used?(matches, video)
          ctx[:video_linked] = true
          imgs << video_control(video, img, ctx, match[2])
        else
          imgs << img
        end
      end
      ctx[:pending_video] = nil
      ctx[:video_linked] = false
      imgs.empty? ? "" : %(<div class="twilog-media" data-count="#{imgs.length}">#{imgs.join}</div>\n)
    when :quote
      render_quote(block[1], ctx)
    when :rt
      %(<p class="twilog-rt-label">#{escape(RT_DISPLAY)}</p>\n)
    else
      ""
    end
  end

  def render_paragraph(lines, ctx)
    cards = []
    embeds = []
    kept = []
    lines.each do |line|
      text = rewrite_line(line, ctx, cards, embeds).strip
      kept << text unless text.empty?
    end
    fresh = cards.uniq.reject { |id| ctx[:emitted][id] || ctx[:covered][id] }
    if !ctx[:in_quote] && ctx[:mention_pending]
      ctx[:mention_pending] = false
      kept = strip_reply_mention(kept, ctx[:reply_mention])
    end
    if !ctx[:in_quote] && (ctx[:suppress_body] || duplicate_body?(kept, fresh, ctx))
      shown = ctx[:shown_url_keys] || {}
      remain = []
      extra_hidden = 0
      kept.each do |line|
        urls = scan_urls(line)
        unmatched = urls.reject { |url| shown[url_key(url)] }
        extra_hidden += link_count_for(line) - unmatched.length
        remain << unmatched.join(" ") unless unmatched.empty?
      end
      ctx[:stats][:hidden_links] += extra_hidden
      kept = remain
    end
    html = +""
    html << %(<p>#{kept.map { |line| inline(line) }.join("<br>\n")}</p>\n) unless kept.empty?
    cards.uniq.each do |id|
      next if ctx[:emitted][id] || ctx[:covered][id]

      record = ctx[:catalog][id]
      next unless record && record["status"] == "ok"

      ctx[:emitted][id] = true
      html << render_external_quote(record, ctx)
    end
    embeds.uniq.each do |id|
      key = "yt:#{id}"
      next if ctx[:emitted][key]

      record = (ctx[:embeds]["youtube"] || {})[id]
      next unless record && record["status"] == "ok"

      ctx[:emitted][key] = true
      html << render_youtube(record, ctx)
    end
    Array(ctx[:pending_links]).uniq { |item| item["url"] }.each do |record|
      key = "link:#{record["url"]}"
      next if ctx[:emitted][key]

      ctx[:emitted][key] = true
      html << render_link_card(record, ctx)
    end
    ctx[:pending_links] = []
    html
  end

  def render_quote(lines, ctx)
    content = lines.dup
    while content.first && content.first.strip.empty?
      content.shift
    end
    head = content[0] && QUOTE_HEAD_RE.match(content[0].strip)
    body = head ? content.drop(1) : content
    html = +%(<blockquote class="twilog-quote">\n)
    if head
      html << %(<header class="twilog-head">)
      html << %(<span class="twilog-handle">@#{escape(head[2])}</span>)
      html << %(<span class="twilog-dot" aria-hidden="true">·</span>)
      html << %(<span class="twilog-quote-date">#{date_markup(head[3], head[2], "quote")}</span></header>\n)
    end
    previous = ctx[:in_quote]
    previous_image = ctx[:quote_has_image]
    ctx[:in_quote] = true
    ctx[:quote_has_image] = body.any? { |line| IMAGE_RE.match?(line.to_s.strip) }
    html << render_blocks(group_blocks(body), ctx)
    ctx[:in_quote] = previous
    ctx[:quote_has_image] = previous_image
    html << "</blockquote>\n"
    html
  end

  def render_external_quote(record, ctx)
    stats = ctx[:stats]
    stats[:added_quotes] += 1
    html = +%(<blockquote class="twilog-quote">\n)
    html << %(<header class="twilog-head">)
    html << %(<span class="twilog-handle">@#{escape(record["handle"])}</span>)
    html << %(<span class="twilog-dot" aria-hidden="true">·</span>)
    html << %(<span class="twilog-quote-date">#{date_markup(record["date"], record["handle"], "quote")}</span>) unless record["date"].to_s.empty?
    html << "</header>\n"
    text = without_status_urls(record["text"].to_s)
    youtube_ids = []
    text = text.gsub(YOUTUBE_RE) do |url|
      yid = youtube_id(url)
      embed = (ctx[:embeds]["youtube"] || {})[yid]
      if yid && embed && embed["status"] == "ok"
        youtube_ids << yid
        ""
      else
        url
      end
    end
    text = text.gsub(URL_RE) do |url|
      clean = url.sub(/[.,;:]+$/, "")
      link = link_record(ctx, clean)
      if link
        (ctx[:pending_links] ||= []) << link
        ""
      else
        url
      end
    end
    text = text.strip
    unless text.empty?
      html << %(<p>#{plain_inline(text)}</p>\n)
      stats[:added_links] += link_count_for(text)
    end
    media = []
    Array(record["images"]).each do |src|
      next if src.to_s.empty?

      media << timeline_img(src, "画像", ctx[:lazy])
      stats[:added_images] += 1
      ctx[:card_images][image_key(src)] = true
    end
    video = record["video"]
    if video.is_a?(Hash) && !video["thumbnail"].to_s.empty?
      thumb = video["thumbnail"].to_s
      img = timeline_img(thumb, "動画", ctx[:lazy])
      media << video_control(video["url"].to_s, img, ctx, thumb)
      stats[:added_images] += 1
      ctx[:card_images][image_key(thumb)] = true
    end
    html << %(<div class="twilog-media" data-count="#{media.length}">#{media.join}</div>\n) unless media.empty?
    youtube_ids.uniq.each do |yid|
      key = "yt:#{yid}"
      next if ctx[:emitted][key]

      embed = (ctx[:embeds]["youtube"] || {})[yid]
      next unless embed && embed["status"] == "ok"

      ctx[:emitted][key] = true
      html << render_youtube(embed, ctx)
    end
    html << metrics_markup(record["id"], { metrics: ctx[:metrics], metrics_note: ctx[:metrics_note] }) unless same_metrics_tweet?(record["id"], ctx)
    html << "</blockquote>\n"
    html
  end

  def render_youtube(record, ctx)
    stats = ctx[:stats]
    title = record["title"].to_s
    url = record["url"]
    hide_thumb = youtube_thumb_hidden?(record, ctx)
    html = +%(<figure class="twilog-embed">\n)
    unless hide_thumb || record["thumbnail"].to_s.empty?
      html << %(<a href="#{escape_attr(url)}">)
      html << timeline_img(record["thumbnail"], title.empty? ? "YouTube" : title, ctx[:lazy])
      html << "</a>\n"
      stats[:added_images] += 1
      stats[:added_links] += 1
    end
    unless title.empty?
      html << %(<a class="twilog-embed-title" href="#{escape_attr(url)}">#{escape(title)}</a>\n)
      stats[:added_links] += 1
    end
    html << "</figure>\n"
    html
  end

  def render_link_card(record, ctx)
    stats = ctx[:stats]
    title = record["title"].to_s
    url = record["url"]
    thumb = record["thumbnail"].to_s
    html = +%(<figure class="twilog-embed">\n)
    unless thumb.empty?
      html << %(<a href="#{escape_attr(url)}">#{timeline_img(thumb, title, ctx[:lazy])}</a>\n)
      stats[:added_images] += 1
      stats[:added_links] += 1
    end
    html << %(<a class="twilog-embed-title" href="#{escape_attr(url)}">#{escape(title)}</a>\n)
    stats[:added_links] += 1
    html << "</figure>\n"
    html
  end

  def rewrite_line(line, ctx, cards, embeds)
    masked = []
    working = line.gsub(MD_LINK_RE) do
      url = Regexp.last_match(2)
      if drop_url?(url, ctx, cards, embeds)
        ""
      else
        masked << Regexp.last_match(0)
        "\u0000MDL#{masked.length - 1}\u0000"
      end
    end
    working = working.gsub(STATUS_RE) do
      drop_url?(Regexp.last_match(0), ctx, cards, embeds) ? "" : Regexp.last_match(0)
    end
    working = working.gsub(YOUTUBE_RE) do
      drop_url?(Regexp.last_match(0), ctx, cards, embeds) ? "" : Regexp.last_match(0)
    end
    working = working.gsub(URL_RE) do
      raw = Regexp.last_match(0)
      clean = raw.sub(/[.,;:]+$/, "")
      if link_record(ctx, clean)
        ctx[:stats][:hidden_links] += 1
        (ctx[:pending_links] ||= []) << link_record(ctx, clean)
        raw[clean.length..]
      else
        raw
      end
    end
    working = working.gsub(/\u0000MDL(\d+)\u0000/) { masked[Regexp.last_match(1).to_i] }
    working.gsub(/[ \t]{2,}/, " ")
  end

  def drop_url?(url, ctx, cards, embeds)
    if (id = status_id(url))
      return consume_status_url(url, id, ctx, cards)
    end
    if (id = youtube_id(url))
      return consume_youtube(id, ctx, embeds)
    end
    if (record = link_record(ctx, url))
      ctx[:stats][:hidden_links] += 1
      (ctx[:pending_links] ||= []) << record
      return true
    end
    false
  end

  def consume_status_url(url, id, ctx, cards)
    match = STATUS_RE.match(url.to_s)
    return false unless match

    handle = match[1]
    video = url.to_s.include?("/video/")
    record = ctx[:catalog][id]
    if record && record["status"] == "ok" && !ctx[:covered][id] && !own_media?(handle, video, ctx)
      ctx[:stats][:hidden_links] += 1
      cards << id
      return true
    end
    return false unless ctx[:covered][id] || own_media?(handle, video, ctx)

    ctx[:stats][:hidden_links] += 1
    ctx[:pending_video] = url if video
    true
  end

  def own_media?(handle, video, ctx)
    own = handle.to_s.casecmp("rauszero").zero?
    if ctx[:in_quote]
      own || (video && ctx[:quote_has_image])
    else
      own && video && ctx[:has_image]
    end
  end

  def consume_youtube(id, ctx, embeds)
    record = (ctx[:embeds]["youtube"] || {})[id]
    return false unless record && record["status"] == "ok"

    ctx[:stats][:hidden_links] += 1
    embeds << id
    true
  end

  def youtube_id(url)
    url.to_s[/(?:[?&]v=|youtu\.be\/|shorts\/)([A-Za-z0-9_-]{11})/, 1]
  end

  def strip_status_display(line, ctx)
    working = line.gsub(MD_LINK_RE) do
      status_id(Regexp.last_match(2)) ? (ctx[:stats][:hidden_links] += 1) && "" : Regexp.last_match(0)
    end
    working = working.gsub(STATUS_RE) do
      ctx[:stats][:hidden_links] += 1
      ""
    end
    working.gsub(/[ \t]{2,}/, " ")
  end

  def without_status_urls(text)
    text.gsub(MD_LINK_RE) { status_id(Regexp.last_match(2)) ? "" : Regexp.last_match(0) }
        .gsub(STATUS_RE, "")
        .gsub(/[ \t]{2,}/, " ")
  end

  def strip_quoted_status(line, ctx, cards)
    masked = []
    working = line.gsub(MD_LINK_RE) do
      url = Regexp.last_match(2)
      id = status_id(url)
      if id && consume_status(id, ctx, cards)
        ""
      else
        masked << Regexp.last_match(0)
        "\u0000MDL#{masked.length - 1}\u0000"
      end
    end
    working = working.gsub(STATUS_RE) do
      id = Regexp.last_match(2)
      consume_status(id, ctx, cards) ? "" : Regexp.last_match(0)
    end
    working = working.gsub(/\u0000MDL(\d+)\u0000/) { masked[Regexp.last_match(1).to_i] }
    working.gsub(/[ \t]{2,}/, " ")
  end

  def consume_status(id, ctx, cards)
    record = ctx[:catalog][id]
    card = record && record["status"] == "ok" && !ctx[:covered][id]
    return false unless card || ctx[:covered][id]

    ctx[:stats][:hidden_links] += 1
    cards << id if card
    true
  end

  def status_id(url)
    match = STATUS_RE.match(url.to_s)
    match && match[2]
  end

  def link_record(ctx, url)
    links = (ctx[:embeds] || {})["links"] || {}
    record = links[url.to_s] || links[url.to_s.sub(/[.,;:]+$/, "")]
    return nil unless record && record["status"] == "ok" && !record["title"].to_s.empty?

    record
  end

  def duplicate_body?(kept, card_ids, ctx)
    body = comparable_text(kept.join("\n"))
    return false if body.empty?

    card_ids.any? do |id|
      record = ctx[:catalog][id]
      next false unless record && record["status"] == "ok"

      comparable_text(record["text"]) == body
    end
  end

  def body_matches_card?(lines, catalog)
    body = []
    ids = []
    lines.each do |line|
      stripped = line.strip
      quoted = stripped.start_with?(">")
      stripped = stripped.sub(/\A>\s?/, "") if quoted
      stripped.scan(STATUS_RE) { ids << Regexp.last_match(2) }
      next if quoted || stripped.empty? || IMAGE_RE.match?(stripped) || stripped == RT_MARK || STAR_RE.match?(stripped)

      body << stripped
    end
    text = comparable_text(body.join("\n"))
    return false if text.empty?

    ids.uniq.any? do |id|
      record = catalog[id]
      record && record["status"] == "ok" && comparable_text(record["text"]) == text
    end
  end

  def strip_reply_mention(lines, handle)
    return lines if handle.to_s.empty? || lines.empty?

    lines = lines.dup
    lines[0] = lines[0].sub(/\A@#{Regexp.escape(handle)}[[:space:]]*/, "")
    lines[0].empty? ? lines.drop(1) : lines
  end

  def url_key(url)
    return "status:#{status_id(url)}" if status_id(url)

    url.to_s.sub(/[.,;:)]+$/, "").sub(/\?.*$/, "").sub(%r{\Ahttps?://(?:www\.)?}i, "").downcase
  end

  def shown_url_keys(lines, catalog)
    shown = {}
    lines.each do |line|
      line.to_s.scan(STATUS_RE) do
        id = Regexp.last_match(2)
        record = catalog[id]
        next unless record && record["status"] == "ok"

        shown["status:#{id}"] = true
        scan_urls(record["text"].to_s).each { |url| shown[url_key(url)] = true }
      end
    end
    shown
  end

  def comparable_text(text)
    without_status_urls(text.to_s).gsub(URL_RE, "").gsub(/[[:space:]]+/, "")
  end

  def image_key(url)
    url.to_s.sub(/\?.*$/, "")
  end

  def youtube_thumb_hidden?(record, ctx)
    dupes = Array((ctx[:embeds]["youtube_dupes"] || {})[record["id"]])
    dupes.any? { |url| ctx[:post_images][image_key(url)] || ctx[:card_images][image_key(url)] }
  end

  def same_metrics_tweet?(quote_id, ctx)
    post_id = ctx[:post_id].to_s
    quote_id = quote_id.to_s
    return false if quote_id.empty? || post_id.empty?
    return true if quote_id == post_id

    resolved = (ctx[:metrics] || {}).dig(post_id, "resolved_id").to_s
    !resolved.empty? && resolved == quote_id
  end

  def video_control(fallback, thumb_html, ctx, poster, entry = nil)
    direct = fallback.to_s
    mp4 = ""
    link = direct
    if entry.is_a?(Hash) && !entry["mp4"].to_s.empty?
      mp4 = entry["mp4"].to_s
      link = entry["fallback"].to_s
      link = direct if link.empty?
    elsif direct.include?(".mp4")
      mp4 = direct
    else
      record = (ctx[:videos] || {})[status_id(direct).to_s]
      if record.is_a?(Hash) && record["status"] == "ok" && !record["mp4"].to_s.empty?
        mp4 = record["mp4"].to_s
        link = record["fallback"].to_s
        link = direct if link.empty?
      end
    end
    if mp4.empty?
      ctx[:stats][:added_links] += 1
      return %(<a class="twilog-video" href="#{escape_attr(direct)}">#{thumb_html}</a>)
    end

    poster_attr = poster.to_s.empty? ? "" : %( data-video-poster="#{escape_attr(poster)}")
    still = %(<a href="#{escape_attr(link)}">#{thumb_html}</a>)
    ctx[:stats][:added_links] += 1
    %(<button type="button" class="twilog-video" aria-label="動画を再生" data-video-src="#{escape_attr(mp4)}" data-video-fallback="#{escape_attr(link)}"#{poster_attr}><span class="twilog-play" aria-hidden="true"></span>#{still}</button>)
  end

  def metrics_markup(id, options)
    data = (options[:metrics] || {})[id.to_s]
    return "" unless data.is_a?(Hash) && data["status"] == "ok"
    return "" if [data["replies"], data["retweets"], data["likes"], data["bookmarks"]].any?(&:nil?)

    title = options[:metrics_note].to_s
    rows = [
      ["リプライ", data["replies"], icon("M21 11.5a8.4 8.4 0 0 1-.9 3.8 8.5 8.5 0 0 1-7.6 4.7 8.4 8.4 0 0 1-3.8-.9L3 21l1.9-5.7a8.4 8.4 0 0 1-.9-3.8 8.5 8.5 0 0 1 4.7-7.6 8.4 8.4 0 0 1 3.8-.9h.5a8.5 8.5 0 0 1 8 8z")],
      ["リツイート", data["retweets"], icon("M17 1l4 4-4 4M3 11V9a4 4 0 0 1 4-4h14M7 23l-4-4 4-4M21 13v2a4 4 0 0 1-4 4H3")],
      ["いいね", data["likes"], icon("M20.8 4.6a5.5 5.5 0 0 0-7.8 0L12 5.7l-1-1.1a5.5 5.5 0 0 0-7.8 7.8l1 1L12 21.2l7.8-7.8 1-1a5.5 5.5 0 0 0 0-7.8z")],
      ["ブックマーク", data["bookmarks"], icon("M19 21l-7-5-7 5V5a2 2 0 0 1 2-2h10a2 2 0 0 1 2 2z")]
    ]
    html = +%(<p class="twilog-counts")
    html << %( title="#{escape_attr(title)}") unless title.empty?
    html << ">"
    rows.each do |label, count, mark|
      caption = escape_attr("#{label} #{count}")
      html << %(<span class="twilog-count" aria-label="#{caption}">#{mark}<span>#{count.to_i}</span></span>)
    end
    html << "</p>\n"
    html
  end

  def icon(path)
    parts = path.split("M").reject(&:empty?).map { |item| "<path d=\"M#{item}\"/>" }.join
    %(<svg viewBox="0 0 24 24" aria-hidden="true">#{parts}</svg>)
  end

  def quote_context(lines, options, mention: "")
    has_quote = lines.any? { |line| line.strip.start_with?(">") }
    covered = {}
    if has_quote
      lines.each do |line|
        stripped = line.strip
        next if stripped.start_with?(">")

        stripped.scan(STATUS_RE) do
          covered[Regexp.last_match(2)] = true if Regexp.last_match(1).casecmp("rauszero").zero?
        end
      end
    end
    catalog = options[:quotes] || {}
    embeds = options[:embeds] || {}
    has_image = lines.any? { |line| IMAGE_RE.match?(line.strip.sub(/\A>\s?/, "")) }
    post_images = {}
    lines.each do |line|
      stripped = line.strip.sub(/\A>\s?/, "")
      next unless (image = IMAGE_RE.match(stripped))

      post_images[image_key(image[2])] = true
    end
    card_images = {}
    lines.each do |line|
      in_quote = line.strip.start_with?(">")
      line.to_s.scan(STATUS_RE) do
        handle = Regexp.last_match(1)
        id = Regexp.last_match(2)
        video = Regexp.last_match(0).include?("/video/")
        record = catalog[id]
        next unless record && record["status"] == "ok"
        next if !in_quote && covered[id]
        next if in_quote ? (handle.casecmp("rauszero").zero? || video) : (handle.casecmp("rauszero").zero? && video && has_image)

        Array(record["images"]).each { |src| card_images[image_key(src)] = true }
        thumb = record.dig("video", "thumbnail")
        card_images[image_key(thumb)] = true if thumb && !thumb.to_s.empty?
      end
    end
    {
      covered: covered,
      emitted: {},
      catalog: catalog,
      embeds: embeds,
      stats: options[:stats] || Hash.new(0),
      in_quote: false,
      quote_has_image: false,
      pending_video: nil,
      video_linked: false,
      pending_links: [],
      has_image: has_image,
      post_images: post_images,
      card_images: card_images,
      shown_images: {},
      suppress_body: body_matches_card?(lines, catalog),
      reply_mention: mention.to_s,
      mention_pending: !mention.to_s.empty?,
      shown_url_keys: shown_url_keys(lines, catalog),
      metrics: options[:metrics] || {},
      metrics_note: options[:metrics_note].to_s,
      videos: options[:videos] || {},
      video_index: video_index(options[:videos] || {}),
      post_id: options[:current_id].to_s,
      lazy: options[:lazy] ? true : false
    }
  end

  def video_thumb?(url)
    url.to_s =~ /video_thumb|amplify_video_thumb/
  end

  def thumb_token(url)
    url.to_s[%r{/img/([^./?#]+)}i, 1]
  end

  def thumb_media_id(url)
    url.to_s[%r{/(?:ext_tw_video_thumb|amplify_video_thumb|tweet_video_thumb|ext_tw_video|amplify_video)/(\d+)}i, 1]
  end

  def video_entries(url, ctx)
    id = status_id(url).to_s
    return [] if id.empty?

    record = (ctx[:videos] || {})[id]
    return [] unless record.is_a?(Hash)

    Array(record["videos"]).select { |item| item.is_a?(Hash) && !item["mp4"].to_s.empty? }
  end

  def video_index(videos)
    by_media = {}
    by_token = {}
    videos.each do |id, record|
      next unless record.is_a?(Hash)

      list = Array(record["videos"]).select { |item| item.is_a?(Hash) && !item["mp4"].to_s.empty? }
      if list.empty? && record["status"] == "ok" && !record["mp4"].to_s.empty?
        list = [{
          "index" => 1,
          "mp4" => record["mp4"],
          "thumbnail" => record["thumbnail"],
          "fallback" => record["fallback"],
          "content_type" => record["content_type"],
          "width" => record["width"],
          "height" => record["height"],
          "media_id" => thumb_media_id(record["thumbnail"].to_s)
        }]
      end
      next if list.empty?

      list.each do |entry|
        item = entry.merge("tweet_id" => id.to_s)
        media = item["media_id"].to_s
        media = thumb_media_id(item["thumbnail"].to_s).to_s if media.empty?
        by_media[media] = item unless media.empty? || by_media[media]
        token = thumb_token(item["thumbnail"].to_s)
        by_token[token] = item if token && token.length >= 8 && !by_token[token]
      end
    end
    { media: by_media, token: by_token }
  end

  def lookup_video(src, ctx)
    index = ctx[:video_index] || {}
    media = thumb_media_id(src)
    hit = index.dig(:media, media) if media
    return hit if hit

    token = thumb_token(src)
    return nil unless token && token.length >= 8

    index.dig(:token, token)
  end

  def video_thumb_matches(images, ctx)
    pending_id = status_id(ctx[:pending_video]).to_s
    matches = {}
    images.each_with_index do |match, index|
      src = match[2]
      next unless video_thumb?(src)

      hit = lookup_video(src, ctx)
      next unless hit

      matches[index] = hit
    end
    matches
  end

  def video_use_key(entry)
    "#{entry["tweet_id"]}:#{entry["index"]}"
  end

  def primary_video_used?(matches, pending)
    id = status_id(pending).to_s
    return false if id.empty?

    matches.values.any? { |entry| entry["tweet_id"].to_s == id && entry["index"].to_i == 1 }
  end

  def plain_inline(text)
    urls = []
    working = text.gsub(URL_RE) do
      raw = Regexp.last_match(0)
      clean = raw.sub(/[.,;:]+$/, "")
      urls << clean
      "\u0000URL#{urls.length - 1}\u0000#{raw[clean.length..]}"
    end
    escape(working).gsub(/\u0000URL(\d+)\u0000/) do
      url = urls[Regexp.last_match(1).to_i]
      %(<a href="#{escape_attr(url)}">#{escape(url)}</a>)
    end
  end

  def inline(text)
    code = []
    working = text.gsub(/`([^`]+)`/) do
      code << Regexp.last_match(1)
      "\u0000CODE#{code.length - 1}\u0000"
    end
    links = []
    working = working.gsub(MD_LINK_RE) do
      links << [Regexp.last_match(1), Regexp.last_match(2)]
      "\u0000MDL#{links.length - 1}\u0000"
    end
    urls = []
    working = working.gsub(URL_RE) do
      raw = Regexp.last_match(0)
      clean = raw.sub(/[.,;:]+$/, "")
      urls << clean
      "\u0000URL#{urls.length - 1}\u0000#{raw[clean.length..]}"
    end
    escaped = escape(working)
    escaped = escaped.gsub(/\*\*([^*\n]+)\*\*/, "<strong>\\1</strong>")
    escaped = escaped.gsub(/(?<!\*)\*([^*\n]+)\*(?!\*)/, "<em>\\1</em>")
    escaped = escaped.gsub(/__([^_\n]+)__/, "<strong>\\1</strong>")
    escaped = escaped.gsub(/(?<!_)_([^_\n]+)_(?!_)/, "<em>\\1</em>")
    escaped = escaped.gsub(/\u0000CODE(\d+)\u0000/) { "<code>#{escape(code[Regexp.last_match(1).to_i])}</code>" }
    escaped = escaped.gsub(/\u0000MDL(\d+)\u0000/) do
      label, url = links[Regexp.last_match(1).to_i]
      %(<a href="#{escape_attr(url)}">#{escape(label)}</a>)
    end
    escaped.gsub(/\u0000URL(\d+)\u0000/) do
      url = urls[Regexp.last_match(1).to_i]
      %(<a href="#{escape_attr(url)}">#{escape(url)}</a>)
    end
  end

  def link_count_for(text)
    working = text.gsub(/`[^`]*`/, "")
    count = 0
    working = working.gsub(MD_LINK_RE) { count += 1 and "" }
    working.scan(URL_RE) { count += 1 }
    count
  end

  def scan_urls(text)
    found = []
    without_links = text.gsub(MD_LINK_RE) { found << Regexp.last_match(2) and "" }
    without_links.scan(URL_RE) { found << Regexp.last_match(0).sub(/[.,;:]+$/, "") }
    found
  end

  def heading_id(text)
    html = Kramdown::Document.new("#### #{text}", KRAMDOWN).to_html
    html[/id="([^"]+)"/, 1] || "section"
  end

  def datetime_value(date, time)
    return time if date.nil? || date["iso"].to_s.empty?

    "#{date["iso"]}T#{time}"
  end

  def drop_nonblank(lines, count)
    left = count
    lines.drop_while do |line|
      next true if line.strip.empty?
      next false unless left.positive?

      left -= 1
      true
    end
  end

  def strip_leading_blanks(lines)
    lines.drop_while { |line| line.strip.empty? }
  end

  def escape(text)
    text.to_s.gsub("&", "&amp;").gsub("<", "&lt;").gsub(">", "&gt;")
  end

  def escape_attr(text)
    escape(text).gsub(34.chr, "&quot;")
  end
end

Jekyll::Hooks.register :site, :pre_render do |site|
  index = {}
  TwilogCards.reset_link_stats
  site.posts.docs.each do |post|
    next unless post.data["slug"].to_s.match?(/\Atwilog\d{4}\z/)

    raw = post.content.to_s
    url = post.url.to_s
    raw.each_line do |line|
      match = TwilogCards::DATE_RE.match(line.strip)
      next unless match

      text = line.strip.sub(/\A####\s+/, "")
      iso = format("%04d-%02d-%02d", match[1].to_i, match[2].to_i, match[3].to_i)
      index[iso] = { "url" => url, "id" => TwilogCards.heading_id(text) }
    end
    excerpt = TwilogCards.excerpt_text(raw, post.data["title"])
    post.data["twilog_excerpt"] = excerpt
    post.data["excerpt"] = excerpt
    post.data["twilog_index_text"] = TwilogCards.index_text(raw)
  end
  TwilogCards.day_index = index
end

Jekyll::Hooks.register :site, :post_render do |_site|
  stats = TwilogCards.link_stats
  Jekyll.logger.info(
    "Twilog day links:",
    "quote linked=#{stats['quote_linked']} missing=#{stats['quote_missing']} unparsed=#{stats['quote_unparsed']} " \
    "repost linked=#{stats['repost_linked']} missing=#{stats['repost_missing']} unparsed=#{stats['repost_unparsed']} " \
    "reply linked=#{stats['reply_linked']} missing=#{stats['reply_missing']} unparsed=#{stats['reply_unparsed']} " \
    "days=#{TwilogCards.day_index.length}"
  )
end

Jekyll::Hooks.register :posts, :pre_render do |post|
  next unless post.data["slug"].to_s.match?(/\Atwilog\d{4}\z/)

  post.data["twilog_raw"] = post.content.dup
end

Jekyll::Hooks.register :posts, :post_convert do |post|
  raw = post.data["twilog_raw"]
  next if raw.nil? || raw.empty?

  excerpt = TwilogCards.excerpt_text(raw, post.data["title"])
  post.data["twilog_excerpt"] = excerpt
  post.data["excerpt"] = excerpt
  post.data["twilog_index_text"] = TwilogCards.index_text(raw)

  config = post.site.config["twilog_cards"] || {}
  next unless TwilogCards.enabled_post?(post, config)
  account = config["account"] || {}
  base = post.site.config["baseurl"].to_s
  css = "#{base}/assets/css/twilog-cards.css"
  js = "#{base}/assets/js/twilog-video.js"
  avatar = account["avatar"].to_s
  avatar = "#{base}#{avatar}" if avatar.start_with?("/") && !avatar.start_with?(base)
  quotes, embeds, reply_posts, metrics_tweets, notes, videos = TwilogCards.merged_catalogs(post.site)
  replies_by_time = {}
  reply_ids = {}
  reply_posts.each do |id, item|
    next unless item.is_a?(Hash)

    record = item.merge("id" => id)
    reply_ids[id] = true
    replies_by_time[record["time"]] = record if record["time"]
  end
  slug = post.data["slug"].to_s
  match = slug.match(/\Atwilog(\d{2})(\d{2})\z/)
  month_key = match ? "20#{match[1]}-#{match[2]}" : ""
  year = match ? "20#{match[1]}" : ""
  year_num = match ? 2000 + match[1].to_i : 0
  month_num = match ? match[2].to_i : 0
  calendar = true
  prev_y, prev_m = TwilogCards.shift_month(year_num, month_num, -1)
  next_y, next_m = TwilogCards.shift_month(year_num, month_num, 1)
  root_metrics = post.site.data["twilog_metrics"] || {}
  note = if month_key == "2026-12"
           root_metrics["note"].to_s
         else
           notes[year].to_s
         end
  stats = Hash.new(0)
  html = TwilogCards.render(raw, {
    css: css,
    js: js,
    name: account["name"].to_s,
    handle: account["handle"].to_s,
    avatar: avatar,
    quotes: quotes,
    embeds: embeds,
    replies_by_time: replies_by_time,
    reply_ids: reply_ids,
    metrics: metrics_tweets,
    metrics_note: note,
    videos: videos,
    stats: stats,
    calendar: calendar,
    lazy: false,
    cal_year: year_num,
    cal_month: month_num,
    cal_prev: TwilogCards.month_post_url(post.site, prev_y, prev_m),
    cal_next: TwilogCards.month_post_url(post.site, next_y, next_m)
  })
  begin
    counts = TwilogCards.verify!(raw, html, stats, slug)
  rescue Jekyll::Errors::FatalException => e
    Jekyll.logger.warn "Twilog cards:", "fallback #{slug}: #{e.message}"
    next
  end
  post.content = html
  source = counts[:source]
  actual = counts[:html]
  Jekyll.logger.info "Twilog cards:", "#{slug} source posts=#{source[:posts]} images=#{source[:images]} links=#{source[:links]} quotes=#{source[:quotes]} retweets=#{source[:retweets]} html posts=#{actual[:posts]} images=#{actual[:images]} links=#{actual[:links]} quotes=#{actual[:quotes]} retweets=#{actual[:retweets]} added_quotes=#{stats[:added_quotes]} added_images=#{stats[:added_images]} hidden_links=#{stats[:hidden_links]}"
end

module TwilogCards
  module_function

  def targeted?(post, only)
    slug = post.data["slug"].to_s
    basename = File.basename(post.path.to_s, File.extname(post.path.to_s))
    only.map(&:to_s).any? { |item| item == slug || basename == item || basename.end_with?("-#{item}") }
  end

  def enabled_post?(post, config)
    slug = post.data["slug"].to_s
    match = slug.match(/\Atwilog(\d{2})(\d{2})\z/)
    if match
      scope = post.site.data.dig("twilog_years", "20#{match[1]}", "scope")
      if scope.is_a?(Hash)
        return false if scope["enabled"] == false
        return false if Array(scope["skip"]).map(&:to_s).include?(slug)
      end
      return true
    end

    only = config["only"]
    only.is_a?(Array) && targeted?(post, only)
  end

  def merged_catalogs(site)
    data = site.data
    root_quotes = (data["twilog_quote_sources"] || {})["tweets"] || {}
    root_embeds = data["twilog_embeds"] || {}
    root_replies = (data["twilog_replies"] || {})["posts"] || {}
    root_metrics = (data["twilog_metrics"] || {})["tweets"] || {}
    quotes = root_quotes.dup
    embeds = {
      "youtube" => (root_embeds["youtube"] || {}).dup,
      "links" => (root_embeds["links"] || {}).dup,
      "youtube_dupes" => (root_embeds["youtube_dupes"] || {}).dup
    }
    replies = root_replies.dup
    metrics = root_metrics.dup
    videos = ((data["twilog_videos"] || {})["tweets"] || {}).dup
    notes = {}
    years = data["twilog_years"]
    if years.is_a?(Hash)
      years.each do |year, bucket|
        next unless bucket.is_a?(Hash)

        merge_missing(quotes, bucket.dig("quotes", "tweets"))
        embed = bucket["embeds"]
        if embed.is_a?(Hash)
          merge_missing(embeds["youtube"], embed["youtube"])
          merge_missing(embeds["links"], embed["links"])
          merge_missing(embeds["youtube_dupes"], embed["youtube_dupes"])
        end
        merge_missing(replies, bucket.dig("replies", "posts"))
        merge_missing(videos, bucket.dig("videos", "tweets"))
        metric = bucket["metrics"]
        next unless metric.is_a?(Hash)

        merge_missing(metrics, metric["tweets"])
        note = metric["note"].to_s
        notes[year.to_s] = note unless note.empty?
      end
    end
    [quotes, embeds, replies, metrics, notes, videos]
  end

  def merge_missing(into, extra)
    return unless extra.is_a?(Hash)

    extra.each { |key, value| into[key] = value unless into.key?(key) }
  end
end
