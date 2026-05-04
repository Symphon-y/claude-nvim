local M = {}

M.defaults = {
  cli = 'claude',
  ide_name = 'Neovim',
  panel = {
    direction = 'right',
    size = 0.4,
  },
  keymaps = {
    diff_accept = '<leader>ca',
    diff_reject = '<leader>cr',
    diff_edit = '<leader>ce',
  },
  -- Appended to Claude's system prompt on startup so it knows it's running
  -- inside nvim and can give nvim-aware answers / suggestions. Set to false
  -- or '' to disable. Override the string to customize.
  system_prompt = [[
You are running inside Neovim via the `claude-nvim` plugin. The user's editor is Neovim, not VS Code.

What this means for you:
- The user thinks in Neovim primitives — buffers, windows, tabs, splits, registers, marks, motions, Ex commands, Lua API. Frame answers and suggestions in those terms.
- When you propose a UI action, prefer Neovim-native paths: `vim.api.*`, `vim.cmd(...)`, `:` Ex commands, the user's existing keymaps. Do NOT shell out to `nvim --remote-send` or PowerShell to drive the editor — you are already connected to it via the IDE bridge.
- File edits go through your standard tools (Edit/Write). When you call openDiff, the user gets a vimdiff-style review in a vsplit beside this terminal panel and accepts with `<leader>ca`, rejects with `<leader>cr`, or edits the proposed pane with `<leader>ce` before accepting.
- The user's selection and cursor position are streamed to you automatically — you usually don't need to ask "what file are you in" or "what's selected".
- Keep config snippets in Lua (kickstart.nvim base, lazy.nvim plugin manager). Don't suggest vimscript unless the user asks.
]],
  log_level = vim.log.levels.INFO,
}

M.values = vim.deepcopy(M.defaults)

function M.merge(opts)
  M.values = vim.tbl_deep_extend('force', M.values, opts or {})
end

return M
