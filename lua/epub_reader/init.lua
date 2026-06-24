local parser = require("epub_reader.parser")
local util = require("epub_reader.util")

local M = {}

local defaults = {
  auto_open = false,
  cache_dir = vim.fn.stdpath("cache") .. "/epub-reader",
  data_dir = vim.fn.stdpath("data") .. "/epub-reader",
  filetype = "markdown",
  conceallevel = 2,
  reader_width = 88,
  reader_width_min = 40,
  reader_width_max = 160,
  reader_width_step = 4,
  margins = true,
  cursor = false,
  hide_cursor = true,
  hidden_guicursor = "a:ver1-blinkwait0-blinkon0-blinkoff0",
  smooth_scroll = true,
  scroll_navigation = true,
  scrolloff = 3,
  status_bar = true,
  table_popup_padding = 4,
  position_save_delay = 1000,
  image_link_style = "plain",
  sanitize_image_paths = true,
  integrations = {
    snacks_image = true,
    render_markdown = true,
  },
  keymaps = {
    next = "]c",
    prev = "[c",
    toc = "gt",
    chapter_toc = "gT",
    image = "gi",
    link = "<CR>",
    table = "T",
    help = "?",
    width_increase = { "+", "=" },
    width_decrease = "-",
    scroll_down = { "j", "<Down>" },
    scroll_up = { "k", "<Up>" },
    toggle_cursor = "C",
    mouse_link = "<2-LeftMouse>",
    navigate_left = "<C-h>",
    navigate_right = "<C-l>",
  },
}

local config = vim.deepcopy(defaults)
local state = {
  books = {},
  buffers = {},
  layouts = {},
  settings = {},
  pending_saves = {},
  margins_enabled = true,
  cursor_enabled = false,
  saved_guicursor = nil,
}

local augroup = vim.api.nvim_create_augroup("epub-reader", { clear = true })
local namespace = vim.api.nvim_create_namespace("epub-reader")

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "epub-reader.nvim" })
end

local function book_id(path)
  local normalized = vim.fn.fnamemodify(path, ":p")
  if vim.fn.exists("*sha256") == 1 then
    return vim.fn.sha256(normalized):sub(1, 16)
  end
  return util.safe_segment(normalized):sub(1, 16)
end

local function data_file(id)
  return util.join(config.data_dir, id .. ".json")
end

local function settings_file()
  return util.join(config.data_dir, "settings.json")
end

local function buffer_dir(id)
  return util.join(config.cache_dir, "buffers", id)
end

local function chapter_buffer_name(book, chapter)
  local filename = string.format("%03d-%s.md", chapter.index, util.safe_segment(chapter.title))
  return util.join(buffer_dir(book.id), filename)
end

