local M = {}

M.SCHEMA_VERSION = 1

local reserved = {}

for _, name in ipairs({
    "all", "all_build", "clean", "help",
    "install", "install_local", "install_strip",
    "preinstall", "test", "package",
    "package_source", "edit_cache", "rebuild_cache",
    "zero_check", "project_options",
}) do
    reserved[name] = true
end

local standards = {
    [17] = true,
    [20] = true,
    [23] = true,
    [26] = true,
}

-- ==========================================
-- Validation primitives
-- ==========================================

function M.valid_name(name)
    return type(name) == "string"
        and #name <= 100
        and name:match("^[A-Za-z_][A-Za-z0-9_-]*$")
            ~= nil
        and not reserved[name:lower()]
end

function M.valid_path(path)
    if type(path) ~= "string"
        or path == ""
        or path:sub(1, 1) == "/"
        or path:sub(-1) == "/"
        or path:find("//", 1, true)
    then
        return false
    end

    for part in path:gmatch("[^/]+") do
        if part == "."
            or part == ".."
            or not part:match("^[A-Za-z0-9_.-]+$")
        then
            return false
        end
    end

    return true
end

local source_extensions = {
    cpp = true,
    cc = true,
    cxx = true,
}

local header_extensions = {
    h = true,
    hpp = true,
    hh = true,
    hxx = true,
}

local function validate_files(files, extensions, seen)
    assert(vim.islist(files), "Expected file list")

    for _, path in ipairs(files) do
        assert(M.valid_path(path),
            "Invalid relative path: " .. tostring(path))

        local ext = path:match("%.([^%.]+)$")

        assert(extensions[ext],
            "Unsupported file type: " .. path)

        assert(not seen[path],
            "Duplicate file: " .. path)

        seen[path] = true
    end
end

-- ==========================================
-- Target model
-- ==========================================

function M.target(name, kind, sources, headers, role)
    return {
        name = name,
        type = kind,
        role = role or "normal",

        sources = sources or {},
        headers = headers or {},
        dependencies = {},
    }
end

function M.find_target(project, name)
    for _, target in ipairs(project.targets) do
        if target.name == name then
            return target
        end
    end

    return nil
end

-- ==========================================
-- Complete project validation
-- ==========================================

local function closed(t,keys)
    for key in pairs(t) do assert(keys[key],"Unsupported manifest field") end
end

