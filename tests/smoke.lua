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

local function writefile(path, text)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile(vim.split(text, "\n", { plain = true }), path)
end

local function make_epub()
  local root = vim.fn.tempname()
  vim.fn.mkdir(root, "p")

  writefile(root .. "/META-INF/container.xml", [[
<container><rootfiles><rootfile full-path="OEBPS/content.opf"/></rootfiles></container>
]])

  writefile(root .. "/OEBPS/content.opf", [[
<package version="3.0">
  <metadata><dc:title>Sample Book</dc:title></metadata>
  <manifest>
    <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
    <item id="c1" href="Text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="c2" href="Text/ch2.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine><itemref idref="c1"/><itemref idref="c2"/></spine>
</package>
]])

  writefile(root .. "/OEBPS/nav.xhtml", [[
<html><body><nav><ol>
  <li><a href="Text/ch1.xhtml">Summary</a></li>
  <li><a href="Text/ch2.xhtml">Summary</a></li>
</ol></nav></body></html>
]])

  local long_text = table.concat(vim.tbl_map(function()
    return "wrappedword"
  end, vim.fn.range(1, 350)), " ")

  writefile(root .. "/OEBPS/Text/ch1.xhtml", string.format([[
<html><body>
  <h1 id="start">Real Chapter One</h1>
  <h2>Section A</h2>
  <p>%s</p>
  <table><tr><th>A</th><th>Long B</th></tr><tr><td>One</td><td>Two</td></tr></table>
  <p>Go to <a href="ch2.xhtml#target">chapter two</a>.</p>
</body></html>
]], long_text))

  writefile(root .. "/OEBPS/Text/ch2.xhtml", [[
<html><body><h1 id="target">Real Chapter Two</h1><p>End.</p></body></html>
]])

  local cmd = string.format("cd %s && zip -Xqr sample.epub META-INF OEBPS", vim.fn.shellescape(root))
  vim.fn.system(cmd)
  if vim.v.shell_error ~= 0 then
    error("failed to create test EPUB")
  end

  return root .. "/sample.epub"
end

vim.opt.runtimepath:append(vim.fn.getcwd())
vim.opt.lines = 10
vim.opt.columns = 120

local data_dir = vim.fn.tempname()
local cache_dir = vim.fn.tempname()
local epub = make_epub()

local reader = require("epub_reader")
reader.setup({
  data_dir = data_dir,
  cache_dir = cache_dir,
  reader_width = 60,
  integrations = {
    render_markdown = false,
    snacks_image = false,
  },
})

local original_guicursor = vim.o.guicursor
reader.open(epub)

local context = reader.current_context()
assert_eq(context.book.title, "Sample Book", "book title")
assert_eq(context.chapter.title, "Real Chapter One", "chapter title should prefer content heading over duplicate nav label")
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
assert_true(#vim.b.epub_reader_tables >= 1, "chapter tables should be indexed")
assert_true(#vim.b.epub_reader_links >= 1, "chapter links should be indexed")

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

context = reader.current_context()
local link = context.chapter.links[1]
vim.api.nvim_win_set_cursor(0, { link.start_line, link.start_col })
reader.follow_link()
context = reader.current_context()
assert_eq(context.chapter.title, "Real Chapter Two", "internal link should navigate to target chapter")
assert_match(reader.winbar(), "002/002", "winbar should update after chapter navigation")

vim.cmd("doautocmd VimLeavePre")
local files = vim.fn.glob(data_dir .. "/*.json", false, true)
assert_true(#files >= 1, "position should be saved")
local saved = vim.json.decode(table.concat(vim.fn.readfile(files[1]), "\n"))
assert_eq(saved.version, 2, "position state should use version 2")
assert_eq(saved.position.chapter_path, "OEBPS/Text/ch2.xhtml", "position state should include chapter path")
assert_true(saved.position.cursor.line >= 1, "position state should include cursor line")

print("epub-reader smoke tests passed")
