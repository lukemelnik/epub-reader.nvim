local actions = require("epub_reader.actions")

local M = {}

function M.create()
  vim.api.nvim_create_user_command("EpubReaderOpen", function(args)
    actions.open(args.args)
  end, { nargs = 1, complete = "file", desc = "Open EPUB in epub-reader.nvim", force = true })

  vim.api.nvim_create_user_command("EpubOpen", function(args)
    actions.open(args.args)
  end, { nargs = 1, complete = "file", desc = "Open EPUB in epub-reader.nvim", force = true })

  vim.api.nvim_create_user_command("EpubReaderNext", actions.next_chapter, { desc = "Next EPUB chapter", force = true })
  vim.api.nvim_create_user_command("EpubReaderPrev", actions.prev_chapter, { desc = "Previous EPUB chapter", force = true })
  vim.api.nvim_create_user_command("EpubReaderToc", actions.toc, { desc = "EPUB book table of contents", force = true })
  vim.api.nvim_create_user_command("EpubReaderChapterToc", actions.chapter_toc, { desc = "EPUB current chapter outline", force = true })
  vim.api.nvim_create_user_command("EpubReaderSearch", actions.search, { desc = "Search EPUB book", force = true })
  vim.api.nvim_create_user_command("EpubReaderOpenTable", actions.open_table, { desc = "Open EPUB table near cursor", force = true })
  vim.api.nvim_create_user_command("EpubReaderOpenImage", actions.open_image, { desc = "Open EPUB image at cursor", force = true })
  vim.api.nvim_create_user_command("EpubReaderFollowLink", actions.follow_link, { desc = "Follow EPUB link at cursor", force = true })
  vim.api.nvim_create_user_command("EpubReaderHelp", actions.help, { desc = "Show EPUB reader help", force = true })
  vim.api.nvim_create_user_command("EpubReaderWider", actions.increase_width, { desc = "Increase EPUB reader width", force = true })
  vim.api.nvim_create_user_command("EpubReaderNarrower", actions.decrease_width, { desc = "Decrease EPUB reader width", force = true })
  vim.api.nvim_create_user_command("EpubReaderToggleMargins", actions.toggle_margins, { desc = "Toggle EPUB reader side margins", force = true })
  vim.api.nvim_create_user_command("EpubReaderToggleCursor", actions.toggle_cursor, { desc = "Toggle EPUB reader cursor", force = true })
end

return M
