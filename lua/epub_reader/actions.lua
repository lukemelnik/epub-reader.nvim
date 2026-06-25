local buffer = require("epub_reader.buffer")
local config = require("epub_reader.config")
local integrations = require("epub_reader.integrations")
local layout = require("epub_reader.layout")
local parser = require("epub_reader.parser")
local paths = require("epub_reader.paths")
local state = require("epub_reader.state")
local status = require("epub_reader.status")
local storage = require("epub_reader.storage")
local util = require("epub_reader.util")

local M = {}

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "epub-reader.nvim" })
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
  local buf = buffer.create_or_update_chapter_buffer(book, chapter)
  local open_position = buffer.normalize_open_position(position)

  local win = layout.show_chapter_buffer(book, buf)
  integrations.attach(buf)

  local line = math.max(1, math.min(open_position.line or 1, vim.api.nvim_buf_line_count(buf)))
  local column = buffer.clamp_cursor_column(buf, line, open_position.column or 0)
  pcall(vim.api.nvim_win_set_cursor, win, { line, column })

  if not restore_view(win, open_position.view, line, column) then
    pcall(vim.api.nvim_win_call, win, function()
      vim.cmd("normal! zv")
    end)
  end

  layout.update_reader_window(win)
  layout.apply_cursor_visibility()

  buffer.remember(buf, book, chapter_index, {
    line = line,
    column = column,
    view = open_position.view,
  })
  storage.save_position(buf)
end

function M.open(path)
  if not path or path == "" then
    notify("Provide an EPUB path", vim.log.levels.ERROR)
    return
  end

  storage.ensure_setup()

  local normalized = vim.fn.fnamemodify(path, ":p")
  if vim.fn.filereadable(normalized) ~= 1 then
    notify("EPUB not found: " .. normalized, vim.log.levels.ERROR)
    return
  end

  local id = paths.book_id(normalized)
  local extract_dir = paths.extract_dir(id)
  local ok, book_or_error = pcall(parser.parse, normalized, extract_dir, config.get())
  if not ok then
    notify(tostring(book_or_error), vim.log.levels.ERROR)
    return
  end

  local book = book_or_error
  book.id = id

  local saved = storage.load_position(id)
  book.read_chapters = storage.read_chapters_from_position(saved)
  state.books[id] = book

  local position = storage.normalized_saved_position(book, saved)
  open_chapter(book, position.chapter_index, position)
  notify("Opened " .. book.title)
end

function M.next_chapter()
  local book, ref = state.current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  storage.save_position(vim.api.nvim_get_current_buf())
  if ref.chapter >= #book.chapters then
    notify("Already at the last chapter")
    return
  end

  open_chapter(book, ref.chapter + 1, { line = 1, column = 0 })
end

function M.prev_chapter()
  local book, ref = state.current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  storage.save_position(vim.api.nvim_get_current_buf())
  if ref.chapter <= 1 then
    notify("Already at the first chapter")
    return
  end

  open_chapter(book, ref.chapter - 1, { line = 1, column = 0 })
end

function M.toc()
  local book, ref = state.current_book()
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
      storage.save_position(original_buf)
      open_chapter(book, choice.index, { line = 1, column = 0 })
    elseif layout.is_valid_win(original_win) and vim.api.nvim_win_get_buf(original_win) == original_buf then
      pcall(vim.api.nvim_win_call, original_win, function()
        vim.fn.winrestview(original_view)
      end)
    end
  end)
end

function M.chapter_toc()
  local book, ref = state.current_book()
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
      storage.save_position(buf)
    elseif layout.is_valid_win(original_win) and vim.api.nvim_win_get_buf(original_win) == buf then
      pcall(vim.api.nvim_win_call, original_win, function()
        vim.fn.winrestview(original_view)
      end)
    end
  end)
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

