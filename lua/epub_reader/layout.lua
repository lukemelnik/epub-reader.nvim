local config = require("epub_reader.config")
local state = require("epub_reader.state")
local status = require("epub_reader.status")

local M = {}

function M.set_win_option(win, name, value)
  pcall(vim.api.nvim_set_option_value, name, value, { win = win or 0 })
end

function M.is_valid_win(win)
  return win and vim.api.nvim_win_is_valid(win)
end

function M.is_floating_win(win)
  if not M.is_valid_win(win) then
    return false
  end
  return vim.api.nvim_win_get_config(win).relative ~= ""
end

local function set_reading_window_options(win)
  win = win or 0
  local opts = config.get()
  M.set_win_option(win, "wrap", true)
  M.set_win_option(win, "linebreak", true)
  M.set_win_option(win, "breakindent", true)
  M.set_win_option(win, "number", false)
  M.set_win_option(win, "relativenumber", false)
  M.set_win_option(win, "signcolumn", "auto:1")
  M.set_win_option(win, "conceallevel", opts.conceallevel)
  M.set_win_option(win, "spell", false)
  M.set_win_option(win, "cursorline", false)
  M.set_win_option(win, "cursorcolumn", false)
  M.set_win_option(win, "scrolloff", tonumber(opts.scrolloff) or config.defaults.scrolloff)
  if opts.smooth_scroll ~= false then
    M.set_win_option(win, "smoothscroll", true)
  end
  status.update(win)
end

function M.restore_cursor_visibility()
  if state.saved_guicursor then
    vim.o.guicursor = state.saved_guicursor
    state.saved_guicursor = nil
  end
end

function M.apply_cursor_visibility()
  local opts = config.get()
  if opts.hide_cursor == false then
    M.restore_cursor_visibility()
    return
  end

  local ref = state.current_ref()
  if ref and not state.cursor_enabled then
    if not state.saved_guicursor then
      state.saved_guicursor = vim.o.guicursor
    end
    vim.o.guicursor = opts.hidden_guicursor or config.defaults.hidden_guicursor
    return
  end

  M.restore_cursor_visibility()
end

local function is_margin_buffer(buf)
  return vim.api.nvim_buf_is_valid(buf) and vim.b[buf].epub_reader_margin == true
end

function M.is_margin_window(win)
  return M.is_valid_win(win) and is_margin_buffer(vim.api.nvim_win_get_buf(win))
end

local function close_window(win)
  if M.is_valid_win(win) then
    pcall(vim.api.nvim_win_close, win, true)
  end
end

function M.close_layout(layout)
  if not layout then
    return
  end
  close_window(layout.left_win)
  close_window(layout.right_win)
  layout.left_win = nil
  layout.right_win = nil
end

local function find_normal_window()
  local current = vim.api.nvim_get_current_win()
  if M.is_valid_win(current) and not M.is_floating_win(current) and not M.is_margin_window(current) then
    return current
  end

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if not M.is_floating_win(win) and not M.is_margin_window(win) then
      return win
    end
  end
  return current
end

function M.layout_for_window(win)
  for _, layout in pairs(state.layouts) do
    if layout.reader_win == win or layout.left_win == win or layout.right_win == win then
      return layout
    end
  end
  return nil
end

local function current_base_window(book)
  local layout = state.layouts[book.id]
  if layout and M.is_valid_win(layout.reader_win) then
    return layout.reader_win, layout
  end

  local current = vim.api.nvim_get_current_win()
  local current_layout = M.layout_for_window(current)
  if current_layout and M.is_valid_win(current_layout.reader_win) then
    return current_layout.reader_win, current_layout
  end

  return find_normal_window(), layout
end

local function create_margin_buffer()
  local buf = vim.api.nvim_create_buf(false, true)
  vim.b[buf].epub_reader_margin = true
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "" })
  vim.bo[buf].modifiable = false
  vim.bo[buf].modified = false
  return buf
end

local function set_margin_window_options(win)
  M.set_win_option(win, "number", false)
  M.set_win_option(win, "relativenumber", false)
  M.set_win_option(win, "signcolumn", "no")
  M.set_win_option(win, "foldcolumn", "0")
  M.set_win_option(win, "wrap", false)
  M.set_win_option(win, "cursorline", false)
  M.set_win_option(win, "winfixwidth", true)
  M.set_win_option(win, "statusline", " ")
  M.set_win_option(win, "winbar", "")
  M.set_win_option(win, "fillchars", "eob:\\ ")
end

local function create_margin_window(reader_win, side)
  if not M.is_valid_win(reader_win) then
    return nil
  end

  local previous = vim.api.nvim_get_current_win()
  vim.api.nvim_set_current_win(reader_win)
  if side == "left" then
    vim.cmd("silent keepalt leftabove vertical split")
  else
    vim.cmd("silent keepalt rightbelow vertical split")
  end

  local margin_win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(margin_win, create_margin_buffer())
  set_margin_window_options(margin_win)

  if M.is_valid_win(reader_win) then
    vim.api.nvim_set_current_win(reader_win)
  elseif M.is_valid_win(previous) then
    vim.api.nvim_set_current_win(previous)
  end

  return margin_win
end

