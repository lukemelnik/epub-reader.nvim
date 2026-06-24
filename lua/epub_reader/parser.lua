local util = require("epub_reader.util")
local xml = require("epub_reader.xml")

local M = {}

local MARKER = string.char(30)

local block_passthrough = {
  body = true,
  main = true,
  section = true,
  article = true,
  div = true,
  header = true,
  footer = true,
  nav = true,
}

local function unzip(epub_path, output_dir)
  vim.fn.mkdir(output_dir, "p")
  local cmd = string.format("unzip -oq %s -d %s 2>&1", vim.fn.shellescape(epub_path), vim.fn.shellescape(output_dir))
  local output = vim.fn.system(cmd)
  if vim.v.shell_error ~= 0 then
    error("Failed to extract EPUB: " .. output)
  end
end

local function read_extracted(book, epub_relative_path)
  local path = util.join(book.extract_dir, epub_relative_path)
  return util.read_file(path) or ""
end

local function parse_doc(book, epub_relative_path)
  return xml.parse(read_extracted(book, epub_relative_path))
end

local function metadata_value(node, name)
  local child = xml.find_first_by_tag(node, name)
  return child and util.collapse_space(util.html_unescape(xml.text(child))) or nil
end

local function item_properties(item)
  local properties = item.attributes["properties"] or ""
  local result = {}
  for property in properties:gmatch("%S+") do
    result[property] = true
  end
  return result
end

local function resolve_package_path(rootdir, href)
  if href:sub(1, 1) == "/" then
    return util.normalize_path(href:sub(2))
  end
  return util.normalize_path(rootdir .. href)
end

local function nav_text(node)
  return util.collapse_space(util.html_unescape(xml.text(node)))
end

local function collect_epub3_nav(book, manifest)
  local nav_titles = {}
  local nav_item

  for _, item in pairs(manifest) do
    if item.properties.nav or item.id == "nav" then
      nav_item = item
      break
    end
  end

  if not nav_item then
    return nav_titles
  end

  local doc = parse_doc(book, nav_item.path)
  for _, link in ipairs(xml.find_by_tag(doc, "a")) do
    local href = link.attributes["href"]
    if href and href ~= "" then
      local target = util.resolve_relative(nav_item.path, util.html_unescape(href))
      target = util.strip_fragment(target)
      local title = nav_text(link)
      if title ~= "" then
        nav_titles[target] = title
      end
    end
  end

  return nav_titles
end

local function collect_epub2_nav(book, package_node, manifest)
  local nav_titles = {}
  local spine = xml.find_first_by_tag(package_node, "spine")
  if not spine then
    return nav_titles
  end

  local toc_id = spine.attributes["toc"] or "ncx"
  local toc_item = manifest[toc_id]
  if not toc_item then
    return nav_titles
  end

  local doc = parse_doc(book, toc_item.path)
  for _, nav_point in ipairs(xml.find_by_tag(doc, "navPoint")) do
    local content = xml.find_first_by_tag(nav_point, "content")
    local text_node = xml.find_first_by_tag(nav_point, "text")
    if content and content.attributes["src"] and text_node then
      local target = util.resolve_relative(toc_item.path, util.html_unescape(content.attributes["src"]))
      target = util.strip_fragment(target)
      local title = nav_text(text_node)
      if title ~= "" then
        nav_titles[target] = title
      end
    end
  end

  return nav_titles
end

local function markdown_target(path, config)
  return util.escape_markdown_link(path, config.image_link_style)
end

local function copy_or_symlink(source, target)
  local uv = vim.uv or vim.loop
  os.remove(target)

  if uv and uv.fs_symlink then
    local ok = uv.fs_symlink(source, target)
    if ok then
      return target
    end
  end

  if uv and uv.fs_copyfile then
    local ok = uv.fs_copyfile(source, target)
    if ok then
      return target
    end
  end

  return source
end

local function marker(kind, id)
  return MARKER .. kind .. ":" .. tostring(id) .. MARKER
end

