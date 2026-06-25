local M = {}

local source = debug.getinfo(1, "S").source:gsub("^@", "")
local tests_dir = vim.fn.fnamemodify(source, ":p:h")
local fixtures_dir = tests_dir .. "/fixtures"

local function assert_ok(condition, message)
  if not condition then
    error(message, 2)
  end
end

function M.epub(name)
  local source_dir = fixtures_dir .. "/" .. name
  assert_ok(vim.fn.isdirectory(source_dir) == 1, "missing fixture: " .. name)

  local output_dir = vim.fn.tempname()
  vim.fn.mkdir(output_dir, "p")
  local output = output_dir .. "/" .. name .. ".epub"
  local cmd = string.format("cd %s && zip -Xqr %s .", vim.fn.shellescape(source_dir), vim.fn.shellescape(output))
  local result = vim.fn.system(cmd)
  assert_ok(vim.v.shell_error == 0, "failed to zip fixture " .. name .. ": " .. result)
  return output
end

function M.unsafe_zip()
  local root = vim.fn.tempname()
  vim.fn.mkdir(root .. "/root", "p")
  vim.fn.writefile({ "evil" }, root .. "/evil.xhtml")

  local output = root .. "/root/unsafe.epub"
  local cmd = string.format("cd %s && zip -q %s ../evil.xhtml", vim.fn.shellescape(root .. "/root"), vim.fn.shellescape(output))
  local result = vim.fn.system(cmd)
  assert_ok(vim.v.shell_error == 0, "failed to build unsafe zip fixture: " .. result)
  return output
end

return M
