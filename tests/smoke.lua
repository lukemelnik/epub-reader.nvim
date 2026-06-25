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
assert_eq(vim.fn.maparg("<2-LeftMouse>", "n", false, true).desc, "Follow EPUB link under mouse", "double-click should follow links")
assert_true(vim.o.guicursor ~= original_guicursor, "cursor should be hidden/minimized in reader mode")
assert_true(#vim.b.epub_reader_headings >= 2, "chapter headings should be indexed")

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