function M.validate(p)
    assert(type(p) == "table", "Invalid project model")

    closed(p,{schema_version=true,name=true,version=true,cpp_standard=true,default_preset=true,
        main_target=true,features=true,targets=true})
    assert(p.schema_version == M.SCHEMA_VERSION,
        "Unsupported project schema")

    assert(M.valid_name(p.name),
        "Invalid project name")

    assert(type(p.version) == "string"
        and p.version:match("^%d+%.%d+%.%d+$"),
        "Invalid project version (expected major.minor.patch)")

    assert(standards[p.cpp_standard],
        "Unsupported C++ standard")

    assert(p.default_preset == "clang-debug"
        or p.default_preset == "gcc-debug",
        "Invalid default preset")

    assert(type(p.features) == "table",
        "Missing project features")

    closed(p.features,{testing=true,benchmarking=true})
    assert(type(p.features.testing) == "boolean",
        "Invalid testing option")

    assert(type(p.features.benchmarking) == "boolean",
        "Invalid benchmarking option")

    assert(vim.islist(p.targets),
        "Invalid target list")

    local targets = {}

    for _, t in ipairs(p.targets) do
        closed(t,{name=true,type=true,role=true,sources=true,headers=true,dependencies=true})
        assert(M.valid_name(t.name),
            "Invalid target name: " .. tostring(t.name))

        assert(not targets[t.name],
            "Duplicate target: " .. t.name)

        assert(
            t.type == "executable"
            or t.type == "static"
            or t.type == "shared",
            "Invalid target type: " .. t.name
        )

        assert(
            t.role == "normal"
            or t.role == "test"
            or t.role == "benchmark",
            "Invalid target role: " .. t.name
        )

        if t.role == "test" then
            assert(p.features.testing,
                "Testing is disabled")

            assert(t.type == "executable"
                and t.name:match("_tests$"),
                "Invalid test target")

        elseif t.role == "benchmark" then
            assert(p.features.benchmarking,
                "Benchmarking is disabled")

            assert(t.type == "executable"
                and t.name == "benchmarks",
                "Invalid benchmark target")

        else
            assert(t.name ~= "benchmarks"
                and not t.name:match("_tests$"),
                "Reserved target name: " .. t.name)
        end

        local seen = {}

        validate_files(
            t.sources, source_extensions, seen
        )

        validate_files(
            t.headers, header_extensions, seen
        )

        assert(#t.sources > 0,
            "Target has no source files: " .. t.name)

        assert(vim.islist(t.dependencies),
            "Invalid dependency list: " .. t.name)

        targets[t.name] = t
    end

    local main = targets[p.main_target]

    assert(main
        and main.type == "executable"
        and main.role == "normal",
        "Main executable is missing")

    -- Validate dependencies.
    for _, t in ipairs(p.targets) do
        local seen = {}

        for _, dep in ipairs(t.dependencies) do
            assert(type(dep) == "string",
                "Invalid dependency")

            assert(targets[dep],
                "Unknown dependency: " .. dep)

            assert(targets[dep].type ~= "executable",
                "Cannot link executable: " .. dep)

            assert(dep ~= t.name,
                "Self dependency: " .. dep)

            assert(not seen[dep],
                "Duplicate dependency: " .. dep)

            seen[dep] = true
        end
    end

    -- Detect dependency cycles.
    local visiting = {}
    local visited = {}

    local function visit(name)
        if visited[name] then
            return
        end

        assert(not visiting[name],
            "Dependency cycle detected: " .. name)

        visiting[name] = true

        for _, dep in ipairs(
            targets[name].dependencies
        ) do
            visit(dep)
        end

        visiting[name] = nil
        visited[name] = true
    end

    for name in pairs(targets) do
        visit(name)
    end

    return true
end

-- ==========================================
-- Create a new project model
-- ==========================================

function M.new(opts)
    assert(M.valid_name(opts.name),
        "Invalid project name")

    local compiler = opts.compiler or "clang"

    assert(compiler == "clang" or compiler == "gcc",
        "Invalid compiler")

    local p = {
        schema_version = M.SCHEMA_VERSION,

        name = opts.name,
        version = "1.0.0",

        cpp_standard = opts.standard or 23,

        default_preset = compiler .. "-debug",

        main_target = opts.name,

        features = {
            testing = opts.tests == true,
            benchmarking = opts.benchmarks == true,
        },

        targets = {},
    }

    p.targets[#p.targets + 1] = M.target(
        p.name,
        "executable",
        { "main.cpp" },
        { "app.hpp" }
    )

    if p.features.testing then
        p.targets[#p.targets + 1] = M.target(
            p.name .. "_tests",
            "executable",
            { "tests/" .. p.name .. "_test.cpp" },
            { "app.hpp" },
            "test"
        )
    end

    if p.features.benchmarking then
        p.targets[#p.targets + 1] = M.target(
            "benchmarks",
            "executable",
            {
                "benchmarks/"
                .. p.name
                .. "_benchmark.cpp"
            },
            { "app.hpp" },
            "benchmark"
        )
    end

    M.validate(p)

    return p
end

-- ==========================================
-- Serialization
-- ==========================================

function M.encode(p)
    M.validate(p)

    return vim.json.encode(p) .. "\n"
end

function M.load(root)
    local path = vim.fs.joinpath(
        root, ".project.json"
    )

    local io=require("core.project.observation_io")
    local bytes=assert(io.read(root,path,2097152))
    assert(not require("core.project.metadata").external(bytes),
        "Edit this target in CMakeLists.txt. Only generated targets support this change.")
    local p=io.decode(bytes)

    M.validate(p)

    return p
end

-- ==========================================
-- Locate a managed project
-- ==========================================

function M.find_root(start)
    local found = vim.fs.find(
        ".project.json",
        {
            path = start or vim.uv.cwd(),
            upward = true,
            type = "file",
            limit = 1,
        }
    )

    if found[1] then
        return vim.fs.dirname(found[1])
    end

    return nil
end

return M
