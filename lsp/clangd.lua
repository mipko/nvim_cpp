return {
    cmd = function(dispatchers,config)
        local args={
            "/usr/bin/clangd",
            "--background-index",
            "--clang-tidy",
            "--completion-style=detailed",
            "--header-insertion=iwyu",
            "--pch-storage=memory",
        }
        local dir=require("core.cmake").clangd_directory(config.root_dir)
        if dir then args[#args+1]="--compile-commands-dir="..dir end
        return vim.lsp.rpc.start(args,dispatchers,{cwd=config.root_dir,env=config.cmd_env,detached=config.detached})
    end,

    filetypes = {
        "c",
        "cpp",
        "objc",
        "objcpp",
        "cuda",
    },

    root_markers = {
        ".clangd",
        "compile_commands.json",
        "compile_flags.txt",
        "CMakeLists.txt",
        ".git",
    },

    init_options = {
        completeUnimported = true,
    },
}
