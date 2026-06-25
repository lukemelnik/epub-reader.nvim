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

  if maps.next then
    vim.keymap.set("n", maps.next, action("next_chapter"), { buffer = buf, desc = "Next EPUB chapter" })
  end
  if maps.prev then
    vim.keymap.set("n", maps.prev, action("prev_chapter"), { buffer = buf, desc = "Previous EPUB chapter" })
  end
  if maps.toc then
    vim.keymap.set("n", maps.toc, action("toc"), { buffer = buf, desc = "EPUB book table of contents" })
  end
  if maps.chapter_toc then
    vim.keymap.set("n", maps.chapter_toc, action("chapter_toc"), { buffer = buf, desc = "EPUB chapter outline" })
  end
  if maps.image then
    vim.keymap.set("n", maps.image, action("open_image"), { buffer = buf, desc = "Open EPUB image" })
  end
  if maps.link then
    vim.keymap.set("n", maps.link, action("follow_link"), { buffer = buf, desc = "Follow EPUB link" })
  end
  if maps.mouse_link then
    vim.keymap.set("n", maps.mouse_link, action("follow_link_at_mouse"), { buffer = buf, desc = "Follow EPUB link under mouse" })
  end
  if maps.table then
    vim.keymap.set("n", maps.table, action("open_table"), { buffer = buf, desc = "Open EPUB table" })
  end
  if maps.help then
    vim.keymap.set("n", maps.help, action("help"), { buffer = buf, desc = "EPUB reader help" })
  end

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
