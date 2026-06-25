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

local function action(name)
  return function()
    require("epub_reader")[name]()
  end
end

local function set_many(buf, lhs_values, handler, desc)
  for _, lhs in ipairs(normalize(lhs_values)) do
    vim.keymap.set("n", lhs, handler, { buffer = buf, desc = desc })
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
  set_many(buf, maps.navigate_left, action("navigate_left"), "Navigate left from EPUB reader")
  set_many(buf, maps.navigate_right, action("navigate_right"), "Navigate right from EPUB reader")
end

return M
