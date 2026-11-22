-- Lean 4 via lean.nvim: filetype, LSP (leanls), infoview and unicode abbreviations.
-- lean.nvim starts the language server itself; it is not listed in lua/plugins/lsp.lua.
-- `lean`/`lake` come from elan in the Nix wrapper, which installs each project's
-- toolchain (its `lean-toolchain` file) into ~/.elan on first use.
vim.g.lean_config = {
  mappings = true, -- <LocalLeader> mappings, see the lean.nvim manual
}
vim.pack.add { 'https://github.com/Julian/lean.nvim' }
