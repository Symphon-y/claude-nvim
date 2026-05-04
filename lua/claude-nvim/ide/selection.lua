-- Pushes selection_changed notifications to the Claude CLI as the cursor / visual
-- selection moves. Debounced so we don't flood the socket.

local M = {}
local protocol = require('claude-nvim.ide.protocol')

local DEBOUNCE_MS = 100
local augroup
local timer
local current_client

local function path_to_uri(p)
  p = p:gsub('\\', '/')
  if p:match('^%a:') then return 'file:///' .. p end
  return 'file://' .. p
end

local function emit()
  if not current_client then return end
  local buf = vim.api.nvim_get_current_buf()
  local name = vim.api.nvim_buf_get_name(buf)
  if name == '' then return end

  local mode = vim.api.nvim_get_mode().mode
  local cursor = vim.api.nvim_win_get_cursor(0)
  local sel
  local txt = ''
  if mode:match('[vV\22]') then
    local s = vim.fn.getpos('v')
    sel = {
      start = { line = s[2] - 1, character = s[3] - 1 },
      ['end'] = { line = cursor[1] - 1, character = cursor[2] },
      isEmpty = false,
    }
  else
    sel = {
      start = { line = cursor[1] - 1, character = cursor[2] },
      ['end'] = { line = cursor[1] - 1, character = cursor[2] },
      isEmpty = true,
    }
  end

  protocol.notify(current_client, 'selection_changed', {
    text = txt,
    filePath = name,
    fileUrl = path_to_uri(name),
    selection = sel,
  })
end

local function schedule_emit()
  if not current_client then return end
  if timer then timer:stop(); timer:close(); timer = nil end
  timer = (vim.uv or vim.loop).new_timer()
  timer:start(DEBOUNCE_MS, 0, vim.schedule_wrap(function()
    if timer then timer:close(); timer = nil end
    emit()
  end))
end

function M.attach(client)
  current_client = client
  augroup = vim.api.nvim_create_augroup('claude_nvim_selection', { clear = true })
  vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI', 'ModeChanged' }, {
    group = augroup,
    callback = schedule_emit,
  })
  -- Send an initial snapshot so Claude knows where we are.
  vim.schedule(emit)
end

function M.detach()
  current_client = nil
  if augroup then pcall(vim.api.nvim_del_augroup_by_id, augroup); augroup = nil end
  if timer then pcall(function() timer:stop(); timer:close() end); timer = nil end
end

return M
