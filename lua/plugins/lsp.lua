-- Language servers come from the Nix wrapper (see flake.nix), not Mason.
-- Metals (Scala) is configured separately in lua/lang/scala.lua.
vim.pack.add { 'https://github.com/neovim/nvim-lspconfig' }

vim.api.nvim_create_autocmd('LspAttach', {
  group = vim.api.nvim_create_augroup('kickstart-lsp-attach', { clear = true }),
  callback = function(event)
    local map = function(keys, func, desc, mode)
      mode = mode or 'n'
      vim.keymap.set(mode, keys, func, { buffer = event.buf, desc = 'LSP: ' .. desc })
    end

    map('grn', vim.lsp.buf.rename, '[R]e[n]ame')
    map('gra', vim.lsp.buf.code_action, '[G]oto Code [A]ction', { 'n', 'x' })
    -- WARN: This is not Goto Definition, this is Goto Declaration (e.g. the C header).
    map('grD', vim.lsp.buf.declaration, '[G]oto [D]eclaration')

    -- Highlight references of the word under the cursor when it rests there.
    local client = vim.lsp.get_client_by_id(event.data.client_id)
    if client and client:supports_method('textDocument/documentHighlight', event.buf) then
      local highlight_augroup = vim.api.nvim_create_augroup('kickstart-lsp-highlight', { clear = false })
      vim.api.nvim_create_autocmd({ 'CursorHold', 'CursorHoldI' }, {
        buffer = event.buf,
        group = highlight_augroup,
        callback = vim.lsp.buf.document_highlight,
      })

      vim.api.nvim_create_autocmd({ 'CursorMoved', 'CursorMovedI' }, {
        buffer = event.buf,
        group = highlight_augroup,
        callback = vim.lsp.buf.clear_references,
      })

      vim.api.nvim_create_autocmd('LspDetach', {
        group = vim.api.nvim_create_augroup('kickstart-lsp-detach', { clear = true }),
        callback = function(event2)
          vim.lsp.buf.clear_references()
          vim.api.nvim_clear_autocmds { group = 'kickstart-lsp-highlight', buffer = event2.buf }
        end,
      })
    end

    if client and client:supports_method('textDocument/inlayHint', event.buf) then
      map('<leader>th', function() vim.lsp.inlay_hint.enable(not vim.lsp.inlay_hint.is_enabled { bufnr = event.buf }) end, '[T]oggle Inlay [H]ints')
    end
  end,
})

-- See `:help lsp-config` for the available keys
---@type table<string, vim.lsp.Config>
local servers = {
  clangd = {},
  basedpyright = {},
  clojure_lsp = {},

  -- YAML: schema comments in each file select the schema, including local files.
  yamlls = {
    settings = {
      yaml = {
        validate = true,
        completion = true,
        hover = true,
      },
    },
  },

  -- Rust
  rust_analyzer = {
    settings = {
      ['rust-analyzer'] = {
        checkOnSave = { command = 'clippy' },
      },
    },
  },

  -- Haskell
  hls = {
    filetypes = { 'haskell', 'lhaskell', 'cabal' },
  },

  -- Nix
  nil_ls = {
    settings = {
      ['nil'] = {
        formatting = { command = { 'alejandra' } },
      },
    },
  },

  -- Grammar Checking
  -- 'ltex_plus' runs the `ltex-ls-plus` binary; plain 'ltex' would look for `ltex-ls`.
  -- Its settings namespace is still `ltex`.
  ltex_plus = {
    filetypes = { 'typst', 'markdown', 'tex', 'gitcommit' },
    settings = {
      ltex = {
        language = 'en-US',
        additionalRules = {
          enablePickyRules = true,
          motherTongue = 'en-US',
        },
        enabled = { 'typst', 'latex', 'markdown' },
      },
    },
  },

  -- TYPST
  tinymist = {
    settings = {
      formatterMode = 'typstyle',
      exportPdf = 'onType',
      semanticTokens = 'disable',
    },
  },

  stylua = {}, -- Used to format Lua code

  -- Formulang (local dev checkout)
  formulang = {
    cmd = { vim.fn.expand '~/dev/formulang/formulang', 'lsp' },
    filetypes = { 'formulang' },
    root_markers = { '.git', 'project.scala' },
  },

  -- Ska scripts; `ska` comes from the system PATH, not the Nix wrapper
  ska = {
    cmd = { 'ska', 'lsp' },
    filetypes = { 'ska' },
    root_dir = function(bufnr, on_dir)
      -- Conjure's log buffer is a .ska file too; it isn't a script.
      if vim.api.nvim_buf_get_name(bufnr):match 'conjure%-log' then return end
      on_dir(vim.fs.root(bufnr, { 'ska.ska', '.git' }))
    end,
  },

  -- Special Lua Config, as recommended by neovim help docs
  lua_ls = {
    on_init = function(client)
      if client.workspace_folders then
        local path = client.workspace_folders[1].name
        if path ~= vim.fn.stdpath 'config' and (vim.uv.fs_stat(path .. '/.luarc.json') or vim.uv.fs_stat(path .. '/.luarc.jsonc')) then return end
      end

      client.config.settings.Lua = vim.tbl_deep_extend('force', client.config.settings.Lua, {
        runtime = {
          version = 'LuaJIT',
          path = { 'lua/?.lua', 'lua/?/init.lua' },
        },
        workspace = {
          checkThirdParty = false,
          -- NOTE: this is a lot slower and will cause issues when working on your own configuration.
          --  See https://github.com/neovim/nvim-lspconfig/issues/3189
          library = vim.tbl_extend('force', vim.api.nvim_get_runtime_file('', true), {
            '${3rd}/luv/library',
            '${3rd}/busted/library',
          }),
        },
      })
    end,
    settings = {
      Lua = {},
    },
  },
}

for name, server in pairs(servers) do
  vim.lsp.config(name, server)
  vim.lsp.enable(name)
end
