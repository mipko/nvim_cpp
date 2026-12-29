local M = {}

local api = vim.api
local uv = vim.uv
local fs = vim.fs

local dialog = require("core.project.dialog")
local model = require("core.project.model")
local tx = require("core.project.transactions")
local cmake = require("core.cmake")
local items = require("core.project.items")

local busy = false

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

local function notify(message, level)
    require("core.project.dialog").notify(message, level or vim.log.levels.INFO, {
        title = "Project Manager",
    })
end

local function clean_error(err)
    return tostring(err):gsub("^.-:%d+: ", "")
end

-- ==========================================
-- Path helpers
-- ==========================================

local function inside(root, path)
    return path == root
        or root == "/"
        or path:sub(1, #root + 1) == root .. "/"
end

local function relative_to(root, path)
    assert(inside(root, path),
        "Path is outside project")

    if path == root then
        return ""
    end

    if root == "/" then
        return path:sub(2)
    end

    return path:sub(#root + 2)
end

local function ignored_directory(name)
    return name:sub(1, 1) == "."
        or name == "build" or name:match("^cmake%-build%-") or name=="CMakeFiles" or name=="_deps"
        or name == "cmake"
end

local function safe_directory(value)
    local path = vim.trim(value or "")

    if path == "" or path == "." then
        return ""
    end

    assert(model.valid_path(path),
        "Invalid relative directory: " .. path)

    for part in path:gmatch("[^/]+") do
        assert(not ignored_directory(part),
            "Reserved directory: " .. part)
    end

    return path
end

local function join_relative(prefix, path)
    if prefix == "" then
        return path
    end

    return prefix .. "/" .. path
end

local function file_kind(name)
    local ext = name:match("%.([^.]+)$")

    if source_extensions[ext] then
        return "source"
    end

    if header_extensions[ext] then
        return "header"
    end

    return nil
end

-- ==========================================
-- Directory discovery
-- ==========================================

local function has_cmake(directory)
    local path = fs.joinpath(directory, "CMakeLists.txt")
    local stat, err, code = uv.fs_lstat(path)
    if not stat and code ~= "ENOENT" then
        error("Cannot inspect " .. path .. ": " .. tostring(err), 0)
    end
    return stat ~= nil
end

local function check_boundary(root, directory)
    while directory ~= root do
        assert(not has_cmake(directory),
            "This directory belongs to another CMake project. Use Import Entire Project.")
        local parent = fs.dirname(directory)
        if not parent or parent == directory then break end
        directory = parent
    end
end

local function canonical_source(path)
    if path == "~" then path = uv.os_homedir() end
    if path:sub(1, 2) == "~/" then path = uv.os_homedir() .. path:sub(2) end
    -- Resolve links before interpreting "..".
    return assert(uv.fs_realpath(path), "Source directory does not exist")
end

function M.discover(root, values, yield_scan)
    root = assert(uv.fs_realpath(root), "Invalid active project root")
    assert(
        values.sources or values.headers,
        "Enable source or header import"
    )

    local source = canonical_source(values.source)
    local stat = uv.fs_stat(source)

    assert(stat and stat.type == "directory",
        "Source location is not a directory")

    local internal = inside(root, source)

    check_boundary(root, source)
    assert(source==root or not ignored_directory(fs.basename(source)) and not uv.fs_lstat(source.."/CMakeCache.txt"),
        "Choose a source folder outside build and cache directories")

    local prefix

    if internal then
        prefix = safe_directory(
            relative_to(root, source)
        )
    else
        prefix = safe_directory(
            values.directory
        )
    end

    local records = {}
    local skipped = 0

    local visited=0
    local function scan(directory, relative)
        local handle, err =
            uv.fs_scandir(directory)

        assert(handle,
            "Cannot scan directory: "
                .. directory
                .. ": "
                .. tostring(err))

        while true do
            local name = uv.fs_scandir_next(handle)

            if not name then
                break
            end

            visited=visited+1
            if yield_scan and visited%64==0 then yield_scan() end
            local path =
                fs.joinpath(directory, name)

            local rel =
                join_relative(relative, name)

            local entry, stat_error =
                uv.fs_lstat(path)

            assert(entry,
                "Cannot inspect: "
                    .. path
                    .. ": "
                    .. tostring(stat_error))

            if entry.type == "directory" then
                if values.recursive then
                    if ignored_directory(name)
                        or not model.valid_path(rel)
                        or has_cmake(path) or uv.fs_lstat(path.."/CMakeCache.txt")
                        or (
                            not internal
                            and path == root
                        )
                    then
                        skipped = skipped + 1
                    else
                        scan(path, rel)
                    end
                end

            elseif entry.type == "file" then
                local kind = file_kind(name)

                local enabled =
                    (kind == "source" and values.sources)
                    or
                    (kind == "header" and values.headers)

                if enabled then
                    local destination =
                        join_relative(prefix, rel)

                    if name:sub(1, 1) == "."
                        or not model.valid_path(destination)
                    then
                        skipped = skipped + 1
                    else
                        records[#records + 1] = {
                            source = path,
                            source_root = source,
                            project_root = root,
                            destination = destination,
                            kind = kind,
                            internal = internal,
                        }

                        assert(#records <= 400,
                            "Too many files. Select a smaller directory.")
                    end
                end

            elseif entry.type == "link" then
                -- Never follow symbolic links.
                skipped = skipped + 1
            end
        end
    end

    scan(source, "")

    table.sort(records, function(a, b)
        return a.destination < b.destination
    end)

    assert(#records > 0,
        "No supported C++ files found")

    return {
        source = source,
        internal = internal,
        records = records,
        skipped = skipped,
    }
end

-- ==========================================
-- External source protection
-- ==========================================

local function verify_source(record)
    local stat = uv.fs_lstat(record.source)

    assert(stat and stat.type == "file",
        "Source file no longer exists: "
            .. record.source)

    assert(
        uv.fs_realpath(record.source) == record.source,
        "Source path has changed: "
            .. record.source
    )
end

function M.internal(root,path)
    local kind=file_kind(path)
    assert(kind,"Choose a C++ source or header.")
    local record={internal=true,kind=kind,project_root=root,source=path,destination=relative_to(root,path)}
    verify_source(record)
    check_boundary(root,fs.dirname(path))
    return record
end

local function read_external(record)
    verify_source(record)

    -- Do not copy stale disk contents when the
    -- source has unsaved modifications in Neovim.
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf)
            and vim.bo[buf].buftype == ""
            and vim.bo[buf].modified
        then
            local name = api.nvim_buf_get_name(buf)

            if name ~= ""
                and uv.fs_realpath(name) == record.source
            then
                error(
                    "Save external source first: "
                        .. name,
                    0
                )
            end
        end
    end

    local file, err =
        io.open(record.source, "rb")

    assert(file,
        "Cannot read source: " .. tostring(err))

    local content, read_error =
        file:read("*a")

    file:close()

    assert(content,
        "Cannot read source: "
            .. tostring(read_error))

    return content
end

-- ==========================================
-- Project import plan
-- ==========================================

function M.plan(old_model, options, selected)
    model.validate(old_model)

    assert(#selected > 0,
        "Select at least one file")

    if options.mode == "single" then
        assert(#selected == 1,
            "Select exactly one file")
    end

    local project = vim.deepcopy(old_model)

    local destination

    if options.destination == "existing" then
        destination = model.find_target(
            project,
            options.target
        )

        assert(destination,
            "Destination target not found")
    else
        local kind = options.destination

        assert(
            kind == "static"
            or kind == "shared"
            or kind == "executable",
            "Invalid target type"
        )

        local name =
            vim.trim(options.new_target or "")

        assert(model.valid_name(name),
            "Invalid new target name")

        assert(not model.find_target(project, name),
            "Target already exists: " .. name)

        destination = model.target(
            name,
            kind,
            {},
            {}
        )

        project.targets[#project.targets + 1] =
            destination

        if options.link
            and kind ~= "executable"
        then
            local target = model.find_target(
                project,
                options.target
            )

            assert(target,
                "Link target not found")

            target.dependencies[
                #target.dependencies + 1
            ] = name
        end
    end

    -- Files already registered anywhere in the
    -- project must not be overwritten.
    local registered = {}

    for _, target in ipairs(project.targets) do
        for _, path in ipairs(target.sources) do
            registered[path] = true
        end

        for _, path in ipairs(target.headers) do
            registered[path] = true
        end
    end

    local existing = {}

    for _, path in ipairs(destination.sources) do
        existing[path] = true
    end

    for _, path in ipairs(destination.headers) do
        existing[path] = true
    end

    local copies = {}
    local added = {}
    local skipped = 0

    for _, record in ipairs(selected) do
        local path = record.destination

        assert(model.valid_path(path),
            "Invalid destination path: " .. path)

        verify_source(record)
        if record.project_root then
            check_boundary(record.project_root, fs.dirname(record.source))
        end

        if record.internal and existing[path] then
            skipped = skipped + 1
        else
            if not record.internal then
                assert(
                    not registered[path]
                    and not copies[path],
                    "Destination already registered: "
                        .. path
                )

                copies[path] =
                    read_external(record)
            end

            if record.kind == "source" then
                destination.sources[
                    #destination.sources + 1
                ] = path
            else
                destination.headers[
                    #destination.headers + 1
                ] = path
            end

            existing[path] = true
            registered[path] = true

            added[#added + 1] = path
        end
    end

    assert(#added > 0,
        "All selected files are already registered")

    model.validate(project)

    return {
        project = project,
        copies = copies,
        added = added,
        skipped = skipped,
        target = destination.name,
    }
end

-- ==========================================
-- Transaction validation
-- ==========================================

local function active_context(root)
    local context = cmake.project_context()

    assert(
        context
        and uv.fs_realpath(context.root) == root,
        "Active project has changed"
    )

    return context
end

local function verify_boundaries(root, options, selected)
    local source = canonical_source(options.source)
    for _, record in ipairs(selected) do
        assert(source == record.source_root and root == record.project_root
            and inside(source, record.source)
            and inside(root, record.source) == record.internal,
            "Import source changed since review")
    end
end

local function prepare(
    root, project, options, selected, guard
)
    active_context(root)

    verify_boundaries(root, options, selected)
    local plan = M.plan(
        project,
        options,
        selected
    )

    if guard then
        local allowed, reason =
            guard(plan.copies)

        assert(allowed, reason)
    end

    local valid, err = tx.check_update(
        root,
        project,
        plan.copies
    )

    assert(valid, err)

    return plan
end

-- ==========================================
-- Apply import transaction
-- ==========================================

local function apply(
    root, project, options, selected, guard
)
    if busy then
        return notify(
            "Project import is in progress."
        )
    end

    local permit
    busy = true

    local ok, result, plan = pcall(function()
        local context = active_context(root)

        local current_preset =
            context.preset or project.default_preset


        permit = cmake.begin_mutation(root, current_preset, "Import sources")
        local prepared = prepare(
            root,
            project,
            options,
            selected,
            guard
        )

        if #vim.api.nvim_list_uis()==0 then notify("Validating project import...") end

        local updated, err = tx.update(
            root,
            project,
            prepared.project,
            prepared.copies,

            function(project_root)
                return items.probe_configure(
                    project_root,
                    current_preset, permit
                )
            end,
            permit
        )

        assert(updated, err)

        return updated, prepared
    end)

    busy = false

    if not ok then
        return notify(
            clean_error(result),
            vim.log.levels.ERROR
        )
    end


    notify(string.format(
        "Imported %d file(s) into %s.\n"
            .. "Copied: %d | Already registered: %d",
        #plan.added,
        plan.target,
        result.files_created,
        plan.skipped
    ))

    cmake.refresh_mutation(root, permit)

end

-- ==========================================
-- File selection dialog
-- ==========================================

function M.open(guard)
    if busy then
        return notify(
            "Project import is in progress."
        )
    end

    local context = cmake.project_context()

    if not context then
        return notify("No active CMake project.")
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

    local ok, project = pcall(model.load, root)

    if not ok then
        return notify(
            clean_error(project),
            vim.log.levels.ERROR
        )
    end

    local targets = {}

    for _, target in ipairs(project.targets) do
        targets[#targets + 1] = {
            label = target.name
                .. " (" .. target.type .. ")",

            value = target.name,
        }
    end

    local scan,problem,subproject,serial=nil,nil,nil,0
    local function directory(v) return v.mode=="directory" end
    local function existing(v) return v.destination=="existing" end
    local function library(v) return v.destination=="static" or v.destination=="shared" end
    local function eligible(v)
        local registered={}
        for _,target in ipairs(project.targets) do
            for _,list in ipairs({target.sources,target.headers}) do
                for _,path in ipairs(list) do registered[path]=true end
            end
        end
        local result={}
        for _,r in ipairs(scan and scan.records or {}) do
            if not registered[r.destination] then
                table.insert(result,{label=r.destination.."   •   "..r.kind,value=r.source,record=r})
            end
        end
        return result
    end
    local function selected(v)
        local result={}
        for _,option in ipairs(eligible(v)) do
            if v.files[option.value] then table.insert(result,option.record) end
        end
        return result
    end
    local function change(v,name,render,d)
        if name=="files" or name=="link" or name=="new_target" then return end
        serial=serial+1
        local id,options=serial,vim.deepcopy(v)
        scan,problem,subproject=nil,"Scanning…",nil
        local co=coroutine.create(function()
            local source=canonical_source(options.source)
            if source~=root and has_cmake(source) then subproject=source return end
            return M.discover(root,options,coroutine.yield)
        end)
        local function step()
            if id~=serial or d.closed then return end
            local success,result=coroutine.resume(co)
            if coroutine.status(co)~="dead" then return vim.schedule(step) end
            problem=nil
            if not success then problem=clean_error(result)
            elseif result then
                scan=result
                if directory(v) then
                    for _,o in ipairs(eligible(v)) do v.files[o.value]=true end
                end
            end
            d.indices.files=1
            render()
        end
        step()
    end
    local function external(v)
        local source=uv.fs_realpath(v.source)
        return source and not inside(root,source)
    end
    local fields={
        {type="radio",name="mode",label="Import",default="multiple",
            options={{label="Existing files",value="multiple"},{label="Directory",value="directory"}}},
        {type="directory",name="source",label="Source directory",default=root,required=true},
        {type="checkbox",name="recursive",label="Include subdirectories",default=true},
        {type="checkbox",name="sources",label="Source files",default=true},
        {type="checkbox",name="headers",label="Headers",default=true},
        {type="input",name="directory",label="Copy into",default="imported",visible=external},
        {type="list",name="files",label=function(v)
            return ("%s    %d of %d selected    / Filter"):format(scan and not scan.internal and "Copy" or "Register",
                #selected(v),#eligible(v))
        end,options=eligible,empty="No eligible files"},
        {type="select",name="destination",label="Destination",options={
            {label="Existing target",value="existing"},{label="New static library",value="static"},
            {label="New shared library",value="shared"},{label="New executable",value="executable"}}},
        {type="input",name="new_target",label="New target name",required=true,visible=function(v) return not existing(v) end},
        {type="checkbox",name="link",label="Link new library",visible=library},
        {type="select",name="target",label=function(v) return existing(v) and "Destination target" or "Link to" end,
            options=targets,default=project.main_target,visible=function(v) return existing(v) or library(v) and v.link end},
    }
    for i=3,#fields do
        local visible=fields[i].visible
        fields[i].visible=function(v) return not subproject and (not visible or visible(v)) end
    end
    local chosen
    dialog.open({
        title=function(v) return directory(v) and "Import Directory" or "Import Existing Files" end,
        subtitle=project.name,fields=fields,on_change=change,hint="e Edit   b Browse   Space Toggle   Tab Next",
        submit_label=function(v) return subproject and "Subproject Options" or directory(v) and "Import Directory" or "Import Files" end,
        preview=function(v)
            if subproject then return {"CMake project detected. Register separately to keep its targets."} end
            if problem then return {problem} end
            return {("%d files to %s   •   %d skipped"):format(#selected(v),scan.internal and "register" or "copy",scan.skipped)}
        end,
        validate=function(v)
            if subproject then return end
            if problem then return problem end
            local ok,why=pcall(function()
                assert(scan and vim.deep_equal(scan,M.discover(root,v)),"Files changed. Choose the source again.")
                chosen=selected(v)
                prepare(root,project,v,chosen,guard)
            end)
            if not ok then return clean_error(why) end
        end,
        on_submit=function(v)
            if subproject then
                return require("core.project.subproject_ui").open(subproject,inside(root,subproject) and "nested" or "copy")
            end
            apply(root,project,v,chosen,guard)
        end,
    })
end
return M
