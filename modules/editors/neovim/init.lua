-- Minimal pure-Nix Neovim configuration.
-- Plugins and Treesitter grammars are provided by Home Manager; no plugin manager runs at startup.

vim.g.mapleader = " "
vim.g.maplocalleader = " "

local opt = vim.opt
opt.number = true
opt.relativenumber = true
opt.cursorline = true
opt.signcolumn = "yes"
opt.termguicolors = true
opt.clipboard = "unnamedplus"
opt.undofile = true
opt.ignorecase = true
opt.smartcase = true
opt.expandtab = true
opt.shiftwidth = 2
opt.tabstop = 2
opt.smartindent = true
opt.wrap = false
opt.scrolloff = 6
opt.splitright = true
opt.splitbelow = true
opt.updatetime = 250
opt.confirm = true

local function apply_colorscheme()
  -- On a NixOS desktop, a link named after the theme in use, such as solforge-dark.
  local link = vim.g.my_theme_link and vim.uv.fs_readlink(vim.g.my_theme_link) or ""
  local name = link:match("([^/]+)%-%a+$") or vim.g.my_colorscheme or "orrery"
  if not pcall(vim.cmd.colorscheme, name) then
    vim.cmd.colorscheme("habamax")
  end
end

apply_colorscheme()

local group = vim.api.nvim_create_augroup("my_neovim", { clear = true })

-- Re-apply the theme when the terminal flips dark/light appearance.
vim.api.nvim_create_autocmd("OptionSet", {
  group = group,
  pattern = "background",
  callback = apply_colorscheme,
})

-- Enable built-in Treesitter highlighting whenever a Nix-prebuilt parser exists.
vim.api.nvim_create_autocmd("FileType", {
  group = group,
  callback = function(ev)
    pcall(vim.treesitter.start, ev.buf)
  end,
})

-- Indent guides only make sense in file buffers, not help, terminals or pickers.
vim.api.nvim_create_autocmd({ "FileType", "TermOpen" }, {
  group = group,
  callback = function(ev)
    if vim.bo[ev.buf].buftype ~= "" then
      vim.b[ev.buf].miniindentscope_disable = true
    end
  end,
})

require("mini.pairs").setup()
require("mini.pick").setup()
require("mini.statusline").setup()
require("mini.surround").setup()
require("mini.extra").setup() -- adds the `diagnostic` and `lsp` pickers to mini.pick
require("mini.ai").setup({
  -- Keep the built-in `an`/`in` (node selection) and `al`/`il` mappings.
  mappings = { around_next = "aN", inside_next = "iN", around_last = "aL", inside_last = "iL" },
  custom_textobjects = { B = require("mini.extra").gen_ai_spec.buffer() },
  n_lines = 500, -- Nix attribute sets are often long.
})
require("mini.bracketed").setup({
  comment = { suffix = "k" }, -- `]c` stays "next change" in diff mode.
  undo = { suffix = "" }, -- Would remap `u` and `<C-r>`.
})
local indentscope = require("mini.indentscope")
indentscope.setup({
  symbol = "│",
  draw = { animation = indentscope.gen_animation.none() },
})
require("treesitter-context").setup({ max_lines = 5 })
require("gitsigns").setup()
require("which-key").setup()

-- This repository, in any checkout or worktree.
local function is_fleet(root)
  for _, path in ipairs({ "lib/mkSystem.nix", "hosts/amarna", "hosts/hyperion" }) do
    if not vim.uv.fs_stat(vim.fs.joinpath(root, path)) then
      return false
    end
  end
  return true
end

-- nixd and nixfmt come from a project's devShell; without them Nix files open as plain buffers.
vim.lsp.config("nixd", {
  cmd = { "nixd" },
  filetypes = { "nix" },
  root_dir = function(bufnr, on_dir)
    if vim.fn.executable("nixd") == 1 then
      on_dir(vim.fs.root(bufnr, { "flake.nix", ".git" }))
    end
  end,
  settings = { nixd = { formatting = { command = { "nixfmt" } } } },
  before_init = function(_, config)
    if not (config.root_dir and is_fleet(config.root_dir)) then
      return
    end
    local flake = "(builtins.getFlake " .. vim.json.encode(config.root_dir) .. ")"
    local hyperion = flake .. ".darwinConfigurations.hyperion"
    local amarna = flake .. ".nixosConfigurations.amarna"
    local this_platform = vim.uv.os_uname().sysname == "Darwin" and hyperion or amarna
    local settings = config.settings.nixd
    settings.nixpkgs = { expr = this_platform .. ".pkgs" }
    settings.options = {
      darwin = { expr = hyperion .. ".options" },
      nixos = { expr = amarna .. ".options" },
      -- `hm` is an alias option without sub-options, so expose Home Manager's tree under it.
      ["home-manager"] = {
        expr = "{ hm = " .. this_platform .. ".options.home-manager.users.type.getSubOptions [ ]; }",
      },
    }
  end,
})
vim.lsp.enable("nixd")

local map = vim.keymap.set
map("n", "<Esc>", "<cmd>nohlsearch<cr>", { desc = "Clear search highlight" })
map("n", "<leader>ff", "<cmd>Pick files<cr>", { desc = "Find files" })
map("n", "<leader>fg", "<cmd>Pick grep_live<cr>", { desc = "Live grep" })
map("n", "<leader>fb", "<cmd>Pick buffers<cr>", { desc = "Find buffers" })
map("n", "<leader>fd", "<cmd>Pick diagnostic<cr>", { desc = "Find diagnostics" })
map("n", "<leader>fs", "<cmd>Pick lsp scope='document_symbol'<cr>", { desc = "Find document symbols" })
map("n", "<leader>cf", vim.lsp.buf.format, { desc = "Format buffer" })
map("n", "<leader>w", "<cmd>write<cr>", { desc = "Save buffer" })
map("n", "<leader>q", "<cmd>quit<cr>", { desc = "Quit window" })