local function current_ref(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  return state.buffers[buf]
end

local function current_book()
  local ref = current_ref()
  if not ref then
    return nil, nil
  end
  return state.books[ref.book_id], ref
end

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

local function restore_cursor_visibility()
  if state.saved_guicursor then
    vim.o.guicursor = state.saved_guicursor
    state.saved_guicursor = nil
  end
end

local function apply_cursor_visibility()
  if config.hide_cursor == false then
    restore_cursor_visibility()
    return
  end

  local ref = current_ref()
  if ref and not state.cursor_enabled then
    if not state.saved_guicursor then
      state.saved_guicursor = vim.o.guicursor
    end
    vim.o.guicursor = config.hidden_guicursor or defaults.hidden_guicursor
    return
  end

  restore_cursor_visibility()
end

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

local function reader_width_max()
  local max = tonumber(config.reader_width_max)
  if max and max > 0 then
    return max
  end
  return nil
end

local function sanitize_reader_width(value)
  local min = tonumber(config.reader_width_min) or defaults.reader_width_min
  local width = math.floor((tonumber(value) or defaults.reader_width) + 0.5)
  return clamp(width, min, reader_width_max())
end

local function load_settings(apply_reader_width)
  state.settings = util.read_json(settings_file()) or {}
  if apply_reader_width ~= false and tonumber(state.settings.reader_width) then
    config.reader_width = sanitize_reader_width(state.settings.reader_width)
  end
end

local function save_settings()
  state.settings.reader_width = sanitize_reader_width(config.reader_width)
  util.write_json(settings_file(), {
    version = 1,
    reader_width = state.settings.reader_width,
    updated_at = os.time(),
  })
end

local function set_win_option(win, name, value)
  pcall(vim.api.nvim_set_option_value, name, value, { win = win or 0 })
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

local function reader_statusline(win)
  if config.status_bar == false then
    return ""
  end

  win = win or 0
  local ok_buf, buf = pcall(vim.api.nvim_win_get_buf, win)
  if not ok_buf then
    return ""
  end

  local ref = current_ref(buf)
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

local function update_reader_status(win)
  if config.status_bar == false then
    set_win_option(win or 0, "winbar", "")
  else
    set_win_option(win or 0, "winbar", "%!v:lua.require('epub_reader').winbar()")
  end
  pcall(vim.cmd, "redrawstatus!")
end

local function set_reading_window_options(win)
  win = win or 0
  set_win_option(win, "wrap", true)
  set_win_option(win, "linebreak", true)
  set_win_option(win, "breakindent", true)
  set_win_option(win, "number", false)
  set_win_option(win, "relativenumber", false)
  set_win_option(win, "signcolumn", "no")
  set_win_option(win, "conceallevel", config.conceallevel)
  set_win_option(win, "spell", false)
  set_win_option(win, "cursorline", false)
  set_win_option(win, "cursorcolumn", false)
  set_win_option(win, "scrolloff", tonumber(config.scrolloff) or defaults.scrolloff)
  if config.smooth_scroll ~= false then
    set_win_option(win, "smoothscroll", true)
  end
  update_reader_status(win)
end

local function is_valid_win(win)
  return win and vim.api.nvim_win_is_valid(win)
end

local function is_floating_win(win)
  if not is_valid_win(win) then
    return false
  end
  return vim.api.nvim_win_get_config(win).relative ~= ""
end

local function is_margin_buffer(buf)
  return vim.api.nvim_buf_is_valid(buf) and vim.b[buf].epub_reader_margin == true
end

local function is_margin_window(win)
  return is_valid_win(win) and is_margin_buffer(vim.api.nvim_win_get_buf(win))
end

local function close_window(win)
  if is_valid_win(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
end

local function close_layout(layout)
  if not layout then
    return
  end
  close_window(layout.left_win)
  close_window(layout.right_win)
  layout.left_win = nil
  layout.right_win = nil
end

local function find_normal_window()
  local current = vim.api.nvim_get_current_win()
  if is_valid_win(current) and not is_floating_win(current) and not is_margin_window(current) then
    return current
  end

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not is_floating_win(win) and not is_margin_window(win) then
      return win
    end
  end
  return current
end

local function layout_for_window(win)
  for _, layout in pairs(state.layouts) do
    if layout.reader_win == win or layout.left_win == win or layout.right_win == win then
      return layout
    end
  end
  return nil
end

local function current_base_window(book)
  local layout = state.layouts[book.id]
  if layout and is_valid_win(layout.reader_win) then
    return layout.reader_win, layout
  end

  local current = vim.api.nvim_get_current_win()
  local current_layout = layout_for_window(current)
  if current_layout and is_valid_win(current_layout.reader_win) then
    return current_layout.reader_win, current_layout
  end

  return find_normal_window(), layout
end

local function create_margin_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].epub_reader_margin = true
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  return buf
end

local function set_margin_window_options(win)
  set_win_option(win, "number", false)
  set_win_option(win, "relativenumber", false)
  set_win_option(win, "signcolumn", "no")
  set_win_option(win, "foldcolumn", "0")
  set_win_option(win, "wrap", false)
  set_win_option(win, "cursorline", false)
  set_win_option(win, "winfixwidth", true)
  set_win_option(win, "statusline", " ")
  set_win_option(win, "winbar", "")
  set_win_option(win, "fillchars", "eob:\\ ")
end

local function create_margin_window(reader_win, side)
  if not is_valid_win(reader_win) then
    return nil
  end

  local previous = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(reader_win)
  if side == "left" then
    vim.cmd("silent keepalt leftabove vertical split")
  else
    vim.cmd("silent keepalt rightbelow vertical split")
  end

  local margin_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(margin_win, create_margin_buffer())
  set_margin_window_options(margin_win)

  if is_valid_win(reader_win) then
    vim.api.nvim_set_current_win(reader_win)
  elseif is_valid_win(previous) then
    vim.api.nvim_set_current_win(previous)
  end

  return margin_win
end

local function layout_total_width(layout)
  local total = 0
  for _, key in ipairs({ "left_win", "reader_win", "right_win" }) do
    local win = layout[key]
    if is_valid_win(win) then
      total = total + vim.api.nvim_win_get_width(win)
    end
  end
  return total
end

local function resize_reader_layout(layout)
  if not layout or not is_valid_win(layout.reader_win) then
    return
  end

  if config.margins == false or state.margins_enabled == false then
    close_layout(layout)
    set_reading_window_options(layout.reader_win)
    return
  end

  local total_width = layout_total_width(layout)
  if total_width <= 0 then
    return
  end

  local reader_width = math.min(sanitize_reader_width(config.reader_width), total_width)
  local margin_total = total_width - reader_width

  if margin_total < 4 then
    close_layout(layout)
    set_reading_window_options(layout.reader_win)
    return
  end

  if not is_valid_win(layout.left_win) then
    layout.left_win = create_margin_window(layout.reader_win, "left")
  end
  if not is_valid_win(layout.right_win) then
    layout.right_win = create_margin_window(layout.reader_win, "right")
  end

  local left_width = math.max(1, math.floor(margin_total / 2))
  local right_width = math.max(1, margin_total - left_width)

  pcall(vim.api.nvim_win_set_width, layout.left_win, left_width)
  pcall(vim.api.nvim_win_set_width, layout.right_win, right_width)
  pcall(vim.api.nvim_win_set_width, layout.reader_win, reader_width)
  set_margin_window_options(layout.left_win)
  set_margin_window_options(layout.right_win)
  set_reading_window_options(layout.reader_win)
end

local function update_reader_window(win)
  if not is_valid_win(win) then
    return
  end

  local layout = layout_for_window(win)
  if layout then
    resize_reader_layout(layout)
  elseif not is_margin_window(win) then
    set_reading_window_options(win)
  end
end

local function refresh_reader_layouts()
  for id, layout in pairs(state.layouts) do
    if not is_valid_win(layout.reader_win) then
      close_layout(layout)
      state.layouts[id] = nil
    else
      resize_reader_layout(layout)
    end
  end
end

local function skip_margin_window(win)
  if not is_margin_window(win) then
    return
  end

  local layout = layout_for_window(win)
  if not layout or not is_valid_win(layout.reader_win) then
    return
  end

  local previous_win = vim.fn.win_getid(vim.fn.winnr("#"))
  vim.schedule(function()
    if not is_valid_win(win) or vim.api.nvim_get_current_win() ~= win then
      return
    end

    local command
    if win == layout.left_win then
      command = previous_win == layout.reader_win and "wincmd h" or "wincmd l"
    elseif win == layout.right_win then
      command = previous_win == layout.reader_win and "wincmd l" or "wincmd h"
    end

    if command then
      pcall(vim.cmd, command)
    end

    local current = vim.api.nvim_get_current_win()
    if current == win or is_margin_window(current) then
      pcall(vim.api.nvim_set_current_win, layout.reader_win)
    end
  end)
end

local function show_chapter_buffer(book, buf)
  local reader_win, layout = current_base_window(book)
  if not is_valid_win(reader_win) then
    reader_win = find_normal_window()
  end

  if not layout then
    layout = {
      reader_win = reader_win,
    }
    state.layouts[book.id] = layout
  else
    layout.reader_win = reader_win
  end

  vim.api.nvim_win_set_buf(reader_win, buf)
  vim.api.nvim_set_current_win(reader_win)
  resize_reader_layout(layout)
  return reader_win
end

local function attach_integrations(buf)
  local integrations = config.integrations or {}

  if integrations.snacks_image ~= false then
    pcall(function()
      local snacks = rawget(_G, "Snacks")
      if snacks and snacks.image and snacks.image.doc then
        snacks.image.doc.attach(buf)
      end
    end)
  end

  if integrations.render_markdown ~= false then
    pcall(function()
      vim.api.nvim_buf_call(buf, function()
        local state_module = require("render-markdown.state")
        state_module.cache[buf] = nil

        local render_markdown = require("render-markdown")
        render_markdown.buf_enable()
        render_markdown.render({
          buf = buf,
          config = {
            anti_conceal = {
              enabled = false,
            },
          },
        })
      end)
    end)
  end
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

local function read_chapters_payload(book)
  local read = book and book.read_chapters or nil
  local result = vim.empty_dict and vim.empty_dict() or {}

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

local function read_chapters_from_position(saved)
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

local function save_position(buf)
  local ref = current_ref(buf)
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

  util.write_json(data_file(ref.book_id), {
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
      anchors = vim.empty_dict and vim.empty_dict() or {},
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

local function clear_reader_modified_flags()
  for buf in pairs(state.buffers) do
    if vim.api.nvim_buf_is_valid(buf) then
      pcall(vim.api.nvim_set_option_value, "modified", false, { buf = buf })
    end
  end
end

local function save_all_positions()
  local saved_books = {}

  for _, win in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(win)
    local ref = state.buffers[buf]
    if ref and not saved_books[ref.book_id] then
      save_position(buf)
      saved_books[ref.book_id] = true
    end
  end

  clear_reader_modified_flags()
end

local function schedule_save_position(buf)
  if state.pending_saves[buf] then
    return
  end

  state.pending_saves[buf] = true
  vim.defer_fn(function()
    state.pending_saves[buf] = nil
    if vim.api.nvim_buf_is_valid(buf) and state.buffers[buf] then
      save_position(buf)
    end
  end, tonumber(config.position_save_delay) or defaults.position_save_delay)
end

local function load_position(id)
  return util.read_json(data_file(id)) or {}
end

local function normalize_epub_path(path)
  return util.normalize_path(util.url_decode(util.strip_fragment(path or "")))
end

local function find_chapter_index_by_path(book, path)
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

local function normalized_saved_position(book, saved)
  saved = saved or {}
  local position = saved.position or {}
  local cursor = position.cursor or {}

  local chapter_index = tonumber(position.chapter_index or saved.chapter) or 1
  local chapter_path = position.chapter_path or saved.chapter_path
  if chapter_path then
    chapter_index = find_chapter_index_by_path(book, chapter_path) or chapter_index
  end

  return {
    chapter_index = clamp(chapter_index, 1, #book.chapters),
    line = tonumber(cursor.line or position.line or saved.line) or 1,
    column = tonumber(cursor.column or position.column or saved.column) or 0,
    view = position.view or saved.view,
  }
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

local function remember_buffer(buf, book, chapter_index, position)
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

local function normalize_keymaps(value)
  if value == nil or value == false then
    return {}
  end
  if type(value) == "table" then
    return value
  end
  return { value }
end

local function setup_buffer_keymaps(buf)
  local maps = config.keymaps or {}
  if maps.next then
    vim.keymap.set("n", maps.next, M.next_chapter, { buffer = buf, desc = "Next EPUB chapter" })
  end
  if maps.prev then
    vim.keymap.set("n", maps.prev, M.prev_chapter, { buffer = buf, desc = "Previous EPUB chapter" })
  end
  if maps.toc then
    vim.keymap.set("n", maps.toc, M.toc, { buffer = buf, desc = "EPUB book table of contents" })
  end
  if maps.chapter_toc then
    vim.keymap.set("n", maps.chapter_toc, M.chapter_toc, { buffer = buf, desc = "EPUB chapter outline" })
  end
  if maps.image then
    vim.keymap.set("n", maps.image, M.open_image, { buffer = buf, desc = "Open EPUB image" })
  end
  if maps.link then
    vim.keymap.set("n", maps.link, M.follow_link, { buffer = buf, desc = "Follow EPUB link" })
  end
  if maps.mouse_link then
    vim.keymap.set("n", maps.mouse_link, M.follow_link_at_mouse, { buffer = buf, desc = "Follow EPUB link under mouse" })
  end
  if maps.table then
    vim.keymap.set("n", maps.table, M.open_table, { buffer = buf, desc = "Open EPUB table" })
  end
  if maps.help then
    vim.keymap.set("n", maps.help, M.help, { buffer = buf, desc = "EPUB reader help" })
  end
  for _, lhs in ipairs(normalize_keymaps(maps.width_increase)) do
    vim.keymap.set("n", lhs, M.increase_width, { buffer = buf, desc = "Increase EPUB reader width" })
  end
  for _, lhs in ipairs(normalize_keymaps(maps.width_decrease)) do
    vim.keymap.set("n", lhs, M.decrease_width, { buffer = buf, desc = "Decrease EPUB reader width" })
  end
  if config.scroll_navigation ~= false then
    local down_maps = maps.scroll_down or maps.visual_down
    local up_maps = maps.scroll_up or maps.visual_up
    for _, lhs in ipairs(normalize_keymaps(down_maps)) do
      vim.keymap.set("n", lhs, M.scroll_down, { buffer = buf, desc = "Scroll EPUB down" })
    end
    for _, lhs in ipairs(normalize_keymaps(up_maps)) do
      vim.keymap.set("n", lhs, M.scroll_up, { buffer = buf, desc = "Scroll EPUB up" })
    end
  end
  for _, lhs in ipairs(normalize_keymaps(maps.toggle_margins)) do
    vim.keymap.set("n", lhs, M.toggle_margins, { buffer = buf, desc = "Toggle EPUB reader margins" })
  end
  for _, lhs in ipairs(normalize_keymaps(maps.toggle_cursor)) do
    vim.keymap.set("n", lhs, M.toggle_cursor, { buffer = buf, desc = "Toggle EPUB reader cursor" })
  end
  for _, lhs in ipairs(normalize_keymaps(maps.navigate_left)) do
    vim.keymap.set("n", lhs, M.navigate_left, { buffer = buf, desc = "Navigate left from EPUB reader" })
  end
  for _, lhs in ipairs(normalize_keymaps(maps.navigate_right)) do
    vim.keymap.set("n", lhs, M.navigate_right, { buffer = buf, desc = "Navigate right from EPUB reader" })
  end
end

local function set_buffer_lines(buf, lines)
  vim.bo[buf].buftype = "nowrite"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].readonly = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].filetype = config.filetype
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

local function create_or_update_chapter_buffer(book, chapter)
  local name = chapter_buffer_name(book, chapter)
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
  remember_buffer(buf, book, chapter.index, state.buffers[buf])
  set_buffer_lines(buf, chapter.lines)
  vim.b[buf].epub_reader_images = scan_images(chapter.lines)
  vim.b[buf].epub_reader_tables = scan_tables(chapter.lines)
  vim.b[buf].epub_reader_headings = scan_headings(chapter.lines)
  vim.b[buf].epub_reader_links = chapter.links or {}
  vim.b[buf].epub_reader_anchors = chapter.anchors or {}
  setup_buffer_keymaps(buf)
  apply_link_extmarks(buf, chapter.links)

  return buf
end

local function clamp_cursor_column(buf, line, column)
  local text = vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ""
  return clamp(column or 0, 0, #text)
end

local function restore_view(win, view, line, column)
  if type(view) ~= "table" then
    return false
  end

  local restored = vim.deepcopy(view)
  restored.lnum = line
  restored.col = column
  return pcall(vim.api.nvim_win_call, win, function()
    vim.fn.winrestview(restored)
  end)
end

local function open_chapter(book, chapter_index, position)
  chapter_index = math.max(1, math.min(#book.chapters, chapter_index))
  local chapter = book.chapters[chapter_index]
  local buf = create_or_update_chapter_buffer(book, chapter)
  local open_position = normalize_open_position(position)

  local win = show_chapter_buffer(book, buf)
  attach_integrations(buf)

  local line = math.max(1, math.min(open_position.line or 1, vim.api.nvim_buf_line_count(buf)))
  local column = clamp_cursor_column(buf, line, open_position.column or 0)
  pcall(vim.api.nvim_win_set_cursor, win, { line, column })

  if not restore_view(win, open_position.view, line, column) then
    pcall(vim.api.nvim_win_call, win, function()
      vim.cmd("normal! zv")
    end)
  end
  update_reader_window(win)
  apply_cursor_visibility()

  remember_buffer(buf, book, chapter_index, {
    line = line,
    column = column,
    view = open_position.view,
  })
  save_position(buf)
end

local function ensure_setup()
  vim.fn.mkdir(config.cache_dir, "p")
  vim.fn.mkdir(config.data_dir, "p")
end

local function link_at_cursor(buf, line, column)
  local links = vim.b[buf].epub_reader_links or {}

  for _, link in ipairs(links) do
    local start_line = link.start_line or 1
    local end_line = link.end_line or start_line
    local start_col = link.start_col or 0
    local end_col = link.end_col or start_col

    local after_start = line > start_line or (line == start_line and column >= start_col)
    local before_end = line < end_line or (line == end_line and column < end_col)
    if after_start and before_end then
      return link
    end
  end

  return nil
end

local function open_external_url(url)
  if vim.ui and vim.ui.open then
    local ok = pcall(vim.ui.open, url)
    if ok then
      return
    end
  end
  util.open_path(url)
end

local function find_anchor(chapter, fragment)
  if not chapter or not fragment or fragment == "" then
    return nil
  end

  local anchors = chapter.anchors or {}
  return anchors[fragment] or anchors[util.url_decode(fragment)] or anchors[util.html_unescape(fragment)]
end

function M.open(path)
  if not path or path == "" then
    notify("Provide an EPUB path", vim.log.levels.ERROR)
    return
  end

  ensure_setup()

  local normalized = vim.fn.fnamemodify(path, ":p")
  if vim.fn.filereadable(normalized) ~= 1 then
    notify("EPUB not found: " .. normalized, vim.log.levels.ERROR)
    return
  end

  local id = book_id(normalized)
  local extract_dir = util.join(config.cache_dir, "extracted", id)
  local ok, book_or_error = pcall(parser.parse, normalized, extract_dir, config)
  if not ok then
    notify(tostring(book_or_error), vim.log.levels.ERROR)
    return
  end

  local book = book_or_error
  book.id = id

  local saved = load_position(id)
  book.read_chapters = read_chapters_from_position(saved)
  state.books[id] = book

  local position = normalized_saved_position(book, saved)
  open_chapter(book, position.chapter_index, position)
  notify("Opened " .. book.title)
end

function M.next_chapter()
  local book, ref = current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  save_position(vim.api.nvim_get_current_buf())
  if ref.chapter >= #book.chapters then
    notify("Already at the last chapter")
    return
  end

  open_chapter(book, ref.chapter + 1, { line = 1, column = 0 })
end

function M.prev_chapter()
  local book, ref = current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  save_position(vim.api.nvim_get_current_buf())
  if ref.chapter <= 1 then
    notify("Already at the first chapter")
    return
  end

  open_chapter(book, ref.chapter - 1, { line = 1, column = 0 })
end

function M.toc()
  local book, ref = current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local original_buf = vim.api.nvim_get_current_buf()
  local original_win = vim.api.nvim_get_current_win()
  local original_view = vim.fn.winsaveview()

  local choices = {}
  local read_chapters = book.read_chapters or {}
  for _, chapter in ipairs(book.chapters) do
    local current = chapter.index == ref.chapter
    local read = read_chapters[chapter.path] == true
    choices[#choices + 1] = {
      index = chapter.index,
      label = string.format("%s %s %03d/%03d  %s", current and "▶" or " ", read and "✓" or " ", chapter.index, #book.chapters, chapter.title),
    }
  end

  vim.ui.select(choices, {
    prompt = "EPUB book table of contents",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if choice then
      save_position(original_buf)
      open_chapter(book, choice.index, { line = 1, column = 0 })
    elseif is_valid_win(original_win) and vim.api.nvim_win_get_buf(original_win) == original_buf then
      pcall(vim.api.nvim_win_call, original_win, function()
        vim.fn.winrestview(original_view)
      end)
    end
  end)
end

function M.chapter_toc()
  local book, ref = current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local headings = vim.b[buf].epub_reader_headings or {}
  if #headings == 0 then
    notify("No headings in this chapter", vim.log.levels.WARN)
    return
  end

  local original_win = vim.api.nvim_get_current_win()
  local original_view = vim.fn.winsaveview()
  local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
  local choices = {}

  for _, heading in ipairs(headings) do
    local current = heading.line == cursor_line
    choices[#choices + 1] = {
      line = heading.line,
      label = string.format("%s %s%s", current and "▶" or " ", string.rep("  ", math.max(0, heading.level - 1)), heading.title),
    }
  end

  vim.ui.select(choices, {
    prompt = "EPUB chapter outline",
    format_item = function(item)
      return item.label
    end,
  }, function(choice)
    if choice then
      local line = math.max(1, math.min(choice.line, vim.api.nvim_buf_line_count(buf)))
      pcall(vim.api.nvim_win_set_cursor, original_win, { line, 0 })
      pcall(vim.api.nvim_win_call, original_win, function()
        vim.cmd("normal! zvzz")
      end)
      save_position(buf)
    elseif is_valid_win(original_win) and vim.api.nvim_win_get_buf(original_win) == buf then
      pcall(vim.api.nvim_win_call, original_win, function()
        vim.fn.winrestview(original_view)
      end)
    end
  end)
end

local function follow_link_target(book, ref, buf, link)
  if link.type == "external" and link.url and link.url:match("^https?://") then
    open_external_url(link.url)
    return
  end

  if link.type ~= "internal" then
    notify("Unsupported EPUB link: " .. (link.href or ""), vim.log.levels.WARN)
    return
  end

  local target_index = find_chapter_index_by_path(book, link.target_path or ref.chapter_path)
  if not target_index then
    notify("EPUB link target not found: " .. (link.href or link.target_path or ""), vim.log.levels.WARN)
    return
  end

  local target_chapter = book.chapters[target_index]
  local anchor = find_anchor(target_chapter, link.fragment)
  local position = {
    line = anchor and anchor.line or 1,
    column = anchor and anchor.col or 0,
  }

  save_position(buf)
  if target_index == ref.chapter then
    local line = math.max(1, math.min(position.line, vim.api.nvim_buf_line_count(buf)))
    local column = clamp_cursor_column(buf, line, position.column)
    pcall(vim.api.nvim_win_set_cursor, 0, { line, column })
    pcall(vim.cmd, "normal! zv")
    save_position(buf)
    update_reader_status(0)
  else
    open_chapter(book, target_index, position)
  end
end

function M.follow_link()
  local book, ref = current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local link = link_at_cursor(buf, cursor[1], cursor[2])

  if not link then
    notify("No EPUB link under cursor", vim.log.levels.WARN)
    return
  end

  follow_link_target(book, ref, buf, link)
end

function M.follow_link_at_mouse()
  local mouse = vim.fn.getmousepos()
  local win = tonumber(mouse.winid)
  if not is_valid_win(win) then
    return
  end

  local buf = vim.api.nvim_win_get_buf(win)
  local ref = current_ref(buf)
  local book = ref and state.books[ref.book_id]
  if not book then
    return
  end

  local line = tonumber(mouse.line) or 1
  local column = math.max(0, (tonumber(mouse.column) or 1) - 1)
  local link = link_at_cursor(buf, line, column)
  if not link then
    pcall(vim.api.nvim_set_current_win, win)
    pcall(vim.api.nvim_win_set_cursor, win, { math.max(1, math.min(line, vim.api.nvim_buf_line_count(buf))), clamp_cursor_column(buf, line, column) })
    return
  end

  pcall(vim.api.nvim_set_current_win, win)
  pcall(vim.api.nvim_win_set_cursor, win, { math.max(1, math.min(line, vim.api.nvim_buf_line_count(buf))), clamp_cursor_column(buf, line, column) })
  follow_link_target(book, ref, buf, link)
end

local function table_at_or_near_cursor(buf, line)
  local tables = vim.b[buf].epub_reader_tables or {}
  for _, table_info in ipairs(tables) do
    if line >= table_info.start_line and line <= table_info.end_line then
      return table_info
    end
  end

  local nearest
  local nearest_distance
  for _, table_info in ipairs(tables) do
    local distance
    if line < table_info.start_line then
      distance = table_info.start_line - line
    else
      distance = line - table_info.end_line
    end

    if distance <= 3 and (not nearest_distance or distance < nearest_distance) then
      nearest = table_info
      nearest_distance = distance
    end
  end

  return nearest
end

function M.open_table()
  local source_buf = vim.api.nvim_get_current_buf()
  local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
  local table_info = table_at_or_near_cursor(source_buf, cursor_line)

  if not table_info then
    notify("No EPUB table near the cursor", vim.log.levels.WARN)
    return
  end

  local lines = vim.api.nvim_buf_get_lines(source_buf, table_info.start_line - 1, table_info.end_line, false)
  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end

  local padding = tonumber(config.table_popup_padding) or defaults.table_popup_padding
  local popup_width = math.min(math.max(width + padding, 40), math.max(40, vim.o.columns - 4))
  local popup_height = math.min(#lines, math.max(5, vim.o.lines - 6))
  local buf = vim.api.nvim_create_buf(false, true)

  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = config.filetype
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - popup_height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - popup_width) / 2)),
    width = popup_width,
    height = popup_height,
    style = "minimal",
    border = "rounded",
    title = " EPUB table ",
    title_pos = "center",
  })

  set_win_option(win, "wrap", false)
  set_win_option(win, "linebreak", false)
  set_win_option(win, "sidescroll", 1)
  set_win_option(win, "sidescrolloff", 8)
  set_win_option(win, "conceallevel", config.conceallevel)

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true })
end

function M.open_image()
  local buf = vim.api.nvim_get_current_buf()
  local row = vim.api.nvim_win_get_cursor(0)[1]
  local images = vim.b[buf].epub_reader_images or {}
  local image = images[row]

  if not image then
    local line = vim.api.nvim_buf_get_lines(buf, row - 1, row, false)[1] or ""
    image = util.image_path_from_markdown(line)
  end

  if not image then
    notify("No EPUB image on the current line", vim.log.levels.WARN)
    return
  end

  local ok = pcall(function()
    local snacks = rawget(_G, "Snacks")
    if not snacks or not snacks.image then
      error("Snacks image is not available")
    end
    snacks.image.hover()
  end)

  if not ok then
    util.open_path(image)
  end
end

function M.increase_width()
  local step = tonumber(config.reader_width_step) or defaults.reader_width_step
  config.reader_width = sanitize_reader_width((tonumber(config.reader_width) or defaults.reader_width) + step)
  save_settings()
  refresh_reader_layouts()
  notify("EPUB reader width: " .. config.reader_width)
end

function M.decrease_width()
  local step = tonumber(config.reader_width_step) or defaults.reader_width_step
  config.reader_width = sanitize_reader_width((tonumber(config.reader_width) or defaults.reader_width) - step)
  save_settings()
  refresh_reader_layouts()
  notify("EPUB reader width: " .. config.reader_width)
end

local function normal_counted(command)
  local count = math.max(1, vim.v.count1 or 1)
  vim.cmd("normal! " .. count .. command)
end

local function feed_normal_counted(keys)
  local count = math.max(1, vim.v.count1 or 1)
  local typed = vim.api.nvim_replace_termcodes(count .. keys, true, false, true)
  vim.api.nvim_feedkeys(typed, "nx", false)
end

function M.scroll_down()
  if state.cursor_enabled then
    normal_counted("gj")
    update_reader_status(0)
  else
    feed_normal_counted("<C-e>")
    vim.schedule(function()
      schedule_save_position(vim.api.nvim_get_current_buf())
      update_reader_status(0)
    end)
  end
end

function M.scroll_up()
  if state.cursor_enabled then
    normal_counted("gk")
    update_reader_status(0)
  else
    feed_normal_counted("<C-y>")
    vim.schedule(function()
      schedule_save_position(vim.api.nvim_get_current_buf())
      update_reader_status(0)
    end)
  end
end

function M.toggle_cursor()
  state.cursor_enabled = not state.cursor_enabled
  apply_cursor_visibility()
  notify("EPUB reader cursor " .. (state.cursor_enabled and "enabled" or "hidden"))
end

local function run_tmux_aware_navigation(direction)
  local command = direction == "left" and "TmuxNavigateLeft" or "TmuxNavigateRight"
  local fallback = direction == "left" and "wincmd h" or "wincmd l"
  local book, ref = current_book()
  local layout = ref and state.layouts[ref.book_id] or nil

  restore_cursor_visibility()

  if layout and is_valid_win(layout.reader_win) then
    close_layout(layout)
  end

  if vim.fn.exists(":" .. command) == 2 then
    pcall(vim.cmd, command)
  else
    pcall(vim.cmd, fallback)
  end

  if layout and is_valid_win(layout.reader_win) then
    vim.schedule(function()
      if vim.api.nvim_get_current_win() == layout.reader_win then
        resize_reader_layout(layout)
      end
    end)
  end
end

function M.navigate_left()
  run_tmux_aware_navigation("left")
end

function M.navigate_right()
  run_tmux_aware_navigation("right")
end

function M.toggle_margins()
  state.margins_enabled = not state.margins_enabled
  refresh_reader_layouts()
  notify("EPUB reader margins " .. (state.margins_enabled and "enabled" or "disabled"))
end

function M.help()
  local maps = config.keymaps or {}
  local lines = {
    "epub-reader.nvim",
    "",
    string.format("%s / %s  next / previous chapter", maps.next or "]c", maps.prev or "[c"),
    string.format("%s  book table of contents", maps.toc or "gt"),
    string.format("%s  current chapter outline", maps.chapter_toc or "gT"),
    string.format("%s  follow link under cursor", maps.link or "<CR>"),
    string.format("%s  follow link under mouse", maps.mouse_link or "<2-LeftMouse>"),
    string.format("%s  toggle cursor navigation mode", maps.toggle_cursor or "C"),
    string.format("%s  open table near cursor in a wide popup", maps.table or "T"),
    string.format("%s / %s  scroll viewport down / up", "j or <Down>", "k or <Up>"),
    string.format("%s  open image on current line", maps.image or "gi"),
    string.format("%s / %s  wider / narrower reader", "+ or =", "-"),
    ":EpubReaderToggleCursor  toggle cursor navigation mode",
    ":EpubReaderToggleMargins  toggle side margins for full-width reading",
    "zl / zh  scroll horizontally inside table popup",
    "q / <Esc>  close this help",
  }

  local width = 0
  for _, line in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(line))
  end
  width = math.min(math.max(width + 4, 40), math.max(40, vim.o.columns - 4))
  local height = #lines
  local buf = vim.api.nvim_create_buf(false, true)

  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " EPUB reader help ",
    title_pos = "center",
  })

  local function close()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end

  vim.keymap.set("n", "q", close, { buffer = buf, nowait = true })
  vim.keymap.set("n", "<Esc>", close, { buffer = buf, nowait = true })
