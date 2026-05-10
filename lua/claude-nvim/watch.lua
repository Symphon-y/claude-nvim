-- Live buffer sync. While claude-nvim is running, we attach a libuv fs_event
-- watcher to every loaded file buffer. When the file changes on disk (Claude
-- editing it via Edit/Write, or any other external writer), we reload the
-- buffer in place — preserving cursor/scroll via winsaveview. Dirty buffers
-- are NOT reloaded: we surface a warning and let the user resolve via :e! or
-- :w, so unsaved work is never silently clobbered.

local M = {}
local log = require('claude-nvim.log')
local uv = vim.uv or vim.loop

M._watchers = {}   -- bufnr -> uv_fs_event
M._debounce = {}   -- bufnr -> uv_timer
M._augroup = nil

local function close_handle(h)
  if not h then return end
  pcall(function() h:stop() end)
  pcall(function() if not h:is_closing() then h:close() end end)
end

local function unwatch_buf(buf)
  close_handle(M._watchers[buf]); M._watchers[buf] = nil
  close_handle(M._debounce[buf]); M._debounce[buf] = nil
end

local function reload_buffer(buf)
  if not vim.api.nvim_buf_is_loaded(buf) then return end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == '' or vim.fn.filereadable(name) == 0 then return end
  if vim.bo[buf].modified then
    vim.notify(
      ('claude-nvim: %s changed on disk; buffer has unsaved changes (use :e! to discard)')
        :format(vim.fn.fnamemodify(name, ':~:.')),
      vim.log.levels.WARN)
    return
  end
  vim.api.nvim_buf_call(buf, function()
    local view = vim.fn.winsaveview()
    vim.cmd('silent! edit!')
    vim.fn.winrestview(view)
  end)
  log.debug(('watch: reloaded buf=%d %s'):format(buf, name))
end

-- Forward declaration so on_change can call back into watch_buf for re-attach
-- after a rename (atomic-replace writes invalidate the fs_event inode).
local watch_buf

local function on_change(buf, err, _filename, events)
  if err then
    log.warn(('watch: fs_event error buf=%d: %s'):format(buf, err))
    return
  end
  vim.schedule(function()
    if not vim.api.nvim_buf_is_loaded(buf) then
      unwatch_buf(buf)
      return
    end
    close_handle(M._debounce[buf])
    local t = uv.new_timer()
    M._debounce[buf] = t
    t:start(50, 0, vim.schedule_wrap(function()
      close_handle(M._debounce[buf]); M._debounce[buf] = nil
      reload_buffer(buf)
      if events and events.rename then
        close_handle(M._watchers[buf]); M._watchers[buf] = nil
        watch_buf(buf)
      end
    end))
  end)
end

watch_buf = function(buf)
  if M._watchers[buf] then return end
  if not vim.api.nvim_buf_is_loaded(buf) then return end
  if vim.bo[buf].buftype ~= '' then return end
  local name = vim.api.nvim_buf_get_name(buf)
  if name == '' or vim.fn.filereadable(name) == 0 then return end

  local handle = uv.new_fs_event()
  if not handle then return end
  local ok, err = pcall(function()
    handle:start(name, {}, function(e, fn, events) on_change(buf, e, fn, events) end)
  end)
  if not ok then
    log.warn(('watch: failed to start fs_event for %s: %s'):format(name, tostring(err)))
    close_handle(handle)
    return
  end
  M._watchers[buf] = handle
  log.debug(('watch: started buf=%d %s'):format(buf, name))
end

function M.attach()
  if M._augroup then return end
  M._augroup = vim.api.nvim_create_augroup('claude_nvim_watch', { clear = true })

  vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufNewFile', 'BufFilePost' }, {
    group = M._augroup,
    callback = function(args) watch_buf(args.buf) end,
  })
  vim.api.nvim_create_autocmd({ 'BufWipeout', 'BufDelete' }, {
    group = M._augroup,
    callback = function(args) unwatch_buf(args.buf) end,
  })

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    watch_buf(buf)
  end
end

function M.detach()
  if M._augroup then
    pcall(vim.api.nvim_del_augroup_by_id, M._augroup)
    M._augroup = nil
  end
  for buf, _ in pairs(M._watchers) do unwatch_buf(buf) end
  for buf, _ in pairs(M._debounce) do unwatch_buf(buf) end
end

return M
