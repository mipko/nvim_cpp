return {
    cmd = {
        "/usr/bin/clangd",
        "--background-index",
        "--clang-tidy",
        "--completion-style=detailed",
        "--header-insertion=iwyu",
        "--pch-storage=memory",
    },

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
