<p align="center">
  <img src="assets/readme-header.png" alt="epub-reader.nvim header: nerdy Neovim pixel mascot reading a book">
</p>

# epub-reader.nvim — EPUB reading inside Neovim

[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

Open EPUB files in Neovim, render chapters as Markdown-like buffers, and keep the reading experience compatible with normal Neovim navigation, image plugins, and agent tools.

```vim
:EpubReaderOpen ~/Books/MyBook.epub
" read, jump through the TOC, follow links, and resume later
```

## Features

- **Centered reader window** — chapters open at a configurable width with optional side margins.
- **Cursorless reading mode** — `j`/`k` scroll the viewport by default; `C` toggles cursor navigation.
- **Real EPUB navigation** — EPUB3 nav and EPUB2 NCX hierarchies power the book TOC when available.
- **Links and anchors** — `<CR>` and double-click follow internal links, anchors, and external HTTP links.
- **Book search** — `:EpubReaderSearch` searches all rendered chapter lines and jumps to a result.
- **Tables and images** — tables stay in flow with a wide popup option; images become Markdown image links.
- **Agent-friendly buffers** — generated chapters are `buftype=nowrite`, readonly, and easy for `piovim.nvim` to inspect.

## Install

With lazy.nvim:

```lua
{
  "lukemelnik/epub-reader.nvim",
  opts = {},
  config = function(_, opts)
    require("epub_reader").setup(opts)
  end,
}
```

## Quick start

```vim
:EpubReaderOpen ~/Books/MyBook.epub
```

Default reading keys:

| Key | Action |
| --- | --- |
| `]c` / `[c` | Next / previous chapter |
| `gt` | Book table of contents |
| `gT` | Current chapter outline |
| `<CR>` | Follow link under cursor |
| `<2-LeftMouse>` | Follow link under mouse |
| `j` / `<Down>` | Scroll viewport down |
| `k` / `<Up>` | Scroll viewport up |
| `C` | Toggle cursor navigation mode |
| `T` | Open table near cursor in a wide popup |
| `gi` | Open image on current line |
| `?` | Show in-reader help |
| `+` / `=` / `-` | Adjust reader width |

Book search is intentionally unmapped so it does not replace normal `/` search. Use `:EpubReaderSearch`, or set `keymaps.search` if a buffer-local mapping is desired.

## Commands

| Command | Description |
| --- | --- |
| `:EpubReaderOpen <path>` | Open an EPUB |
| `:EpubOpen <path>` | Compatibility alias for `:EpubReaderOpen` |
| `:EpubReaderNext` / `:EpubReaderPrev` | Navigate chapters |
| `:EpubReaderToc` | Open the book table of contents |
| `:EpubReaderChapterToc` | Open the current chapter outline |
| `:EpubReaderSearch` | Search all rendered chapters |
| `:EpubReaderOpenTable` | Open the table near the cursor in a wide popup |
| `:EpubReaderOpenImage` | Open the image on the current line |
| `:EpubReaderFollowLink` | Follow the link under the cursor |
| `:EpubReaderWider` / `:EpubReaderNarrower` | Adjust centered reader width |
| `:EpubReaderToggleCursor` | Toggle cursorless scrolling / cursor navigation |
| `:EpubReaderToggleMargins` | Toggle side margins for full-width reading |
| `:EpubReaderHelp` | Show in-reader key help |

## How it works

EPUB files are ZIP archives. `epub-reader.nvim` extracts each book into Neovim's cache, renders spine chapters into Markdown-like buffers, and keeps EPUB metadata in memory for navigation.

Generated chapter buffers are normal listed buffers with:

- stable cache-path names ending in `.md`
- `buftype=nowrite`, so Neovim never prompts to save rendered chapter text
- `readonly` and `nomodifiable`, so accidental edits do not mark the book dirty
- `filetype=markdown`, so Markdown image integrations can render image links

Reading position is persisted per EPUB in `stdpath("data")/epub-reader/<book-id>.json`, including chapter, cursor, and window view/topline when available.

## TOC, links, and search

The book TOC uses EPUB3 nav or EPUB2 NCX hierarchy when available. Nested entries are indented, current chapters are marked with `▶`, read chapters with `✓`, and entries with fragments jump to the resolved anchor. If navigation data is missing or invalid, the TOC falls back to the flat spine chapter list.

Links are rendered as clean text rather than full Markdown links. Press `<CR>` on a link or double-click it to:

- open `http(s)` links with `vim.ui.open`
- jump to internal chapter links
- jump to same-chapter or cross-chapter anchors when the EPUB exposes usable `id` or `name` anchors

`:EpubReaderSearch` prompts for a query, searches all rendered chapter lines with simple smart-case matching, and jumps to the selected result.

## Companion plugins

`epub-reader.nvim` has no required plugin dependencies, but it pairs well with:

- [`piovim.nvim`](https://github.com/lukemelnik/piovim.nvim) — lets Pi inspect the current chapter through normal Neovim buffers.
- [`image.nvim`](https://github.com/3rd/image.nvim) or other Markdown image renderers — display extracted EPUB images from Markdown image links.
- [`render-markdown.nvim`](https://github.com/MeanderingProgrammer/render-markdown.nvim) — optional Markdown rendering polish.
- [`snacks.nvim`](https://github.com/folke/snacks.nvim) — optional image hover and picker integration.

If `Snacks.picker` is available and `integrations.snacks_picker` is enabled, `gt`, `gT`, and `:EpubReaderSearch` use Snacks pickers with lightweight previews. Otherwise they fall back to `vim.ui.select`.

## Configuration

Minimal setup:

```lua
require("epub_reader").setup()
```

Common options:

```lua
require("epub_reader").setup({
  reader_width = 88,
  margins = true,
  cursor = false,
  scroll_navigation = true,
  status_bar = true,
  integrations = {
    snacks_image = true,
    snacks_picker = true,
    render_markdown = true,
  },
  keymaps = {
    toc = "gt",
    chapter_toc = "gT",
    search = false, -- set to "/" or another key if wanted
    link = "<CR>",
    mouse_link = "<2-LeftMouse>",
    table = "T",
    image = "gi",
    toggle_cursor = "C",
    toggle_margins = false,
  },
})
```

Mappings accept `false`, a string, or a list of strings.

Full defaults live in [`lua/epub_reader/config.lua`](lua/epub_reader/config.lua), and detailed help is available in [`doc/epub-reader.nvim.txt`](doc/epub-reader.nvim.txt).

## Highlight groups

All highlight groups are defined with default values so colorschemes or user config can override them:

- `EpubReaderWinbar`
- `EpubReaderWinbarProgress`
- `EpubReaderLink`
- `EpubReaderTocCurrent`
- `EpubReaderTocRead`
- `EpubReaderTableBorder`
- `EpubReaderTableTitle`
- `EpubReaderHelpTitle`

## Requirements

- Neovim 0.10+
- `unzip`
- Optional: `snacks.nvim`, `render-markdown.nvim`, and a Markdown image renderer

Run the healthcheck with:

```vim
:checkhealth epub_reader
```

## Development

Fixture source folders live under `tests/fixtures/` and are zipped at test runtime.

```sh
git diff --check
nvim --headless -u NONE -l tests/smoke.lua
nvim --headless -u NONE +'set rtp+=.' +'checkhealth epub_reader' +qa
```

## License

MIT

## Credits

Inspired by and partially adapted from [`CrystalDime/epub.nvim`](https://github.com/CrystalDime/epub.nvim), which is MIT licensed and itself was inspired by `bk`.
