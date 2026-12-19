return {
    "catppuccin/nvim",

    name = "catppuccin",
    lazy = false,
    priority = 1000,

    config = function()
        require("catppuccin").setup({
            flavour = "mocha",

            transparent_background = false,

            term_colors = require("core.terminal").cap.rgb,

            no_italic = false,
            no_bold = false,

            auto_integrations = true,
        })

        if require("core.terminal").cap.rgb then
            vim.cmd.colorscheme("catppuccin-mocha")
        else
            -- Catppuccin’s compiled loader sets termguicolors. Keep it off
            -- the limited-terminal startup path, including the first redraw.
            vim.o.background="dark"
            vim.cmd.colorscheme("cpp-terminal")
        end
    end,
}
