local config = require("epub_reader.config")
local util = require("epub_reader.util")

local M = {}

function M.book_id(path)
  local normalized = vim.fn.fnamemodify(path, ":p")
  if vim.fn.exists("*sha256") == 1 then
    return vim.fn.sha256(normalized):sub(1, 16)
  end
  return util.safe_segment(normalized):sub(1, 16)
end

function M.data_file(id)
  return util.join(config.get().data_dir, id .. ".json")
end

function M.settings_file()
  return util.join(config.get().data_dir, "settings.json")
end

function M.buffer_dir(id)
  return util.join(config.get().cache_dir, "buffers", id)
end

function M.extract_dir(id)
  return util.join(config.get().cache_dir, "extracted", id)
end

function M.chapter_buffer_name(book, chapter)
  local filename = string.format("%03d-%s.md", chapter.index, util.safe_segment(chapter.title))
  return util.join(M.buffer_dir(book.id), filename)
end

return M
