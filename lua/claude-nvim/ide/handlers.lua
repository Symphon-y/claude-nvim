-- IDE tool handlers — these are the tools Claude calls *into* nvim.
-- All return values must be wrapped as { content = { { type='text', text='...' } } }.
-- Most "data" responses encode JSON inside the text field, matching the protocol.
--
-- Each tool also has an MCP inputSchema used by `tools/list`. Without these,
-- the CLI doesn't register the tool and won't route through us (e.g. it would
-- show its own inline edit-approval UI instead of calling openDiff).

local M = {}

local function text(s)
  return { content = { { type = 'text', text = s } } }
end

local function json_text(t)
  return text(vim.json.encode(t))
end

local function path_to_uri(p)
  p = p:gsub('\\', '/')
  if p:match('^%a:') then return 'file:///' .. p end
  return 'file://' .. p
end

local function uri_to_path(u)
  local p = u:gsub('^file:///', ''):gsub('^file://', '')
  return p
end

-- ---------- Tool definitions (used by both list() and dispatch) ----------

local SCHEMAS = {
  openFile = {
    description = 'Open a file in the editor, optionally selecting text by anchor strings.',
    inputSchema = {
      type = 'object',
      properties = {
        filePath          = { type = 'string',  description = 'Absolute path to the file.' },
        preview           = { type = 'boolean', description = 'Open as preview tab.' },
        startText         = { type = 'string',  description = 'Pattern marking selection start.' },
        endText           = { type = 'string',  description = 'Pattern marking selection end.' },
        selectToEndOfLine = { type = 'boolean', description = 'Extend selection to end of line.' },
        makeFrontmost     = { type = 'boolean', description = 'Make this file the active tab.' },
      },
      required = { 'filePath' },
    },
  },
  openDiff = {
    description = 'Display a diff in the editor and BLOCK until the user accepts (FILE_SAVED) or rejects (DIFF_REJECTED).',
    inputSchema = {
      type = 'object',
      properties = {
        old_file_path     = { type = 'string', description = 'Path to the original file on disk.' },
        new_file_path     = { type = 'string', description = 'Path the new content will be written to on accept.' },
        new_file_contents = { type = 'string', description = 'Proposed file contents.' },
        tab_name          = { type = 'string', description = 'Optional label for the diff tab.' },
      },
      required = { 'old_file_path', 'new_file_path', 'new_file_contents' },
    },
  },
  getCurrentSelection = {
    description = 'Return the current editor selection.',
    inputSchema = { type = 'object', properties = vim.empty_dict() },
  },
  getLatestSelection = {
    description = 'Return the most recent selection across editors.',
    inputSchema = { type = 'object', properties = vim.empty_dict() },
  },
  getOpenEditors = {
    description = 'List open editor tabs with file paths, language, and dirty state.',
    inputSchema = { type = 'object', properties = vim.empty_dict() },
  },
  getWorkspaceFolders = {
    description = 'Return the workspace folder list.',
    inputSchema = { type = 'object', properties = vim.empty_dict() },
  },
  getDiagnostics = {
    description = 'Return LSP diagnostics for a uri (or all open files if uri omitted).',
    inputSchema = {
      type = 'object',
      properties = { uri = { type = 'string', description = 'file:// URI; omit for all.' } },
    },
  },
  checkDocumentDirty = {
    description = 'Check whether a file has unsaved modifications in the editor.',
    inputSchema = {
      type = 'object',
      properties = { filePath = { type = 'string' } },
      required = { 'filePath' },
    },
  },
  saveDocument = {
    description = 'Save a buffer to disk.',
    inputSchema = {
      type = 'object',
      properties = { filePath = { type = 'string' } },
      required = { 'filePath' },
    },
  },
  close_tab = {
    description = 'Close an editor tab by name.',
    inputSchema = {
      type = 'object',
      properties = { tab_name = { type = 'string' } },
      required = { 'tab_name' },
    },
  },
  closeAllDiffTabs = {
    description = 'Close all open diff tabs. Returns CLOSED_<N>_DIFF_TABS.',
    inputSchema = { type = 'object', properties = vim.empty_dict() },
  },
}

-- ---------- IDE → introspection ----------

function M.getOpenEditors(_args)
  local tabs = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].buflisted then
      local name = vim.api.nvim_buf_get_name(buf)
      if name ~= '' then
        table.insert(tabs, {
          uri = path_to_uri(name),
          isActive = (buf == vim.api.nvim_get_current_buf()),
          label = vim.fn.fnamemodify(name, ':t'),
          languageId = vim.bo[buf].filetype,
          isDirty = vim.bo[buf].modified,
        })
      end
    end
  end
  return json_text({ tabs = tabs })
end

function M.getWorkspaceFolders(_args)
  local cwd = vim.fn.getcwd()
  return json_text({
    success = true,
    folders = { { name = vim.fn.fnamemodify(cwd, ':t'), uri = path_to_uri(cwd), path = cwd } },
    rootPath = cwd,
  })
end

