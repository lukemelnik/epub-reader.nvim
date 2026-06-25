# epub-reader.nvim

A small EPUB reader for Neovim designed to work with `piovim.nvim` and existing Markdown image renderers such as `image.nvim`.

It opens EPUBs directly, extracts assets to Neovim's cache, renders chapters into ordinary Markdown-like Neovim buffers, and emits EPUB images as Markdown image links so your current image setup can render diagrams inline.

## Install

```lua
{
  "yourname/epub-reader.nvim",
  opts = {},
  config = function(_, opts)
    require("epub_reader").setup(opts)
  end,
}
```

## Usage

```vim
:EpubReaderOpen ~/Books/MyBook.epub
```

Aliases/commands:

- `:EpubReaderOpen <path>` opens an EPUB
- `:EpubOpen <path>` compatibility alias
- `:EpubReaderNext` / `:EpubReaderPrev` navigate chapters
- `:EpubReaderToc` opens the book table of contents
- `:EpubReaderChapterToc` opens the current chapter outline
- `:EpubReaderSearch` searches all rendered chapters
- `:EpubReaderOpenTable` opens the table near the cursor in a wide popup
- `:EpubReaderOpenImage` opens the image on the current line externally
- `:EpubReaderFollowLink` follows the link under the cursor
- `:EpubReaderHelp` shows in-reader key help
- `:EpubReaderWider` / `:EpubReaderNarrower` adjust the centered reader width
- `:EpubReaderToggleCursor` toggles cursorless scrolling vs cursor navigation
- `:EpubReaderToggleMargins` toggles side margins for full-width reading

Default in-buffer maps:

- `]c` next chapter
- `[c` previous chapter
- `gt` book table of contents
- `gT` current chapter outline
- book search is unmapped by default; use `:EpubReaderSearch` or set `keymaps.search`
- `T` open table near cursor in a wide popup
- `gi` open image on current line externally
- `<CR>` follow link under cursor
- double-click a link to follow it with the mouse
- `C` toggle cursor navigation mode
- `j` / `<Down>` scroll viewport down one line
- `k` / `<Up>` scroll viewport up one line
- `?` show in-reader help
- `+` / `=` increase reader width (decrease margins)
- `-` decrease reader width (increase margins)

## Reader width and resume

Chapters open in a real centered reader window whose width defaults to 88 columns. When there is room, scratch margin windows are placed on either side; there is no floating overlay, so input always goes to the visible chapter buffer. Margin windows auto-skip during window navigation, and `:EpubReaderToggleMargins` removes/restores them when you want full width. A reader-only top winbar shows the current chapter plus dynamically updated progress with one decimal place: `C` for current chapter progress and `B` for whole-book progress. The winbar uses dedicated highlight groups so colorschemes can override it. By default the reader uses cursorless scrolling: `j`/`k` scroll the viewport one line at a time and the cursor is minimized/hidden; `:EpubReaderToggleCursor` switches back to cursor navigation. Mouse selection still works because the EPUB is a normal Neovim buffer. The chapter buffer text is not rewritten for wrapping; Neovim wraps in the centered reader window.

Width changes made with `+`, `=`, `-`, `:EpubReaderWider`, or `:EpubReaderNarrower` are persisted globally in `stdpath("data")/epub-reader/settings.json`.

Reading position is persisted per EPUB in `stdpath("data")/epub-reader/<book-id>.json`, including source path, chapter index/path/href, cursor line/column, and the saved window view/topline when available. The position is saved on buffer leave, Vim exit, chapter navigation, and throttled cursor movement, then restored when reopening the EPUB.

## Links, tables, and TOCs

The book table of contents remains on `gt` and marks the current chapter with `▶` and read chapters with `✓`, for example `▶ ✓ 006/014  Chapter title`. EPUB3 nav and EPUB2 NCX hierarchies are preserved, so nested TOC entries are indented and fragment targets jump to the matching anchor when available. If the EPUB nav is missing or cannot be resolved, the TOC falls back to the flat spine chapter list. Opening the TOC preserves the current cursor/view unless you choose a chapter.

The current chapter outline is available on `gT`. It lists headings in the open chapter and jumps only when you select one. `:EpubReaderSearch` prompts for a query, searches all rendered chapter lines with simple smart-case matching, and jumps to the selected result.

