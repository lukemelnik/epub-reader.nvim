local function assert_eq(actual, expected, message)
  if actual ~= expected then
    error(string.format("%s\nexpected: %s\nactual:   %s", message or "assertion failed", vim.inspect(expected), vim.inspect(actual)), 2)
  end
end

local function assert_match(value, pattern, message)
  if not tostring(value):match(pattern) then
    error(string.format("%s\npattern: %s\nvalue:   %s", message or "pattern assertion failed", pattern, tostring(value)), 2)
  end
end

local function assert_true(value, message)
  if not value then
    error(message or "expected truthy value", 2)
  end
end

local function with_select(selector, fn)
  local original = vim.ui.select
  vim.ui.select = function(items, opts, callback)
    callback(selector(items, opts))
  end

  local ok, err = xpcall(fn, debug.traceback)
  vim.ui.select = original
  if not ok then
    error(err, 0)
  end
end

local function with_input(value, fn)
  local original = vim.ui.input
  vim.ui.input = function(_, callback)
    callback(value)
  end

  local ok, err = xpcall(fn, debug.traceback)
  vim.ui.input = original
  if not ok then
    error(err, 0)
  end
end

local function choose_where(predicate, message)
  return function(items)
    for _, item in ipairs(items or {}) do
      if predicate(item) then
        return item
      end
    end
    error(message or "expected picker item was not found")
  end
end

