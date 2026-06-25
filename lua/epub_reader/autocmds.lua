local actions = require("epub_reader.actions")
local config = require("epub_reader.config")
local layout = require("epub_reader.layout")
local state = require("epub_reader.state")
local status = require("epub_reader.status")
local storage = require("epub_reader.storage")

local M = {}

local augroup = vim.api.nvim_create_augroup("epub-reader", { clear = true })

function M.create()
  vim.api.nvim_clear_autocmds({ group = augroup })

  vim.api.nvim_create_autocmd("BufLeave", {
    group = augroup,
    callback = function(event)
      if state.buffers[event.buf] then
        storage.save_position(event.buf)
        pcall(vim.api.nvim_set_option_value, "modified", false, { buf = event.buf })
        layout.restore_cursor_visibility()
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
      storage.save_all_positions()
      layout.restore_cursor_visibility()
    end,
  })

  vim.api.nvim_create_autocmd("FocusLost", {
    group = augroup,
    callback = layout.restore_cursor_visibility,
  })

  vim.api.nvim_create_autocmd("FocusGained", {
    group = augroup,
    callback = layout.apply_cursor_visibility,
  })

  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = augroup,
    callback = function(event)
      if state.buffers[event.buf] then
        storage.schedule_save_position(event.buf)
        status.update(vim.api.nvim_get_current_win())
      end
    end,
  })

  vim.api.nvim_create_autocmd("WinScrolled", {
    group = augroup,
    callback = function()
      for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        local buf = vim.api.nvim_win_get_buf(win)
        if state.buffers[buf] then
          storage.schedule_save_position(buf)
          status.update(win)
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
        layout.update_reader_window(win)
        layout.apply_cursor_visibility()
      else
        layout.restore_cursor_visibility()
        layout.skip_margin_window(win)
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWinEnter", {
    group = augroup,
    callback = function(event)
      local win = vim.api.nvim_get_current_win()
      if state.buffers[event.buf] then
        layout.update_reader_window(win)
        layout.apply_cursor_visibility()
        return
      end

      layout.restore_cursor_visibility()
      layout.set_win_option(win, "winbar", "")

      for id, reader_layout in pairs(state.layouts) do
        if reader_layout.reader_win == win then
          layout.close_layout(reader_layout)
          state.layouts[id] = nil
          break
        end
      end
    end,
  })

  vim.api.nvim_create_autocmd({ "WinResized", "VimResized" }, {
    group = augroup,
    callback = layout.refresh_reader_layouts,
  })

  if config.get().auto_open then
    vim.api.nvim_create_autocmd({ "BufReadCmd", "FileReadCmd" }, {
      group = augroup,
      pattern = "*.epub",
      callback = function(event)
        actions.open(event.file)
      end,
    })
  end
end

return M
