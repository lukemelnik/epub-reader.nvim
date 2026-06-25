local config = require("epub_reader.config")

local M = {}

local function snacks_picker()
  local integrations = config.get().integrations or {}
  if integrations.snacks_picker == false then
    return nil
  end

  local snacks = rawget(_G, "Snacks")
  if type(snacks) == "table" and type(snacks.picker) == "table" and type(snacks.picker.pick) == "function" then
    return snacks.picker
  end

  return nil
end

local function choice_text(choice)
  if type(choice) ~= "table" then
    return tostring(choice)
  end
  return choice.text or choice.label or tostring(choice)
end

local function choice_label(choice)
  if type(choice) ~= "table" then
    return tostring(choice)
  end
  return choice.label or choice.text or tostring(choice)
end

local function format_item(item, picker)
  if type(item.format) == "function" then
    return item.format(item, picker)
  end
  if type(item.format) == "table" then
    return item.format
  end
  return { { item.text or "" } }
end

function M.pick(opts)
  opts = opts or {}
  local items = opts.items or {}
  local snacks = snacks_picker()

  if snacks then
    local picker_items = {}
    for _, choice in ipairs(items) do
      local item = vim.tbl_extend("force", {}, choice)
      item.text = choice_text(choice)
      picker_items[#picker_items + 1] = item
    end

    local ok = pcall(snacks.pick, {
      source = opts.source or "epub_reader",
      title = opts.title or opts.prompt,
      items = picker_items,
      format = format_item,
      preview = opts.preview and "preview" or "none",
      layout = opts.layout or { preset = "select" },
      main = { current = true },
      confirm = function(picker, item)
        if picker and picker.close then
          picker:close()
        end
        if item and opts.confirm then
          vim.schedule(function()
            opts.confirm(item)
          end)
        end
      end,
    })

    if ok then
      return true
    end
  end

  vim.ui.select(items, {
    prompt = opts.prompt or opts.title,
    format_item = choice_label,
  }, function(choice)
    if choice and opts.confirm then
      opts.confirm(choice)
    elseif not choice and opts.cancel then
      opts.cancel()
    end
  end)
  return false
end

function M.input(opts, callback)
  vim.ui.input(opts or {}, callback)
end

function M.has_snacks_picker()
  return snacks_picker() ~= nil
end

return M