local function layout_total_width(layout)
  local total = 0
  for _, key in ipairs({ "left_win", "reader_win", "right_win" }) do
    local win = layout[key]
    if M.is_valid_win(win) then
      total = total + vim.api.nvim_win_get_width(win)
    end
  end
  return total
end

function M.resize_reader_layout(layout)
  if not layout or not M.is_valid_win(layout.reader_win) then
    return
  end

  local opts = config.get()
  if opts.margins == false or state.margins_enabled == false then
    M.close_layout(layout)
    set_reading_window_options(layout.reader_win)
    return
  end

  local total_width = layout_total_width(layout)
  if total_width <= 0 then
    return
  end

  local reader_width = math.min(config.sanitize_reader_width(opts.reader_width), total_width)
  local margin_total = total_width - reader_width

  if margin_total < 4 then
    M.close_layout(layout)
    set_reading_window_options(layout.reader_win)
    return
  end

  if not M.is_valid_win(layout.left_win) then
    layout.left_win = create_margin_window(layout.reader_win, "left")
  end
  if not M.is_valid_win(layout.right_win) then
    layout.right_win = create_margin_window(layout.reader_win, "right")
  end

  local left_width = math.max(1, math.floor(margin_total / 2))
  local right_width = math.max(1, margin_total - left_width)

  pcall(vim.api.nvim_win_set_width, layout.left_win, left_width)
  pcall(vim.api.nvim_win_set_width, layout.right_win, right_width)
  pcall(vim.api.nvim_win_set_width, layout.reader_win, reader_width)
  set_margin_window_options(layout.left_win)
  set_margin_window_options(layout.right_win)
  set_reading_window_options(layout.reader_win)
end

function M.update_reader_window(win)
  if not M.is_valid_win(win) then
    return
  end

  local found_layout = M.layout_for_window(win)
  if found_layout then
    M.resize_reader_layout(found_layout)
  elseif not M.is_margin_window(win) then
    set_reading_window_options(win)
  end
end

function M.refresh_reader_layouts()
  for id, found_layout in pairs(state.layouts) do
    if not M.is_valid_win(found_layout.reader_win) then
      M.close_layout(found_layout)
      state.layouts[id] = nil
    else
      M.resize_reader_layout(found_layout)
    end
  end
end

function M.skip_margin_window(win)
  if not M.is_margin_window(win) then
    return
  end

  local found_layout = M.layout_for_window(win)
  if not found_layout or not M.is_valid_win(found_layout.reader_win) then
    return
  end

  local previous_win = vim.fn.win_getid(vim.fn.winnr("#"))
  vim.schedule(function()
    if not M.is_valid_win(win) or vim.api.nvim_get_current_win() ~= win then
      return
    end

    local command
    if win == found_layout.left_win then
      command = previous_win == found_layout.reader_win and "wincmd h" or "wincmd l"
    elseif win == found_layout.right_win then
      command = previous_win == found_layout.reader_win and "wincmd l" or "wincmd h"
    end

    if command then
      pcall(vim.cmd, command)
    end

    local current = vim.api.nvim_get_current_win()
    if current == win or M.is_margin_window(current) then
      pcall(vim.api.nvim_set_current_win, found_layout.reader_win)
    end
  end)
end

function M.show_chapter_buffer(book, buf)
  local reader_win, found_layout = current_base_window(book)
  if not M.is_valid_win(reader_win) then
    reader_win = find_normal_window()
  end

  if not found_layout then
    found_layout = {
      reader_win = reader_win,
    }
    state.layouts[book.id] = found_layout
  else
    found_layout.reader_win = reader_win
  end

  vim.api.nvim_win_set_buf(reader_win, buf)
  vim.api.nvim_set_current_win(reader_win)
  M.resize_reader_layout(found_layout)
  return reader_win
end

function M.tmux_aware_navigation(direction)
  local command = direction == "left" and "TmuxNavigateLeft" or "TmuxNavigateRight"
  local fallback = direction == "left" and "wincmd h" or "wincmd l"
  local _, ref = state.current_book()
  local found_layout = ref and state.layouts[ref.book_id] or nil
  local sidebar = ref and state.note_sidebars[ref.book_id] or nil

  if direction == "left" and sidebar and M.is_valid_win(sidebar.win) and vim.api.nvim_get_current_win() ~= sidebar.win then
    M.restore_cursor_visibility()
    pcall(vim.api.nvim_set_current_win, sidebar.win)
    return
  end

  if direction == "right" and sidebar and M.is_valid_win(sidebar.reader_win) and vim.api.nvim_get_current_win() == sidebar.win then
    pcall(vim.api.nvim_set_current_win, sidebar.reader_win)
    M.apply_cursor_visibility()
    return
  end

  M.restore_cursor_visibility()

  if found_layout and M.is_valid_win(found_layout.reader_win) then
    M.close_layout(found_layout)
  end

  if vim.fn.exists(":" .. command) == 2 then
    pcall(vim.cmd, command)
  else
    pcall(vim.cmd, fallback)
  end

  if found_layout and M.is_valid_win(found_layout.reader_win) then
    vim.schedule(function()
      if vim.api.nvim_get_current_win() == found_layout.reader_win then
        M.resize_reader_layout(found_layout)
      end
    end)
  end
end

return M
