local config = require("epub_reader.config")
local state = require("epub_reader.state")
local util = require("epub_reader.util")

local M = {}

local namespace = vim.api.nvim_create_namespace("epub-reader-annotations")
M.namespace = namespace

local function annotation_config()
  return config.get().annotations or {}
end

function M.is_enabled()
  return annotation_config().enabled ~= false
end

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "epub-reader.nvim" })
end

local function strip_epub_extension(name)
  return (name or "book"):gsub("%.[Ee][Pp][Uu][Bb]$", "")
end

local function book_slug(book)
  local title = book and book.title
  if not title or title == "" then
    title = strip_epub_extension(util.basename(book and book.path or "book"))
  end
  return util.safe_segment(title)
end

local function iso_time()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

local function unique_id()
  local uv = vim.uv or vim.loop
  local suffix = uv and tostring(uv.hrtime() % 1000000000) or tostring(math.random(100000, 999999))
  return "n_" .. os.date("!%Y%m%d%H%M%S") .. "_" .. suffix
end

local function normalized(path)
  if not path then
    return ""
  end
  return vim.fn.fnamemodify(path, ":p"):gsub("/+$", "")
end

local function can_write_dir(path)
  return path ~= "" and (vim.fn.isdirectory(path) ~= 1 or vim.fn.filewritable(path) == 2)
end

local function slug_component(value, fallback)
  value = util.collapse_space(value or "")
  if value == "" then
    if fallback ~= nil then
      value = fallback
    else
      value = "book"
    end
  end
  if value == "" then
    return ""
  end
  return util.safe_segment(value):lower()
end

local function content_hash(book)
  if book and book.content_hash then
    return book.content_hash
  end

  local hash
  if vim.fn.exists("*sha256") == 1 and book and book.path then
    local content = util.read_file(book.path)
    if content then
      hash = vim.fn.sha256(content)
    end
  end

  if not hash or hash == "" then
    local source = normalized(book and book.path or book_slug(book))
    if vim.fn.exists("*sha256") == 1 then
      hash = vim.fn.sha256(source)
    else
      hash = util.safe_segment(source)
    end
  end

  if book then
    book.content_hash = hash
  end
  return hash
end

local function generated_book_key(book, hash)
  local title_fallback = strip_epub_extension(util.basename(book and book.path or "book"))
  local title = slug_component(book and book.title, title_fallback)
  local author = slug_component(book and book.author, "")
  local short_hash = tostring(hash or content_hash(book)):sub(1, 12)

  if author ~= "" and author ~= "unknown" then
    return table.concat({ title, author, short_hash }, "--")
  end
  return table.concat({ title, short_hash }, "--")
end

local function expand_path(path)
  if not path or path == "" then
    return nil
  end
  return normalized(vim.fn.expand(path))
end

local function parent_dir(path)
  local parent = util.dirname(path or "")
  if parent == path then
    return ""
  end
  return parent
end

