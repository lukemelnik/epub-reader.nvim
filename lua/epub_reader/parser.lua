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
    if entry:sub(1, 1) == "/" or entry:match("^%.%./") or entry:match("/%.%./") or entry:match("/%.%.$") then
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

  return book
end

return M
