-- Metals manages its own LSP client, so it isn't in the servers table in plugins/lsp.lua.
-- It also handles Java files inside sbt/Mill builds; other Java goes to jdtls (lang/java.lua).
local M = {}

M.root_markers = { 'build.sbt', 'build.sc', 'build.mill' }

---@param buf integer
function M.is_project(buf) return vim.fs.root(buf, M.root_markers) ~= nil end

-- Conjure evaluates Scala through a long-running REPL (lua/conjure/client/scala/stdio.lua):
-- <localleader>ee / er / eb / ef as in Clojure, cs/cS/cr to start/stop/restart.
-- Ska scripts use `ska nrepl-server` instead (lua/conjure/client/ska/nrepl.lua).
-- conjure#filetypes replaces Conjure's default list, so it repeats it plus scala and ska.
vim.g['conjure#filetype#scala'] = 'conjure.client.scala.stdio'
vim.g['conjure#filetype#ska'] = 'conjure.client.ska.nrepl'
vim.g['conjure#filetypes'] = {
  'clojure', 'elixir', 'fennel', 'janet', 'javascript', 'hy', 'julia', 'racket', 'scheme', 'lua',
  'lisp', 'python', 'ruby', 'rust', 'sql', 'typescript', 'php', 'r', 'picolisp', 'scala', 'ska',
}

vim.pack.add { 'https://github.com/nvim-lua/plenary.nvim' }
vim.pack.add { 'https://github.com/mfussenegger/nvim-dap' }
vim.pack.add { 'https://github.com/scalameta/nvim-metals' }

local metals_config = require('metals').bare_config()

-- Integration with blink.cmp
metals_config.capabilities = require('blink.cmp').get_lsp_capabilities()

metals_config.settings = {
  -- Wider rendering of worksheet results (default 120).
  worksheetScreenWidth = 160,
  -- Cancel runaway worksheet evaluations (e.g. an accidental infinite loop) after 60 s.
  worksheetCancelTimeout = 60000,
}

-- Worksheets (*.worksheet.sc): Metals evaluates the file on save and reports each
-- line's result as an inlay hint, so hints must be on in those buffers. The keymaps
-- use <localleader>w… so Conjure keeps <localleader>e… for REPL evaluation.
---@param bufnr integer
local function setup_worksheet(bufnr)
  vim.lsp.inlay_hint.enable(true, { bufnr = bufnr })
  local function map(lhs, rhs, desc) vim.keymap.set('n', lhs, rhs, { buffer = bufnr, desc = 'Worksheet: ' .. desc }) end
  map('<localleader>ww', '<cmd>silent write<cr>', '[W]orksheet: evaluate (save)')
  map('<localleader>wh', function() require('metals').hover_worksheet { border = 'rounded' } end, '[W]orksheet: [H]over full result of line')
  map('<localleader>wc', function() require('metals').copy_worksheet_output() end, '[W]orksheet: [C]opy with results as comments')
end

metals_config.on_attach = function(_, bufnr)
  require('metals').setup_dap()
  -- Type of the expression under the cursor at the end of the line (<leader>tt toggles).
  require('lang.scala_types').attach(bufnr)
  if vim.api.nvim_buf_get_name(bufnr):match '%.worksheet%.sc$' then setup_worksheet(bufnr) end
end

vim.api.nvim_create_autocmd('FileType', {
  group = vim.api.nvim_create_augroup('nvim-metals', { clear = true }),
  pattern = { 'scala', 'sbt', 'java' },
  callback = function(ev)
    if vim.bo[ev.buf].filetype == 'java' and not M.is_project(ev.buf) then return end
    -- Conjure's log buffer is a .scala file too; it isn't part of the build.
    if vim.api.nvim_buf_get_name(ev.buf):match 'conjure%-log' then return end
    require('metals').initialize_or_attach(metals_config)
  end,
})

return M
