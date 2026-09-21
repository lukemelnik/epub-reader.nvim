local annotations = require("epub_reader.annotations")
local config = require("epub_reader.config")
local keymaps = require("epub_reader.keymaps")
local paths = require("epub_reader.paths")
local state = require("epub_reader.state")
local util = require("epub_reader.util")

local M = {}

local namespace = vim.api.nvim_create_namespace("epub-reader")

local function find_buffer_by_name(name)
  local normalized = vim.fn.fnamemodify(name, ":p")
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) ~= "" then
      if vim.fn.fnamemodify(vim.api.nvim_buf_get_name(buf), ":p") == normalized then
        return buf
      end
    end
  end
  return nil
end

local function normalize_open_position(position)
  if type(position) == "number" then
    return { line = position, column = 0 }
  end
  if type(position) ~= "table" then
    return { line = 1, column = 0 }
  end
  return {
    line = tonumber(position.line) or 1,
    column = tonumber(position.column or position.col) or 0,
    view = position.view,
  }
end

function M.remember(buf, book, chapter_index, position)
  position = normalize_open_position(position)
  local chapter = book.chapters[chapter_index]

  state.buffers[buf] = {
    book_id = book.id,
    path = book.path,
    chapter = chapter_index,
    chapter_path = chapter and chapter.path,
    chapter_href = chapter and chapter.href,
    line = position.line or 1,
    column = position.column or 0,
    view = position.view,
  }
  vim.b[buf].epub_reader = true
  vim.b[buf].epub_reader_book_id = book.id
  vim.b[buf].epub_reader_source = book.path
  vim.b[buf].epub_reader_chapter = chapter_index
  vim.b[buf].epub_reader_chapter_path = chapter and chapter.path or nil
end

local function scan_images(lines)
  local images = {}
  for index, line in ipairs(lines) do
    local image = util.image_path_from_markdown(line)
    if image then
      images[index] = image
    end
  end
  return images
end

local function is_markdown_table_line(line)
  line = util.trim(line or "")
  return line:sub(1, 1) == "|" and line:find("|", 2, true) ~= nil
end

local function scan_tables(lines)
  local tables = {}
  local index = 1

  while index <= #lines do
    if is_markdown_table_line(lines[index]) then
      local start_line = index
      local width = 0

      while index <= #lines and is_markdown_table_line(lines[index]) do
        width = math.max(width, vim.fn.strdisplaywidth(lines[index]))
        index = index + 1
      end

      if index - start_line >= 2 then
        tables[#tables + 1] = {
          start_line = start_line,
          end_line = index - 1,
          width = width,
        }
      end
    else
      index = index + 1
    end
  end

  return tables
end

local function scan_headings(lines)
  local headings = {}
  for index, line in ipairs(lines or {}) do
    local marks, title = line:match("^(#+)%s+(.+)$")
    if marks and title then
      title = util.collapse_space(title:gsub("%s+#*$", ""))
      if title ~= "" then
        headings[#headings + 1] = {
          line = index,
          level = #marks,
          title = title,
        }
      end
    end
  end
  return headings
end

local function set_buffer_lines(buf, lines)
  vim.bo[buf].buftype = "nowrite"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].readonly = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = config.get().filetype
  vim.bo[buf].readonly = true
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
end

local function apply_link_extmarks(buf, links)
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)

  for _, link in ipairs(links or {}) do
    local start_line = link.start_line or 1
    local end_line = link.end_line or start_line
    local start_col = link.start_col or 0
    local end_col = link.end_col or start_col

    if start_line > 0 and end_line > 0 and (end_line > start_line or end_col > start_col) then
      pcall(vim.api.nvim_buf_set_extmark, buf, namespace, start_line - 1, start_col, {
        end_row = end_line - 1,
        end_col = end_col,
        hl_group = "EpubReaderLink",
        priority = 100,
      })
    end
  end
end

function M.create_or_update_chapter_buffer(book, chapter)
  local name = paths.chapter_buffer_name(book, chapter)
  vim.fn.mkdir(vim.fn.fnamemodify(name, ":h"), "p")

  local buf = chapter.bufnr
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    buf = find_buffer_by_name(name)
  end

  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    buf = vim.api.nvim_create_buf(true, false)
    vim.api.nvim_buf_set_name(buf, name)
  end

  chapter.bufnr = buf
  M.remember(buf, book, chapter.index, state.buffers[buf])
  set_buffer_lines(buf, chapter.lines)
  vim.b[buf].epub_reader_images = scan_images(chapter.lines)
  vim.b[buf].epub_reader_tables = scan_tables(chapter.lines)
  vim.b[buf].epub_reader_headings = scan_headings(chapter.lines)
  vim.b[buf].epub_reader_links = chapter.links or {}
  vim.b[buf].epub_reader_anchors = chapter.anchors or {}
  keymaps.setup(buf)
  apply_link_extmarks(buf, chapter.links)
  annotations.apply_to_buffer(buf, book, chapter.index)

  return buf
end

function M.clamp_cursor_column(buf, line, column)
  local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ""
  column = tonumber(column) or 0
  if column < 0 then
    return 0
  end
  if column > #text then
    return #text
  end
  return column
end

function M.normalize_open_position(position)
  return normalize_open_position(position)
end

return M
