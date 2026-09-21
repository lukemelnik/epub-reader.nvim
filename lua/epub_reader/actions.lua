local annotations = require("epub_reader.annotations")
local buffer = require("epub_reader.buffer")
local config = require("epub_reader.config")
local integrations = require("epub_reader.integrations")
local layout = require("epub_reader.layout")
local parser = require("epub_reader.parser")
local picker = require("epub_reader.picker")
local paths = require("epub_reader.paths")
local state = require("epub_reader.state")
local status = require("epub_reader.status")
local storage = require("epub_reader.storage")
local util = require("epub_reader.util")

local M = {}

local notes_sidebar_namespace = vim.api.nvim_create_namespace("epub-reader-notes-sidebar")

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

local function find_anchor(chapter, fragment)
  if not chapter or not fragment or fragment == "" then
    return nil
  end

  local anchors = chapter.anchors or {}
  return anchors[fragment] or anchors[util.url_decode(fragment)] or anchors[util.html_unescape(fragment)]
end

local function position_for_fragment(chapter, fragment)
  local anchor = find_anchor(chapter, fragment)
  return {
    line = anchor and anchor.line or 1,
    column = anchor and anchor.col or 0,
  }
end

local function restore_original_view(win, buf, view)
  if layout.is_valid_win(win) and vim.api.nvim_win_get_buf(win) == buf then
    pcall(vim.api.nvim_win_call, win, function()
      vim.fn.winrestview(view)
    end)
  end
end

