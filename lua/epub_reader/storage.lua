local config = require("epub_reader.config")
local paths = require("epub_reader.paths")
local state = require("epub_reader.state")
local util = require("epub_reader.util")

local M = {}

function M.ensure_setup()
  local opts = config.get()
  vim.fn.mkdir(opts.cache_dir, "p")
  vim.fn.mkdir(opts.data_dir, "p")
end

function M.load_settings(apply_reader_width)
  state.settings = util.read_json(paths.settings_file()) or {}
  if apply_reader_width ~= false and tonumber(state.settings.reader_width) then
    config.get().reader_width = config.sanitize_reader_width(state.settings.reader_width)
  end
end

function M.save_settings()
  state.settings.reader_width = config.sanitize_reader_width(config.get().reader_width)
  util.write_json(paths.settings_file(), {
    version = 1,
    reader_width = state.settings.reader_width,
    updated_at = os.time(),
  })
end

local function find_window_for_buf(buf)
  local current_win = vim.api.nvim_get_current_win()
  if vim.api.nvim_win_get_buf(current_win) == buf then
    return current_win
  end

  for _, candidate in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(candidate) == buf then
      return candidate
    end
  end

  return nil
end

local function serializable_view(view)
  if type(view) ~= "table" then
    return nil
  end

  local result = {}
  for _, key in ipairs({ "lnum", "col", "curswant", "topline", "topfill", "leftcol", "skipcol" }) do
    if view[key] ~= nil then
      result[key] = view[key]
    end
  end
  return result
end

local function chapter_for_ref(ref)
  local book = ref and state.books[ref.book_id]
  if not book then
    return nil
  end
  return book.chapters[ref.chapter]
end

local function empty_dict()
  return vim.empty_dict and vim.empty_dict() or {}
end

local function read_chapters_payload(book)
  local read = book and book.read_chapters or nil
  local result = empty_dict()

  if type(read) ~= "table" then
    return result
  end

  for path, value in pairs(read) do
    if value then
      result[path] = true
    end
  end

  return result
end

function M.read_chapters_from_position(saved)
  saved = saved or {}
  local progress = saved.progress or (saved.position and saved.position.progress) or {}
  local source = progress.read_chapters or saved.read_chapters or {}
  local result = {}

  if type(source) ~= "table" then
    return result
  end

  for key, value in pairs(source) do
    if type(key) == "number" then
      if type(value) == "string" then
        result[value] = true
      end
    elseif value then
      result[key] = true
    end
  end

  return result
end

local function mark_chapter_read(ref)
  local book = ref and state.books[ref.book_id]
  local chapter = chapter_for_ref(ref)
  if not book or not chapter then
    return
  end

  book.read_chapters = book.read_chapters or {}
  if chapter.path then
    book.read_chapters[chapter.path] = true
  end
end

function M.save_position(buf)
  local ref = state.current_ref(buf)
  if not ref then
    return
  end

  mark_chapter_read(ref)

  local win = find_window_for_buf(buf)
  local line = ref.line or 1
  local column = ref.column or 0
  local view = ref.view

  if win then
    local cursor = vim.api.nvim_win_get_cursor(win)
    line = cursor[1]
    column = cursor[2]
    local ok, saved_view = pcall(vim.api.nvim_win_call, win, vim.fn.winsaveview)
    if ok then
      view = saved_view
    end
  end

  ref.line = line
  ref.column = column
  ref.view = view

  local chapter = chapter_for_ref(ref)
  local book = state.books[ref.book_id]
  local read_chapters = read_chapters_payload(book)

  util.write_json(paths.data_file(ref.book_id), {
    version = 2,
    source = {
      path = ref.path,
      id = ref.book_id,
    },
    position = {
      type = "cursor",
      chapter_index = ref.chapter,
      chapter_path = chapter and chapter.path or ref.chapter_path,
      chapter_href = chapter and chapter.href or ref.chapter_href,
      cursor = {
        line = line,
        column = column,
      },
      view = serializable_view(view),
      anchors = empty_dict(),
      progress = {
        read_chapters = read_chapters,
      },
    },
    progress = {
      read_chapters = read_chapters,
    },
    path = ref.path,
    chapter = ref.chapter,
    chapter_path = chapter and chapter.path or ref.chapter_path,
    chapter_href = chapter and chapter.href or ref.chapter_href,
    line = line,
    column = column,
    updated_at = os.time(),
  })
end

function M.clear_reader_modified_flags()
  for buf in pairs(state.buffers) do
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_set_option_value, "modified", false, { buf = buf })
    end
  end
end

function M.save_all_positions()
  local saved_books = {}

  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    local ref = state.buffers[buf]
    if ref and not saved_books[ref.book_id] then
      M.save_position(buf)
      saved_books[ref.book_id] = true
    end
  end

  M.clear_reader_modified_flags()
end

function M.schedule_save_position(buf)
  if state.pending_saves[buf] then
    return
  end

  state.pending_saves[buf] = true
  vim.defer_fn(function()
    state.pending_saves[buf] = nil
    if vim.api.nvim_buf_is_valid(buf) and state.buffers[buf] then
      M.save_position(buf)
    end
  end, tonumber(config.get().position_save_delay) or config.defaults.position_save_delay)
end

function M.load_position(id)
  return util.read_json(paths.data_file(id)) or {}
end

local function normalize_epub_path(path)
  return util.normalize_path(util.url_decode(util.strip_fragment(path or "")))
end

function M.find_chapter_index_by_path(book, path)
  if not book or not path then
    return nil
  end

  local target = normalize_epub_path(path)
  for _, chapter in ipairs(book.chapters) do
    if normalize_epub_path(chapter.path) == target or normalize_epub_path(chapter.href) == target then
      return chapter.index
    end
  end

  return nil
end

function M.normalized_saved_position(book, saved)
  saved = saved or {}
  local position = saved.position or {}
  local cursor = position.cursor or {}

  local chapter_index = tonumber(position.chapter_index or saved.chapter) or 1
  local chapter_path = position.chapter_path or saved.chapter_path
  if chapter_path then
    chapter_index = M.find_chapter_index_by_path(book, chapter_path) or chapter_index
  end

  chapter_index = math.max(1, math.min(#book.chapters, chapter_index))

  return {
    chapter_index = chapter_index,
    line = tonumber(cursor.line or position.line or saved.line) or 1,
    column = tonumber(cursor.column or position.column or saved.column) or 0,
    view = position.view or saved.view,
  }
end

return M