local function dedupe(values)
  local seen = {}
  local result = {}
  for _, value in ipairs(values) do
    if value ~= "" and not seen[value] then
      seen[value] = true
      result[#result + 1] = value
    end
  end
  return result
end

local function register_anchor(node, state)
  local attrs = node.attributes or {}
  local names = {}

  for _, attr in ipairs({ "id", "name", "xml:id" }) do
    local value = attrs[attr]
    if value and value ~= "" then
      value = util.html_unescape(value)
      names[#names + 1] = value

      local decoded = util.url_decode(value)
      if decoded ~= value then
        names[#names + 1] = decoded
      end
    end
  end

  names = dedupe(names)
  if #names == 0 then
    return ""
  end

  state.next_anchor_id = (state.next_anchor_id or 0) + 1
  local id = state.next_anchor_id
  state.anchors_by_id[id] = {
    id = id,
    names = names,
  }

  return marker("A", id)
end

local function classify_href(chapter, href)
  href = util.html_unescape(href or "")

  if href:match("^https?://") then
    return {
      type = "external",
      href = href,
      url = href,
    }
  end

  if href:match("^%a[%w+.-]*:") then
    return {
      type = "unsupported",
      href = href,
      url = href,
    }
  end

  local target_path, fragment = util.resolve_href(chapter.path, href)
  if fragment and fragment ~= "" then
    fragment = util.url_decode(util.html_unescape(fragment))
  else
    fragment = nil
  end

  return {
    type = "internal",
    href = href,
    target_path = target_path,
    fragment = fragment,
  }
end

local function register_link(chapter, href, text, state)
  state.next_link_id = (state.next_link_id or 0) + 1
  local id = state.next_link_id
  local link = classify_href(chapter, href)

  link.id = id
  link.text = text
  link.source_path = chapter.path
  state.links_by_id[id] = link

  return marker("LS", id) .. text .. marker("LE", id)
end

local function prepend_marker(value, prefix)
  value = value or ""
  if prefix == "" then
    return value
  end

  local leading = value:match("^%s*") or ""
  return leading .. prefix .. value:sub(#leading + 1)
end

local function renderable_image_path(book, chapter, source)
  if book.config and book.config.sanitize_image_paths == false then
    return source
  end

  local image_dir = util.join(book.extract_dir, ".epub-reader-images")
  vim.fn.mkdir(image_dir, "p")

  local extension = source:match("(%.[%w]+)$") or ""
  local index = #chapter.images + 1
  local target = util.join(image_dir, string.format("%03d-%03d%s", chapter.index, index, extension))
  return copy_or_symlink(source, target)
end

local function image_markdown(book, chapter, node, config)
  local attrs = node.attributes or {}
  local src = attrs["src"] or attrs["href"] or attrs["xlink:href"]
  if not src or src == "" then
    return ""
  end

  src = util.html_unescape(src)

  if src:match("^data:") then
    return "\n\n![embedded image omitted]()\n\n"
  end

  local resolved = util.resolve_relative(chapter.path, src)
  local abs_path = util.join(book.extract_dir, util.url_decode(resolved))
  local render_path = renderable_image_path(book, chapter, abs_path)
  local alt_source = util.html_unescape(attrs["alt"] or attrs["title"] or util.basename(resolved))
  local alt = util.escape_markdown_text(util.collapse_space(alt_source))

  chapter.images[#chapter.images + 1] = {
    alt = alt,
    path = abs_path,
    render_path = render_path,
    source = resolved,
  }

  return "\n\n![" .. alt .. "](" .. markdown_target(render_path, config) .. ")\n\n"
end

local function render_children(book, chapter, node, config, state)
  local parts = {}
  for _, child in ipairs(xml.children(node)) do
    parts[#parts + 1] = M.render_node(book, chapter, child, config, state)
  end
  return table.concat(parts)
end

local function render_inline_children(book, chapter, node, config, state)
  local text = render_children(book, chapter, node, config, state)
  text = text:gsub("\n+", " ")
  return util.collapse_space(text)
end

local function escape_table_cell(text)
  text = util.collapse_space((text or ""):gsub("\n+", " "))
  text = text:gsub("|", "\\|")
  return text
end

local function render_table_row(book, chapter, node, config, state)
  local cells = {}
  local has_header_cell = false

  for _, child in ipairs(xml.children(node)) do
    local tag = child.type == "element" and xml.local_name(child.tag) or ""
    if tag == "td" or tag == "th" then
      cells[#cells + 1] = escape_table_cell(render_inline_children(book, chapter, child, config, state))
      has_header_cell = has_header_cell or tag == "th"

      local colspan = tonumber(child.attributes and child.attributes["colspan"] or nil) or 1
      for _ = 2, colspan do
        cells[#cells + 1] = ""
      end
    end
  end

  if #cells == 0 then
    return nil
  end

  return {
    cells = cells,
    header = has_header_cell,
  }
end

local function collect_table_parts(book, chapter, node, config, state, rows, captions)
  if node.type ~= "element" then
    return
  end

  local tag = xml.local_name(node.tag)
  if tag == "caption" then
    local caption = render_inline_children(book, chapter, node, config, state)
    if caption ~= "" then
      captions[#captions + 1] = caption
    end
    return
  end

  if tag == "tr" then
    local row = render_table_row(book, chapter, node, config, state)
    if row then
      rows[#rows + 1] = row
    end
    return
  end

  for _, child in ipairs(xml.children(node)) do
    collect_table_parts(book, chapter, child, config, state, rows, captions)
  end
end

local function normalize_table_width(rows)
  local width = 0
  for _, row in ipairs(rows) do
    width = math.max(width, #row.cells)
  end
  for _, row in ipairs(rows) do
    while #row.cells < width do
      row.cells[#row.cells + 1] = ""
    end
  end
  return width
end

local function markdown_table_line(cells)
  return "| " .. table.concat(cells, " | ") .. " |"
end

local function render_table(book, chapter, node, config, state)
  local rows = {}
  local captions = {}
  collect_table_parts(book, chapter, node, config, state, rows, captions)

  if #rows == 0 then
    return render_children(book, chapter, node, config, state)
  end

  local width = normalize_table_width(rows)
  if width == 0 then
    return ""
  end

  local lines = {}
  for _, caption in ipairs(captions) do
    lines[#lines + 1] = "*" .. caption .. "*"
    lines[#lines + 1] = ""
  end

  local body_start = 2
  local header = rows[1].cells
  local separator = {}
  for _ = 1, width do
    separator[#separator + 1] = "---"
  end

  lines[#lines + 1] = markdown_table_line(header)
  lines[#lines + 1] = markdown_table_line(separator)

  if not rows[1].header then
    body_start = 2
  end

  for index = body_start, #rows do
    lines[#lines + 1] = markdown_table_line(rows[index].cells)
  end

  return "\n\n" .. table.concat(lines, "\n") .. "\n\n"
end

local function render_pre(node)
  return util.html_unescape(xml.text(node)):gsub("^\n+", ""):gsub("\n+$", "")
end

function M.render_node(book, chapter, node, config, state)
  state = state or {}
  state.links_by_id = state.links_by_id or {}
  state.anchors_by_id = state.anchors_by_id or {}

  if node.type == "text" then
    local text = util.html_unescape(node.text or "")
    if state.pre then
      return text
    end
    return text:gsub("%s+", " ")
  end

  local tag = xml.local_name(node.tag)
  local anchor = register_anchor(node, state)
  local function done(value)
    return prepend_marker(value, anchor)
  end

  if tag == "br" then
    return done("\n")
  end

  if tag == "hr" then
    return done("\n\n* * *\n\n")
  end

  if tag == "img" or tag == "image" then
    return done(image_markdown(book, chapter, node, config))
  end

  if tag == "svg" then
    local rendered = render_children(book, chapter, node, config, state)
    if rendered ~= "" then
      return done(rendered)
    end
    return done("\n\n[inline SVG omitted]\n\n")
  end

  if tag:match("^h[1-6]$") then
    local level = tonumber(tag:sub(2, 2)) or 2
    local text = render_inline_children(book, chapter, node, config, state)
    if text == "" then
      return done("")
    end
    return done("\n\n" .. string.rep("#", level) .. " " .. text .. "\n\n")
  end

  if tag == "p" then
    local text = render_children(book, chapter, node, config, state)
    if util.collapse_space(text) == "" then
      return done("")
    end
    return done("\n\n" .. util.trim(text) .. "\n\n")
  end

  if tag == "blockquote" then
    local text = render_children(book, chapter, node, config, state)
    text = util.trim(text):gsub("\n", "\n> ")
    if text == "" then
      return done("")
    end
    return done("\n\n> " .. text .. "\n\n")
  end

  if tag == "ul" or tag == "ol" then
    return done("\n" .. render_children(book, chapter, node, config, state) .. "\n")
  end

  if tag == "li" then
    local text = render_children(book, chapter, node, config, state)
    text = util.trim(text):gsub("\n+", " ")
    if text == "" then
      return done("")
    end
    return done("- " .. text .. "\n")
  end

  if tag == "figure" then
    return done("\n\n" .. util.trim(render_children(book, chapter, node, config, state)) .. "\n\n")
  end

  if tag == "figcaption" or tag == "caption" then
    local text = render_inline_children(book, chapter, node, config, state)
    if text == "" then
      return done("")
    end
    return done("\n*" .. text .. "*\n")
  end

  if tag == "strong" or tag == "b" then
    local text = render_inline_children(book, chapter, node, config, state)
    return done(text ~= "" and ("**" .. text .. "**") or "")
  end

  if tag == "em" or tag == "i" or tag == "cite" then
    local text = render_inline_children(book, chapter, node, config, state)
    return done(text ~= "" and ("*" .. text .. "*") or "")
  end

  if tag == "code" and not state.pre then
    local text = render_inline_children(book, chapter, node, config, state)
    return done(text ~= "" and ("`" .. text:gsub("`", "\\`") .. "`") or "")
  end

  if tag == "pre" then
    local text = render_pre(node)
    if text == "" then
      return done("")
    end
    return done("\n\n```text\n" .. text .. "\n```\n\n")
  end

  if tag == "a" then
    local text = render_inline_children(book, chapter, node, config, state)
    local href = node.attributes and node.attributes["href"]
    if text == "" then
      return done("")
    end
    if href and href ~= "" then
      return done(register_link(chapter, href, text, state))
    end
    return done(text)
  end

  if tag == "table" then
    return done(render_table(book, chapter, node, config, state))
  end

  if tag == "tr" then
    local row = render_table_row(book, chapter, node, config, state)
    if row then
      return done(markdown_table_line(row.cells) .. "\n")
    end
    return done(render_children(book, chapter, node, config, state))
  end

  if tag == "td" or tag == "th" then
    return done(render_inline_children(book, chapter, node, config, state))
  end

  if block_passthrough[tag] then
    return done(render_children(book, chapter, node, config, state))
  end

  return done(render_children(book, chapter, node, config, state))
end

local function normalize_markdown(text)
  text = text or ""
  text = text:gsub("\r\n", "\n")
  text = text:gsub("\r", "\n")
  text = text:gsub("[ \t]+\n", "\n")
  text = text:gsub("\n[ \t]+", "\n")
  text = text:gsub("\n\n\n+", "\n\n")
  text = util.trim(text)
  return text
end

local function split_lines(text)
  if text == "" then
    return { "" }
  end
  return vim.split(text, "\n", { plain = true })
end

local function append_segment(parts, segment)
  if segment == "" then
    return 0
  end
  parts[#parts + 1] = segment
  return #segment
end

local function clean_marker_lines(marked_lines, render_state)
  local clean_lines = {}
  local anchors = {}

  for line_index, line in ipairs(marked_lines) do
    local parts = {}
    local output_len = 0
    local cursor = 1

    while true do
      local start_pos = line:find(MARKER, cursor, true)
      if not start_pos then
        output_len = output_len + append_segment(parts, line:sub(cursor))
        break
      end

      local end_pos = line:find(MARKER, start_pos + 1, true)
      if not end_pos then
        output_len = output_len + append_segment(parts, line:sub(cursor))
        break
      end

      output_len = output_len + append_segment(parts, line:sub(cursor, start_pos - 1))

      local payload = line:sub(start_pos + 1, end_pos - 1)
      local kind, raw_id = payload:match("^([A-Z]+):(%d+)$")
      local id = tonumber(raw_id)

      if kind == "LS" and id and render_state.links_by_id[id] then
        local link = render_state.links_by_id[id]
        link.start_line = line_index
        link.start_col = output_len
      elseif kind == "LE" and id and render_state.links_by_id[id] then
        local link = render_state.links_by_id[id]
        link.end_line = line_index
        link.end_col = output_len
      elseif kind == "A" and id and render_state.anchors_by_id[id] then
        local anchor = render_state.anchors_by_id[id]
        anchor.line = line_index
        anchor.col = output_len
        for _, name in ipairs(anchor.names or {}) do
          if not anchors[name] then
            anchors[name] = {
              line = line_index,
              col = output_len,
            }
          end
        end
      else
        output_len = output_len + append_segment(parts, MARKER .. payload .. MARKER)
      end

      cursor = end_pos + 1
    end

    clean_lines[line_index] = table.concat(parts)
  end

  local links = {}
  for _, link in pairs(render_state.links_by_id or {}) do
    if link.start_line and link.end_line then
      links[#links + 1] = link
    end
  end

  table.sort(links, function(a, b)
    if a.start_line ~= b.start_line then
      return a.start_line < b.start_line
    end
    if a.start_col ~= b.start_col then
      return a.start_col < b.start_col
    end
    return (a.id or 0) < (b.id or 0)
  end)

  return clean_lines, links, anchors
end

local function first_markdown_heading(lines)
  for _, line in ipairs(lines) do
    local heading = line:match("^#+%s+(.+)$")
    if heading then
      heading = heading:gsub("%s+#*$", "")
      heading = util.collapse_space(heading)
      if heading ~= "" then
        return heading
      end
    end
  end
  return nil
end

local function generic_title(title)
  title = util.collapse_space(title or "")
  if title == "" then
    return true
  end
  if title:match("^%d+$") then
    return true
  end
  if title:match("^[ivxlcdmIVXLCDM]+$") then
    return true
  end
  return false
end

local function improve_chapter_titles(chapters)
  local counts = {}
  for _, chapter in ipairs(chapters) do
    local normalized = util.collapse_space(chapter.title):lower()
    counts[normalized] = (counts[normalized] or 0) + 1
  end

  for _, chapter in ipairs(chapters) do
    local content_title = chapter.content_title
    local normalized = util.collapse_space(chapter.title):lower()
    if content_title and content_title ~= "" and content_title ~= chapter.title then
      if generic_title(chapter.title) or (counts[normalized] or 0) > 1 then
        local old_title = chapter.title
        chapter.title = content_title
        if chapter.lines and chapter.lines[1] == "# " .. old_title then
          chapter.lines[1] = "# " .. content_title
          chapter.text = table.concat(chapter.lines, "\n")
        end
      end
    end
  end
end

local function render_chapter(book, chapter, config)
  chapter.images = {}
  chapter.links = {}
  chapter.anchors = {}

  local doc = parse_doc(book, chapter.path)
  local body = xml.find_first_by_tag(doc, "body") or doc
  local title_node = xml.find_first_by_tag(doc, "title")
  local document_title = title_node and util.collapse_space(util.html_unescape(xml.text(title_node))) or nil
  if document_title == "" then
    document_title = nil
  end
  local render_state = {
    links_by_id = {},
    anchors_by_id = {},
  }
  local markdown = normalize_markdown(M.render_node(book, chapter, body, config, render_state))
  local visible_markdown = normalize_markdown(markdown:gsub(MARKER .. "[A-Z]+:%d+" .. MARKER, ""))
  local content_title = first_markdown_heading(split_lines(visible_markdown)) or document_title

  if visible_markdown == "" then
    markdown = "# " .. chapter.title
  elseif not visible_markdown:match("^#") then
    markdown = "# " .. chapter.title .. "\n\n" .. markdown
  end

  local lines, links, anchors = clean_marker_lines(split_lines(markdown), render_state)

  chapter.lines = lines
  chapter.text = table.concat(lines, "\n")
  chapter.links = links
  chapter.anchors = anchors
  chapter.content_title = content_title or first_markdown_heading(lines)
end

function M.parse(epub_path, extract_dir, config)
  epub_path = vim.fn.fnamemodify(epub_path, ":p")
  config = config or {}

  unzip(epub_path, extract_dir)

  local book = {
    path = epub_path,
    extract_dir = extract_dir,
    config = config,
    rootdir = "",
    title = vim.fn.fnamemodify(epub_path, ":t:r"),
    author = nil,
    chapters = {},
    meta = {},
  }

  local container = parse_doc(book, "META-INF/container.xml")
  local rootfile = xml.find_first_by_tag(container, "rootfile")
  if not rootfile or not rootfile.attributes["full-path"] then
    error("Invalid EPUB: missing META-INF/container.xml rootfile")
  end

  local package_path = rootfile.attributes["full-path"]
  book.rootdir = package_path:match("^(.*)/[^/]*$")
  if book.rootdir and book.rootdir ~= "" then
    book.rootdir = book.rootdir .. "/"
  else
    book.rootdir = ""
  end

  local package_doc = parse_doc(book, package_path)
  local package_node = xml.find_first_by_tag(package_doc, "package") or package_doc
  local metadata = xml.find_first_by_tag(package_node, "metadata")
  local manifest_node = xml.find_first_by_tag(package_node, "manifest")
  local spine_node = xml.find_first_by_tag(package_node, "spine")

  if metadata then
    book.title = metadata_value(metadata, "title") or book.title
    book.author = metadata_value(metadata, "creator")
  end

  if not manifest_node or not spine_node then
    error("Invalid EPUB: missing manifest or spine")
  end

  local manifest = {}
  for _, item in ipairs(xml.find_by_tag(manifest_node, "item")) do
    local id = item.attributes["id"]
    local href = item.attributes["href"]
    if id and href then
      href = util.html_unescape(href)
      manifest[id] = {
        id = id,
        href = href,
        path = resolve_package_path(book.rootdir, href),
        media_type = item.attributes["media-type"],
        properties = item_properties(item),
      }
    end
  end

  local nav_titles = {}
  if package_node.attributes and package_node.attributes["version"] == "3.0" then
    nav_titles = collect_epub3_nav(book, manifest)
  else
    nav_titles = collect_epub2_nav(book, package_node, manifest)
  end

  local fallback_index = 1
  for _, itemref in ipairs(xml.find_by_tag(spine_node, "itemref")) do
    local item = manifest[itemref.attributes["idref"]]
    if item then
      local title = nav_titles[item.path] or tostring(fallback_index)
      local chapter = {
        index = #book.chapters + 1,
        id = item.id,
        href = item.href,
        title = title,
        path = item.path,
        images = {},
        links = {},
        anchors = {},
        lines = {},
        text = "",
      }

      local ok, err = pcall(render_chapter, book, chapter, config)
      if ok and util.collapse_space(chapter.text) ~= "" then
        book.chapters[#book.chapters + 1] = chapter
      elseif not ok then
        vim.notify("Failed to render EPUB chapter " .. item.path .. ": " .. tostring(err), vim.log.levels.WARN)
      end
      fallback_index = fallback_index + 1
    end
  end

  if #book.chapters == 0 then
    error("EPUB did not contain any readable spine chapters")
  end

  improve_chapter_titles(book.chapters)

  return book
end

return M