local function note_editor_body_line(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for index, line in ipairs(lines) do
    if line == "Note:" then
      return index
    end
  end
  return nil
end

local function set_current_note_editor_body(body)
  local buf = vim.api.nvim_get_current_buf()
  local note_line = note_editor_body_line(buf)
  assert_true(note_line, "note editor should include a Note: section")
  vim.api.nvim_buf_set_lines(buf, note_line, -1, false, { body })
end

local function save_current_note_editor(body)
  set_current_note_editor_body(body)
  vim.cmd("write")
  vim.cmd("write")
  vim.cmd("quit")
end

vim.opt.runtimepath:append(vim.fn.getcwd())
vim.opt.lines = 10
vim.opt.columns = 120

local fixtures = dofile("tests/fixtures.lua")
local data_dir = vim.fn.tempname()
local cache_dir = vim.fn.tempname()
local epubs = {
  basic = fixtures.epub("basic"),
  nested = fixtures.epub("nested-toc"),
  anchors = fixtures.epub("anchors"),
  tables = fixtures.epub("tables"),
  ncx = fixtures.epub("ncx-toc"),
  math = fixtures.epub("math"),
}

local reader = require("epub_reader")
reader.setup({
  data_dir = data_dir,
  cache_dir = cache_dir,
  reader_width = 60,
  integrations = {
    render_markdown = false,
    snacks_image = false,
    snacks_picker = false,
  },
})

for _, group in ipairs({
  "EpubReaderWinbar",
  "EpubReaderWinbarProgress",
  "EpubReaderLink",
  "EpubReaderAnnotationMarker",
  "EpubReaderNotesSidebarTitle",
  "EpubReaderNotesSidebarHint",
  "EpubReaderNotesSidebarLocation",
  "EpubReaderNotesSidebarBody",
  "EpubReaderNotesSidebarQuote",
  "EpubReaderTocCurrent",
  "EpubReaderTocRead",
  "EpubReaderTableBorder",
  "EpubReaderTableTitle",
  "EpubReaderHelpTitle",
}) do
  assert_eq(vim.fn.hlexists(group), 1, group .. " highlight should exist")
end

local original_guicursor = vim.o.guicursor
reader.open(epubs.basic)

local context = reader.current_context()
assert_eq(context.book.title, "Basic Fixture", "book title")
assert_eq(context.chapter.title, "Basic One", "chapter title should prefer content heading when no nav is available")
assert_eq(vim.bo.buftype, "nowrite", "reader buffer should not prompt for writes")
assert_eq(vim.bo.modified, false, "reader buffer should not be modified")
assert_true(#vim.api.nvim_tabpage_list_wins(0) >= 1, "reader should open in a window")
assert_true(vim.b.epub_reader == true, "current buffer should be an EPUB reader buffer")
assert_true(not vim.b.epub_reader_margin, "current window should be the reader, not a margin")
assert_eq(vim.fn.maparg("j", "n", false, true).desc, "Scroll EPUB down", "j should scroll in reader mode")
assert_eq(vim.fn.maparg("C", "n", false, true).desc, "Toggle EPUB reader cursor", "C should toggle cursor mode")
assert_eq(vim.fn.maparg("\\rn", "n", false, true).desc, "Create EPUB note", "leader-rn should create notes")
assert_eq(vim.fn.maparg("\\re", "n", false, true).desc, "Edit EPUB note", "leader-re should edit notes")
assert_eq(vim.fn.maparg("\\rN", "n", false, true).desc, "List EPUB notes", "leader-rN should list notes")
assert_eq(vim.fn.maparg("\\rs", "n", false, true).desc, "Toggle EPUB notes sidebar", "leader-rs should toggle notes sidebar")
assert_eq(vim.fn.maparg("]n", "n", false, true).desc, "Next EPUB note", "]n should jump to next note")
assert_eq(vim.fn.maparg("[n", "n", false, true).desc, "Previous EPUB note", "[n should jump to previous note")
assert_eq(vim.fn.maparg("\\rx", "n", false, true).desc, "Export EPUB notes", "leader-rx should export notes")
assert_eq(vim.fn.maparg("\\rn", "x", false, true).desc, "Create EPUB note", "visual leader-rn should create notes")
assert_eq(vim.fn.maparg("<2-LeftMouse>", "n", false, true).desc, "Follow EPUB link under mouse", "double-click should follow links")
assert_true(vim.o.guicursor ~= original_guicursor, "cursor should be hidden/minimized in reader mode")
assert_true(#vim.b.epub_reader_headings >= 2, "chapter headings should be indexed")
local annotations = reader._annotations
local capture_buf = vim.api.nvim_get_current_buf()
vim.fn.setpos("'<", { capture_buf, 1, 1, 0 })
vim.fn.setpos("'>", { capture_buf, 2, 1, 0 })
local second_capture_line = vim.api.nvim_buf_get_lines(capture_buf, 1, 2, false)[1] or ""
local linewise = annotations.capture_selection(capture_buf, { range = 0, visual_mode = "V", line1 = 1, line2 = 2 })
assert_eq(linewise.start_col, 0, "linewise selection should start at column zero")
assert_eq(linewise.end_line, 2, "linewise selection should include the final line")
assert_eq(linewise.end_col, #second_capture_line, "linewise selection should include the full final line")
local ex_range = annotations.capture_selection(capture_buf, { range = 1, line1 = 1, line2 = 2 })
assert_eq(ex_range.start_col, 0, "Ex range should start at column zero")
assert_eq(ex_range.end_line, 2, "Ex range should include the final line")
assert_eq(ex_range.end_col, #second_capture_line, "Ex range should ignore stale visual columns")
vim.api.nvim_win_set_cursor(0, { math.min(3, vim.api.nvim_buf_line_count(0)), 0 })
reader.note({ args = "", range = 0 })
assert_true(vim.api.nvim_win_get_config(0).relative ~= "", "creating a note should open the note editor")
assert_eq(vim.api.nvim_win_get_width(0), reader._config().reader_width, "note editor should match reader width")
assert_eq(vim.fn.maparg("<Esc>", "n", false, true).desc, "Close EPUB note", "normal Escape should close note editor")
assert_eq(vim.fn.maparg("<Esc>", "i", false, true).desc, "Close EPUB note", "insert Escape should close note editor")
save_current_note_editor("Remember the opening section")
local current_book = reader._state.books[context.book.id]
local saved_notes = annotations.load(current_book)
assert_eq(#saved_notes, 1, "creating a note should write one annotation")
assert_match(saved_notes[1].body, "Remember the opening section", "annotation body should be saved")
reader.note({ args = "", range = 0 })
set_current_note_editor_body("discarded draft")
vim.cmd("Q")
assert_eq(#annotations.load(current_book), 1, ":Q should discard a draft note without saving")
local note_choices = annotations.choices(current_book)
assert_match(note_choices[1].preview.text, "Selected text", "note choices should include selected-text previews")
assert_match(note_choices[1].preview.text, "Remember the opening section", "note preview should include note body")
local note_store = annotations.store(current_book)
assert_eq(note_store.mode, "library", "annotation storage should use the EPUB folder by default")
assert_match(note_store.annotations_file, "%.epub%-reader/annotations/basic%-fixture%-%-[0-9a-f]+%.jsonl$", "default JSONL should use readable book key")
assert_match(note_store.notes_file, "/notes/basic%-fixture%-%-[0-9a-f]+%.md$", "default Markdown export should live in notes dir")
assert_eq(vim.fn.filereadable(note_store.annotations_file), 1, "annotations JSONL should be written")
assert_eq(vim.fn.filereadable(note_store.notes_file), 1, "notes Markdown export should be written")
local stale_lock = note_store.annotations_file .. ".lock"
vim.fn.mkdir(stale_lock, "p")
vim.fn.writefile({ vim.json.encode({
  token = "stale-test",
  pid = 99999999,
  hostname = (vim.uv or vim.loop).os_gethostname(),
  created_at = os.time() - 600,
}) }, stale_lock .. "/owner.json")
saved_notes[1].body = "Remember the opening section"
annotations.upsert(current_book, saved_notes[1])
assert_eq(vim.fn.isdirectory(stale_lock), 0, "stale annotation lock should be reclaimed")
local exported_note = table.concat(vim.fn.readfile(note_store.notes_file), "\n")
assert_match(exported_note, "Remember the opening section", "Markdown export should include note body")
assert_match(exported_note, "chapter 001, line", "Markdown export should include compact location metadata")
assert_true(not exported_note:find("Type: note", 1, true), "Markdown export should not include a verbose type block")
assert_true(not exported_note:find("epub-reader:note", 1, true), "Markdown export should not include internal note markers")
assert_true(#annotations.at_cursor(vim.api.nvim_get_current_buf()) >= 1, "note should be discoverable at the cursor")

local valid_records = vim.fn.readfile(note_store.annotations_file)
vim.fn.writefile(vim.list_extend(vim.deepcopy(valid_records), { "{ malformed" }), note_store.annotations_file)
local corrupted_records = table.concat(vim.fn.readfile(note_store.annotations_file), "\n")
local malformed_ok = pcall(annotations.upsert, current_book, saved_notes[1])
assert_true(not malformed_ok, "malformed annotation records should block rewrites")
assert_eq(table.concat(vim.fn.readfile(note_store.annotations_file), "\n"), corrupted_records, "malformed annotation records should be preserved for recovery")
vim.fn.writefile(valid_records, note_store.annotations_file)

local moved_dir = vim.fn.tempname()
vim.fn.mkdir(moved_dir, "p")
local moved_epub = moved_dir .. "/Moved Fixture.epub"
local moved_result = vim.fn.system(string.format("cp %s %s", vim.fn.shellescape(epubs.basic), vim.fn.shellescape(moved_epub)))
assert_eq(vim.v.shell_error, 0, "fixture move copy should succeed: " .. moved_result)
local moved_book = vim.deepcopy(current_book)
moved_book.path = moved_epub
local moved_store = annotations.store(moved_book)
assert_eq(moved_store.annotations_file, note_store.annotations_file, "moved EPUB should retain its recorded annotation store")
assert_eq(#annotations.load(moved_book), 1, "moved EPUB should retain its annotations")

local library_dir = vim.fn.tempname()
vim.fn.mkdir(library_dir .. "/reading", "p")
local library_epub = library_dir .. "/reading/Renamed Fixture.epub"
local copy_result = vim.fn.system(string.format("cp %s %s", vim.fn.shellescape(epubs.basic), vim.fn.shellescape(library_epub)))
assert_eq(vim.v.shell_error, 0, "fixture EPUB copy should succeed: " .. copy_result)
reader._config().annotations.library_dir = library_dir
reader.open(library_epub)
context = reader.current_context()
vim.api.nvim_win_set_cursor(0, { math.min(3, vim.api.nvim_buf_line_count(0)), 0 })
reader.note({ args = "", range = 0 })
save_current_note_editor("Library rooted note")
local library_book = reader._state.books[context.book.id]
local library_store = annotations.store(library_book)
assert_eq(library_store.mode, "library", "explicit annotation library should use library storage")
assert_match(library_store.annotations_file, "%.epub%-reader/annotations/basic%-fixture%-%-[0-9a-f]+%.jsonl$", "library JSONL should use readable book key")
assert_match(library_store.notes_file, "/notes/basic%-fixture%-%-[0-9a-f]+%.md$", "library Markdown export should live in notes dir")
assert_eq(vim.fn.filereadable(library_store.annotations_file), 1, "library annotations JSONL should be written")
assert_eq(vim.fn.filereadable(library_store.notes_file), 1, "library notes Markdown should be written")
assert_eq(vim.fn.filereadable(library_store.registry_file), 1, "library registry should be written")
local registry = vim.json.decode(table.concat(vim.fn.readfile(library_store.registry_file), "\n"))
assert_eq(registry[library_store.content_hash].key, library_store.book_key, "registry should map content hash to readable book key")
assert_eq(registry[library_store.content_hash].current_path, "reading/Renamed Fixture.epub", "registry should track current relative path")
vim.api.nvim_win_set_cursor(0, { 1, 0 })
reader.next_note()
assert_eq(vim.api.nvim_win_get_cursor(0)[1], saved_notes[1].start_line, "next note should jump to note location")
reader.prev_note()
assert_eq(vim.api.nvim_win_get_cursor(0)[1], saved_notes[1].start_line, "previous note should wrap to note location")
reader.toggle_notes_sidebar()
local sidebar = reader._state.note_sidebars[library_book.id]
assert_true(sidebar, "notes sidebar should open")
assert_eq(vim.api.nvim_get_current_win(), sidebar.win, "opening sidebar should focus it")
assert_eq(vim.fn.maparg("<C-l>", "n", false, true).desc, "Return to EPUB reader", "sidebar should map C-l back to reader")
assert_eq(vim.fn.maparg("\\rs", "n", false, true).desc, "Toggle EPUB notes sidebar", "sidebar should map leader-rs to toggle")
assert_eq(vim.fn.maparg("e", "n", false, true).desc, "Edit EPUB note", "sidebar should map e to edit notes")
assert_eq(vim.fn.maparg("d", "n", false, true).desc, "Delete EPUB note", "sidebar should map d to delete notes")
local sidebar_lines = table.concat(vim.api.nvim_buf_get_lines(sidebar.buf, 0, -1, false), "\n")
assert_match(sidebar_lines, "EPUB Notes", "sidebar should render a title")
assert_match(sidebar_lines, "Library rooted note", "sidebar should render note body")
reader.toggle_notes_sidebar()
assert_true(not reader._state.note_sidebars[library_book.id], "notes sidebar should close when focused")
reader.toggle_notes_sidebar()
sidebar = reader._state.note_sidebars[library_book.id]
vim.api.nvim_set_current_win(sidebar.reader_win)
reader.navigate_left()
assert_eq(vim.api.nvim_get_current_win(), sidebar.win, "left navigation should enter notes sidebar")
vim.api.nvim_set_current_win(sidebar.reader_win)
reader.toggle_notes_sidebar()
assert_true(not reader._state.note_sidebars[library_book.id], "notes sidebar should close from reader")
local library_note_id = annotations.load(library_book)[1].id
assert_true(annotations.delete(library_book, library_note_id), "deleting an annotation should succeed")
assert_eq(#annotations.load(library_book), 0, "deleted annotation should be removed from JSONL")
reader._config().annotations.library_dir = nil

local winbar_before = reader.winbar()
assert_match(winbar_before, "C 0%.0%%", "winbar should show chapter progress")
assert_match(winbar_before, "B 0%.0%%", "winbar should show book progress")
reader.scroll_down()
vim.wait(50)
local winbar_after = reader.winbar()
assert_true(winbar_after ~= winbar_before, "winbar progress should update after scrolling")
assert_match(winbar_after, "C %d+%.%d%%", "winbar should include decimal chapter progress")
assert_match(winbar_after, "B %d+%.%d%%", "winbar should include decimal book progress")

reader.toggle_cursor()
assert_true(reader._state.cursor_enabled, "cursor toggle should enable cursor mode")
assert_eq(vim.o.guicursor, original_guicursor, "cursor mode should restore guicursor")
reader.toggle_cursor()
assert_true(not reader._state.cursor_enabled, "cursor toggle should hide cursor again")

local wins_with_margins = #vim.api.nvim_tabpage_list_wins(0)
reader.toggle_margins()
assert_true(#vim.api.nvim_tabpage_list_wins(0) < wins_with_margins, "toggle margins should remove margin windows")
reader.toggle_margins()
assert_true(#vim.api.nvim_tabpage_list_wins(0) >= wins_with_margins, "toggle margins should restore margin windows")

with_select(choose_where(function(item)
  return item.index == 2
end, "fallback TOC should include flat chapter two"), function()
  reader.toc()
end)
context = reader.current_context()
assert_eq(context.chapter.index, 2, "fallback TOC should jump to selected flat spine chapter")
assert_eq(vim.bo.buftype, "nowrite", "TOC target buffer should remain nowrite")
assert_eq(vim.bo.modified, false, "TOC target buffer should remain unmodified")

with_input("needle", function()
  with_select(choose_where(function(item)
    return item.label and item.label:find("needle", 1, true)
  end, "search should include the expected result"), function()
    reader.search()
  end)
end)
context = reader.current_context()
assert_eq(context.chapter.index, 2, "search result should jump to matching chapter")
local search_line = vim.api.nvim_get_current_line()
assert_match(search_line, "needle", "search result should jump to matching line")

reader.open(epubs.nested)
context = reader.current_context()
local nested_book = reader._state.books[context.book.id]
assert_eq(nested_book.nav[1].label, "Part One", "EPUB3 nav root label")
assert_eq(nested_book.nav[1].children[1].label, "Section A", "EPUB3 nested nav child label")
assert_eq(nested_book.nav[2].children[1].fragment, "deep", "EPUB3 nested nav fragment")
assert_eq(nested_book.nav[2].children[1].chapter_index, 2, "EPUB3 nested nav chapter resolution")

with_select(choose_where(function(item)
  return item.label and item.label:find("Deep Anchor", 1, true)
end, "nested TOC should include deep anchor entry"), function()
  reader.toc()
end)
context = reader.current_context()
local deep_anchor = nested_book.chapters[2].anchors.deep
assert_eq(context.chapter.index, 2, "fragment TOC should jump to target chapter")
assert_eq(vim.api.nvim_win_get_cursor(0)[1], deep_anchor.line, "fragment TOC should jump to target anchor line")

reader.open(epubs.ncx)
context = reader.current_context()
local ncx_book = reader._state.books[context.book.id]
assert_eq(ncx_book.nav[1].label, "NCX Part One", "EPUB2 NCX nav root label")
assert_eq(ncx_book.nav[1].children[1].label, "NCX Section", "EPUB2 NCX nested nav child label")
assert_eq(ncx_book.nav[1].children[1].fragment, "ncx-section", "EPUB2 NCX fragment")
assert_eq(ncx_book.nav[1].children[1].chapter_index, 1, "EPUB2 NCX chapter resolution")

reader.open(epubs.anchors)
context = reader.current_context()
local link = context.chapter.links[1]
assert_true(link, "chapter links should be indexed")
vim.api.nvim_win_set_cursor(0, { link.start_line, link.start_col })
reader.follow_link()
context = reader.current_context()
local anchor_book = reader._state.books[context.book.id]
local target_anchor = anchor_book.chapters[2].anchors.target
assert_eq(context.chapter.index, 2, "internal link should navigate to target chapter")
assert_eq(vim.api.nvim_win_get_cursor(0)[1], target_anchor.line, "internal link should jump to target anchor")
assert_match(reader.winbar(), "002/002", "winbar should update after chapter navigation")
assert_eq(vim.bo.buftype, "nowrite", "link target buffer should remain nowrite")
assert_eq(vim.bo.modified, false, "link target buffer should remain unmodified")

reader.open(epubs.math)
local math_text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
assert_match(math_text, "y_w", "MathML subscripts should render compactly")
assert_match(math_text, "y_l", "MathML losing-response subscript should render compactly")
assert_match(math_text, "s_w = r%(x, y_w%)", "MathML scores should render readable function calls")
assert_match(math_text, "r_θ%(x, y_w%) %- r_θ%(x, y_l%)", "MathML reward formula should render readable subscripts and operators")
assert_match(math_text, "z_1 = 7", "pretty-printed MathML semantics should skip indentation and annotations")
assert_true(not math_text:find("y w", 1, true), "MathML should not flatten subscripts with spaces")

reader.open(epubs.tables)
assert_true(#vim.b.epub_reader_tables >= 1, "chapter tables should be indexed")
local table_info = vim.b.epub_reader_tables[1]
vim.api.nvim_win_set_cursor(0, { table_info.start_line, 0 })
local reader_win = vim.api.nvim_get_current_win()
reader.open_table()
local table_win = vim.api.nvim_get_current_win()
assert_true(vim.api.nvim_win_get_config(table_win).relative ~= "", "table should open in a popup")
assert_match(vim.wo[table_win].winhl, "EpubReaderTableBorder", "table popup should use dedicated border highlight")
vim.api.nvim_win_close(table_win, true)
vim.api.nvim_set_current_win(reader_win)

reader.help()
local help_win = vim.api.nvim_get_current_win()
assert_true(vim.api.nvim_win_get_config(help_win).relative ~= "", "help should open in a popup")
assert_match(vim.wo[help_win].winhl, "EpubReaderHelpTitle", "help popup should use dedicated title highlight")
vim.api.nvim_win_close(help_win, true)
vim.api.nvim_set_current_win(reader_win)

local parser = require("epub_reader.parser")
local ok, err = pcall(parser.parse, fixtures.unsafe_zip(), vim.fn.tempname(), {})
assert_true(not ok, "unsafe zip entries should be rejected")
assert_match(err, "unsafe EPUB entry", "unsafe zip rejection error")

vim.cmd("doautocmd VimLeavePre")
local files = vim.fn.glob(data_dir .. "/*.json", false, true)
assert_true(#files >= 1, "position should be saved")
local saved = vim.json.decode(table.concat(vim.fn.readfile(files[1]), "\n"))
assert_eq(saved.version, 2, "position state should use version 2")
assert_true(saved.position.cursor.line >= 1, "position state should include cursor line")

print("epub-reader smoke tests passed")
