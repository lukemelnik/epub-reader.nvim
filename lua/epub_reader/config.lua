local M = {}

M.defaults = {
  auto_open = false,
  cache_dir = vim.fn.stdpath("cache") .. "/epub-reader",
  data_dir = vim.fn.stdpath("data") .. "/epub-reader",
  filetype = "markdown",
  conceallevel = 2,
  reader_width = 88,
  reader_width_min = 40,
  reader_width_max = 160,
  reader_width_step = 4,
  margins = true,
  cursor = false,
  hide_cursor = true,
  hidden_guicursor = "a:ver1-blinkwait0-blinkon0-blinkoff0",
  smooth_scroll = true,
  scroll_navigation = true,
  scrolloff = 3,
  status_bar = true,
  table_popup_padding = 4,
  position_save_delay = 1000,
  image_link_style = "plain",
  sanitize_image_paths = true,
  annotations = {
    enabled = true,
    storage = "library", -- "library", "book_dir", or "data_dir"
    library_dir = nil,
    state_dir = ".epub-reader",
    notes_dir = "notes",
    auto_export_markdown = true,
    sidebar_width = 34,
    sidebar_min_columns = 100,
  },
  integrations = {
    snacks_image = true,
    snacks_picker = true,
    render_markdown = true,
  },
  keymaps = {
    next = "]c",
    prev = "[c",
    toc = "gt",
    chapter_toc = "gT",
    search = false,
    image = "gi",
    link = "<CR>",
    mouse_link = "<2-LeftMouse>",
    table = "T",
    help = "?",
    width_increase = { "+", "=" },
    width_decrease = "-",
    scroll_down = { "j", "<Down>" },
    scroll_up = { "k", "<Up>" },
    toggle_cursor = "C",
    toggle_margins = false,
    note = "<leader>rn",
    edit_note = "<leader>re",
    notes = "<leader>rN",
    toggle_notes_sidebar = "<leader>rs",
    next_note = "]n",
    prev_note = "[n",
    export_notes = "<leader>rx",
    navigate_left = "<C-h>",
    navigate_right = "<C-l>",
  },
}

M.values = vim.deepcopy(M.defaults)

local function replace_table(target, source)
  for key in pairs(target) do
    target[key] = nil
  end
  for key, value in pairs(source) do
    target[key] = value
  end
end

function M.get()
  return M.values
end

function M.reader_width_max()
  local max = tonumber(M.values.reader_width_max)
  if max and max > 0 then
    return max
  end
  return nil
end

function M.sanitize_reader_width(value)
  local min = tonumber(M.values.reader_width_min) or M.defaults.reader_width_min
  local width = math.floor((tonumber(value) or M.defaults.reader_width) + 0.5)

  if width < min then
    return min
  end

  local max = M.reader_width_max()
  if max and width > max then
    return max
  end

  return width
end

function M.setup(opts)
  opts = opts or {}
  local explicit_reader_width = opts.reader_width ~= nil or opts.max_width ~= nil

  if opts.max_width and opts.reader_width == nil then
    opts = vim.tbl_deep_extend("force", {}, opts, { reader_width = opts.max_width })
  end

  local next_values = vim.tbl_deep_extend("force", vim.deepcopy(M.defaults), opts)
  replace_table(M.values, next_values)
  M.values.reader_width = M.sanitize_reader_width(M.values.reader_width or M.values.max_width)

  return {
    explicit_reader_width = explicit_reader_width,
  }
end

return M
