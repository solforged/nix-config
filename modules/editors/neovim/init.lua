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
  local name = vim.g.my_colorscheme or "orrery"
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

require("mini.pairs").setup()
require("mini.pick").setup()
require("mini.statusline").setup()
require("mini.surround").setup()
require("gitsigns").setup()
require("which-key").setup()

local map = vim.keymap.set
map("n", "<Esc>", "<cmd>nohlsearch<cr>", { desc = "Clear search highlight" })
map("n", "<leader>ff", "<cmd>Pick files<cr>", { desc = "Find files" })
map("n", "<leader>fg", "<cmd>Pick grep_live<cr>", { desc = "Live grep" })
map("n", "<leader>fb", "<cmd>Pick buffers<cr>", { desc = "Find buffers" })
map("n", "<leader>w", "<cmd>write<cr>", { desc = "Save buffer" })
map("n", "<leader>q", "<cmd>quit<cr>", { desc = "Quit window" })