local function chapter_excerpt(chapter, line, radius)
  radius = tonumber(radius) or 3
  line = math.max(1, math.min(tonumber(line) or 1, #(chapter.lines or {})))

  local lines = {
    string.format("# %03d  %s", chapter.index or 0, chapter.title or ""),
    "",
  }
  local first = math.max(1, line - radius)
  local last = math.min(#chapter.lines, line + radius)

  for index = first, last do
    lines[#lines + 1] = string.format("%s%4d │ %s", index == line and "▶ " or "  ", index, chapter.lines[index] or "")
  end

  return table.concat(lines, "\n")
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

local function toc_marker_format(current, read, rest)
  return {
    { current and "▶" or " ", "EpubReaderTocCurrent" },
    { " " },
    { read and "✓" or " ", "EpubReaderTocRead" },
    { " " },
    { rest },
  }
end

local function nav_has_resolvable_targets(entries)
  for _, entry in ipairs(entries or {}) do
    if entry.chapter_index then
      return true
    end
    if nav_has_resolvable_targets(entry.children) then
      return true
    end
  end
  return false
end

local function toc_choice_for_chapter(book, ref, read_chapters, chapter, title, depth, fragment)
  local current = chapter.index == ref.chapter
  local read = read_chapters[chapter.path] == true
  local indent = string.rep("  ", math.max(0, depth or 0))
  local rest = string.format("%s%03d/%03d  %s", indent, chapter.index, #book.chapters, title or chapter.title)
  local position = position_for_fragment(chapter, fragment)

  return {
    index = chapter.index,
    line = position.line,
    column = position.column,
    fragment = fragment,
    label = string.format("%s %s %s", current and "▶" or " ", read and "✓" or " ", rest),
    text = string.format("%s %s %s", current and "▶" or " ", read and "✓" or " ", rest),
    format = toc_marker_format(current, read, rest),
    preview = {
      text = chapter_excerpt(chapter, position.line, 4),
      ft = config.get().filetype,
    },
  }
end

local function add_nav_toc_choices(choices, book, ref, read_chapters, entries, depth)
  for _, entry in ipairs(entries or {}) do
    local chapter = entry.chapter_index and book.chapters[entry.chapter_index]
    if chapter then
      local title = entry.label ~= "" and entry.label or chapter.title
      choices[#choices + 1] = toc_choice_for_chapter(book, ref, read_chapters, chapter, title, depth, entry.fragment)
    end
    add_nav_toc_choices(choices, book, ref, read_chapters, entry.children, (depth or 0) + 1)
  end
end

local function toc_choices(book, ref)
  local choices = {}
  local read_chapters = book.read_chapters or {}

  if nav_has_resolvable_targets(book.nav) then
    add_nav_toc_choices(choices, book, ref, read_chapters, book.nav, 0)
  else
    for _, chapter in ipairs(book.chapters) do
      choices[#choices + 1] = toc_choice_for_chapter(book, ref, read_chapters, chapter, chapter.title, 0, nil)
    end
  end

  return choices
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
  local choices = toc_choices(book, ref)

  picker.pick({
    source = "epub_reader_toc",
    title = "EPUB book table of contents",
    prompt = "EPUB book table of contents",
    items = choices,
    preview = true,
    confirm = function(choice)
      storage.save_position(original_buf)
      open_chapter(book, choice.index, { line = choice.line or 1, column = choice.column or 0 })
    end,
    cancel = function()
      restore_original_view(original_win, original_buf, original_view)
    end,
  })
end

function M.chapter_toc()
  local book, ref = state.current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local chapter = book.chapters[ref.chapter]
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
    local rest = string.rep("  ", math.max(0, heading.level - 1)) .. heading.title
    choices[#choices + 1] = {
      line = heading.line,
      label = string.format("%s %s", current and "▶" or " ", rest),
      text = string.format("%s %s", current and "▶" or " ", rest),
      format = {
        { current and "▶" or " ", "EpubReaderTocCurrent" },
        { " " },
        { rest },
      },
      preview = {
        text = chapter_excerpt(chapter, heading.line, 4),
        ft = config.get().filetype,
      },
    }
  end

  picker.pick({
    source = "epub_reader_chapter_toc",
    title = "EPUB chapter outline",
    prompt = "EPUB chapter outline",
    items = choices,
    preview = true,
    confirm = function(choice)
      if not layout.is_valid_win(original_win) then
        return
      end
      local line = math.max(1, math.min(choice.line, vim.api.nvim_buf_line_count(buf)))
      pcall(vim.api.nvim_win_set_cursor, original_win, { line, 0 })
      pcall(vim.api.nvim_win_call, original_win, function()
        vim.cmd("normal! zvzz")
      end)
      storage.save_position(buf)
    end,
    cancel = function()
      restore_original_view(original_win, buf, original_view)
    end,
  })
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

local function has_uppercase(value)
  return tostring(value or ""):find("%u") ~= nil
end

local function search_match(line, query, case_sensitive)
  if case_sensitive then
    return tostring(line or ""):find(query, 1, true)
  end

  return tostring(line or ""):lower():find(query:lower(), 1, true)
end

local function search_snippet(line)
  local snippet = util.collapse_space(line or "")
  if #snippet > 140 then
    return snippet:sub(1, 137) .. "…"
  end
  return snippet
end

local function search_choices(book, query)
  local choices = {}
  local case_sensitive = has_uppercase(query)

  for _, chapter in ipairs(book.chapters or {}) do
    for line_number, line in ipairs(chapter.lines or {}) do
      local start_col = search_match(line, query, case_sensitive)
      if start_col then
        local label = string.format("%03d/%03d:%d  %s  %s", chapter.index, #book.chapters, line_number, chapter.title, search_snippet(line))
        choices[#choices + 1] = {
          index = chapter.index,
          line = line_number,
          column = math.max(0, start_col - 1),
          label = label,
          text = label,
          preview = {
            text = chapter_excerpt(chapter, line_number, 4),
            ft = config.get().filetype,
          },
        }
      end
    end
  end

  return choices
end

function M.search()
  local book = state.current_book()
  if not book then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local original_buf = vim.api.nvim_get_current_buf()
  picker.input({ prompt = "Search EPUB book: " }, function(query)
    if not query or util.trim(query) == "" then
      return
    end

    local choices = search_choices(book, query)
    if #choices == 0 then
      notify("No EPUB search matches: " .. query, vim.log.levels.WARN)
      return
    end

    picker.pick({
      source = "epub_reader_search",
      title = "EPUB book search",
      prompt = "EPUB book search",
      items = choices,
      preview = true,
      confirm = function(choice)
        storage.save_position(original_buf)
        open_chapter(book, choice.index, { line = choice.line, column = choice.column or 0 })
      end,
    })
  end)
end

local function annotation_type(args)
  local value = args and util.trim(args.args or "") or ""
  if value == "" then
    return "note"
  end
  return value
end

local function note_snippet(value, max)
  local snippet = util.collapse_space(value or "")
  max = max or 80
  if #snippet > max then
    return snippet:sub(1, max - 1) .. "…"
  end
  return snippet
end

local function map_values(value)
  if value == nil or value == false then
    return {}
  end
  if type(value) == "table" then
    return value
  end
  return { value }
end

local function close_notes_sidebar(book_id)
  local sidebar = state.note_sidebars[book_id]
  if not sidebar then
    return
  end
  if layout.is_valid_win(sidebar.win) then
    pcall(vim.api.nvim_win_close, sidebar.win, true)
  end
  state.note_sidebars[book_id] = nil
end

local function render_notes_sidebar(book)
  local sidebar = book and state.note_sidebars[book.id]
  if not sidebar or not vim.api.nvim_buf_is_valid(sidebar.buf) then
    return
  end

  local choices = annotations.choices(book)
  local lines = { "EPUB Notes", "j/k move · <CR> jump · e edit · d delete · <C-l> book · q close", "" }
  local line_to_choice = {}
  local note_lines = {}
  local styles = {
    [1] = "EpubReaderNotesSidebarTitle",
    [2] = "EpubReaderNotesSidebarHint",
  }

  if #choices == 0 then
    lines[#lines + 1] = "No notes yet."
    styles[#lines] = "EpubReaderNotesSidebarHint"
  end

  for _, choice in ipairs(choices) do
    local annotation = choice.annotation or {}
    local body = note_snippet(annotation.body, 58)
    if util.trim(body) == "" then
      body = "No note text"
    end

    lines[#lines + 1] = string.format("▌ %03d:%d", tonumber(choice.index) or 0, tonumber(choice.line) or 1)
    styles[#lines] = "EpubReaderNotesSidebarLocation"
    line_to_choice[#lines] = choice
    note_lines[#note_lines + 1] = #lines

    lines[#lines + 1] = "  " .. body
    styles[#lines] = "EpubReaderNotesSidebarBody"
    line_to_choice[#lines] = choice

    lines[#lines + 1] = "  “" .. note_snippet(annotation.selected_text, 64) .. "”"
    styles[#lines] = "EpubReaderNotesSidebarQuote"
    line_to_choice[#lines] = choice
    lines[#lines + 1] = ""
  end

  vim.bo[sidebar.buf].modifiable = true
  vim.api.nvim_buf_set_lines(sidebar.buf, 0, -1, false, lines)
  vim.bo[sidebar.buf].modifiable = false
  vim.bo[sidebar.buf].modified = false
  vim.api.nvim_buf_clear_namespace(sidebar.buf, notes_sidebar_namespace, 0, -1)
  for line, group in pairs(styles) do
    pcall(vim.api.nvim_buf_set_extmark, sidebar.buf, notes_sidebar_namespace, line - 1, 0, {
      end_col = #lines[line],
      hl_group = group,
      hl_eol = false,
    })
  end
  vim.b[sidebar.buf].epub_reader_note_sidebar_map = line_to_choice
  vim.b[sidebar.buf].epub_reader_note_sidebar_lines = note_lines
end

function M.note(args)
  local book, ref = state.current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  if not annotations.is_enabled() then
    notify("EPUB annotations are disabled", vim.log.levels.WARN)
    return
  end

  local buf = vim.api.nvim_get_current_buf()
  local selection = annotations.capture_selection(buf, args or {})
  local kind = annotation_type(args)
  local annotation = annotations.new_annotation(book, ref, selection, "", kind)
  if not annotation then
    return
  end

  annotations.open_editor(book, annotation, function()
    render_notes_sidebar(book)
  end, { start_insert = true })
end

local function annotation_choice(annotation)
  local snippet = util.collapse_space(annotation.body or annotation.selected_text or "")
  if #snippet > 80 then
    snippet = snippet:sub(1, 77) .. "…"
  end
  return {
    annotation = annotation,
    label = string.format("%03d:%d  %s", tonumber(annotation.chapter_index) or 0, tonumber(annotation.start_line) or 1, snippet),
    text = snippet,
  }
end

function M.edit_note()
  local book, ref = state.current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local matches = annotations.at_cursor(vim.api.nvim_get_current_buf())
  if #matches == 0 then
    notify("No EPUB note under cursor", vim.log.levels.WARN)
    return
  end

  if #matches == 1 then
    annotations.open_editor(book, matches[1], function()
      render_notes_sidebar(book)
    end)
    return
  end

  local choices = {}
  for _, annotation in ipairs(matches) do
    choices[#choices + 1] = annotation_choice(annotation)
  end

  picker.pick({
    source = "epub_reader_note_at_cursor",
    title = "EPUB notes at cursor",
    prompt = "EPUB notes at cursor",
    items = choices,
    confirm = function(choice)
      annotations.open_editor(book, choice.annotation, function()
        render_notes_sidebar(book)
      end)
    end,
  })
end

function M.notes()
  local book, ref = state.current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local choices = annotations.choices(book)
  if #choices == 0 then
    notify("No EPUB notes for this book", vim.log.levels.WARN)
    return
  end

  local original_buf = vim.api.nvim_get_current_buf()
  picker.pick({
    source = "epub_reader_notes",
    title = "EPUB notes",
    prompt = "EPUB notes",
    items = choices,
    preview = true,
    layout = { preset = "default" },
    confirm = function(choice)
      storage.save_position(original_buf)
      open_chapter(book, choice.index, { line = choice.line or 1, column = choice.column or 0 })
    end,
  })
end

function M.toggle_notes_sidebar()
  local book, ref = state.current_book()
  if not book or not ref then
    local sidebar_buf = vim.api.nvim_get_current_buf()
    local sidebar_book_id = vim.b[sidebar_buf].epub_reader_note_sidebar_book_id
    if sidebar_book_id then
      book = state.books[sidebar_book_id]
      ref = { book_id = sidebar_book_id }
    end
  end
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local existing = state.note_sidebars[book.id]
  if existing and layout.is_valid_win(existing.win) then
    close_notes_sidebar(book.id)
    return
  end

  local annotation_opts = config.get().annotations or {}
  local min_columns = tonumber(annotation_opts.sidebar_min_columns) or 100
  if vim.o.columns < min_columns then
    notify("Not enough columns for EPUB notes sidebar", vim.log.levels.WARN)
    return
  end

  local reader_win = vim.api.nvim_get_current_win()
  local width = math.min(tonumber(annotation_opts.sidebar_width) or 34, math.max(20, vim.o.columns - 40))
  vim.cmd("silent keepalt topleft vertical new")
  local sidebar_win = vim.api.nvim_get_current_win()
  local sidebar_buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_win_set_buf(sidebar_win, sidebar_buf)
  pcall(vim.api.nvim_win_set_width, sidebar_win, width)

  vim.b[sidebar_buf].epub_reader_note_sidebar = true
  vim.b[sidebar_buf].epub_reader_note_sidebar_book_id = book.id
  vim.bo[sidebar_buf].buftype = "nofile"
  vim.bo[sidebar_buf].bufhidden = "wipe"
  vim.bo[sidebar_buf].swapfile = false
  vim.bo[sidebar_buf].filetype = "markdown"
  vim.wo[sidebar_win].number = false
  vim.wo[sidebar_win].relativenumber = false
  vim.wo[sidebar_win].signcolumn = "no"
  vim.wo[sidebar_win].wrap = true
  vim.wo[sidebar_win].linebreak = true
  vim.wo[sidebar_win].cursorline = true
  vim.wo[sidebar_win].winfixwidth = true
  vim.wo[sidebar_win].winbar = ""

  state.note_sidebars[book.id] = {
    win = sidebar_win,
    buf = sidebar_buf,
    reader_win = reader_win,
  }
  render_notes_sidebar(book)

  local function sidebar_note_lines()
    return vim.b[sidebar_buf].epub_reader_note_sidebar_lines or {}
  end

  local function move_sidebar_note(direction)
    local lines = sidebar_note_lines()
    if #lines == 0 then
      return
    end

    local cursor_line = vim.api.nvim_win_get_cursor(sidebar_win)[1]
    local target = direction == "prev" and lines[#lines] or lines[1]
    if direction == "prev" then
      for index = #lines, 1, -1 do
        if lines[index] < cursor_line then
          target = lines[index]
          break
        end
      end
    else
      for _, line in ipairs(lines) do
        if line > cursor_line then
          target = line
          break
        end
      end
    end
    pcall(vim.api.nvim_win_set_cursor, sidebar_win, { target, 0 })
  end

  local function choice_from_sidebar_cursor()
    local line = vim.api.nvim_win_get_cursor(sidebar_win)[1]
    local choice = vim.b[sidebar_buf].epub_reader_note_sidebar_map[line]
    if choice then
      return choice
    end
    for _, note_line in ipairs(sidebar_note_lines()) do
      if note_line <= line then
        choice = vim.b[sidebar_buf].epub_reader_note_sidebar_map[note_line]
      else
        break
      end
    end
    return choice
  end

  local function jump_from_sidebar()
    local choice = choice_from_sidebar_cursor()
    if not choice then
      return
    end
    if layout.is_valid_win(reader_win) then
      vim.api.nvim_set_current_win(reader_win)
    end
    storage.save_position(vim.api.nvim_get_current_buf())
    open_chapter(book, choice.index, { line = choice.line or 1, column = choice.column or 0 })
    if layout.is_valid_win(sidebar_win) then
      vim.api.nvim_set_current_win(sidebar_win)
    end
  end

  vim.keymap.set("n", "q", function()
    close_notes_sidebar(book.id)
  end, { buffer = sidebar_buf, nowait = true, desc = "Close EPUB notes sidebar" })
  local function edit_from_sidebar()
    local choice = choice_from_sidebar_cursor()
    if not choice then
      return
    end
    annotations.open_editor(book, choice.annotation, function()
      render_notes_sidebar(book)
    end)
  end

  local function delete_from_sidebar()
    local choice = choice_from_sidebar_cursor()
    if not choice or not choice.annotation then
      return
    end

    local snippet = note_snippet(choice.annotation.body ~= "" and choice.annotation.body or choice.annotation.selected_text, 50)
    vim.ui.select({ "Delete", "Cancel" }, {
      prompt = "Delete EPUB note? " .. snippet,
    }, function(selection)
      if selection ~= "Delete" then
        return
      end
      if annotations.delete(book, choice.annotation.id) then
        render_notes_sidebar(book)
        notify("Deleted EPUB note")
      end
    end)
  end

  vim.keymap.set("n", "<CR>", jump_from_sidebar, { buffer = sidebar_buf, nowait = true, desc = "Jump to EPUB note" })
  vim.keymap.set("n", "e", edit_from_sidebar, { buffer = sidebar_buf, nowait = true, desc = "Edit EPUB note" })
  vim.keymap.set("n", "d", delete_from_sidebar, { buffer = sidebar_buf, nowait = true, desc = "Delete EPUB note" })
  vim.keymap.set("n", "j", function()
    move_sidebar_note("next")
  end, { buffer = sidebar_buf, nowait = true, desc = "Next EPUB sidebar note" })
  vim.keymap.set("n", "k", function()
    move_sidebar_note("prev")
  end, { buffer = sidebar_buf, nowait = true, desc = "Previous EPUB sidebar note" })
  vim.keymap.set("n", "<C-l>", function()
    if layout.is_valid_win(reader_win) then
      vim.api.nvim_set_current_win(reader_win)
      layout.apply_cursor_visibility()
    end
  end, { buffer = sidebar_buf, nowait = true, desc = "Return to EPUB reader" })
  for _, lhs in ipairs(map_values((config.get().keymaps or {}).toggle_notes_sidebar)) do
    vim.keymap.set("n", lhs, M.toggle_notes_sidebar, { buffer = sidebar_buf, desc = "Toggle EPUB notes sidebar" })
  end
  vim.api.nvim_set_current_win(sidebar_win)
end

local function is_note_after(choice, ref, cursor)
  local chapter = tonumber(choice.index) or 0
  local line = tonumber(choice.line) or 1
  local column = tonumber(choice.column) or 0

  if chapter ~= ref.chapter then
    return chapter > ref.chapter
  end
  if line ~= cursor[1] then
    return line > cursor[1]
  end
  return column > cursor[2]
end

local function is_note_before(choice, ref, cursor)
  local chapter = tonumber(choice.index) or 0
  local line = tonumber(choice.line) or 1
  local column = tonumber(choice.column) or 0

  if chapter ~= ref.chapter then
    return chapter < ref.chapter
  end
  if line ~= cursor[1] then
    return line < cursor[1]
  end
  return column < cursor[2]
end

local function jump_to_note(direction)
  local book, ref = state.current_book()
  if not book or not ref then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local choices = annotations.choices(book)
  if #choices == 0 then
    notify("No EPUB notes for this book", vim.log.levels.WARN)
    return
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local target
  if direction == "prev" then
    for index = #choices, 1, -1 do
      if is_note_before(choices[index], ref, cursor) then
        target = choices[index]
        break
      end
    end
    target = target or choices[#choices]
  else
    for _, choice in ipairs(choices) do
      if is_note_after(choice, ref, cursor) then
        target = choice
        break
      end
    end
    target = target or choices[1]
  end

  storage.save_position(vim.api.nvim_get_current_buf())
  open_chapter(book, target.index, { line = target.line or 1, column = target.column or 0 })
end

function M.next_note()
  jump_to_note("next")
end

function M.prev_note()
  jump_to_note("prev")
end

function M.export_notes()
  local book = state.current_book()
  if not book then
    notify("Current buffer is not an EPUB chapter", vim.log.levels.WARN)
    return
  end

  local path = annotations.export_markdown(book)
  if path then
    notify("Exported EPUB notes: " .. path)
  end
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

  layout.set_win_option(win, "winhl", "FloatBorder:EpubReaderTableBorder,FloatTitle:EpubReaderTableTitle")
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

local function map_label(value, fallback)
  if value == nil or value == false then
    return fallback
  end
  if type(value) == "table" then
    return table.concat(value, " or ")
  end
  return tostring(value)
end

function M.help()
  local maps = config.get().keymaps or {}
  local search_map = map_label(maps.search, ":EpubReaderSearch")
  local lines = {
    "epub-reader.nvim",
    "",
    string.format("%s / %s  next / previous chapter", map_label(maps.next, "]c"), map_label(maps.prev, "[c")),
    string.format("%s  book table of contents", map_label(maps.toc, "gt")),
    string.format("%s  current chapter outline", map_label(maps.chapter_toc, "gT")),
    string.format("%s  search across the book", search_map),
    string.format("%s  follow link under cursor", map_label(maps.link, "<CR>")),
    string.format("%s  follow link under mouse", map_label(maps.mouse_link, "<2-LeftMouse>")),
    string.format("%s  toggle cursor navigation mode", map_label(maps.toggle_cursor, "C")),
    string.format("%s  open table near cursor in a wide popup", map_label(maps.table, "T")),
    string.format("%s / %s  scroll viewport down / up", map_label(maps.scroll_down, "j or <Down>"), map_label(maps.scroll_up, "k or <Up>")),
    string.format("%s  open image on current line", map_label(maps.image, "gi")),
    string.format("%s  create a note from selection/current line", map_label(maps.note, ":EpubReaderNote")),
    string.format("%s  edit note under cursor", map_label(maps.edit_note, ":EpubReaderEditNote")),
    string.format("%s  list notes for this book", map_label(maps.notes, ":EpubReaderNotes")),
    string.format("%s  toggle notes sidebar", map_label(maps.toggle_notes_sidebar, ":EpubReaderToggleNotes")),
    string.format("%s / %s  next / previous note", map_label(maps.next_note, "]n"), map_label(maps.prev_note, "[n")),
    string.format("%s / %s  wider / narrower reader", map_label(maps.width_increase, "+ or ="), map_label(maps.width_decrease, "-")),
    ":EpubReaderExportNotes  export notes to Markdown",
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

  layout.set_win_option(win, "winhl", "FloatTitle:EpubReaderHelpTitle")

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
