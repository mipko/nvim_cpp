local M = {}

local uv = vim.uv
local fs = vim.fs

local dialog = require("core.project.dialog")
local model = require("core.project.model")
local templates = require("core.project.templates")
local tx = require("core.project.transactions")
local cmake = require("core.cmake")

local busy = false

local kinds = {
    static = true,
    shared = true,
    executable = true,
    pair = true,
    existing = true,
    source = true,
    header = true,
}

local function notify(message, level)
    require("core.project.dialog").notify(message, level or vim.log.levels.INFO, {
        title = "Project Manager",
    })
end

local function clean_error(err)
    return tostring(err):gsub("^.-:%d+: ", "")
end

-- ==========================================
-- Path and filename validation
-- ==========================================

local function item_name(values)
    local name = vim.trim(values.name or "")

    -- Accept both "foo" and "foo.cpp".
    if values.kind == "source" then
        name = name:gsub("%.cpp$", "")

    elseif values.kind == "header" then
        name = name:gsub("%.hpp$", "")
    end

    assert(
        #name <= 100
        and name:match(
            "^[A-Za-z_][A-Za-z0-9_-]*$"
        ),
        "Invalid item name"
    )

    return name
end

local function relative_directory(value)
    local path = vim.trim(value or "")

    if path == "" or path == "." then
        return ""
    end

    assert(model.valid_path(path),
        "Invalid relative directory")

    local first = path:match("^[^/]+")

    assert(
        first ~= "build"
        and first ~= ".git"
        and first ~= ".cache"
        and first ~= "cmake"
        and not first:match("^%.project%-trash%-"),
        "Reserved project directory"
    )

    return path
end

local function file_path(directory, filename)
    if directory == "" then
        return filename
    end

    return fs.joinpath(directory, filename)
end

-- ==========================================
-- Pure project modification plan
-- ==========================================

