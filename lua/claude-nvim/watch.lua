-- Live buffer sync. While claude-nvim is running, we attach a libuv fs_event
-- watcher to every loaded file buffer. When the file changes on disk (Claude
-- editing it via Edit/Write, or any other external writer), we reload the
-- buffer in place — preserving cursor/scroll via winsaveview. Dirty buffers
-- are NOT reloaded: we surface a warning and let the user resolve via :e! or
-- :w, so unsaved work is never silently clobbered.

local M = {}
local log = require('claude-nvim.log')
local uv = vim.uv or vim.loop

M._watchers    = {}   -- bufnr -> uv_fs_event
M._debounce    = {}   -- bufnr -> uv_timer
M._augroup     = nil
M._dir_watcher  = nil  -- uv_fs_event handle for workspace directory
M._dir_debounce = nil  -- uv_timer for debouncing tree refreshes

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

-- ---------- File tree directory watcher ----------

local function is_file_tree_buf(buf)
  if not vim.api.nvim_buf_is_loaded(buf) then return false end
  local ft = vim.bo[buf].filetype
  if ft == 'NvimTree' or ft == 'neo-tree' or ft == 'minifiles' then return true end
  return vim.bo[buf].buftype == 'acwrite'
    and vim.api.nvim_buf_get_name(buf):match('^oil://') ~= nil
end

local function refresh_file_trees()
  local cfg = require('claude-nvim.config').values.file_tree
  local fired = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if is_file_tree_buf(buf) then
      local ft = vim.bo[buf].filetype
      if ft == 'NvimTree' and not fired.nvim_tree then
        fired.nvim_tree = true
        pcall(function() require('nvim-tree.api').tree.reload() end)
        log.debug('watch: refreshed nvim-tree')
      elseif ft == 'neo-tree' and not fired.neo_tree then
        fired.neo_tree = true
        pcall(function() require('neo-tree.sources.manager').refresh('filesystem') end)
        log.debug('watch: refreshed neo-tree')
      elseif ft == 'minifiles' and not fired.mini_files then
        fired.mini_files = true
        pcall(function() require('mini.files').refresh() end)
        log.debug('watch: refreshed mini.files')
      elseif vim.bo[buf].buftype == 'acwrite' then
        -- oil.nvim: each buffer is an independent directory view
        local name = vim.api.nvim_buf_get_name(buf)
        pcall(function() vim.api.nvim_buf_call(buf, function() vim.cmd('edit!') end) end)
        log.debug(('watch: refreshed oil buf=%d %s'):format(buf, name))
      end
    end
  end
  for _, cb in ipairs(cfg.refresh_callbacks or {}) do pcall(cb) end
end

local function on_dir_change(err, _filename, events)
  if err then log.warn(('watch: dir fs_event error: %s'):format(err)); return end
  if not (events and events.rename) then return end
  vim.schedule(function()
    local cfg = require('claude-nvim.config').values.file_tree
    close_handle(M._dir_debounce)
    local t = uv.new_timer()
    M._dir_debounce = t
    t:start(cfg.debounce_ms or 150, 0, vim.schedule_wrap(function()
      close_handle(M._dir_debounce); M._dir_debounce = nil
      refresh_file_trees()
    end))
  end)
end

local function stop_dir_watcher()
  close_handle(M._dir_watcher);  M._dir_watcher  = nil
  close_handle(M._dir_debounce); M._dir_debounce = nil
end

local function start_dir_watcher()
  local cfg = require('claude-nvim.config').values.file_tree
  if not cfg or cfg.enabled == false then return end
  local cwd = vim.fn.getcwd()
  if cwd == '' then return end
  local handle = uv.new_fs_event()
  if not handle then return end
  -- { recursive = true } works on Windows (ReadDirectoryChangesW) and macOS
  -- (FSEvents). On Linux, libuv falls back to watching only the immediate CWD
  -- because inotify does not support recursive watches.
  local ok, err = pcall(function()
    handle:start(cwd, { recursive = true }, function(e, fn, evts)
      on_dir_change(e, fn, evts)
    end)
  end)
  if not ok then
    log.warn(('watch: failed to start dir fs_event for %s: %s'):format(cwd, tostring(err)))
    close_handle(handle)
    return
  end
  M._dir_watcher = handle
  log.debug(('watch: started dir watcher for %s'):format(cwd))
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

  start_dir_watcher()
end

function M.detach()
  if M._augroup then
    pcall(vim.api.nvim_del_augroup_by_id, M._augroup)
    M._augroup = nil
  end
  for buf, _ in pairs(M._watchers) do unwatch_buf(buf) end
  for buf, _ in pairs(M._debounce) do unwatch_buf(buf) end
  stop_dir_watcher()
end

return M
