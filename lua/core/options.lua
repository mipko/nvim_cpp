local opt = vim.opt

-- Display
opt.number = true
opt.relativenumber = true
opt.cursorline = true
opt.signcolumn = "yes"
opt.colorcolumn = "100"
opt.showmatch = true
opt.showmode = false

-- Indentation
opt.tabstop = 4
opt.softtabstop = 4
opt.shiftwidth = 4
opt.expandtab = true
opt.smartindent = true

-- Editing
opt.wrap = false
opt.mouse = "a"
-- Preserve Neovim/user clipboard policy. IDE actions copy explicitly.
opt.confirm = true
opt.undofile = true
opt.swapfile = false
opt.backup = false

-- Search
opt.ignorecase = true
opt.smartcase = true
opt.hlsearch = true
opt.incsearch = true

-- Navigation
opt.scrolloff = 8
opt.sidescrolloff = 8
opt.splitright = true
opt.splitbelow = true

-- Completion
opt.completeopt = {
    "menu",
    "menuone",
    "noselect",
}

-- Performance
opt.updatetime = 250
opt.timeoutlen = 400
opt.redrawtime = 1500

-- Whitespace
opt.list = true
if vim.g.cpp_ascii then opt.fillchars={vert="|",horiz="-",horizup="+",horizdown="+",vertleft="+",vertright="+",verthoriz="+"} end
opt.listchars = vim.g.cpp_ascii and {tab="> ",trail=".",nbsp="_"} or {
    tab = "» ",
    trail = "·",
    nbsp = "␣",
}

-- Folding
opt.foldmethod = "indent"
opt.foldlevel = 99
opt.foldlevelstart = 99