local function path_is_under(path, root)
  path = normalized(path)
  root = normalized(root)
  return path == root or path:sub(1, #root + 1) == root .. "/"
end

local function find_marked_library_dir(book, opts)
  local dir = parent_dir(normalized(book.path))
  while dir ~= "" do
    local base = util.basename(dir):lower()
    if base == "books" or vim.fn.isdirectory(util.join(dir, opts.state_dir or ".epub-reader")) == 1 or vim.fn.isdirectory(util.join(dir, opts.notes_dir or "notes")) == 1 then
      return dir
    end

    local next_dir = parent_dir(dir)
    if next_dir == dir then
      break
    end
    dir = next_dir
  end

  return nil
end

local function discover_library_dir(book)
  local opts = annotation_config()
  local explicit = expand_path(opts.library_dir)
  if explicit then
    return explicit
  end

  if not book or not book.path then
    return nil
  end

  local marked = find_marked_library_dir(book, opts)
  if marked then
    return marked
  end

  local cwd = normalized(vim.fn.getcwd())
  if cwd ~= "" and path_is_under(book.path, cwd) then
    return cwd
  end

  return parent_dir(normalized(book.path))
end

local function registry_file(root)
  return util.join(root, annotation_config().state_dir or ".epub-reader", "books.json")
end

local function read_registry(root)
  local value = util.read_json(registry_file(root))
  return type(value) == "table" and value or {}
end

local function with_lock(path, fn)
  local lock = path .. ".lock"
  local uv = vim.uv or vim.loop
  local owner_file = util.join(lock, "owner.json")
  local token = string.format("%s-%s", vim.fn.getpid(), uv.hrtime())
  local hostname = uv.os_gethostname and uv.os_gethostname() or "unknown"
  local deadline = uv.now() + 5000

  vim.fn.mkdir(vim.fn.fnamemodify(lock, ":h"), "p")

  local function owner_is_stale()
    local owner = util.read_json(owner_file)
    if type(owner) ~= "table" or type(owner.created_at) ~= "number" then
      local stat = uv.fs_stat(lock)
      local modified_at = stat and stat.mtime and stat.mtime.sec
      return type(modified_at) == "number" and os.time() - modified_at >= 2
    end

    if owner.hostname == hostname and tonumber(owner.pid) then
      local alive, kill_err = uv.kill(tonumber(owner.pid), 0)
      if alive then
        return false
      end
      if tostring(kill_err or ""):find("ESRCH", 1, true) then
        return true
      end
    end

    return os.time() - owner.created_at > 300
  end

  local acquired = false
  while not acquired do
    local created, err = uv.fs_mkdir(lock, 448)
    if created then
      local result = vim.fn.writefile({ vim.json.encode({
        token = token,
        pid = vim.fn.getpid(),
        hostname = hostname,
        created_at = os.time(),
      }) }, owner_file)
      if result ~= 0 then
        uv.fs_rmdir(lock)
        return nil, "could not record annotation lock ownership: " .. lock
      end
      acquired = true
    else
      local message = tostring(err or "")
      if not (message:find("EEXIST", 1, true) or message:lower():find("exist", 1, true)) then
        return nil, "could not acquire annotation lock " .. lock .. ": " .. message
      end

      if owner_is_stale() then
        local stale = lock .. ".stale." .. token
        if uv.fs_rename(lock, stale) then
          uv.fs_unlink(util.join(stale, "owner.json"))
          uv.fs_rmdir(stale)
        end
      elseif uv.now() >= deadline then
        return nil, "timed out acquiring annotation lock: " .. lock
      else
        vim.wait(25)
      end
    end
  end

  local ok, result = xpcall(fn, debug.traceback)
  local owner = util.read_json(owner_file)
  local released = type(owner) == "table" and owner.token == token
  if released then
    uv.fs_unlink(owner_file)
    released = uv.fs_rmdir(lock) and true or false
  end
  if not ok then return nil, result end
  if not released then return nil, "annotation lock ownership changed before release: " .. lock end
  return true, result
end

local function atomic_write(path, lines)
  local dir = vim.fn.fnamemodify(path, ":h")
  vim.fn.mkdir(dir, "p")
  local tmp = string.format("%s.tmp.%s.%s", path, vim.fn.getpid(), vim.loop.hrtime())
  local ok, result = pcall(vim.fn.writefile, lines, tmp)
  if not ok or result ~= 0 then
    vim.fn.delete(tmp)
    return nil, ok and ("writefile failed for " .. tmp) or result
  end
  if vim.fn.rename(tmp, path) ~= 0 then
    vim.fn.delete(tmp)
    return nil, "could not atomically replace " .. path
  end
  return true
end

local function atomic_json(path, value)
  return atomic_write(path, { vim.json.encode(value) })
end

local function book_key_for_root(book, root, hash)
  hash = hash or content_hash(book)
  local registry = root and read_registry(root) or {}
  local entry = registry[hash]
  if type(entry) == "table" and type(entry.key) == "string" and entry.key ~= "" then
    return entry.key
  end
  return generated_book_key(book, hash)
end

local function relative_path(path, root)
  path = normalized(path)
  root = normalized(root)
  if path:sub(1, #root + 1) == root .. "/" then
    return path:sub(#root + 2)
  end
  return path
end

local function locator_file()
  return util.join(config.get().data_dir, "annotation-locations.json")
end

local function read_locator()
  local value = util.read_json(locator_file())
  return type(value) == "table" and value or {}
end

local function locator_store(book)
  local hash = content_hash(book)
  local entry = read_locator()[hash]
  if type(entry) ~= "table" or type(entry.root) ~= "string" then
    return nil
  end

  local registry_entry = read_registry(entry.root)[hash]
  local key = type(registry_entry) == "table" and registry_entry.key or entry.key
  if type(key) ~= "string" or key == "" then
    return nil
  end

  local annotation_file = util.join(entry.root, annotation_config().state_dir or ".epub-reader", "annotations", key .. ".jsonl")
  if vim.fn.isdirectory(entry.root) == 1 and vim.fn.filewritable(entry.root) == 2 and vim.fn.filereadable(annotation_file) == 1 then
    return entry.root
  end
  return nil
end

local function library_store(book, root, mode)
  local opts = annotation_config()
  local state_dir = opts.state_dir or ".epub-reader"
  local notes_dir = opts.notes_dir or "notes"
  local hash = content_hash(book)
  local key = book_key_for_root(book, root, hash)
  local dir = util.join(root, state_dir)

  return {
    mode = mode or "library",
    root = root,
    dir = dir,
    book_key = key,
    content_hash = hash,
    registry_file = registry_file(root),
    annotations_file = util.join(dir, "annotations", key .. ".jsonl"),
    notes_file = util.join(root, notes_dir, key .. ".md"),
  }
end

function M.store(book)
  local opts = annotation_config()
  local storage = opts.storage or "library"

  if storage == "book_dir" and book and book.path then
    local root = parent_dir(normalized(book.path))
    if root ~= "" and can_write_dir(root) then
      return library_store(book, root, "book_dir")
    end
  elseif storage ~= "data_dir" then
    local explicit = expand_path(opts.library_dir)
    if not explicit then
      local located = locator_store(book)
      if located then
        return library_store(book, located, "library")
      end
    end

    local root = discover_library_dir(book)
    if root and can_write_dir(root) then
      return library_store(book, root, "library")
    end
  end

  local hash = content_hash(book)
  local key = generated_book_key(book, hash)
  local dir = util.join(config.get().data_dir, "books", key)
  return {
    mode = "data_dir",
    dir = dir,
    book_key = key,
    content_hash = hash,
    annotations_file = util.join(dir, "annotations.jsonl"),
    notes_file = util.join(dir, "notes.md"),
  }
end

local function register_book(book, store)
  if not book or not store or (store.mode ~= "library" and store.mode ~= "book_dir") then
    return
  end

  local now = iso_time()
  local registry = read_registry(store.root)
  local existing = type(registry[store.content_hash]) == "table" and registry[store.content_hash] or {}
  registry[store.content_hash] = vim.tbl_extend("force", existing, {
    key = store.book_key,
    title = book.title,
    author = book.author,
    current_path = relative_path(book.path, store.root),
    content_hash = store.content_hash,
    updated_at = now,
    created_at = existing.created_at or now,
  })

  local ok, err = with_lock(store.registry_file, function()
    local latest = read_registry(store.root)
    local current = type(latest[store.content_hash]) == "table" and latest[store.content_hash] or {}
    latest[store.content_hash] = vim.tbl_extend("force", current, registry[store.content_hash])
    local write_ok, write_err = atomic_json(store.registry_file, latest)
    if not write_ok then error(write_err or "failed to write annotation registry") end
  end)
  if not ok then
    error(err or "failed to update annotation registry")
  end
  local locator = read_locator()
  locator[store.content_hash] = { root = store.root, key = store.book_key, updated_at = now }
  local locator_ok, locator_err = with_lock(locator_file(), function()
    local latest = read_locator()
    latest[store.content_hash] = locator[store.content_hash]
    local write_ok, write_err = atomic_json(locator_file(), latest)
    if not write_ok then error(write_err or "failed to write annotation locator") end
  end)
  if not locator_ok then error(locator_err or "failed to update annotation locator") end
end

local function read_jsonl(path)
  local annotations = {}
  if vim.fn.filereadable(path) ~= 1 then
    return annotations
  end

  for line_number, line in ipairs(vim.fn.readfile(path)) do
    line = util.trim(line)
    if line ~= "" then
      local ok, decoded = pcall(vim.json.decode, line)
      if not ok or type(decoded) ~= "table" then
        error(string.format("invalid annotation record in %s at line %d; refusing to rewrite", path, line_number))
      end
      if decoded.deleted ~= true then
        annotations[#annotations + 1] = decoded
      end
    end
  end

  return annotations
end

local function compare_annotations(a, b)
  local a_chapter = tonumber(a.chapter_index) or math.huge
  local b_chapter = tonumber(b.chapter_index) or math.huge
  if a_chapter ~= b_chapter then
    return a_chapter < b_chapter
  end

  local a_line = tonumber(a.start_line) or math.huge
  local b_line = tonumber(b.start_line) or math.huge
  if a_line ~= b_line then
    return a_line < b_line
  end

  local a_col = tonumber(a.start_col) or math.huge
  local b_col = tonumber(b.start_col) or math.huge
  if a_col ~= b_col then
    return a_col < b_col
  end

  return tostring(a.id or "") < tostring(b.id or "")
end

local function write_jsonl(path, annotations)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  table.sort(annotations, compare_annotations)

  local lines = {}
  for _, annotation in ipairs(annotations) do
    lines[#lines + 1] = vim.json.encode(annotation)
  end

  local ok, err = atomic_write(path, lines)
  if not ok then
    error(err or "failed to write annotations")
  end
end

function M.load(book)
  if not book then
    return {}
  end
  return read_jsonl(M.store(book).annotations_file)
end

local function save_all(book, annotations, store)
  store = store or M.store(book)
  register_book(book, store)
  write_jsonl(store.annotations_file, annotations)
end

local function same_chapter(annotation, chapter, chapter_index)
  if not annotation then
    return false
  end
  if annotation.chapter_path and chapter and chapter.path then
    return annotation.chapter_path == chapter.path
  end
  return tonumber(annotation.chapter_index) == tonumber(chapter_index)
end

local function clamp(value, min, max)
  value = tonumber(value) or min
  if value < min then
    return min
  end
  if max and value > max then
    return max
  end
  return value
end

local function annotation_range_for_buffer(annotation, buf)
  local line_count = math.max(1, vim.api.nvim_buf_line_count(buf))
  local start_line = clamp(annotation.start_line, 1, line_count)
  local end_line = clamp(annotation.end_line or start_line, start_line, line_count)
  local start_text = vim.api.nvim_buf_get_lines(buf, start_line - 1, start_line, false)[1] or ""
  local end_text = vim.api.nvim_buf_get_lines(buf, end_line - 1, end_line, false)[1] or ""
  local start_col = clamp(annotation.start_col, 0, #start_text)
  local end_col = clamp(annotation.end_col or #end_text, 0, #end_text)

  if start_line == end_line and end_col <= start_col then
    end_col = math.min(#start_text, start_col + 1)
  end

  return start_line, end_line, start_col, end_col
end

function M.apply_to_buffer(buf, book, chapter_index)
  vim.api.nvim_buf_clear_namespace(buf, namespace, 0, -1)
  if not M.is_enabled() or not book then
    return
  end

  local chapter = book.chapters and book.chapters[chapter_index]
  for _, annotation in ipairs(M.load(book)) do
    if same_chapter(annotation, chapter, chapter_index) then
      local start_line, end_line, _, end_col = annotation_range_for_buffer(annotation, buf)
      for line = start_line, end_line do
        pcall(vim.api.nvim_buf_set_extmark, buf, namespace, line - 1, 0, {
          priority = 80,
          sign_text = "▌",
          sign_hl_group = "EpubReaderAnnotationMarker",
        })
      end
      pcall(vim.api.nvim_buf_set_extmark, buf, namespace, end_line - 1, end_col, {
        priority = 90,
        virt_text = { { " 󰎚", "EpubReaderAnnotationMarker" } },
        virt_text_pos = "inline",
      })
    end
  end
end

function M.refresh_book(book)
  if not book then
    return
  end

  for buf, ref in pairs(state.buffers) do
    if ref.book_id == book.id and vim.api.nvim_buf_is_valid(buf) then
      M.apply_to_buffer(buf, book, ref.chapter)
    end
  end
end

local function line_text(buf, line)
  return vim.api.nvim_buf_get_lines(buf, line - 1, line, false)[1] or ""
end

local function text_from_range(buf, start_line, end_line, start_col, end_col)
  local lines = vim.api.nvim_buf_get_lines(buf, start_line - 1, end_line, false)
  if #lines == 0 then
    return ""
  end

  if #lines == 1 then
    return lines[1]:sub(start_col + 1, end_col)
  end

  lines[1] = lines[1]:sub(start_col + 1)
  lines[#lines] = lines[#lines]:sub(1, end_col)
  return table.concat(lines, "\n")
end

local function range_from_visual_marks(buf, args)
  if not args or not args.visual_mode then
    return nil
  end

  local start_pos = vim.fn.getpos("'<")
  local end_pos = vim.fn.getpos("'>")
  local start_buf = tonumber(start_pos[1]) or 0
  local end_buf = tonumber(end_pos[1]) or 0
  if not ((start_buf == 0 or start_buf == buf) and (end_buf == 0 or end_buf == buf)) then
    return nil
  end

  local start_line = tonumber(start_pos[2]) or args.line1
  local end_line = tonumber(end_pos[2]) or args.line2
  if start_line > end_line then start_line, end_line = end_line, start_line end
  local start_col = math.max(0, (tonumber(start_pos[3]) or 1) - 1)
  local end_col = tonumber(end_pos[3]) or 1
  if args.visual_mode == "V" then
    start_col = 0
    end_col = #line_text(buf, math.max(start_line, end_line))
  elseif args.visual_mode == "\022" then
    start_col = math.min(start_col, end_col - 1)
    end_col = math.max(start_col + 1, end_col)
  end

  if start_line <= 0 or end_line <= 0 then
    return nil
  end

  local range_start = tonumber(args.line1)
  local range_end = tonumber(args.line2)
  if range_start and range_end then
    local mark_start = math.min(start_line, end_line)
    local mark_end = math.max(start_line, end_line)
    if mark_start ~= math.min(range_start, range_end) or mark_end ~= math.max(range_start, range_end) then
      return nil
    end
  end

  if start_line > end_line or (start_line == end_line and start_col > end_col) then
    start_line, end_line = end_line, start_line
    start_col, end_col = math.max(0, end_col - 1), start_col + 1
  end

  return start_line, end_line, start_col, end_col
end

function M.capture_selection(buf, args)
  local line_count = math.max(1, vim.api.nvim_buf_line_count(buf))
  local start_line, end_line, start_col, end_col = range_from_visual_marks(buf, args)

  if not start_line and args and tonumber(args.range) and tonumber(args.range) > 0 then
    start_line = tonumber(args.line1) or 1
    end_line = tonumber(args.line2) or start_line
    start_col = 0
    end_col = #line_text(buf, end_line)
  end

  if not start_line then
    start_line = vim.api.nvim_win_get_cursor(0)[1]
    end_line = start_line
    start_col = 0
    end_col = #line_text(buf, start_line)
  end

  start_line = clamp(start_line, 1, line_count)
  end_line = clamp(end_line, start_line, line_count)
  start_col = clamp(start_col, 0, #line_text(buf, start_line))
  end_col = clamp(end_col, 0, #line_text(buf, end_line))

  if start_line == end_line and end_col <= start_col then
    end_col = #line_text(buf, start_line)
  end

  local selected_text = text_from_range(buf, start_line, end_line, start_col, end_col)
  if util.trim(selected_text) == "" then
    start_col = 0
    end_col = #line_text(buf, start_line)
    end_line = start_line
    selected_text = text_from_range(buf, start_line, end_line, start_col, end_col)
  end

  local first_line = line_text(buf, start_line)
  local last_line = line_text(buf, end_line)

  return {
    start_line = start_line,
    end_line = end_line,
    start_col = start_col,
    end_col = end_col,
    selected_text = selected_text,
    prefix = first_line:sub(math.max(1, start_col - 80), start_col),
    suffix = last_line:sub(end_col + 1, end_col + 80),
  }
end

function M.new_annotation(book, ref, selection, body, annotation_type)
  if not book or not ref or not selection then
    return nil
  end

  local chapter = book.chapters and book.chapters[ref.chapter]
  if not chapter then
    return nil
  end

  local now = iso_time()
  return {
    version = 1,
    id = unique_id(),
    type = annotation_type or "note",
    book_id = book.id,
    book_title = book.title,
    source_path = book.path,
    chapter_index = ref.chapter,
    chapter_title = chapter.title,
    chapter_path = chapter.path,
    chapter_href = chapter.href,
    start_line = selection.start_line,
    end_line = selection.end_line,
    start_col = selection.start_col,
    end_col = selection.end_col,
    selected_text = selection.selected_text,
    prefix = selection.prefix,
    suffix = selection.suffix,
    body = body or "",
    tags = {},
    created_at = now,
    updated_at = now,
  }
end

function M.create(book, ref, selection, body, annotation_type)
  local annotation = M.new_annotation(book, ref, selection, body, annotation_type)
  if annotation then
    M.upsert(book, annotation)
  end
  return annotation
end

function M.upsert(book, annotation)
  if not book or not annotation or not annotation.id then
    return nil
  end

  local store = M.store(book)
  local ok, err = with_lock(store.annotations_file, function()
    local annotations = read_jsonl(store.annotations_file)
    local replaced = false
    annotation.updated_at = iso_time()
    for index, existing in ipairs(annotations) do
      if existing.id == annotation.id then annotations[index] = annotation; replaced = true; break end
    end
    if not replaced then
      annotation.created_at = annotation.created_at or annotation.updated_at
      annotations[#annotations + 1] = annotation
    end
    save_all(book, annotations, store)
  end)
  if not ok then error(err or "failed to save annotation") end
  if annotation_config().auto_export_markdown ~= false then
    M.export_markdown(book)
  end
  M.refresh_book(book)
  return annotation
end

function M.delete(book, annotation_id)
  if not book or not annotation_id then
    return false
  end

  local store = M.store(book)
  local deleted = false
  local ok, err = with_lock(store.annotations_file, function()
    local kept = {}
    for _, annotation in ipairs(read_jsonl(store.annotations_file)) do
      if annotation.id == annotation_id then deleted = true else kept[#kept + 1] = annotation end
    end
    if deleted then save_all(book, kept, store) end
  end)
  if not ok then error(err or "failed to delete annotation") end
  if not deleted then return false end
  if annotation_config().auto_export_markdown ~= false then
    M.export_markdown(book)
  end
  M.refresh_book(book)
  return true
end

local function contains_position(annotation, line, col)
  local start_line = tonumber(annotation.start_line) or 1
  local end_line = tonumber(annotation.end_line or start_line) or start_line
  local start_col = tonumber(annotation.start_col) or 0
  local end_col = tonumber(annotation.end_col) or math.huge

  if line < start_line or line > end_line then
    return false
  end
  if start_line == end_line then
    return col >= start_col and col < end_col
  end
  if line == start_line then
    return col >= start_col
  end
  if line == end_line then
    return col < end_col
  end
  return true
end

function M.at_cursor(buf)
  buf = buf or vim.api.nvim_get_current_buf()
  local book, ref = state.current_book(buf)
  if not book or not ref then
    return {}
  end

  local cursor = vim.api.nvim_win_get_cursor(0)
  local line = cursor[1]
  local col = cursor[2]
  local chapter = book.chapters[ref.chapter]
  local matches = {}

  local book_annotations = M.load(book)
  for _, annotation in ipairs(book_annotations) do
    if same_chapter(annotation, chapter, ref.chapter) and contains_position(annotation, line, col) then
      matches[#matches + 1] = annotation
    end
  end

  if #matches == 0 then
    for _, annotation in ipairs(book_annotations) do
      local start_line = tonumber(annotation.start_line) or 1
      local end_line = tonumber(annotation.end_line or start_line) or start_line
      if same_chapter(annotation, chapter, ref.chapter) and line >= start_line and line <= end_line then
        matches[#matches + 1] = annotation
      end
    end
  end

  table.sort(matches, compare_annotations)
  return matches
end

local function split_lines(value)
  value = tostring(value or "")
  if value == "" then
    return {}
  end
  return vim.split(value, "\n", { plain = true })
end

local function quote_lines(value)
  local lines = split_lines(value)
  if #lines == 0 then
    return { ">" }
  end

  for index, line in ipairs(lines) do
    lines[index] = "> " .. line
  end
  return lines
end

local function body_lines(annotation)
  local lines = split_lines(annotation.body or "")
  if #lines == 0 then
    return { "" }
  end
  return lines
end

local function trim_trailing_empty(lines)
  while #lines > 0 and lines[#lines] == "" do
    table.remove(lines)
  end
  return lines
end

function M.open_editor(book, annotation, on_save, opts)
  if not book or not annotation then
    return
  end

  local lines = {}
  lines[#lines + 1] = "Selected text:"
  for _, line in ipairs(quote_lines(annotation.selected_text)) do
    lines[#lines + 1] = line
  end
  lines[#lines + 1] = ""
  lines[#lines + 1] = "Note:"
  local body_start = #lines + 1
  for _, line in ipairs(body_lines(annotation)) do
    lines[#lines + 1] = line
  end

  local reader_width = config.sanitize_reader_width(config.get().reader_width)
  local width = math.min(reader_width, math.max(40, vim.o.columns - 4))
  local height = math.min(math.max(8, #lines), math.max(8, vim.o.lines - 6))
  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, "epub-note://" .. annotation.id .. ".md")
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false

  local win = vim.api.nvim_open_win(buf, true, {
    relative = "editor",
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1),
    col = math.max(0, math.floor((vim.o.columns - width) / 2)),
    width = width,
    height = height,
    style = "minimal",
    border = "rounded",
    title = " EPUB note: Esc close · <C-s> save ",
    title_pos = "center",
  })

  local function discard()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    elseif vim.api.nvim_buf_is_valid(buf) then
      vim.api.nvim_buf_delete(buf, { force = true })
    end
  end

  local function save()
    if not vim.api.nvim_buf_is_valid(buf) then
      return false
    end

    local updated = vim.api.nvim_buf_get_lines(buf, body_start - 1, -1, false)
    annotation.body = table.concat(trim_trailing_empty(updated), "\n")
    M.upsert(book, annotation)
    if type(on_save) == "function" then
      on_save(annotation)
    end
    vim.bo[buf].modified = false
    notify("Saved EPUB note")
    return true
  end

  local function request_close()
    if vim.fn.mode():sub(1, 1) == "i" then
      vim.cmd("stopinsert")
    end
    if not vim.api.nvim_buf_is_valid(buf) then
      return
    end
    if not vim.bo[buf].modified then
      discard()
      return
    end

    vim.ui.select({ "Save", "Discard", "Cancel" }, {
      prompt = "Save EPUB note changes?",
    }, function(choice)
      if choice == "Save" then
        if save() then
          discard()
        end
      elseif choice == "Discard" then
        discard()
      end
    end)
  end

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    callback = function()
      save()
    end,
    desc = "Save EPUB note",
  })

  vim.keymap.set({ "n", "i" }, "<C-s>", function()
    if vim.fn.mode():sub(1, 1) == "i" then
      vim.cmd("stopinsert")
    end
    save()
  end, { buffer = buf, nowait = true, desc = "Save EPUB note" })
  vim.keymap.set({ "n", "i" }, "<Esc>", request_close, { buffer = buf, nowait = true, desc = "Close EPUB note" })
  vim.api.nvim_buf_create_user_command(buf, "Q", discard, { desc = "Discard and close EPUB note" })
  vim.keymap.set("n", "q", request_close, { buffer = buf, nowait = true, desc = "Close EPUB note" })
  pcall(vim.api.nvim_win_set_cursor, win, { body_start, 0 })
  if opts and opts.start_insert then
    vim.schedule(function()
      if vim.api.nvim_win_is_valid(win) then
        vim.api.nvim_set_current_win(win)
        pcall(vim.cmd, "startinsert")
      end
    end)
  end
end

local function annotation_location(annotation)
  local start_line = tonumber(annotation.start_line) or 1
  local end_line = tonumber(annotation.end_line or start_line) or start_line
  if start_line == end_line then
    return string.format("chapter %03d, line %d", tonumber(annotation.chapter_index) or 0, start_line)
  end
  return string.format("chapter %03d, lines %d-%d", tonumber(annotation.chapter_index) or 0, start_line, end_line)
end

local function annotation_date(annotation)
  local value = tostring(annotation.created_at or "")
  local date, time = value:match("^(%d%d%d%d%-%d%d%-%d%d)T(%d%d:%d%d)")
  if date and time then
    return date .. " " .. time .. " UTC"
  end
  return value
end

function M.export_markdown(book)
  if not book then
    return nil
  end

  local store = M.store(book)
  register_book(book, store)
  local ok, err = with_lock(store.notes_file, function()
    local annotations = read_jsonl(store.annotations_file)
    table.sort(annotations, compare_annotations)

    local lines = {
      "# " .. (book.title or book_slug(book)) .. " — Notes",
      "",
      "<!-- Generated by epub-reader.nvim from annotations.jsonl. Edit notes in the reader; this file may be overwritten. -->",
      "",
    }

    if #annotations == 0 then
      lines[#lines + 1] = "_No notes yet._"
    end

    local current_chapter
    for _, annotation in ipairs(annotations) do
      local chapter_key = tostring(annotation.chapter_index or annotation.chapter_path or "")
      if chapter_key ~= current_chapter then
        current_chapter = chapter_key
        lines[#lines + 1] = "## Chapter " .. string.format("%03d", tonumber(annotation.chapter_index) or 0) .. " — " .. (annotation.chapter_title or "")
        lines[#lines + 1] = ""
      end

      for _, quoted in ipairs(quote_lines(annotation.selected_text)) do
        lines[#lines + 1] = quoted
      end
      lines[#lines + 1] = "> _" .. annotation_location(annotation) .. " · " .. annotation_date(annotation) .. "_"
      lines[#lines + 1] = ""

      local note_body = util.trim(annotation.body or "")
      if note_body ~= "" then
        for _, line in ipairs(split_lines(note_body)) do
          lines[#lines + 1] = line
        end
      else
        lines[#lines + 1] = "_No comment._"
      end

      lines[#lines + 1] = ""
    end

    local write_ok, write_err = atomic_write(store.notes_file, lines)
    if not write_ok then error(write_err or "failed to export annotations") end
  end)
  if not ok then error(err or "failed to export annotations") end
  return store.notes_file
end

local function annotation_preview(annotation)
  local lines = { "Selected text", "" }
  for _, line in ipairs(quote_lines(annotation.selected_text)) do
    lines[#lines + 1] = line
  end

  local body = util.trim(annotation.body or "")
  if body ~= "" then
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Note"
    lines[#lines + 1] = ""
    for _, line in ipairs(split_lines(body)) do
      lines[#lines + 1] = line
    end
  end

  lines[#lines + 1] = ""
  lines[#lines + 1] = annotation_location(annotation) .. " · " .. annotation_date(annotation)
  return table.concat(lines, "\n")
end

function M.choices(book)
  local choices = {}
  for _, annotation in ipairs(M.load(book)) do
    local snippet = util.collapse_space(annotation.body or annotation.selected_text or "")
    if #snippet > 90 then
      snippet = snippet:sub(1, 87) .. "…"
    end

    local label = string.format("%03d:%d  %s", tonumber(annotation.chapter_index) or 0, tonumber(annotation.start_line) or 1, snippet)
    choices[#choices + 1] = {
      annotation = annotation,
      index = annotation.chapter_index,
      line = annotation.start_line,
      column = annotation.start_col or 0,
      label = label,
      text = label,
      preview = {
        text = annotation_preview(annotation),
        ft = config.get().filetype,
      },
    }
  end

  table.sort(choices, function(a, b)
    return compare_annotations(a.annotation, b.annotation)
  end)
  return choices
end

return M
