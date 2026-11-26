-- Jupyter notebooks: open .ipynb files as Markdown and run their cells in a Jupyter kernel.
--   jupytext.nvim  converts .ipynb <-> Markdown on read/write (`jupytext` CLI from the Nix wrapper)
--   molten-nvim    runs code in a Jupyter kernel, shows output (images via snacks.nvim)
--   quarto-nvim    cell runner (run cell/above/all) on top of molten
--   otter.nvim     LSP (basedpyright, ...) inside the Markdown code cells
-- Molten is a Python remote plugin. Its host is Neovim's python3 provider, whose Nix
-- environment (flake.nix) has pynvim, jupyter_client and ipykernel; its manifest is built by
-- the PackChanged hook in lua/config/autocmds.lua (`:UpdateRemotePlugins`, then restart).

-- Molten options are read when the remote plugin starts, so set them before loading it.
vim.g.molten_image_provider = 'snacks.nvim'
vim.g.molten_auto_open_output = false -- open with <localleader>mo instead
vim.g.molten_wrap_output = true
vim.g.molten_virt_text_output = true -- output stays visible below the cell
vim.g.molten_virt_lines_off_by_1 = true -- ...below the closing ``` fence
vim.g.molten_output_win_max_height = 20

vim.pack.add {
  'https://github.com/folke/snacks.nvim',
  'https://github.com/nvim-treesitter/nvim-treesitter',
  'https://github.com/benlubas/molten-nvim',
  'https://github.com/GCBallesteros/jupytext.nvim',
  'https://github.com/jmbuhr/otter.nvim',
  'https://github.com/quarto-dev/quarto-nvim',
}

require('jupytext').setup {
  style = 'markdown',
  output_extension = 'md',
  force_ft = 'markdown',
}

require('quarto').setup {
  lspFeatures = {
    enabled = true,
    -- jupytext writes ```python fences; the default 'curly' only matches ```{python}
    chunks = 'all',
    languages = { 'python' },
    diagnostics = { enabled = true, triggers = { 'BufWritePost' } },
    completion = { enabled = true },
  },
  codeRunner = {
    enabled = true,
    default_method = 'molten',
  },
}

-- molten writes each kernel's connection file to <jupyter data dir>/runtime without creating it
do
  local data_dir = os.getenv 'JUPYTER_DATA_DIR'
  if not data_dir or data_dir == '' then data_dir = (os.getenv 'XDG_DATA_HOME' or vim.fn.expand '~/.local/share') .. '/jupyter' end
  vim.fn.mkdir(data_dir .. '/runtime', 'p')
end

local function is_notebook(buf) return vim.api.nvim_buf_get_name(buf):match '%.ipynb$' ~= nil end

local function molten_ready()
  if vim.fn.exists ':MoltenInit' == 2 then return true end
  vim.notify('molten-nvim is not registered yet: run :UpdateRemotePlugins and restart Neovim', vim.log.levels.WARN)
  return false
end

-- Buffer-local keymaps for notebook (.ipynb) and Quarto buffers
local function notebook_keymaps(buf)
  local runner = require 'quarto.runner'
  local map = function(mode, lhs, rhs, desc) vim.keymap.set(mode, lhs, rhs, { buffer = buf, silent = true, desc = desc }) end

  map('n', '<localleader>rc', runner.run_cell, 'Notebook: [R]un [C]ell')
  map('n', '<localleader>ra', runner.run_above, 'Notebook: [R]un cell and [A]bove')
  map('n', '<localleader>rb', runner.run_below, 'Notebook: [R]un cell and [B]elow')
  map('n', '<localleader>rA', runner.run_all, 'Notebook: [R]un [A]ll cells')
  map('n', '<localleader>rl', runner.run_line, 'Notebook: [R]un [L]ine')
  map('v', '<localleader>r', runner.run_range, 'Notebook: [R]un selection')

  map('n', '<localleader>mi', '<cmd>MoltenInit<cr>', 'Molten: [I]nit kernel')
  map('n', '<localleader>mr', '<cmd>MoltenRestart!<cr>', 'Molten: [R]estart kernel')
  map('n', '<localleader>mc', '<cmd>MoltenInterrupt<cr>', 'Molten: interrupt ([C]trl-C)')
  map('n', '<localleader>mo', '<cmd>noautocmd MoltenEnterOutput<cr>', 'Molten: enter [O]utput window')
  map('n', '<localleader>mh', '<cmd>MoltenHideOutput<cr>', 'Molten: [H]ide output')
  map('n', '<localleader>md', '<cmd>MoltenDelete<cr>', 'Molten: [D]elete cell output')
  map('n', '<localleader>mx', '<cmd>MoltenOpenInBrowser<cr>', 'Molten: open HTML output in browser')

  -- Jump between code cells (opening fences with a language)
  map({ 'n', 'x', 'o' }, ']b', function() vim.fn.search('^```\\w', 'W') end, 'Next code cell')
  map({ 'n', 'x', 'o' }, '[b', function() vim.fn.search('^```\\w', 'bW') end, 'Previous code cell')

  require('which-key').add {
    { '<localleader>r', group = 'Notebook [R]un', buffer = buf, mode = { 'n', 'v' } },
    { '<localleader>m', group = '[M]olten', buffer = buf },
  }
