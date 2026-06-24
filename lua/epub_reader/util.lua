local M = {}

function M.trim(value)
  return (value or ""):match("^%s*(.-)%s*$")
end

function M.collapse_space(value)
  value = value or ""
  value = value:gsub("%s+", " ")
  return M.trim(value)
end

function M.url_decode(value)
  value = value or ""
  value = value:gsub("+", " ")
  return (value:gsub("%%(%x%x)", function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

function M.html_unescape(value)
  value = value or ""
  local named = {
    amp = "&",
    lt = "<",
    gt = ">",
    quot = '"',
    apos = "'",
    nbsp = " ",
    ndash = "–",
    mdash = "—",
    lsquo = "‘",
    rsquo = "’",
    ldquo = "“",
    rdquo = "”",
    hellip = "…",
  }

  value = value:gsub("&#x([%x]+);", function(hex)
    local code = tonumber(hex, 16)
    if code then
      return vim.fn.nr2char(code)
    end
    return ""
  end)

  value = value:gsub("&#(%d+);", function(num)
    local code = tonumber(num, 10)
    if code then
      return vim.fn.nr2char(code)
    end
    return ""
  end)

  value = value:gsub("&([%a]+);", function(name)
    return named[name] or "&" .. name .. ";"
  end)

  return value
end

function M.escape_markdown_text(value)
  value = value or ""
  value = value:gsub("([%[%]])", "\\%1")
  return value
end

function M.escape_markdown_link(value, style)
  value = value or ""
  if style == "plain" then
    return value:gsub(" ", "%%20"):gsub("%)", "%%29")
  end
  return "<" .. value:gsub(">", "%%3E") .. ">"
end

function M.safe_segment(value)
  value = value or "untitled"
  value = value:gsub("[^%w%._%-]+", "-")
  value = value:gsub("%-+", "-")
  value = value:gsub("^%-", ""):gsub("%-$", "")
  if value == "" then
    return "untitled"
  end
  return value:sub(1, 80)
end

function M.dirname(path)
  return path:match("^(.*)/[^/]*$") or ""
end

function M.basename(path)
  return path:match("([^/]+)$") or path
end

function M.split_fragment(path)
  path = path or ""
  local fragment
  local hash = path:find("#", 1, true)

  if hash then
    fragment = path:sub(hash + 1)
    path = path:sub(1, hash - 1)
  end

  local query = path:find("?", 1, true)
  if query then
    path = path:sub(1, query - 1)
  end

  return path, fragment
end

function M.strip_fragment(path)
  local without_fragment = M.split_fragment(path)
  return without_fragment
end

function M.normalize_path(path)
  path = path or ""
  local absolute = path:sub(1, 1) == "/"
  local parts = {}

  for part in path:gmatch("[^/]+") do
    if part == ".." then
      if #parts > 0 then
        table.remove(parts)
      end
    elseif part ~= "." and part ~= "" then
      parts[#parts + 1] = part
    end
  end

  local normalized = table.concat(parts, "/")
  if absolute then
    normalized = "/" .. normalized
  end
  return normalized
end

function M.resolve_relative(base_file, relative)
  relative = M.strip_fragment(relative or "")
  if relative == "" then
    return base_file
  end

  if relative:match("^%a[%w+.-]*:") then
    return relative
  end

  if relative:sub(1, 1) == "/" then
    return M.normalize_path(relative:sub(2))
  end

  local dir = M.dirname(base_file)
  if dir == "" then
    return M.normalize_path(relative)
  end
  return M.normalize_path(dir .. "/" .. relative)
end

function M.resolve_href(base_file, href)
  local path, fragment = M.split_fragment(href or "")
  return M.resolve_relative(base_file, path), fragment
end

function M.join(...)
  local parts = { ... }
  local path = table.concat(parts, "/")
  path = path:gsub("/+", "/")
  return path
end

function M.read_file(path)
  local fs_path = M.url_decode(path)
  local file = io.open(fs_path, "rb")
  if not file then
    return nil
  end
  local content = file:read("*a")
  file:close()
  return content
end

function M.write_json(path, value)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  vim.fn.writefile({ vim.json.encode(value) }, path)
end

function M.read_json(path)
  if vim.fn.filereadable(path) ~= 1 then
    return nil
  end

  local lines = vim.fn.readfile(path)
  if not lines[1] then
    return nil
  end

  local ok, decoded = pcall(vim.json.decode, lines[1])
  if ok then
    return decoded
  end
  return nil
end

function M.open_path(path)
  if vim.ui and vim.ui.open then
    vim.ui.open(path)
    return
  end

  local command
  if vim.fn.has("mac") == 1 then
    command = { "open", path }
  elseif vim.fn.has("win32") == 1 then
    command = { "cmd", "/c", "start", "", path }
  else
    command = { "xdg-open", path }
  end

  vim.fn.jobstart(command, { detach = true })
end

function M.image_path_from_markdown(line)
  line = line or ""
  local target = line:match("!%[[^%]]*%]%(<([^>]+)>%)") or line:match("!%[[^%]]*%]%(([^%)]+)%)")
  if not target then
    return nil
  end

  target = target:gsub("^file://", "")
  return M.url_decode(target)
end

return M
