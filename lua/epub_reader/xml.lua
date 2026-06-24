local M = {}

local function local_name(tag)
  if type(tag) ~= "string" then
    return ""
  end
  return tag:match("([^:]+)$") or tag
end

local function trim(value)
  return (value or ""):match("^%s*(.-)%s*$")
end

local function parse_attributes(raw)
  local attrs = {}
  raw = raw or ""

  for name, quote, value in raw:gmatch("([%w:%-_.]+)%s*=%s*(['\"])(.-)%2") do
    attrs[name] = value
  end

  return attrs
end

function M.parse(xml)
  local stack = {}
  local current = { type = "element", tag = "root", attributes = {}, children = {} }
  local i = 1

  xml = xml or ""

  while i <= #xml do
    if xml:sub(i, i + 3) == "<!--" then
      local close = xml:find("-->", i + 4, true)
      i = close and close + 3 or #xml + 1
    elseif xml:sub(i, i + 1) == "<?" then
      local close = xml:find("?>", i + 2, true) or xml:find(">", i + 2, true)
      i = close and close + 1 or #xml + 1
    elseif xml:sub(i, i + 8) == "<![CDATA[" then
      local close = xml:find("]]>", i + 9, true)
      local text = close and xml:sub(i + 9, close - 1) or xml:sub(i + 9)
      table.insert(current.children, { type = "text", text = text, parent = current })
      i = close and close + 3 or #xml + 1
    elseif xml:sub(i, i + 1) == "<!" then
      local close = xml:find(">", i + 2, true)
      i = close and close + 1 or #xml + 1
    elseif xml:sub(i, i + 1) == "</" then
      local close = xml:find(">", i + 2, true)
      if not close then
        break
      end

      local tag = trim(xml:sub(i + 2, close - 1))
      if #stack > 0 and local_name(tag) == local_name(current.tag) then
        current = table.remove(stack)
      else
        for index = #stack, 1, -1 do
          if local_name(stack[index].tag) == local_name(tag) then
            current = table.remove(stack, index)
            break
          end
        end
      end
      i = close + 1
    elseif xml:sub(i, i) == "<" then
      local close = xml:find(">", i + 1, true)
      if not close then
        break
      end

      local tag_content = trim(xml:sub(i + 1, close - 1))
      local self_closing = tag_content:sub(-1) == "/"
      if self_closing then
        tag_content = trim(tag_content:sub(1, -2))
      end

      local tag, attr_text = tag_content:match("^(%S+)%s*(.-)$")
      if tag then
        local node = {
          type = "element",
          tag = tag,
          attributes = parse_attributes(attr_text),
          children = {},
          parent = current,
        }
        table.insert(current.children, node)

        if not self_closing then
          table.insert(stack, current)
          current = node
        end
      end
      i = close + 1
    else
      local next_tag = xml:find("<", i, true)
      local text
      if next_tag then
        text = xml:sub(i, next_tag - 1)
        i = next_tag
      else
        text = xml:sub(i)
        i = #xml + 1
      end
      if text ~= "" then
        table.insert(current.children, { type = "text", text = text, parent = current })
      end
    end
  end

  while current.parent do
    current = current.parent
  end

  for _, child in ipairs(current.children) do
    if child.type == "element" then
      return child
    end
  end

  return current
end

function M.local_name(tag)
  return local_name(tag)
end

function M.matches_tag(node, tag)
  return node and node.type == "element" and local_name(node.tag) == tag
end

function M.find_by_tag(node, tag)
  local results = {}
  if not node then
    return results
  end

  if M.matches_tag(node, tag) then
    results[#results + 1] = node
  end

  if node.type == "element" then
    for _, child in ipairs(node.children or {}) do
      local child_results = M.find_by_tag(child, tag)
      for _, result in ipairs(child_results) do
        results[#results + 1] = result
      end
    end
  end

  return results
end

function M.find_first_by_tag(node, tag)
  return M.find_by_tag(node, tag)[1]
end

function M.find_by_attribute(node, name, value)
  local results = {}
  if not node then
    return results
  end

  if node.type == "element" and node.attributes and node.attributes[name] == value then
    results[#results + 1] = node
  end

  if node.type == "element" then
    for _, child in ipairs(node.children or {}) do
      local child_results = M.find_by_attribute(child, name, value)
      for _, result in ipairs(child_results) do
        results[#results + 1] = result
      end
    end
  end

  return results
end

function M.find_first_by_attribute(node, name, value)
  return M.find_by_attribute(node, name, value)[1]
end

function M.children(node)
  if node and node.type == "element" then
    return node.children or {}
  end
  return {}
end

function M.text(node)
  if not node then
    return ""
  end
  if node.type == "text" then
    return node.text or ""
  end

  local parts = {}
  for _, child in ipairs(M.children(node)) do
    parts[#parts + 1] = M.text(child)
  end
  return trim(table.concat(parts, " "))
end

return M
