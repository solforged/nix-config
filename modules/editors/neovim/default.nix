{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.my.neovim;
  themeCfg = config.my.theme;

  treesitter = pkgs.vimPlugins.nvim-treesitter.withPlugins (p: [
    p.bash
    p.c
    p.css
    p.diff
    p.dockerfile
    p.git_config
    p.gitcommit
    p.html
    p.javascript
    p.json
    p.lua
    p.markdown
    p.markdown_inline
    p.nix
    p.python
    p.regex
    p.rust
    p.toml
    p.tsx
    p.typescript
    p.vim
    p.vimdoc
    p.yaml
  ]);
in
{
  options.my.neovim = {
    enable = lib.mkEnableOption "pure-Nix Neovim with prebuilt Treesitter grammars and Orrery/Solforge themes";
  };

  config = lib.mkIf cfg.enable {
    hm = {
      xdg.dataFile = {
        "nvim/site/colors/orrery.lua".source = "${themeCfg.source}/nvim/colors/orrery.lua";
        "nvim/site/colors/solforge.lua".source = "${themeCfg.source}/nvim/colors/solforge.lua";
      };

      programs.neovim = {
        enable = true;
        defaultEditor = true;
        viAlias = true;
        vimAlias = true;
        plugins = [
          treesitter
          pkgs.vimPlugins.nvim-treesitter-context
          pkgs.vimPlugins.gitsigns-nvim
          pkgs.vimPlugins.mini-nvim
          pkgs.vimPlugins.which-key-nvim
        ];
        initLua = ''
          vim.g.my_colorscheme = ${builtins.toJSON themeCfg.name}
          vim.g.my_theme_link = ${builtins.toJSON themeCfg.current}
        ''
        + builtins.readFile ./init.lua;
      };
    };
  };
}
