-- Diff approval UI. Inserts two vertical splits to the LEFT of the Claude
-- terminal panel (in the current tab) showing original | proposed in a vimdiff
-- pair. Buffer-local keymaps drive accept / reject / edit. Asynchronous: the
-- on_decision callback fires when the user accepts (FILE_SAVED) or rejects
-- (DIFF_REJECTED), at which point the diff windows are closed and the response
-- is sent back to Claude.

local M = {}
local config = require('claude-nvim.config')
local log = require('claude-nvim.log')

M._current = nil  -- single in-flight diff at a time

local function read_file_lines(path)
  local f = io.open(path, 'r')
  if not f then return {} end
  local content = f:read('*a') or ''
  f:close()
  if content:sub(-1) == '\n' then content = content:sub(1, -2) end
  return vim.split(content, '\n', { plain = true })
end

local function write_file_lines(path, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
  local f = io.open(path, 'w')
  if not f then return false end
  f:write(table.concat(lines, '\n'))
  f:write('\n')
  f:close()
  return true
end

local function close_diff_windows(state)
  for _, win in ipairs({ state.proposed_win, state.original_win }) do
    if win and vim.api.nvim_win_is_valid(win) then
      pcall(vim.api.nvim_win_close, win, true)
    end
  end
end

local function decide(decision)
  local state = M._current
  if not state or state._decided then return end
  state._decided = true
  M._current = nil

  if state.close_augroup then
    pcall(vim.api.nvim_del_augroup_by_id, state.close_augroup)
  end

  if decision == 'FILE_SAVED' and state.new_file_path then
    if vim.api.nvim_buf_is_valid(state.proposed_buf) then
      local lines = vim.api.nvim_buf_get_lines(state.proposed_buf, 0, -1, false)
      write_file_lines(state.new_file_path, lines)
    end
    vim.cmd('checktime')
    vim.notify('claude-nvim: applied diff', vim.log.levels.INFO)
  elseif decision == 'DIFF_REJECTED' then
    vim.notify('claude-nvim: rejected diff', vim.log.levels.WARN)
  end

  log.info('diff decision: ' .. decision)
  close_diff_windows(state)
  if state.on_decision then state.on_decision(decision) end
end

local function setup_keymaps(state)
  local km = config.values.keymaps
  for _, buf in ipairs({ state.original_buf, state.proposed_buf }) do
    if vim.api.nvim_buf_is_valid(buf) then
      vim.keymap.set('n', km.diff_accept, function() decide('FILE_SAVED') end,
        { buffer = buf, desc = 'Claude: accept diff', nowait = true })
      vim.keymap.set('n', km.diff_reject, function() decide('DIFF_REJECTED') end,
        { buffer = buf, desc = 'Claude: reject diff', nowait = true })
      vim.keymap.set('n', km.diff_edit, function()
        if vim.api.nvim_win_is_valid(state.proposed_win) then
          vim.api.nvim_set_current_win(state.proposed_win)
          vim.cmd('startinsert')
        end
      end, { buffer = buf, desc = 'Claude: edit proposed pane', nowait = true })
    end
  end
end

-- Closing either diff window (e.g. user :q) counts as a rejection.
local function setup_close_watcher(state)
  state.close_augroup = vim.api.nvim_create_augroup('claude_nvim_diff', { clear = true })
  vim.api.nvim_create_autocmd('WinClosed', {
    group = state.close_augroup,
    callback = function(args)
      if state ~= M._current or state._decided then return end
      local closed_win = tonumber(args.match)
      if closed_win == state.original_win or closed_win == state.proposed_win then
        decide('DIFF_REJECTED')
      end
    end,
  })
end

local function set_winbar(win, label)
  local km = config.values.keymaps
  local bar = ('  CLAUDE DIFF [%s]   %s accept  %s reject  %s edit'):format(
    label, km.diff_accept, km.diff_reject, km.diff_edit)
  pcall(vim.api.nvim_set_option_value, 'winbar', bar, { win = win })
end

--- Open a diff for user approval. Asynchronous; on_decision fires with
--- 'FILE_SAVED' or 'DIFF_REJECTED'.
function M.open(args)
  if M._current then
    if args.on_decision then args.on_decision('DIFF_REJECTED') end
    vim.notify('claude-nvim: a diff is already open; new diff rejected',
      vim.log.levels.WARN)
    return
  end

  vim.schedule(function()
    local original_path = args.old_file_path
    local proposed = args.new_file_contents or ''
    local label = args.tab_name or 'Proposed changes'
    local ft = vim.filetype.match({ filename = original_path }) or ''

    -- Anchor on the Claude terminal window if it's open; otherwise just split
    -- from wherever the user currently is. We always want diff panes in the
    -- SAME tab so the panel stays visible alongside.
    local panel = require('claude-nvim.panel')
    local anchor_win = panel.window()
    if anchor_win then
      vim.api.nvim_set_current_win(anchor_win)
    end

    -- Insert the proposed pane to the left of the Claude window. After this
    -- call, focus is in the new window, sitting between [old left content] and
    -- [Claude].
    vim.cmd('leftabove vsplit')
    local proposed_win = vim.api.nvim_get_current_win()
    local proposed_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(proposed_win, proposed_buf)
    local proposed_lines = vim.split(proposed, '\n', { plain = true })
    if #proposed_lines > 0 and proposed_lines[#proposed_lines] == '' then
      table.remove(proposed_lines)
    end
    vim.api.nvim_buf_set_lines(proposed_buf, 0, -1, false, proposed_lines)
    if ft ~= '' then vim.bo[proposed_buf].filetype = ft end
    vim.bo[proposed_buf].buftype = 'nofile'
    vim.bo[proposed_buf].bufhidden = 'wipe'
    pcall(vim.api.nvim_buf_set_name, proposed_buf,
      vim.fn.fnamemodify(args.new_file_path or original_path, ':t') .. ' [proposed]')
    vim.cmd('diffthis')

    -- Insert the original pane to the LEFT of the proposed pane, so layout is
    -- [...] [original] [proposed] [Claude].
    vim.cmd('leftabove vsplit')
    local original_win = vim.api.nvim_get_current_win()
    local original_buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(original_win, original_buf)
    vim.api.nvim_buf_set_lines(original_buf, 0, -1, false, read_file_lines(original_path))
    if ft ~= '' then vim.bo[original_buf].filetype = ft end
    vim.bo[original_buf].buftype = 'nofile'
    vim.bo[original_buf].bufhidden = 'wipe'
    vim.bo[original_buf].modifiable = false
    pcall(vim.api.nvim_buf_set_name, original_buf,
      vim.fn.fnamemodify(original_path, ':t') .. ' [original]')
    vim.cmd('diffthis')

    M._current = {
      original_win = original_win,
      original_buf = original_buf,
      proposed_win = proposed_win,
      proposed_buf = proposed_buf,
      new_file_path = args.new_file_path,
      on_decision = args.on_decision,
      _decided = false,
    }

    setup_keymaps(M._current)
    setup_close_watcher(M._current)

    set_winbar(original_win, 'original')
    set_winbar(proposed_win, 'proposed')

    -- Land focus in the proposed pane in normal mode so accept/reject keys work.
    vim.api.nvim_set_current_win(proposed_win)
    vim.cmd('stopinsert')

    log.info(('diff opened: %s'):format(label))

    local km = config.values.keymaps
    vim.notify(
      ('Claude diff opened\n  %s accept  |  %s reject  |  %s edit'):format(
        km.diff_accept, km.diff_reject, km.diff_edit),
      vim.log.levels.INFO)
  end)
end

function M.close_all()
  if not M._current then return 0 end
  decide('DIFF_REJECTED')
  return 1
end

return M
