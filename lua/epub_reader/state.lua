local M = {
  books = {},
  buffers = {},
  layouts = {},
  note_sidebars = {},
  settings = {},
  pending_saves = {},
  margins_enabled = true,
  cursor_enabled = false,
  saved_guicursor = nil,
}

function M.current_ref(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  return M.buffers[buf]
end

function M.current_book(buf)
  local ref = M.current_ref(buf)
  if not ref then
    return nil, nil
  end
  return M.books[ref.book_id], ref
end

function M.reset_runtime_flags(config)
  M.margins_enabled = true
  M.cursor_enabled = config and config.cursor == true or false
  M.pending_saves = {}
end

return M