function M.plan(old_model, values)
    model.validate(old_model)

    assert(kinds[values.kind],
        "Invalid item type")

    local project = vim.deepcopy(old_model)

    local kind = values.kind
    if kind=="existing" then
        local record=assert(values.record,"Choose a file")
        local plan=require("core.project.import").plan(old_model,
            {mode="single",destination="existing",target=values.target},{record})
        return plan.project,plan.copies,plan.added[1]
    end
    local name = item_name(values)

    local directory =
        relative_directory(values.directory)

    local source = file_path(
        directory, name .. ".cpp"
    )

    local header = file_path(
        directory, name .. ".hpp"
    )

    local files = {}

    local claimed = {}

    for _, target in ipairs(project.targets) do
        for _, path in ipairs(target.sources) do
            claimed[path] = true
        end

        for _, path in ipairs(target.headers) do
            claimed[path] = true
        end
    end

    local function add_file(path, content)
        assert(not claimed[path],
            "File already belongs to project: " .. path)

        assert(not files[path],
            "Duplicate new file: " .. path)

        files[path] = content
        claimed[path] = true
    end

    local open_file

    -- ======================================
    -- Create static/shared library
    -- ======================================

    if kind == "static" or kind == "shared" then
        assert(model.valid_name(name),
            "Invalid library name")

        assert(not model.find_target(project, name),
            "Target already exists: " .. name)

        add_file(header, templates.header())

        add_file(
            source,
            templates.source(fs.basename(header))
        )

        local library = model.target(
            name,
            kind,
            { source },
            { header }
        )

        project.targets[#project.targets + 1] =
            library

        if values.link then
            local target = model.find_target(
                project,
                values.target
            )

            assert(target,
                "Link target not found")

            target.dependencies[
                #target.dependencies + 1
            ] = name
        end

        open_file = source

    -- ======================================
    -- Create additional executable
    -- ======================================

    elseif kind == "executable" then
        assert(model.valid_name(name),
            "Invalid executable name")

        assert(not model.find_target(project, name),
            "Target already exists: " .. name)

        add_file(
            source,
            templates.executable(name)
        )

        project.targets[#project.targets + 1] =
            model.target(
                name,
                "executable",
                { source },
                {}
            )

        open_file = source

    -- ======================================
    -- Add files to an existing target
    -- ======================================

    else
        local target = model.find_target(
            project,
            values.target
        )

        assert(target, "Target not found")

        if kind == "pair" then
            add_file(header, templates.header())

            add_file(
                source,
                templates.source(fs.basename(header))
            )

            target.headers[#target.headers + 1] =
                header

            target.sources[#target.sources + 1] =
                source

            open_file = source

        elseif kind == "source" then
            add_file(source, templates.source())

            target.sources[#target.sources + 1] =
                source

            open_file = source

        elseif kind == "header" then
            add_file(header, templates.header())

            target.headers[#target.headers + 1] =
                header

            open_file = header
        end
    end

    model.validate(project)

    return project, files, open_file
end

-- ==========================================
-- Isolated CMake configuration validation
-- ==========================================

local function probe_configure(root, preset, permit)
    cmake.consume_probe(permit, root, preset)
    local directory, err = uv.fs_mkdtemp(
        vim.fn.tempname() .. "-XXXXXX"
    )

    assert(directory,
        "Cannot create temporary build directory: "
        .. tostring(err))

    local identity=require("core.execution").identity
    local original=assert(identity(directory),"Unsafe temporary build root")
    -- wait() can process events. Keep this workspace reserved during validation.
    permit.project.busy = true
    local ok, result = pcall(function()
        return vim.system({
            "cmake",
            "--preset", preset,
            "-B", directory,
            "-DCMAKE_EXPORT_COMPILE_COMMANDS=ON",
        }, {
            cwd = root,
            text = true,
            env = { LC_ALL = "C" },
        }):wait(60000)
    end)

    permit.project.busy = false

    -- Delete only our own temporary build tree.
    if identity(directory)~=original or vim.fn.delete(directory, "rf") ~= 0 then
        notify(
            "Temporary build directory preserved: "
            .. directory,
            vim.log.levels.WARN
        )
    end

    assert(ok, tostring(result))

    if result.code ~= 0 then
        error(
            "CMake validation failed:\n"
            .. (result.stdout or "")
            .. "\n"
            .. (result.stderr or ""),
            0
        )
    end

    -- Only a successful, still-current probe can authorize the corresponding refresh.
    assert(require("core.execution").valid(permit), "Cancelled: context changed during probe")
    permit.phase = "refresh"
    return true
end

-- ==========================================
-- Execute Add Item transaction
-- ==========================================

local function apply(root, old_model, values, guard, resumed, opened, issue)
    if busy then
        return notify("Project update is in progress.")
    end

    if guard then
        local allowed, reason = guard()

        if not allowed then
            return notify(
                reason,
                vim.log.levels.WARN
            )
        end
    end

    local context = cmake.project_context()

    if not context
        or uv.fs_realpath(context.root) ~= root
    then
        return notify(
            "Active project has changed.",
            vim.log.levels.ERROR
        )
    end

    local preset =
        context.preset or old_model.default_preset

    if not resumed then
        local verification=require("core.project.verification")
        local problem=issue or verification.problem(context,preset)
        if problem then
            local saved=vim.deepcopy(values)
            local _,files=M.plan(old_model,saved)
            local function check()
                if guard then assert(guard(files)) end
                assert(tx.check_update(root,old_model,files))
            end
            return verification.open(context,preset,problem,{files=saved.record and {[saved.record.destination]=true} or files,check=check,
                resume=function() apply(root,old_model,saved,guard,true,opened) end})
        end
    end

    local permit
    busy = true

    local ok, result, open_file = pcall(function()
        permit = cmake.begin_mutation(root, preset, "Add item")

        local next_model, files, first =
            M.plan(old_model, values)

        if guard then
            local allowed, reason = guard(files)

            assert(allowed, reason)
        end

        notify(
            "Validating project update..."
        )

        local updated, err = tx.update(
            root,
            old_model,
            next_model,
            files,
            function(path)
                return probe_configure(
                    path,
                    preset, permit
                )
            end,
            permit
        )

        if not updated then
            error(err, 0)
        end

        return updated, first
    end)

    busy = false

    if not ok then
        return notify(
            clean_error(result),
            vim.log.levels.ERROR
        )
    end

    -- The project update has passed validation.
    notify(
        string.format(
            "Added %s. Created %d file(s).",
            values.name,
            result.files_created
        )
    )

    if opened then
        return cmake.refresh_mutation(root,permit,nil,function() opened(open_file) end)
    end
    cmake.refresh_mutation(root, permit)
    if require("core.execution").root() ~= root then return end

    -- Open the newly generated source or header.
    local opened, open_error = pcall(function()
        vim.cmd(
            "hide edit "
            .. vim.fn.fnameescape(
                fs.joinpath(root, open_file)
            )
        )
    end)

    if not opened then
        notify(
            "Item added, but opening file failed:\n"
            .. tostring(open_error),
            vim.log.levels.WARN
        )
    end
end

-- ==========================================
-- Add Item dialog
-- ==========================================

function M.open(guard)
    if busy then
        return notify("Project update is in progress.")
    end

    local context = cmake.project_context()

    if not context then
        return notify(
            "No active CMake project.",
            vim.log.levels.WARN
        )
    end

    if context.tree then
        return notify("Select a native preset in F4 before adding project files.",vim.log.levels.WARN)
    end
    local root = uv.fs_realpath(context.root)

    if not root then
        return notify("Invalid project directory.")
    end

    local managed = model.find_root(root)

    if not managed
        or uv.fs_realpath(managed) ~= root
    then
        return notify(
            "This project is not managed by Project Manager.",
            vim.log.levels.WARN
        )
    end

    local ok, project = pcall(
        model.load,
        root
    )

    if not ok then
        return notify(
            clean_error(project),
            vim.log.levels.ERROR
        )
    end

    local identity=require("core.execution").identity
    local original,tab=identity(root),vim.api.nvim_get_current_tabpage()
    local submitted=false
    local targets = {}

    for _, target in ipairs(project.targets) do
        targets[#targets + 1] = {
            label = target.name
                .. " (" .. target.type .. ")",

            value = target.name,
        }
    end

    local function library(v) return v.kind=="static" or v.kind=="shared" end
    dialog.open({
        title = "Add Item",

        subtitle = project.name,

        width = 78,

        submit_label = "Add Item",

        fields = {
            {
                type = "radio",
                name = "kind", vertical=true,
                label = "Item type",
                default = "static",

                options = {
                    {
                        label = "Static Library (.a)",
                        value = "static",
                    },
                    {
                        label = "Shared Library (.so)",
                        value = "shared",
                    },
                    {
                        label = "Executable",
                        value = "executable",
                    },
                    {
                        label = "Source + Header",
                        value = "pair",
                    },
                    {
                        label = "C++ Source (.cpp)",
                        value = "source",
                    },
                    {
                        label = "C++ Header (.hpp)",
                        value = "header",
                    },
                },
            },

            {
                type = "input",
                name = "name",
                label = "Item name",
                default = "",
                required = true,
            },

            {
                type = "directory", root=root,
                name = "directory",
                label = "Directory",
                default = ".",
            },

            {type="checkbox",name="link",label="Link library to a target",visible=library},
            {type="select",name="target",label=function(v) return library(v) and "Link to" or "Destination target" end,
                default=project.main_target,options=targets,
                visible=function(v) return v.kind~="executable" and (not library(v) or v.link) end},
        },
        hint="e Edit   b Browse   Tab Next   Esc Cancel",
        preview=function(v)
            if v.name=="" then return {"Enter a name to preview files"} end
            local ok,m,files=pcall(M.plan,project,v)
            if not ok then return {clean_error(m)} end
            local paths=vim.tbl_keys(files)
            table.sort(paths)
            return {"Create    "..table.concat(paths,"   •   ")}
        end,
        validate = function(values)
                    local planned, next_model, files = pcall(
                        M.plan,
                        project,
                        values
                    )

                    if not planned then
                        return clean_error(next_model)
                    end

                    if guard then
                        local allowed, reason = guard(files)

                        if not allowed then
                            return reason
                        end
                    end

                    local valid, err = tx.check_update(
                        root,
                        project,
                        files
                    )

                    if not valid then
                        return clean_error(err)
                    end

                    return nil
                end,
        on_submit = function(values)
            if submitted then return end
            submitted=true
            local live=cmake.project_context()
            if not live or live.root~=root or identity(root)~=original or tab~=vim.api.nvim_get_current_tabpage()
                or live.preset~=context.preset or live.target~=context.target or live.epoch~=context.epoch then
                return notify("Project changed. Reopen Add Item.",vim.log.levels.WARN)
            end
            apply(
                root,
                project,
                values,
                guard
            )
        end,
    })
end

-- Share the existing configure validator
-- with the removal engine.
M.apply=apply
M.probe_configure = probe_configure

return M
