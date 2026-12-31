local M = {}

local uv = vim.uv
local fs = vim.fs

local dialog = require("core.project.dialog")
local model = require("core.project.model")
local tx = require("core.project.transactions")
local cmake = require("core.cmake")

local busy = false

local function notify(message, level)
    require("core.project.dialog").notify(message, level or vim.log.levels.INFO, {
        title = "Project Import",
    })
end

local function clean_error(err)
    return tostring(err):gsub("^.-:%d+: ", "")
end

-- ==========================================
-- Generic CMake integration presets
-- ==========================================

local function generate_presets()
    local configure = {}
    local build = {}

    local compilers = {
        {
            name = "clang",
            c = "/usr/bin/clang",
            cxx = "/usr/bin/clang++",
        },
        {
            name = "gcc",
            c = "/usr/bin/gcc",
            cxx = "/usr/bin/g++",
        },
    }

    local configurations = {
        { name = "debug", value = "Debug" },
        { name = "release", value = "Release" },
        {
            name = "relwithdebinfo",
            value = "RelWithDebInfo",
        },
    }

    for _, compiler in ipairs(compilers) do
        for _, config in ipairs(configurations) do
            local name = compiler.name
                .. "-"
                .. config.name

            configure[#configure + 1] = {
                name = name,
                generator = "Ninja",

                binaryDir =
                    "${sourceDir}/build/${presetName}",

                cacheVariables = {
                    CMAKE_C_COMPILER = compiler.c,

                    CMAKE_CXX_COMPILER = compiler.cxx,

                    CMAKE_BUILD_TYPE = config.value,

                    CMAKE_EXPORT_COMPILE_COMMANDS =
                        true,
                },
            }

            build[#build + 1] = {
                name = name,
                configurePreset = name,
            }
        end
    end

    return vim.json.encode({
        version = 6,
        configurePresets = configure,
        buildPresets = build,
    }) .. "\n"
end

-- ==========================================
-- Preset compatibility
-- ==========================================

local function read_json(path)
    local content = table.concat(
        vim.fn.readfile(path),
        "\n"
    )

    return vim.json.decode(content)
end

M.generate_presets = generate_presets