function M.getCurrentSelection(_args)
  local mode = vim.api.nvim_get_mode().mode
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  local sel = { start = { line = 0, character = 0 }, ['end'] = { line = 0, character = 0 } }
  local txt = ''

  if mode:match('[vV\22]') then
    local s = vim.fn.getpos('v')
    local e = vim.fn.getpos('.')
    sel.start = { line = s[2] - 1, character = s[3] - 1 }
    sel['end'] = { line = e[2] - 1, character = e[3] - 1 }
    local ok, text_lines = pcall(vim.api.nvim_buf_get_text, buf,
      sel.start.line, sel.start.character, sel['end'].line, sel['end'].character + 1, {})
    if ok then txt = table.concat(text_lines, '\n') end
  end

  return json_text({ success = true, text = txt, filePath = name, selection = sel })
end

M.getLatestSelection = M.getCurrentSelection

function M.getDiagnostics(args)
  local results = {}
  local function fmt(buf, items)
    local sevs = { 'Error', 'Warning', 'Information', 'Hint' }
    local diags = {}
    for _, d in ipairs(items) do
      table.insert(diags, {
        message = d.message,
        severity = sevs[d.severity] or 'Information',
        range = {
          start = { line = d.lnum, character = d.col },
          ['end'] = { line = d.end_lnum or d.lnum, character = d.end_col or d.col },
        },
        source = d.source,
      })
    end
    table.insert(results, {
      uri = path_to_uri(vim.api.nvim_buf_get_name(buf)),
      diagnostics = diags,
    })
  end

  if args.uri then
    local p = uri_to_path(args.uri)
    local buf = vim.fn.bufnr(p)
    if buf > 0 then fmt(buf, vim.diagnostic.get(buf)) end
  else
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_loaded(buf) then
        local items = vim.diagnostic.get(buf)
        if #items > 0 then fmt(buf, items) end
      end
    end
  end
  return json_text(results)
end

function M.checkDocumentDirty(args)
  local p = args.filePath
  local buf = vim.fn.bufnr(p)
  if buf < 0 then
    return json_text({ success = false, filePath = p, message = 'not open' })
  end
  return json_text({
    success = true,
    filePath = p,
    isDirty = vim.bo[buf].modified,
    isUntitled = (vim.api.nvim_buf_get_name(buf) == ''),
  })
end

function M.saveDocument(args)
  local buf = vim.fn.bufnr(args.filePath)
  if buf < 0 then
    return json_text({ success = false, filePath = args.filePath, saved = false, message = 'not open' })
  end
  vim.api.nvim_buf_call(buf, function() vim.cmd('silent! write') end)
  return json_text({ success = true, filePath = args.filePath, saved = true, message = 'Document saved successfully' })
end

-- ---------- IDE → file ops ----------

function M.openFile(args)
  vim.schedule(function()
    vim.cmd.edit(vim.fn.fnameescape(args.filePath))
    if args.startText then
      local found = vim.fn.search(vim.fn.escape(args.startText, [[\.*~^$[]]), 'w')
      if found > 0 then vim.cmd('normal! zz') end
    end
  end)
  if args.makeFrontmost then
    return text('Opened file: ' .. args.filePath)
  end
  local buf = vim.fn.bufnr(args.filePath)
  return json_text({
    success = true,
    filePath = args.filePath,
    languageId = (buf > 0 and vim.bo[buf].filetype) or '',
    lineCount = (buf > 0 and vim.api.nvim_buf_line_count(buf)) or 0,
  })
end

function M.close_tab(args)
  vim.schedule(function()
    local buf = vim.fn.bufnr(args.tab_name)
    if buf > 0 then pcall(vim.api.nvim_buf_delete, buf, { force = false }) end
  end)
  return text('TAB_CLOSED')
end

function M.closeAllDiffTabs(_args)
  local diff = require('claude-nvim.diff')
  local count = diff.close_all()
  return text(('CLOSED_%d_DIFF_TABS'):format(count))
end

-- openDiff is BLOCKING — Claude awaits a single response (FILE_SAVED or DIFF_REJECTED).
-- Async on our side: the user's accept/reject keymap triggers ctx.respond(...).
-- If Claude cancels (e.g. user picks "No" at the CLI confirmation), the
-- protocol layer fires our on_cancel which tears the diff down.
function M.openDiff(args, ctx)
  local diff = require('claude-nvim.diff')
  diff.open({
    old_file_path = args.old_file_path,
    new_file_path = args.new_file_path,
    new_file_contents = args.new_file_contents,
    tab_name = args.tab_name or 'Proposed changes',
    on_decision = function(decision)
      ctx.respond({ content = { { type = 'text', text = decision } } })
    end,
  })
  ctx.on_cancel(function() diff.close_all() end)
  return nil  -- async; diff UI calls ctx.respond when user decides
end

-- ---------- Listing ----------

function M.list()
  local out = {}
  for name, def in pairs(SCHEMAS) do
    table.insert(out, {
      name = name,
      description = def.description,
      inputSchema = def.inputSchema,
    })
  end
  return out
end

return M
