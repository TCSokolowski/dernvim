{
  description = "Kickstart.nvim as a Nix Flake";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
  };

  outputs = {
    self,
    nixpkgs,
    flake-utils,
  }:
    flake-utils.lib.eachDefaultSystem (system: let
      pkgs = import nixpkgs {inherit system;};

      # Define external dependencies required by kickstart.nvim
      runtimeDeps = with pkgs; [
        git # vim.pack clones and updates plugins
        gcc
        gnumake
        unzip
        wget
        ripgrep
        fd
        xclip # For clipboard support
        lua-language-server
        nil # Nix LSP
        tree-sitter
        nodejs
        luarocks

        clojure # JVM Clojure CLI
        babashka # bb, including its built-in nREPL server
        clojure-lsp # Clojure/Babashka completion, diagnostics and formatting
        luaPackages.fennel # Standalone Fennel REPL for Conjure

        basedpyright # Python
        yaml-language-server # YAML schema validation and completion
        rust-analyzer # Rust
        haskell-language-server # Haskell
        metals # Scala
        bloop
        jdk25 # metals and jdtls runtime
        jdt-language-server # Java (jdtls)
        ant # Java build tools, for the Neovim terminal
        gradle
        maven
        leiningen # Clojure (project.clj); clojure-lsp uses it for the classpath
        tinymist # Typst
        elan # Lean 4 toolchain manager (provides lean, lake)
        ltex-ls-plus

        zathura # for lifepreview to work, we install this wonderful pdf viewer

        stylua # Lua
        isort # Python (Sorts imports)
        black # Python (Formats code)
        scalafmt # Scala
        fourmolu # Haskell
        alejandra # Nix
        typstyle # Typst
        rustfmt # Rust
        just # Just (Used as a formatter here)
        taplo # TOML (Note: the package/binary is often 'taplo', not 'tombi')

        mermaid-cli # mmdc: renders mermaid blocks for snacks.image
        imagemagick # magick: image conversion/identification for snacks.image

        python3Packages.jupytext # .ipynb <-> Markdown for jupytext.nvim
      ];

      # Python for Jupyter notebooks (lua/lang/jupyter.lua): Neovim's python3 provider, which
      # hosts the molten-nvim remote plugin and runs the default `python3` kernel. Project
      # environments can add their own kernels (`python -m ipykernel install --user --name NAME`).
      notebookPythonPackages = ps:
        with ps; [
          jupyter-client # Talks to Jupyter kernels
          ipykernel # The default python3 kernel
          nbformat # Import/export cell outputs from/to .ipynb
          cairosvg # SVG outputs as images
          pillow # Image outputs
          pyperclip # Copy cell outputs
          numpy
          pandas
          matplotlib
        ];

      # Wrap Neovim with the init.lua and dependencies
      kickstart-nvim = pkgs.neovim.override {
        # The wrapper adds pynvim and sets g:python3_host_prog
        withPython3 = true;
        extraPython3Packages = notebookPythonPackages;
        # Load the live config from stdpath('config') (~/.config/nvim, a symlink to the
        # ~/dev/dernvim checkout) so edits apply on restart, without a rebuild. Without a
        # checkout, fall back to the copy of this flake baked into the package.
        configure = {
          customRC = ''
            lua << EOF
            local live = vim.fn.stdpath('config')
            local root = vim.uv.fs_stat(live .. '/init.lua') and live or '${self}'
            vim.opt.rtp:prepend(root)
            vim.env.MYVIMRC = root .. '/init.lua'
            dofile(vim.env.MYVIMRC)
            EOF
          '';
        };
      };
    in {
      # Allow Metals to be installed independently into a user or system profile.
      packages.metals = pkgs.metals;

      packages.default = pkgs.symlinkJoin {
        name = "nvim";
        paths = [kickstart-nvim];
        buildInputs = [pkgs.makeWrapper];
        postBuild = ''
          wrapProgram $out/bin/nvim \
          --prefix PATH : ${pkgs.lib.makeBinPath runtimeDeps} \
          --set DERNVIM_JDK17 ${pkgs.jdk17}/lib/openjdk \
          --set DERNVIM_JDK25 ${pkgs.jdk25}/lib/openjdk \
          --set DERNVIM_JAVA_DEBUG ${pkgs.vscode-extensions.vscjava.vscode-java-debug}/share/vscode/extensions/vscjava.vscode-java-debug/server \
          --set DERNVIM_JAVA_TEST ${pkgs.vscode-extensions.vscjava.vscode-java-test}/share/vscode/extensions/vscjava.vscode-java-test/server
        '';
      };

      apps.default = {
        type = "app";
        program = "${self.packages.${system}.default}/bin/nvim";
      };
    });
}
