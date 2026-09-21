local renderer = require("epub_reader.renderer")
local util = require("epub_reader.util")
local xml = require("epub_reader.xml")

local M = {}

local function validate_zip_entries(epub_path)
  local cmd = string.format("unzip -Z1 %s 2>&1", vim.fn.shellescape(epub_path))
  local output = vim.fn.system(cmd)
  if vim.v.shell_error ~= 0 then
    error("Failed to inspect EPUB zip entries: " .. output)
  end

  for _, entry in ipairs(vim.split(output, "\n", { trimempty = true })) do
    if entry == ".." or entry:sub(1, 1) == "/" or entry:match("^%.%./") or entry:match("/%.%./") or entry:match("/%.%.$") then
      error("Refusing to extract unsafe EPUB entry: " .. entry)
    end
  end
end

local function unzip(epub_path, output_dir)
  validate_zip_entries(epub_path)
  vim.fn.delete(output_dir, "rf")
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

local function direct_children_by_tag(node, tag)
  local results = {}
  for _, child in ipairs(xml.children(node)) do
    if xml.matches_tag(child, tag) then
      results[#results + 1] = child
    end
  end
  return results
end

local function first_direct_child_by_tag(node, tag)
  return direct_children_by_tag(node, tag)[1]
end

local function append_all(target, source)
  for _, value in ipairs(source or {}) do
    target[#target + 1] = value
  end
end

local function resolved_nav_target(base_path, href)
  href = util.html_unescape(href or "")
  if href == "" then
    return nil, nil
  end

  local target_path, fragment = util.resolve_href(base_path, href)
  if fragment and fragment ~= "" then
    fragment = util.url_decode(util.html_unescape(fragment))
  else
    fragment = nil
  end

  return target_path, fragment
end

local function nav_entry(base_path, label, href, children)
  local target_path, fragment = resolved_nav_target(base_path, href)
  label = util.collapse_space(label or "")

  return {
    label = label,
    title = label,
    href = href,
    target_path = target_path,
    fragment = fragment,
    children = children or {},
  }
end

local function find_epub3_nav_item(manifest)
  for _, item in pairs(manifest) do
    if item.properties.nav then
      return item
    end
  end

  for _, item in pairs(manifest) do
    if item.id == "nav" then
      return item
    end
  end

  return nil
end

local function find_epub3_toc_nav(doc)
  local navs = xml.find_by_tag(doc, "nav")
  for _, nav in ipairs(navs) do
    local attrs = nav.attributes or {}
    local nav_type = attrs["epub:type"] or attrs["type"] or ""
    if nav_type:match("%f[%w]toc%f[%W]") or nav_type:find("toc", 1, true) then
      return nav
    end
  end

  return navs[1]
end

local parse_epub3_ol

local function parse_epub3_li(base_path, li)
  local label_node
  local href

  for _, child in ipairs(xml.children(li)) do
    if xml.matches_tag(child, "a") then
      label_node = child
      href = child.attributes and child.attributes["href"] or nil
      break
    elseif not label_node and xml.matches_tag(child, "span") then
      label_node = child
    end
  end

  local children = {}
  for _, ol in ipairs(direct_children_by_tag(li, "ol")) do
    append_all(children, parse_epub3_ol(base_path, ol))
  end

  local label = nav_text(label_node)
  if label == "" and (not href or href == "") then
    return children
  end

  return { nav_entry(base_path, label, href, children) }
end

parse_epub3_ol = function(base_path, ol)
  local entries = {}
  for _, li in ipairs(direct_children_by_tag(ol, "li")) do
    append_all(entries, parse_epub3_li(base_path, li))
  end
  return entries
end

local function collect_epub3_nav(book, manifest)
  local nav_item = find_epub3_nav_item(manifest)
  if not nav_item then
    return {}
  end

  local doc = parse_doc(book, nav_item.path)
  local nav = find_epub3_toc_nav(doc)
  if not nav then
    return {}
  end

  local ol = first_direct_child_by_tag(nav, "ol") or xml.find_first_by_tag(nav, "ol")
  if not ol then
    return {}
  end

  return parse_epub3_ol(nav_item.path, ol)
end

local function parse_epub2_nav_point(base_path, nav_point)
  local nav_label = first_direct_child_by_tag(nav_point, "navLabel")
  local text_node = nav_label and xml.find_first_by_tag(nav_label, "text") or nil
  local content = first_direct_child_by_tag(nav_point, "content")
  local href = content and content.attributes and content.attributes["src"] or nil
  local label = nav_text(text_node)
  local children = {}

  for _, child_nav_point in ipairs(direct_children_by_tag(nav_point, "navPoint")) do
    children[#children + 1] = parse_epub2_nav_point(base_path, child_nav_point)
  end

  return nav_entry(base_path, label, href, children)
end

local function collect_epub2_nav(book, package_node, manifest)
  local spine = xml.find_first_by_tag(package_node, "spine")
  if not spine then
    return {}
  end

  local toc_id = spine.attributes["toc"] or "ncx"
  local toc_item = manifest[toc_id]
  if not toc_item then
    return {}
  end

  local doc = parse_doc(book, toc_item.path)
  local nav_map = xml.find_first_by_tag(doc, "navMap") or doc
  local entries = {}

  for _, nav_point in ipairs(direct_children_by_tag(nav_map, "navPoint")) do
    entries[#entries + 1] = parse_epub2_nav_point(toc_item.path, nav_point)
  end

  return entries
end

local function collect_nav_titles(nav)
  local titles = {}
  local fallback_titles = {}

  local function visit(entries)
    for _, entry in ipairs(entries or {}) do
      if entry.target_path and entry.label and entry.label ~= "" then
        if entry.fragment then
          fallback_titles[entry.target_path] = fallback_titles[entry.target_path] or entry.label
        else
          titles[entry.target_path] = titles[entry.target_path] or entry.label
        end
      end
      visit(entry.children)
    end
  end

  visit(nav)

  for path, title in pairs(fallback_titles) do
    titles[path] = titles[path] or title
  end

  return titles
end

local function normalized_epub_path(path)
  return util.normalize_path(util.url_decode(util.strip_fragment(path or "")))
end

local function find_chapter_index_by_path(book, path)
  if not path then
    return nil
  end

  local target = normalized_epub_path(path)
  for _, chapter in ipairs(book.chapters or {}) do
    if normalized_epub_path(chapter.path) == target or normalized_epub_path(chapter.href) == target then
      return chapter.index
    end
  end

  return nil
end

local function assign_nav_chapters(book)
  local function visit(entries)
    for _, entry in ipairs(entries or {}) do
      entry.chapter_index = find_chapter_index_by_path(book, entry.target_path)
      visit(entry.children)
    end
  end

  visit(book.nav)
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
    nav = {},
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
    book.meta.identifier = metadata_value(metadata, "identifier")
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

  book.nav = collect_epub3_nav(book, manifest)
  if #book.nav == 0 then
    book.nav = collect_epub2_nav(book, package_node, manifest)
  end

  local nav_titles = collect_nav_titles(book.nav)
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

      local ok, err = pcall(renderer.render_chapter, book, chapter, config)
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

  renderer.improve_chapter_titles(book.chapters)
  assign_nav_chapters(book)

  return book
end

return M
