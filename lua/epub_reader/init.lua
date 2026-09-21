local actions = require("epub_reader.actions")
local annotations = require("epub_reader.annotations")
local autocmds = require("epub_reader.autocmds")
local commands = require("epub_reader.commands")
local config = require("epub_reader.config")
local layout = require("epub_reader.layout")
local state = require("epub_reader.state")
local status = require("epub_reader.status")
local storage = require("epub_reader.storage")

local M = {}

for _, name in ipairs({
  "open",
  "next_chapter",
  "prev_chapter",
  "toc",
  "chapter_toc",
  "search",
  "follow_link",
  "follow_link_at_mouse",
  "open_table",
  "open_image",
  "increase_width",
  "decrease_width",
  "scroll_down",
  "scroll_up",
  "toggle_cursor",
  "navigate_left",
  "navigate_right",
  "toggle_margins",
  "note",
  "edit_note",
  "notes",
  "toggle_notes_sidebar",
  "next_note",
  "prev_note",
  "export_notes",
  "help",
  "current_context",
}) do
  M[name] = actions[name]
end

function M.winbar()
  return status.winbar()
end

function M.setup(opts)
  local setup_result = config.setup(opts or {})
  state.reset_runtime_flags(config.get())
  layout.restore_cursor_visibility()
  storage.ensure_setup()
  storage.load_settings(not setup_result.explicit_reader_width)
  status.create_highlights()
  commands.create()
  autocmds.create()
end

M._state = state
M._annotations = annotations
M._config = function()
  return config.get()
end

return M
