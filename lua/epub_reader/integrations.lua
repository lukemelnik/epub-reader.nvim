local config = require("epub_reader.config")

local M = {}

function M.attach(buf)
  local integrations = config.get().integrations or {}

  if integrations.snacks_image ~= false then
    pcall(function()
      local snacks = rawget(_G, "Snacks")
      if snacks and snacks.image and snacks.image.doc then
        snacks.image.doc.attach(buf)
      end
    end)
  end

  if integrations.render_markdown ~= false then
    pcall(function()
      vim.api.nvim_buf_call(buf, function()
        local state_module = require("render-markdown.state")
        state_module.cache[buf] = nil

        local render_markdown = require("render-markdown")
        render_markdown.buf_enable()
        render_markdown.render({
          buf = buf,
          config = {
            anti_conceal = {
              enabled = false,
            },
          },
        })
      end)
    end)
  end
end

return M