end

function M.winbar()
  local win = tonumber(vim.g.statusline_winid) or vim.api.nvim_get_current_win()
  if not is_valid_win(win) then
    win = vim.api.nvim_get_current_win()
  end
  return reader_statusline(win)
end

function M.current_context()
  local book, ref = current_book()
  if not book or not ref then
    return nil
  end

  local chapter = book.chapters[ref.chapter]
  return {
    book = {
      id = book.id,
      title = book.title,
      author = book.author,
      path = book.path,
    },
    chapter = {
      index = chapter.index,
      title = chapter.title,
      href = chapter.href,
      path = chapter.path,
      images = chapter.images,
      links = chapter.links,
      anchors = chapter.anchors,
    },
    reader = {
      width = config.reader_width,
    },
  }
end

local function create_commands()
  vim.api.nvim_create_user_command("EpubReaderOpen", function(args)
    M.open(args.args)
  end, { nargs = 1, complete = "file", desc = "Open EPUB in epub-reader.nvim", force = true })

  vim.api.nvim_create_user_command("EpubOpen", function(args)
    M.open(args.args)
  end, { nargs = 1, complete = "file", desc = "Open EPUB in epub-reader.nvim", force = true })

  vim.api.nvim_create_user_command("EpubReaderNext", M.next_chapter, { desc = "Next EPUB chapter", force = true })
  vim.api.nvim_create_user_command("EpubReaderPrev", M.prev_chapter, { desc = "Previous EPUB chapter", force = true })
  vim.api.nvim_create_user_command("EpubReaderToc", M.toc, { desc = "EPUB book table of contents", force = true })
  vim.api.nvim_create_user_command("EpubReaderChapterToc", M.chapter_toc, { desc = "EPUB current chapter outline", force = true })
  vim.api.nvim_create_user_command("EpubReaderOpenTable", M.open_table, { desc = "Open EPUB table near cursor", force = true })
  vim.api.nvim_create_user_command("EpubReaderOpenImage", M.open_image, { desc = "Open EPUB image at cursor", force = true })
  vim.api.nvim_create_user_command("EpubReaderFollowLink", M.follow_link, { desc = "Follow EPUB link at cursor", force = true })
  vim.api.nvim_create_user_command("EpubReaderHelp", M.help, { desc = "Show EPUB reader help", force = true })
  vim.api.nvim_create_user_command("EpubReaderWider", M.increase_width, { desc = "Increase EPUB reader width", force = true })
  vim.api.nvim_create_user_command("EpubReaderNarrower", M.decrease_width, { desc = "Decrease EPUB reader width", force = true })
  vim.api.nvim_create_user_command("EpubReaderToggleMargins", M.toggle_margins, { desc = "Toggle EPUB reader side margins", force = true })
  vim.api.nvim_create_user_command("EpubReaderToggleCursor", M.toggle_cursor, { desc = "Toggle EPUB reader cursor", force = true })
