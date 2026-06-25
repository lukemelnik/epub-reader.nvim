local M = {}

local function health_api()
  local health = vim.health or require("health")
  return {
    start = health.start or health.report_start,
    ok = health.ok or health.report_ok,
    warn = health.warn or health.report_warn,
    error = health.error or health.report_error,
    info = health.info or health.report_info,
  }
end

function M.check()
  local h = health_api()
  h.start("epub-reader.nvim")

  if vim.fn.has("nvim-0.10") == 1 then
    h.ok("Neovim 0.10+ detected")
  else
    h.warn("Neovim 0.10+ is recommended; older versions may miss winbar/smoothscroll behavior")
  end

  if vim.fn.executable("unzip") == 1 then
    h.ok("unzip executable found")
  else
    h.error("unzip executable not found; EPUB extraction requires unzip")
  end

  if vim.ui and vim.ui.open then
    h.ok("vim.ui.open available for external links")
  else
    h.warn("vim.ui.open unavailable; external links will fall back to platform open commands")
  end

  local ok_render_markdown = pcall(require, "render-markdown")
  if ok_render_markdown then
    h.ok("render-markdown.nvim available")
  else
    h.info("render-markdown.nvim not found; Markdown rendering integration will be skipped")
  end

  local snacks = rawget(_G, "Snacks")
  if snacks and snacks.image then
    h.ok("Snacks image integration available")
  else
    h.info("Snacks image integration not detected; image links can still open externally")
  end

  if snacks and snacks.picker and snacks.picker.pick then
    h.ok("Snacks picker integration available")
  else
    h.info("Snacks picker integration not detected; vim.ui.select fallback will be used")
  end
end

return M