end

local group = vim.api.nvim_create_augroup('dernvim-jupyter', { clear = true })

-- Quarto activates otter itself in .qmd buffers (its ftplugin); notebooks are Markdown
-- buffers, so activate it only for those, not for every Markdown file (e.g. Obsidian notes).
vim.api.nvim_create_autocmd('FileType', {
  group = group,
  pattern = { 'markdown', 'quarto' },
  callback = function(ev)
    if vim.bo[ev.buf].filetype == 'markdown' then
      if not is_notebook(ev.buf) then return end
      require('quarto').activate()
    end
    notebook_keymaps(ev.buf)
  end,
})

-- Start the notebook's kernel and load its saved outputs. Uses the kernel named in the
-- notebook metadata, else one named after the active virtualenv/conda env. Without a
-- match, nothing starts: use <localleader>mi to pick a kernel.
local function init_notebook(ev)
  vim.schedule(function()
    if not molten_ready() then return end
    local kernels = vim.fn.MoltenAvailableKernels()
    local ok, kernel = pcall(function() return vim.json.decode(table.concat(vim.fn.readfile(ev.file), '\n')).metadata.kernelspec.name end)
    if not ok or not vim.tbl_contains(kernels, kernel) then
      local venv = os.getenv 'VIRTUAL_ENV' or os.getenv 'CONDA_PREFIX'
      kernel = venv and vim.fn.fnamemodify(venv, ':t') or nil
    end
    if kernel and vim.tbl_contains(kernels, kernel) then
      vim.cmd(('MoltenInit %s'):format(kernel))
      vim.cmd 'MoltenImportOutput'
    end
  end)
end

vim.api.nvim_create_autocmd('BufAdd', { group = group, pattern = '*.ipynb', callback = init_notebook })
-- BufAdd does not fire for files given on the command line (nvim foo.ipynb)
vim.api.nvim_create_autocmd('BufEnter', {
  group = group,
  pattern = '*.ipynb',
  callback = function(ev)
    if vim.v.vim_did_enter ~= 1 then init_notebook(ev) end
  end,
})

-- Write the outputs of cells run in this session into the .ipynb (jupytext keeps only code)
vim.api.nvim_create_autocmd('BufWritePost', {
  group = group,
  pattern = '*.ipynb',
  callback = function()
    if vim.fn.exists ':MoltenInit' == 2 and require('molten.status').initialized() == 'Molten' then vim.cmd 'MoltenExportOutput!' end
  end,
})

-- :NewNotebook path/name creates and opens an empty Python notebook (jupytext needs valid JSON)
vim.api.nvim_create_user_command('NewNotebook', function(opts)
  local path = opts.args:match '%.ipynb$' and opts.args or opts.args .. '.ipynb'
  if vim.uv.fs_stat(path) then return vim.notify(path .. ' already exists', vim.log.levels.ERROR) end
  local notebook = {
    cells = { { cell_type = 'markdown', metadata = vim.empty_dict(), source = { '' } } },
    metadata = {
      kernelspec = { display_name = 'Python 3', language = 'python', name = 'python3' },
      language_info = { name = 'python', file_extension = '.py', mimetype = 'text/x-python' },
    },
    nbformat = 4,
    nbformat_minor = 5,
  }
  vim.fn.writefile({ vim.json.encode(notebook) }, path)
  vim.cmd.edit(vim.fn.fnameescape(path))
end, { nargs = 1, complete = 'file', desc = 'Create and open an empty Python notebook' })