end

local function create_autocmds()
  vim.api.nvim_clear_autocmds({ group = augroup })

  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    callback = function(event)
      if state.buffers[event.buf] then
        save_position(event.buf)
        pcall(vim.api.nvim_set_option_value, "modified", false, { buf = event.buf })
        restore_cursor_visibility()
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufModifiedSet", {
    group = augroup,
    callback = function(event)
      if state.buffers[event.buf] then
        pcall(vim.api.nvim_set_option_value, "modified", false, { buf = event.buf })
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "QuitPre", "VimLeavePre" }, {
    group = augroup,
    callback = function()
      save_all_positions()
      restore_cursor_visibility()
    end,
  })

  vim.api.nvim_create_autocmd("FocusLost", {
    group = augroup,
    callback = restore_cursor_visibility,
  })

  vim.api.nvim_create_autocmd("FocusGained", {
    group = augroup,
    callback = apply_cursor_visibility,
  })

  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = augroup,
    callback = function(event)
      if state.buffers[event.buf] then
        schedule_save_position(event.buf)
        update_reader_status(vim.api.nvim_get_current_win())
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinScrolled", {
    group = augroup,
    callback = function()
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        if state.buffers[buf] then
          schedule_save_position(buf)
          update_reader_status(win)
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinEnter", {
    group = augroup,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      local buf = vim.api.nvim_win_get_buf(win)
      if state.buffers[buf] then
        update_reader_window(win)
        apply_cursor_visibility()
      else
        restore_cursor_visibility()
        skip_margin_window(win)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    callback = function(event)
      local win = vim.api.nvim_get_current_win()
      if state.buffers[event.buf] then
        update_reader_window(win)
        apply_cursor_visibility()
        return
      end

      restore_cursor_visibility()
      set_win_option(win, "winbar", "")

      for id, layout in pairs(state.layouts) do
        if layout.reader_win == win then
          close_layout(layout)
          state.layouts[id] = nil
          break
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = augroup,
    callback = refresh_reader_layouts,
  })

  if config.auto_open then
    vim.api.nvim_create_autocmd({ "BufReadCmd", "FileReadCmd" }, {
      group = augroup,
      pattern = "*.epub",
      callback = function(event)
        M.open(event.file)
      end,
    })
  end
end

local function create_highlights()
  vim.cmd("highlight default link EpubReaderLink Underlined")
  vim.api.nvim_set_hl(0, "EpubReaderWinbar", { fg = "#f97316" })
  vim.api.nvim_set_hl(0, "EpubReaderWinbarProgress", { fg = "#f97316", bold = true })
end

function M.setup(opts)
  opts = opts or {}
  local explicit_reader_width = opts.reader_width ~= nil or opts.max_width ~= nil
  if opts.max_width and opts.reader_width == nil then
    opts.reader_width = opts.max_width
  end

  config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts)
  config.reader_width = sanitize_reader_width(config.reader_width or config.max_width)
  state.cursor_enabled = config.cursor == true
  restore_cursor_visibility()
  ensure_setup()
  load_settings(not explicit_reader_width)
  create_highlights()
  create_commands()
  create_autocmds()
end

M._state = state
M._config = function()
  return config
end

return M
