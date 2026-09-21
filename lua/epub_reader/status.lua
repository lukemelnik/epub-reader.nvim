local config = require("epub_reader.config")
local state = require("epub_reader.state")

local M = {}

local highlight_augroup = vim.api.nvim_create_augroup("epub-reader-highlights", { clear = false })

local function clamp(value, min, max)
  value = tonumber(value) or min
  if value < min then
    return min
  end
  if max and value > max then
    return max
  end
  return value
end

local function status_escape(value)
  value = tostring(value or "")
  value = value:gsub("[\r\n]+", " ")
  value = value:gsub("%%", "%%%%")
  return value
end

local function visual_row_count(line, width)
  width = math.max(1, tonumber(width) or 1)
  local display_width = vim.fn.strdisplaywidth(line or "")
  return math.max(1, math.ceil(math.max(display_width, 1) / width))
end

local function chapter_visual_cache(chapter, width)
  width = math.max(1, tonumber(width) or 1)
  chapter._visual_row_cache = chapter._visual_row_cache or {}

  if chapter._visual_row_cache[width] then
    return chapter._visual_row_cache[width]
  end

  local prefix = { 0 }
  local total = 0
  for index, line in ipairs(chapter.lines or {}) do
    total = total + visual_row_count(line, width)
    prefix[index + 1] = total
  end

  local cache = {
    prefix = prefix,
    total = math.max(1, total),
  }
  chapter._visual_row_cache[width] = cache
  return cache
end

function M.render(win)
  if config.get().status_bar == false then
    return ""
  end

  win = win or 0
  local ok_buf, buf = pcall(vim.api.nvim_win_get_buf, win)
  if not ok_buf then
    return ""
  end

  local ref = state.current_ref(buf)
  local book = ref and state.books[ref.book_id]
  local chapter = book and book.chapters[ref.chapter]
  if not book or not chapter then
    return ""
  end

  local line = ref.line or 1
  local skipcol = 0
  local ok_view, view = pcall(vim.api.nvim_win_call, win, vim.fn.winsaveview)
  if ok_view and type(view) == "table" then
    line = tonumber(view.topline or view.lnum) or line
    skipcol = tonumber(view.skipcol) or 0
  else
    local ok_info, info = pcall(vim.fn.getwininfo, win)
    if ok_info and type(info) == "table" and info[1] then
      line = tonumber(info[1].topline) or line
    end
  end

  local line_count = math.max(1, #chapter.lines)
  line = clamp(line, 1, line_count)

  local width = math.max(1, vim.api.nvim_win_get_width(win) - 1)
  local cache = chapter_visual_cache(chapter, width)
  local rows_before = cache.prefix[line] or 0
  local current_line_rows = visual_row_count(chapter.lines[line], width)
  local skipped_rows = clamp(math.floor(skipcol / width), 0, math.max(0, current_line_rows - 1))
  local visual_position = rows_before + skipped_rows

  local chapter_fraction = 0
  if cache.total > 1 then
    chapter_fraction = clamp(visual_position / (cache.total - 1), 0, 1)
  end

  local total_chapters = math.max(1, #book.chapters)
  local chapter_progress = chapter_fraction * 100
  local book_progress = clamp(((ref.chapter - 1) + chapter_fraction) / total_chapters * 100, 0, 100)
  local left = string.format("%03d/%03d  %s", ref.chapter, total_chapters, chapter.title)
  local right = string.format("C %.1f%%  B %.1f%%", chapter_progress, book_progress)

  return "%#EpubReaderWinbar# " .. status_escape(left) .. "%=%#EpubReaderWinbarProgress#" .. status_escape(right) .. " "
end

function M.winbar()
  local win = tonumber(vim.g.statusline_winid) or vim.api.nvim_get_current_win()
  if not (win and vim.api.nvim_win_is_valid(win)) then
    win = vim.api.nvim_get_current_win()
  end
  return M.render(win)
end

function M.update(win)
  if config.get().status_bar == false then
    pcall(vim.api.nvim_set_option_value, "winbar", "", { win = win or 0 })
  else
    pcall(vim.api.nvim_set_option_value, "winbar", "%!v:lua.require('epub_reader').winbar()", { win = win or 0 })
  end
  pcall(vim.cmd, "redrawstatus!")
end

local function set_default_highlight(group, spec)
  spec = vim.tbl_extend("force", { default = true }, spec)
  pcall(vim.api.nvim_set_hl, 0, group, spec)
end

local function define_highlights()
  set_default_highlight("EpubReaderWinbar", { fg = "#f97316" })
  set_default_highlight("EpubReaderWinbarProgress", { fg = "#f97316", bold = true })
  set_default_highlight("EpubReaderLink", { link = "Underlined" })
  set_default_highlight("EpubReaderAnnotationMarker", { fg = "#60a5fa", bold = true })
  set_default_highlight("EpubReaderNotesSidebarTitle", { fg = "#f97316", bold = true })
  set_default_highlight("EpubReaderNotesSidebarHint", { link = "Comment" })
  set_default_highlight("EpubReaderNotesSidebarLocation", { fg = "#60a5fa", bold = true })
  set_default_highlight("EpubReaderNotesSidebarBody", { link = "Normal" })
  set_default_highlight("EpubReaderNotesSidebarQuote", { link = "Comment" })
  set_default_highlight("EpubReaderTocCurrent", { fg = "#f97316", bold = true })
  set_default_highlight("EpubReaderTocRead", { link = "DiagnosticOk" })
  set_default_highlight("EpubReaderTableBorder", { link = "FloatBorder" })
  set_default_highlight("EpubReaderTableTitle", { link = "Title" })
  set_default_highlight("EpubReaderHelpTitle", { link = "Title" })
end

function M.create_highlights()
  define_highlights()
  vim.api.nvim_clear_autocmds({ group = highlight_augroup })
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = highlight_augroup,
    callback = define_highlights,
  })
end

return M
