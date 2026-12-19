-- Headless provisioning and smoke test for install.sh.
-- Keep this inventory aligned with lua/plugins/treesitter.lua.
local parsers = {
    "c", "cpp", "cuda", "cmake", "lua", "python", "bash",
    "json", "yaml", "toml", "markdown", "markdown_inline",
}

local function check()
    assert(vim.v.errmsg == "", "Startup error: " .. vim.v.errmsg)
    local mode = vim.env.NVIM_INSTALL_CHECK
    assert(mode == "install" or mode == "verify", "Invalid install check mode")

    local ts = require("nvim-treesitter")
    if mode == "install" then
        -- The main-branch API is asynchronous; wait before exiting.
        local options = { max_jobs = 4, summary = true }
        assert(ts.install(parsers, options):wait(300000),
            "One or more parser installations failed")
        assert(ts.update(parsers, options):wait(300000),
            "One or more parser updates failed")
        print("[OK] Parser provisioning task completed; verifying in a new process")
        return
    end

    assert(vim.fn.exists(":lsp") == 2, "Native :lsp command unavailable")
    assert(type(require("core.cmake").build_and_resolve) == "function")
    assert(type(require("core.lowlevel").setup) == "function")
    assert(type(require("core.performance").generate) == "function")
    assert(type(require("blink.cmp").get_lsp_capabilities()) == "table")
    require("telescope").load_extension("fzf")
    require("dap")
    assert(require("blink.cmp.fuzzy.rust"))
    assert(type(require("core.save").prepare) == "function")
    assert(type(require("core.debug.memory")) == "table")

    for _, lang in ipairs(parsers) do
        assert(vim.treesitter.language.add(lang), "Parser unavailable: " .. lang)
        local trees = vim.treesitter.get_string_parser("", lang):parse()
        assert(trees and trees[1], "Parser could not parse: " .. lang)
        assert(vim.treesitter.query.get(lang, "highlights"),
            "Highlight query unavailable: " .. lang)
        print("[OK] Tree-sitter parser and highlights: " .. lang)
    end

    -- A real C++ buffer exercises the FileType autocommand and syntax tree.
    local path = vim.fn.tempname() .. ".cpp"
    local buf
    local ok, err = xpcall(function()
        assert(vim.fn.writefile({ "int main() { return 0; }" }, path) == 0)
        vim.cmd.edit(vim.fn.fnameescape(path))
        buf = vim.api.nvim_get_current_buf()
        assert(vim.bo[buf].filetype == "cpp", "C++ filetype detection failed")
        local parser = vim.treesitter.get_parser(buf, "cpp")
        local trees = parser:parse()
        assert(trees[1] and not trees[1]:root():has_error(), "C++ parse failed")
        assert(vim.wo.foldmethod == "expr", "C++ Tree-sitter FileType setup failed")
    end, debug.traceback)
    if buf and vim.api.nvim_buf_is_valid(buf) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
    vim.fn.delete(path)
    assert(ok, err)
    assert(vim.v.errmsg == "", "Smoke test error: " .. vim.v.errmsg)
    print("[OK] C++ buffer, core modules, native LSP, Blink, Telescope FZF and DAP")
end

local ok, err = xpcall(check, debug.traceback)
if not ok then
    io.stderr:write("Installation verification failed: " .. tostring(err) .. "\n")
    vim.cmd("cquit 1")
end
