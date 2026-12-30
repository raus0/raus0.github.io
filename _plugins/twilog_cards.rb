# frozen_string_literal: true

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
        date = {
          "text" => line.strip.sub(/\A####\s+/, ""),
          "iso" => format("%s-%s-%s", match[1], match[2], match[3])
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
    html << %(<div class="twilog-timeline">\n)
    html << render_preamble(preamble)
    blocks.each do |block|
      case block[0]
      when :date
        html << render_date(block[1])
      when :post
        html << render_post(block[1], block[2], block[3], options)
      when :loose
        html << render_loose(block[1])
      end
    end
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
      links: html.scan(/<a href="https?:/).length,
      quotes: html.scan(/<blockquote class="twilog-quote"/).length,
      retweets: html.scan(/class="twilog-rt-label"/).length
    }
  end

  def verify!(markdown, html, label)
    expected = source_counts(markdown)
    actual = html_counts(html)
    return expected if expected == actual

    diffs = expected.keys.map { |key| "#{key}: markdown #{expected[key]}, html #{actual[key]}" unless expected[key] == actual[key] }.compact
    raise Jekyll::Errors::FatalException, "Twilog count mismatch (#{label}): #{diffs.join('; ')}"
  end

  def index_text(markdown)
    markdown.to_s.gsub("\r\n", "\n").split("\n").map do |line|
      text = line.strip.sub(/\A#+\s*/, "").sub(/\A>\s?/, "")
      text = text.sub(IMAGE_RE, "")
      text = text.gsub(MD_LINK_RE) { "#{Regexp.last_match(1)} #{Regexp.last_match(2)}" }
      text.strip
    end.reject(&:empty?).join(" ")
  end

  def render_preamble(lines)
    text = lines.join("\n").strip
    return "" if text.empty?

    Kramdown::Document.new(text, KRAMDOWN).to_html
  end

  def render_date(date)
    id = heading_id(date["text"])
    %(<h4 id="#{escape_attr(id)}">#{escape(date["text"])}</h4>\n)
  end

  def render_post(lines, time, date, options)
    lines = lines.drop_while { |line| line.strip.empty? || STAR_RE.match?(line.strip) }
    nonblank = lines.map(&:strip).reject(&:empty?)
    if nonblank.first == RT_MARK
      head = nonblank[1]
      match = head && RT_HEAD_RE.match(head)
      if match && nonblank.length >= 2
        body = strip_leading_blanks(drop_nonblank(lines, 2))
        return article("rt", options, date, time, body, name: match[1], handle: match[2], label: true)
      end
    end

    if nonblank.first == RT_MARK
      return article_raw(lines, date, time)
    end

    article("post", options, date, time, lines, name: options[:name], handle: options[:handle], avatar: options[:avatar])
  end

  def render_loose(lines)
    render_blocks(group_blocks(lines))
  end

  def article(kind, options, date, time, lines, name:, handle:, avatar: nil, label: false)
    html = +%(<article class="twilog-post" data-kind="#{kind}">\n)
    html << %(<div class="twilog-main">\n)
    html << %(<p class="twilog-rt-label">#{escape(RT_DISPLAY)}</p>\n) if label
    html << render_identity(name, handle, date, time)
    html << %(<div class="twilog-body">\n)
    html << render_blocks(group_blocks(lines))
    html << "</div>\n</div>\n</article>\n"
    html
  end

  def article_raw(lines, date, time)
    html = +%(<article class="twilog-post" data-kind="raw">\n<div class="twilog-main">\n<div class="twilog-body">\n)
    html << render_blocks(group_blocks(lines))
    html << %(<p><time class="twilog-time" datetime="#{escape_attr(datetime_value(date, time))}">#{time_markup(date, time)}</time></p>\n)
    html << "</div>\n</div>\n</article>\n"
    html
  end

  def render_identity(name, handle, date, time)
    html = +%(<header class="twilog-head">)
    html << %(<span class="twilog-name">#{escape(name)}</span>) unless name.to_s.empty?
    html << %(<span class="twilog-handle">@#{escape(handle)}</span>) unless handle.to_s.empty?
    html << %(<span class="twilog-dot" aria-hidden="true">·</span>) if name.to_s != "" || handle.to_s != ""
    html << %(<time class="twilog-time" datetime="#{escape_attr(datetime_value(date, time))}">#{time_markup(date, time)}</time>)
    html << "</header>\n"
    html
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

  def render_blocks(blocks)
    blocks.map { |block| render_block(block) }.join
  end

  def render_block(block)
    case block[0]
    when :p
      %(<p>#{block[1].map { |line| inline(line) }.join("<br>\n")}</p>\n)
    when :images
      count = block[1].length
      imgs = block[1].map do |match|
        alt = match[1].empty? ? "画像" : match[1]
        %(<img src="#{escape_attr(match[2])}" alt="#{escape_attr(alt)}">)
      end
      %(<div class="twilog-media" data-count="#{count}">#{imgs.join}</div>\n)
    when :quote
      render_quote(block[1])
    when :rt
      %(<p class="twilog-rt-label">#{escape(RT_DISPLAY)}</p>\n)
    else
      ""
    end
  end

  def render_quote(lines)
    content = lines.dup
    while content.first && content.first.strip.empty?
      content.shift
    end
    head = content[0] && QUOTE_HEAD_RE.match(content[0].strip)
    body = head ? content.drop(1) : content
    html = +%(<blockquote class="twilog-quote">\n)
    if head
      html << %(<header class="twilog-head"><span class="twilog-name">#{escape(head[1])}</span>)
      html << %(<span class="twilog-handle">@#{escape(head[2])}</span>)
      html << %(<span class="twilog-dot" aria-hidden="true">·</span>)
      html << %(<span class="twilog-quote-date">#{escape(head[3])}</span></header>\n)
    end
    html << render_blocks(group_blocks(body))
    html << "</blockquote>\n"
    html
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

  def visible_time(date, time)
    full, _short = time_texts(date, time)
    full
  end

  def time_markup(date, time)
    full, short = time_texts(date, time)
    %(<span class="twilog-time-full">#{escape(full)}</span><span class="twilog-time-short">#{escape(short)}</span>)
  end

  def time_texts(date, time)
    clock = time.to_s.sub(/:\d{2}\z/, "")
    day = date && date["iso"].to_s.split("-")
    return [clock, clock] unless day && day.length == 3

    ["#{day[0]}年#{day[1]}月#{day[2]}日 #{clock}", "#{day[0]}/#{day[1]}/#{day[2]} #{clock}"]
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

Jekyll::Hooks.register :posts, :pre_render do |post|
  config = post.site.config["twilog_cards"] || {}
  only = config["only"]
  next unless only.is_a?(Array) && TwilogCards.targeted?(post, only)

  post.data["twilog_raw"] = post.content.dup
end

Jekyll::Hooks.register :posts, :post_convert do |post|
  raw = post.data["twilog_raw"]
  next if raw.nil? || raw.empty?

  config = post.site.config["twilog_cards"] || {}
  account = config["account"] || {}
  base = post.site.config["baseurl"].to_s
  css = "#{base}/assets/css/twilog-cards.css"
  avatar = account["avatar"].to_s
  avatar = "#{base}#{avatar}" if avatar.start_with?("/") && !avatar.start_with?(base)
  html = TwilogCards.render(raw, {
    css: css,
    name: account["name"].to_s,
    handle: account["handle"].to_s,
    avatar: avatar
  })
  counts = TwilogCards.verify!(raw, html, post.data["slug"])
  post.content = html
  post.data["twilog_index_text"] = TwilogCards.index_text(raw)
  Jekyll.logger.info "Twilog cards:", "#{post.data["slug"]} posts=#{counts[:posts]} images=#{counts[:images]} links=#{counts[:links]} quotes=#{counts[:quotes]} retweets=#{counts[:retweets]}"
end

module TwilogCards
  module_function

  def targeted?(post, only)
    slug = post.data["slug"].to_s
    basename = File.basename(post.path.to_s, File.extname(post.path.to_s))
    only.map(&:to_s).any? { |item| item == slug || basename == item || basename.end_with?("-#{item}") }
  end
end