local function follow_link_target(book, ref, buf, link)
  if link.type == "external" and link.url and link.url:match("^https?://") then
    open_external_url(link.url)
    return
  end

  if link.type ~= "internal" then
    notify("Unsupported EPUB link: " .. (link.href or ""), vim.log.levels.WARN)
    return
  end

  local target_index = storage.find_chapter_index_by_path(book, link.target_path or ref.chapter_path)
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

  storage.save_position(buf)
  if target_index == ref.chapter then
    local line = math.max(1, math.min(position.line, vim.api.nvim_buf_line_count(buf)))
    local column = buffer.clamp_cursor_column(buf, line, position.column)
    pcall(vim.api.nvim_win_set_cursor, 0, { line, column })
    pcall(vim.cmd, "normal! zv")
    storage.save_position(buf)
    status.update(0)
  else
    open_chapter(book, target_index, position)
  end
end

function M.follow_link()
  local book, ref = state.current_book()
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
  if not layout.is_valid_win(win) then
    return
  end

  local buf = vim.api.nvim_win_get_buf(win)
  local ref = state.current_ref(buf)
  local book = ref and state.books[ref.book_id]
  if not book then
    return
  end

  local line = tonumber(mouse.line) or 1
  local column = math.max(0, (tonumber(mouse.column) or 1) - 1)
  local link = link_at_cursor(buf, line, column)
  if not link then
    pcall(vim.api.nvim_set_current_win, win)
    pcall(vim.api.nvim_win_set_cursor, win, { math.max(1, math.min(line, vim.api.nvim_buf_line_count(buf))), buffer.clamp_cursor_column(buf, line, column) })
    return
  end

  pcall(vim.api.nvim_set_current_win, win)
  pcall(vim.api.nvim_win_set_cursor, win, { math.max(1, math.min(line, vim.api.nvim_buf_line_count(buf))), buffer.clamp_cursor_column(buf, line, column) })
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

  local opts = config.get()
  local padding = tonumber(opts.table_popup_padding) or config.defaults.table_popup_padding
  local popup_width = math.min(math.max(width + padding, 40), math.max(40, vim.o.columns - 4))
  local popup_height = math.min(#lines, math.max(5, vim.o.lines - 6))
  local buf = vim.api.nvim_create_buf(false, true)

  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = opts.filetype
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

  layout.set_win_option(win, "wrap", false)
  layout.set_win_option(win, "linebreak", false)
  layout.set_win_option(win, "sidescroll", 1)
  layout.set_win_option(win, "sidescrolloff", 8)
  layout.set_win_option(win, "conceallevel", opts.conceallevel)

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
  local opts = config.get()
  local step = tonumber(opts.reader_width_step) or config.defaults.reader_width_step
  opts.reader_width = config.sanitize_reader_width((tonumber(opts.reader_width) or config.defaults.reader_width) + step)
  storage.save_settings()
  layout.refresh_reader_layouts()
  notify("EPUB reader width: " .. opts.reader_width)
end

function M.decrease_width()
  local opts = config.get()
  local step = tonumber(opts.reader_width_step) or config.defaults.reader_width_step
  opts.reader_width = config.sanitize_reader_width((tonumber(opts.reader_width) or config.defaults.reader_width) - step)
  storage.save_settings()
  layout.refresh_reader_layouts()
  notify("EPUB reader width: " .. opts.reader_width)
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
    status.update(0)
  else
    feed_normal_counted("<C-e>")
    vim.schedule(function()
      storage.schedule_save_position(vim.api.nvim_get_current_buf())
      status.update(0)
    end)
  end
end

function M.scroll_up()
  if state.cursor_enabled then
    normal_counted("gk")
    status.update(0)
  else
    feed_normal_counted("<C-y>")
    vim.schedule(function()
      storage.schedule_save_position(vim.api.nvim_get_current_buf())
      status.update(0)
    end)
  end
end

function M.toggle_cursor()
  state.cursor_enabled = not state.cursor_enabled
  layout.apply_cursor_visibility()
  notify("EPUB reader cursor " .. (state.cursor_enabled and "enabled" or "hidden"))
end

function M.navigate_left()
  layout.tmux_aware_navigation("left")
end

function M.navigate_right()
  layout.tmux_aware_navigation("right")
end

function M.toggle_margins()
  state.margins_enabled = not state.margins_enabled
  layout.refresh_reader_layouts()
  notify("EPUB reader margins " .. (state.margins_enabled and "enabled" or "disabled"))
end

function M.help()
  local maps = config.get().keymaps or {}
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

function M.current_context()
  local book, ref = state.current_book()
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
      width = config.get().reader_width,
    },
  }
end

return M