local function compatible_presets(root)
    local ok, presets = pcall(
        read_json,
        fs.joinpath(root, "CMakePresets.json")
    )

    if not ok or type(presets) ~= "table" then
        return {}
    end

    local builds = {}
    local result = {}

    for _, preset in ipairs(
        presets.buildPresets or {}
    ) do
        if not preset.hidden
            and preset.name == preset.configurePreset
        then
            builds[preset.name] = true
        end
    end

    for _, preset in ipairs(
        presets.configurePresets or {}
    ) do
        local name = preset.name

        if type(name) == "string"
            and name:match("^[A-Za-z0-9_-]+$")
            and not preset.hidden
            and preset.generator == "Ninja"
            and builds[name]
        then
            local directory = preset.binaryDir

            if directory ==
                "${sourceDir}/build/${presetName}"
                or directory ==
                    "${sourceDir}/build/" .. name
            then
                result[#result + 1] = name
            end
        end
    end

    return result
end

local function preferred_preset(root)
    local compatible = compatible_presets(root)

    local ok, project = pcall(model.load, root)

    if ok
        and vim.tbl_contains(
            compatible,
            project.default_preset
        )
    then
        return project.default_preset
    end

    if vim.tbl_contains(
        compatible, "clang-debug"
    ) then
        return "clang-debug"
    end

    if vim.tbl_contains(
        compatible, "gcc-debug"
    ) then
        return "gcc-debug"
    end

    return compatible[1]
end

-- ==========================================
-- Initial source selection
-- ==========================================

local function initial_file(root)
    local ok, project = pcall(model.load, root)

    if ok then
        local target = model.find_target(
            project,
            project.main_target
        )

        if target then
            for _, relative in ipairs(
                target.sources
            ) do
                local path = fs.joinpath(
                    root, relative
                )

                if uv.fs_stat(path) then
                    return path
                end
            end
        end
    end

    local main = fs.joinpath(root, "main.cpp")

    if uv.fs_stat(main) then
        return main
    end

    return fs.joinpath(root, "CMakeLists.txt")
end

-- ==========================================
-- Activate imported project
-- ==========================================

local function activate(root, auto_configure, switched)
    if not switched then
        vim.cmd("tcd " .. vim.fn.fnameescape(root))
        vim.cmd("hide edit " .. vim.fn.fnameescape(initial_file(root)))
        local session=require("core.project.session")
        if not session.active then session.begin(root,require("core.execution").identity(root)) end
    end

    local preset = preferred_preset(root)

    if not preset then
        notify(
            "Project imported successfully.\n"
            .. "No directly compatible CMake preset found.\n"
            .. "Original CMake configuration preserved.",
            vim.log.levels.WARN
        )

        return
    end

    if not auto_configure then
        notify(
            "Project imported successfully.\n"
            .. "Compatible preset: " .. preset
            .. "\nUse F4 to configure when ready."
        )

        return
    end

    if #vim.api.nvim_list_uis()==0 then notify("Configuring " .. preset .. "...") end

    cmake.use_preset(
        preset,
        false,
        function()
            notify(
                "Imported project is configured.\n"
                .. "F6: Run | F7: Build | F8: Test"
            )
        end,
        function(status, err)
            if status ~= "completed" then
                notify("Project files preserved. Configure " .. status .. ": " .. tostring(err),
                    vim.log.levels.WARN)
            end
        end,
        root
    )
end

-- ==========================================
-- Execute project import
-- ==========================================

local function perform(values, opts)
    if busy then
        return notify("Import is in progress.")
    end

    if opts.guard then
        local allowed, reason = opts.guard()

        if not allowed then
            return notify(
                reason,
                vim.log.levels.WARN
            )
        end
    end

    local paths, err = tx.check_clone(values.source, values.destination)
    if not paths then return notify(clean_error(err),vim.log.levels.ERROR) end
    local identity=require("core.execution").identity(paths.source)
    local result
    local function create()
        assert(identity and identity==require("core.execution").identity(paths.source),"Import source changed.")
        local extra={}
        if values.generate_presets and not uv.fs_lstat(fs.joinpath(paths.source,"CMakePresets.json")) then
            extra["CMakePresets.json"]=generate_presets()
        end
        busy=true
        local ok,imported,why=pcall(tx.clone,paths.source,paths.destination,extra)
        busy=false
        if not ok then error(imported,0) end
        result=assert(imported,why)
    end
    local function after(switched)
        notify(string.format(
            "Project copied to:\n%s\n"
                .. "%d files | %.2f MiB | %d excluded entries",

            result.root,
            result.files_copied,
            result.bytes_copied / (1024 * 1024),
            result.skipped
        ))

        if values.git and opts.initialize_git then
            opts.initialize_git(result.root)
        end

        -- Preserve a successfully imported project
        -- even if workspace activation fails.
        local activated, err = pcall(
            activate,
            result.root,
            values.auto_configure,
            switched
        )

        if not activated then
            notify(
                "Project copied, but activation failed:\n"
                    .. clean_error(err),
                vim.log.levels.WARN
            )
        end
    end
    local ok,why=pcall(require("core.project.switch").request,{
        root=paths.destination,name=fs.basename(paths.destination),initial=initial_file
    },create,nil,after)
    if not ok then notify(clean_error(why),vim.log.levels.ERROR) end
end

-- ==========================================
-- Entire project import dialog
-- ==========================================

function M.open(opts)
    opts = opts or {}

    if busy then
        return notify("Import is in progress.")
    end

    local ctx=require("core.cmake").project_context()
    local modes={{value="copy",label="Copy into new or empty workspace"}}
    if ctx and ctx.preset and ctx.root==uv.cwd() then
        table.insert(modes,{value="nested",label="Register as subproject"})
    end
    local function copying(v) return v.mode~="nested" end
    dialog.open({
        title = "Import CMake Project",

        hint="e Edit   b Browse   Tab Next   Esc Cancel",

        width = 82,
        preview_hl="IdeOk",
        preview=function(v) return copying(v) and {"The original project stays unchanged."} or {} end,

        submit_label=function(v) return copying(v) and "Import Project" or "Subproject Options" end,

        fields = {
            {
                type = "directory",
                name = "source",
                label = "Source CMake project",
                hint=function(v)
                    if not uv.fs_stat(fs.joinpath(v.source,"CMakeLists.txt")) then return "Choose a folder containing CMakeLists.txt" end
                    return "✓  CMakeLists.txt    "..fs.basename(v.source)..(uv.fs_stat(fs.joinpath(v.source,"CMakePresets.json")) and "    •    Presets" or "")
                end,
                default = opts.source
                    or uv.os_homedir(),
                required = true,
            },

            {type="radio",name="mode",label="Import mode",options=modes},
            {
                type = "directory",visible=copying,
                name = "destination",
                label = "Destination directory",
                default = uv.cwd(),
                required = true,

                new_directory_default = function(values)
                    local name = fs.basename(
                        fs.normalize(values.source)
                    )

                    return (name or "Project")
                        .. "_copy"
                end,
            },

            {
                type = "checkbox",visible=copying,
                name = "git",
                label = "Initialize new Git repository",
                default = true,
            },

            {
                type = "checkbox",visible=copying,
                name = "generate_presets",
                label =
                    "Generate compatible presets if missing",
                default = true,
            },

            {
                type = "checkbox",visible=copying,
                name = "auto_configure",
                label =
                    "Configure after import",
                default = false,
            },
        },

        validate = function(values)
            if not copying(values) then
                if not uv.fs_stat(fs.joinpath(values.source,"CMakeLists.txt")) then return "Choose a CMake project" end
                return
            end
            local valid, err = tx.check_clone(
                values.source,
                values.destination
            )

            if not valid then
                return clean_error(err)
            end

            return nil
        end,

        on_submit = function(values)
            if not copying(values) then return require("core.project.subproject_ui").open(values.source,"nested") end
            perform(values, opts)
        end,
    })
end

return M
