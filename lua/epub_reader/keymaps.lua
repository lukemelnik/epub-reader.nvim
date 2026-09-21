local config = require("epub_reader.config")

local M = {}

local function normalize(value)
  if value == nil or value == false then
    return {}
  end
  if type(value) == "table" then
    return value
  end
  return { value }
end

local function action(name, args)
  return function()
    require("epub_reader")[name](args)
  end
end

local function set_many(buf, lhs_values, handler, desc, mode)
  for _, lhs in ipairs(normalize(lhs_values)) do
    vim.keymap.set(mode or "n", lhs, handler, { buffer = buf, desc = desc })
  end
end

local function register_which_key_group(buf)
  local ok, wk = pcall(require, "which-key")
  if not ok or type(wk) ~= "table" then
    return
  end

  if type(wk.add) == "function" then
    pcall(wk.add, {
      { "<leader>r", group = "EPUB reader", mode = { "n", "x" }, buffer = buf },
    })
  elseif type(wk.register) == "function" then
    pcall(wk.register, { r = { name = "EPUB reader" } }, { prefix = "<leader>", buffer = buf, mode = "n" })
    pcall(wk.register, { r = { name = "EPUB reader" } }, { prefix = "<leader>", buffer = buf, mode = "x" })
  end
end

function M.setup(buf)
  local maps = config.get().keymaps or {}

  set_many(buf, maps.next, action("next_chapter"), "Next EPUB chapter")
  set_many(buf, maps.prev, action("prev_chapter"), "Previous EPUB chapter")
  set_many(buf, maps.toc, action("toc"), "EPUB book table of contents")
  set_many(buf, maps.chapter_toc, action("chapter_toc"), "EPUB chapter outline")
  set_many(buf, maps.search, action("search"), "Search EPUB book")
  set_many(buf, maps.image, action("open_image"), "Open EPUB image")
  set_many(buf, maps.link, action("follow_link"), "Follow EPUB link")
  set_many(buf, maps.mouse_link, action("follow_link_at_mouse"), "Follow EPUB link under mouse")
  set_many(buf, maps.table, action("open_table"), "Open EPUB table")
  set_many(buf, maps.help, action("help"), "EPUB reader help")
  set_many(buf, maps.width_increase, action("increase_width"), "Increase EPUB reader width")
  set_many(buf, maps.width_decrease, action("decrease_width"), "Decrease EPUB reader width")

  if config.get().scroll_navigation ~= false then
    set_many(buf, maps.scroll_down or maps.visual_down, action("scroll_down"), "Scroll EPUB down")
    set_many(buf, maps.scroll_up or maps.visual_up, action("scroll_up"), "Scroll EPUB up")
  end

  set_many(buf, maps.toggle_margins, action("toggle_margins"), "Toggle EPUB reader margins")
  set_many(buf, maps.toggle_cursor, action("toggle_cursor"), "Toggle EPUB reader cursor")
  set_many(buf, maps.note, action("note"), "Create EPUB note")
  set_many(buf, maps.note, function()
    require("epub_reader").note({ visual_mode = vim.fn.mode() })
  end, "Create EPUB note", "x")
  set_many(buf, maps.edit_note, action("edit_note"), "Edit EPUB note")
  set_many(buf, maps.notes, action("notes"), "List EPUB notes")
  set_many(buf, maps.toggle_notes_sidebar, action("toggle_notes_sidebar"), "Toggle EPUB notes sidebar")
  set_many(buf, maps.next_note, action("next_note"), "Next EPUB note")
  set_many(buf, maps.prev_note, action("prev_note"), "Previous EPUB note")
  set_many(buf, maps.export_notes, action("export_notes"), "Export EPUB notes")
  register_which_key_group(buf)
  set_many(buf, maps.navigate_left, action("navigate_left"), "Navigate left from EPUB reader")
  set_many(buf, maps.navigate_right, action("navigate_right"), "Navigate right from EPUB reader")
end

return M
