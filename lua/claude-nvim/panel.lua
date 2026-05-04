-- Manages the terminal split that runs the `claude` CLI.
local M = {}
local config = require('claude-nvim.config')

local function open_split()
  local cfg = config.values.panel
  local total = (cfg.direction == 'bottom') and vim.o.lines or vim.o.columns
  local size = math.floor(total * cfg.size)
  if cfg.direction == 'bottom' then
    vim.cmd(('botright %dnew'):format(size))
  else
    vim.cmd(('botright %dvnew'):format(size))
  end
end

-- Build the argv for the claude CLI. Uses list form so nvim handles arg
-- quoting safely (Windows or POSIX), instead of us building a shell string.
local function build_argv()
  local cli = config.values.cli
  local argv = { cli }
  local prompt = config.values.system_prompt
  if type(prompt) == 'string' and prompt ~= '' then
    -- Trim leading/trailing whitespace; multi-line prompts are fine.
    prompt = prompt:gsub('^%s+', ''):gsub('%s+$', '')
    table.insert(argv, '--append-system-prompt')
    table.insert(argv, prompt)
  end
  return argv
end

function M.open(info)
  open_split()
  M._win = vim.api.nvim_get_current_win()

  local env = {
    CLAUDE_CODE_SSE_PORT = tostring(info.port),
    ENABLE_IDE_INTEGRATION = 'true',
  }

  M._term_buf = vim.api.nvim_get_current_buf()

  vim.fn.jobstart(build_argv(), {
    term = true,
    env = env,
    on_exit = function()
      vim.schedule(function()
        if M._term_buf and vim.api.nvim_buf_is_valid(M._term_buf) then
          pcall(vim.api.nvim_buf_delete, M._term_buf, { force = true })
        end
      end)
    end,
  })

  vim.bo.bufhidden = 'wipe'
  vim.cmd('startinsert')
end

function M.close()
  if M._win and vim.api.nvim_win_is_valid(M._win) then
    pcall(vim.api.nvim_win_close, M._win, true)
  end
  if M._term_buf and vim.api.nvim_buf_is_valid(M._term_buf) then
    pcall(vim.api.nvim_buf_delete, M._term_buf, { force = true })
  end
  M._win = nil
  M._term_buf = nil
end

function M.window()
  if M._win and vim.api.nvim_win_is_valid(M._win) then return M._win end
  return nil
end

return M