Large inline tables stay in the normal reader flow without resizing the reader. Press `T` on or near a table to open just that table in a wider no-wrap popup; use `zl` / `zh` inside the popup for horizontal scrolling.

EPUB links are tracked while parsing/rendering and displayed as clean linked text rather than full Markdown links. Press `<CR>` on a link or double-click it with the mouse to:

- open `http(s)` links with `vim.ui.open`
- jump to internal chapter links
- jump to same-chapter or cross-chapter anchors when the EPUB exposes usable `id`/`name` anchors

## Piovim behavior

Each visited chapter is a normal listed Neovim buffer with:

- a stable cache-path buffer name ending in `.md`
- `buftype=nowrite`, so Neovim never prompts to save generated chapter text
- `filetype=markdown`, so Markdown image integrations can render images
- `readonly`/`nomodifiable`, so the chapter text is not accidentally edited

The chapter buffers are generated in memory. They are not written as converted Markdown files unless you explicitly write them yourself.

Piovim can read the current chapter text via its normal `nvim_read_buffer` tool. Images/diagrams appear as Markdown image links pointing at extracted EPUB assets; your image renderer can display them visually in Neovim.

## Config

```lua
require("epub_reader").setup({
  auto_open = false,
  cache_dir = vim.fn.stdpath("cache") .. "/epub-reader",
  data_dir = vim.fn.stdpath("data") .. "/epub-reader",
  filetype = "markdown",
  conceallevel = 2,
  reader_width = 88, -- max centered reader width; max_width is accepted as an alias
  reader_width_min = 40,
  reader_width_max = 160,
  reader_width_step = 4,
  margins = true,
  cursor = false, -- default cursorless reader mode
  hide_cursor = true,
  hidden_guicursor = "a:ver1-blinkwait0-blinkon0-blinkoff0",
  smooth_scroll = true,
  scroll_navigation = true, -- j/k scroll the viewport instead of moving the cursor
  scrolloff = 3,
  status_bar = true, -- top winbar with chapter + C/B progress
  table_popup_padding = 4,
  position_save_delay = 1000,
  image_link_style = "plain", -- "plain" or "angle"
  sanitize_image_paths = true, -- creates safe cached symlinks for Markdown/image.nvim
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
    search = false, -- set to "/" or another key if you want a search mapping
    image = "gi",
    link = "<CR>",
    mouse_link = "<2-LeftMouse>", -- double-click follows links; drag selection still works
    table = "T",
    help = "?",
    width_increase = { "+", "=" },
    width_decrease = "-",
    scroll_down = { "j", "<Down>" },
    scroll_up = { "k", "<Up>" },
    toggle_cursor = "C",
    toggle_margins = false, -- set to a key like "<localleader>m" if wanted
    navigate_left = "<C-h>", -- closes/skips margins before tmux-aware navigation
    navigate_right = "<C-l>",
  },
})
```

## Healthcheck

```vim
:checkhealth epub_reader
```

Checks Neovim version, `unzip`, external-link support, and optional integrations including Snacks image/picker support.

## Optional Snacks picker integration

If `Snacks.picker` is available and `integrations.snacks_picker` is not disabled, `gt`, `gT`, and `:EpubReaderSearch` use Snacks pickers. TOC and search items include lightweight previews. Without Snacks, epub-reader.nvim falls back to `vim.ui.select`.

## Highlight groups

- `EpubReaderWinbar` and `EpubReaderWinbarProgress` for the reader winbar
- `EpubReaderLink` for EPUB links
- `EpubReaderTocCurrent` and `EpubReaderTocRead` for TOC markers in picker UIs
- `EpubReaderTableBorder` and `EpubReaderTableTitle` for table popups
- `EpubReaderHelpTitle` for the help popup title

## Development

Source fixture folders live under `tests/fixtures/` and are zipped at test runtime.

```sh
git diff --check
nvim --headless -u NONE -l tests/smoke.lua
nvim --headless -u NONE +'set rtp+=.' +'checkhealth epub_reader' +qa
```

## Credits

Inspired by and partially adapted from [`CrystalDime/epub.nvim`](https://github.com/CrystalDime/epub.nvim), which is MIT licensed and itself was inspired by `bk`.
