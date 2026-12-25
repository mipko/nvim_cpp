local M = {}

local uv = vim.uv
local fs = vim.fs

local model = require("core.project.model")
local J=require("core.project.journal")
local IO=require("core.project.observation_io")

-- ==========================================
-- Filesystem helpers
-- ==========================================

local function lstat(path)
    local stat, err, code = uv.fs_lstat(path)

    if not stat and code ~= "ENOENT" then
        error("Cannot inspect " .. path
            .. ": " .. tostring(err))
    end

    return stat
end

local function absolute_root(path)
    assert(type(path) == "string"
        and vim.trim(path) ~= "",
        "Project directory is required")

    path = fs.normalize(
        vim.fn.fnamemodify(
            fs.normalize(path), ":p"
        )
    )

    path = path:gsub("/+$", "")

    assert(path ~= "",
        "Cannot use filesystem root")

    local parent = fs.dirname(path)

    local real_parent = uv.fs_realpath(parent)

    assert(real_parent,
        "Parent directory does not exist: "
        .. tostring(parent))

    return fs.joinpath(
        real_parent,
        fs.basename(path)
    )
end

local function empty_directory(path)
    local handle, err = uv.fs_scandir(path)

    assert(handle,
        "Cannot inspect directory: "
        .. tostring(err))

    return uv.fs_scandir_next(handle) == nil
end

-- ==========================================
-- Project destination validation
-- ==========================================

local function check_root(root)
    local stat = lstat(root)

    if stat then
        assert(
            stat.type == "directory",
            "Invalid project directory"
        )

        assert(
            empty_directory(root),
            "Project directory is not empty: " .. root
        )
    end

    return root
end

function M.check_destination(path)
    local ok, result = pcall(function()
        assert(
            type(path) == "string"
            and not path:find("%c"),
            "Invalid project directory"
        )

        return check_root(
            absolute_root(path)
        )
    end)

    if not ok then
        return nil, tostring(result)
    end

    return result
end

local function make_directory(path, tx, exclusive)
    local stat = lstat(path)

    if stat then
        assert(not exclusive,"Directory collision: "..path)
        assert(stat.type == "directory",
            "Not a regular directory: " .. path)

        return
    end

    local ok, err = uv.fs_mkdir(path, 493)

    assert(ok,
        "Cannot create directory: "
        .. path .. ": " .. tostring(err))

    tx.directories[#tx.directories + 1] = path
    J.directory(tx.journal,path)
end

local function ensure_relative_directory(
    root, relative, tx
)
    if relative == "." or relative == "" then
        return
    end

    assert(model.valid_path(relative),
        "Invalid directory path: " .. relative)

    local current = root

    for part in relative:gmatch("[^/]+") do
        current = fs.joinpath(current, part)

        make_directory(current, tx)
    end
end

-- ==========================================
-- Exclusive file creation
-- ==========================================

local function create_file(path, content, tx, mode)
    if tx.journal then J.check(tx.journal,path) end
    -- O_CREAT | O_EXCL: never overwrite a file.
    local fd, err = uv.fs_open(path, "wx", 420)

    assert(fd,
        "Cannot create file: "
        .. path .. ": " .. tostring(err))

    -- Track immediately, even if writing fails.
    tx.files[#tx.files + 1] = path

    local ok, write_error = pcall(function()
        if tx.created then
            tx.partial = ""
            tx.created[path] = require("core.project.observation_io").identity(assert(uv.fs_fstat(fd)))
        end
        local offset = 0

        while offset < #content do
            local written, io_error = uv.fs_write(
                fd,
                content:sub(offset + 1),
                offset
            )

            assert(written and written > 0,
                "Write failed: "
                .. tostring(io_error))

            offset = offset + written
            if tx.created then tx.partial = content:sub(1,offset) end
        end
        if mode then assert(uv.fs_fchmod(fd,mode)) end
    end)

    local closed, close_error = uv.fs_close(fd)

    assert(ok, write_error)

    assert(closed,
        "Cannot close file: "
        .. tostring(close_error))
    tx.partial = nil
    J.written(tx.journal,path)
end

-- ==========================================
-- Rollback
-- ==========================================

local function rollback(tx)
    local errors = {}

    for i = #tx.files, 1, -1 do
        local path = tx.files[i]

        local ok,err
        if tx.journal then
            local j=tx.journal
            local e=j.files[path:sub(#j.root+2)]
            local data,_,s=IO.read(j.root,path,32*1024^2)
            if s and IO.identity(s)==tx.created[path] and
                ((e.written==IO.stamp(s) and J.digest(data)==e.after) or (i==#tx.files and data==tx.partial)) then
                ok,err=uv.fs_unlink(path)
            else err="Preserved changed file" end
        else ok,err=uv.fs_unlink(path) end

        if not ok then
            errors[#errors + 1] =
                path .. ": " .. tostring(err)
        end
    end

    for i = #tx.directories, 1, -1 do
        local path = tx.directories[i]

        -- Never recursively delete a directory.
        local j=tx.journal
        local st=uv.fs_lstat(path)
        local ok,err
        if not j or (st and uv.fs_realpath(path)==path and IO.identity(st)==
            (path==j.root and j.identity or j.dirs[path:sub(#j.root+2)])) then
            ok,err=uv.fs_rmdir(path)
        else err="Directory identity changed" end

        if not ok then
            errors[#errors + 1] =
                path .. ": " .. tostring(err)
        end
    end

    return errors
end

-- ==========================================
-- Project creation transaction
-- ==========================================

function M.create(path, files, directories, exclusive)
    local tx = {
        files = {},
        directories = {},
    }

    local ok, result = pcall(function()
        local root = absolute_root(path)

        local names = vim.tbl_keys(files)

        table.sort(names)

        -- Preflight: validate the complete plan.
        for _, name in ipairs(names) do
            assert(model.valid_path(name),
                "Invalid file path: " .. name)

            assert(type(files[name]) == "string",
                "Invalid content: " .. name)
        end

        for _, name in ipairs(directories or {}) do
            assert(model.valid_path(name),
                "Invalid directory path: " .. name)
        end

        -- Do not modify an existing project.

        -- Revalidate immediately before creation.
        check_root(root)
        tx.journal=J.start(root,"new",files)
        tx.created={}
        make_directory(root, tx, exclusive)

        -- Create requested empty directories.
        for _, relative in ipairs(
            directories or {}
        ) do
            ensure_relative_directory(
                root, relative, tx
            )
        end

        -- Materialize the generated files.
        for _, relative in ipairs(names) do
            ensure_relative_directory(
                root,
                fs.dirname(relative) or ".",
                tx
            )

            create_file(
                fs.joinpath(root, relative),
                files[relative],
                tx
            )
        end

        J.commit(tx.journal)
        return {
            root = root,
            files_created = #tx.files,
            directories_created = #tx.directories,
        }
    end)

    if not ok then
        if tx.journal and tx.journal.committed then return nil,tostring(result) end
        local errors = rollback(tx)
        J.finish(tx.journal,#errors>0 and "recovery_required" or "rolled_back")

        local message = tostring(result)

        if #errors > 0 then
            message = message
                .. "\nRollback incomplete:\n"
                .. table.concat(errors, "\n")
        end

        return nil, message
    end

    return result
end
-- ==========================================
-- Managed project update transactions
-- ==========================================

local function read_regular(path)
    local content,why,stat=IO.read(fs.dirname(path),path,2097152)
    assert(content,"Expected a regular file: "..path.." ("..tostring(why)..")")
    return content, stat.mode
end

-- Replace one managed file using a temporary
-- file in the same directory and atomic rename.
local function atomic_replace(path, expected, content, adoption_stamp)
    local function original()
        if not adoption_stamp then return read_regular(path) end
        local io=require("core.project.observation_io")
        local bytes,_,st=io.read(fs.dirname(path),path,2097152)
        assert(st and io.stamp(st)==adoption_stamp,"Root file identity changed")
        assert(st.uid==uv.getuid() and st.mode%4096<512,"Unsupported root file ownership or mode")
        return bytes,st.mode
    end
    local current, mode = original()

    assert(current == expected,
        "File changed externally: " .. path)

    local fd, temporary = uv.fs_mkstemp(
        path .. ".pm-XXXXXX"
    )

    assert(fd,
        "Cannot create temporary file: "
        .. tostring(temporary))

    local created=IO.identity(assert(uv.fs_fstat(fd)))
    local function owned()
        local st=uv.fs_lstat(temporary)
        return st and IO.identity(st)==created and st.type=="file" and st.nlink==1
    end
    local ok, err = pcall(function()
        local offset = 0

        while offset < #content do
            local written, write_error = uv.fs_write(
                fd,
                content:sub(offset + 1),
                offset
            )

            assert(written and written > 0,
                tostring(write_error))

            offset = offset + written
        end

        assert(
            uv.fs_fchmod(fd, mode % 512)
        )

        local closed, close_error =
            uv.fs_close(fd)

        fd = nil

        assert(closed, tostring(close_error))

        assert(original() == expected,
            "File changed externally: " .. path)

        assert(owned() and IO.read(fs.dirname(path),temporary,2097152)==content,
            "Changed replacement file")
        local renamed, rename_error =
            uv.fs_rename(temporary, path)

        assert(renamed, tostring(rename_error))
    end)

    if not ok then
        if fd then
            uv.fs_close(fd)
        end

        if owned() then uv.fs_unlink(temporary) end

        error(err, 0)
    end
end

-- ==========================================
-- Preflight validation
-- ==========================================

-- Adoption has no pre-existing managed model. Its only in-place edit is a
-- checked append to the root list file. Keep the reservation until last
-- during rollback. Never remove a changed or substituted destination.
M.restore_checked=atomic_replace

function M.adopt(plan, validate, permit)
    local io = require("core.project.observation_io")
    local root, log = plan.root, {}
    local tx = {files={},directories={},created={}}
    local directories = {}
    local function check_root_identity()
        assert(uv.fs_realpath(root)==root and io.identity(lstat(root))==plan.identity,
            "Source directory changed")
        for path,id in pairs(directories) do
            assert(io.identity(lstat(path))==id and uv.fs_realpath(path)==path,
                "Directory changed: "..path)
        end
    end
    local function verify(entry)
        check_root_identity()
        local bytes,_,st=io.read(root,entry.path,4194304)
        assert(st and io.stamp(st)==entry.stamp and bytes==entry.content
            and (entry.original or io.identity(st)==tx.created[entry.path]),
            "Preserve changed adoption file: "..entry.path)
    end
    local stage="source_failed"
    local ok,err=pcall(function()
        assert((plan.mode=="setup" and #plan.files==1 and plan.files[1].path=="CMakePresets.json")
            or (validate and plan.files[1].path=="cmake/ide-review-required"),
            "Missing adoption validation")
        local files,originals={},{}
        for _,edit in ipairs(plan.files) do
            files[edit.path]=edit.content
            originals[edit.path]=edit.original
        end
        tx.journal=J.start(root,"adopt",files,originals)
        for _,edit in ipairs(plan.files) do
            check_root_identity()
            local path=root.."/"..edit.path
            assert(model.valid_path(edit.path) and vim.fn.sha256(edit.content)==edit.after,
                "Invalid adoption destination")
            local entry={path=path,content=edit.content,original=edit.original}
            if edit.original then
                assert(edit.path=="CMakeLists.txt" and vim.startswith(edit.content,edit.original)
                    or edit.path==".project.json" and require("core.project.metadata").external(edit.original))
                local bytes,_,st=io.read(root,path,2097152)
                assert(bytes==edit.original and io.stamp(st)==edit.stamp,"Original CMakeLists changed")
                J.check(tx.journal,path)
                atomic_replace(path,edit.original,edit.content,edit.stamp)
            else
                local parent=fs.dirname(path)
                assert(parent==root or parent==root.."/cmake","Unexpected parent")
                if parent~=root then
                    local st=lstat(parent)
                    assert((st and io.identity(st) or false)==(directories[parent] or plan.cmakeDirectory),
                        "Parent changed")
                    ensure_relative_directory(root,"cmake",tx)
                    directories[parent]=io.identity(lstat(parent))
                end
                create_file(path,edit.content,tx)
            end
            log[#log+1]=entry
            local st=lstat(path)
            entry.stamp=io.stamp(st)
            assert(edit.original or tx.created[path]==io.identity(st),"Replaced destination")
            verify(entry)
            if edit.original then J.written(tx.journal,path) end
        end
        J.stage(tx.journal,"probe")
        stage="probe_failed"
        if validate then validate() end
        for _,entry in ipairs(log) do verify(entry) end
        J.commit(tx.journal,permit)
    end)
    if ok then return true end

    if tx.journal and tx.journal.committed then return nil,"rollback_incomplete",tostring(err) end
    local restored,why=pcall(function()
        check_root_identity()
        -- A write failed before create_file returned. Clean up only our inode
        -- containing the exact written prefix.
        local last=tx.files[#tx.files]
        if last and tx.partial then
            local bytes,_,st=io.read(root,last,4194304)
            assert(st and io.identity(st)==tx.created[last] and bytes==tx.partial,
                "Preserve partial destination: "..last)
            assert(uv.fs_unlink(last))
        end
        for i=#log,1,-1 do
            local entry=log[i]
            verify(entry)
            if entry.original then
                atomic_replace(entry.path,entry.content,entry.original,entry.stamp)
                assert(io.read(root,entry.path,2097152)==entry.original)
            else
                assert(uv.fs_unlink(entry.path))
            end
        end
        for _,path in ipairs(tx.directories) do
            check_root_identity()
            assert(uv.fs_rmdir(path))
        end
    end)
    J.finish(tx.journal,restored and "rolled_back" or "recovery_required")
    if not restored then
        return nil,"rollback_incomplete",tostring(err).." / "..tostring(why)
            ..". Preserve files for manual recovery under "..root
    end
    return nil,stage,tostring(err).." (source rollback completed)"
end

local function inspect_update(path, old_model, files)
    local root = absolute_root(path)
    local stat = lstat(root)

    assert(stat and stat.type == "directory",
        "Invalid managed project directory")

    local generator =
        require("core.project.generator")

    local cmake_directory =
        fs.joinpath(root, "cmake")

    stat = lstat(cmake_directory)

    assert(stat and stat.type == "directory",
        "Invalid managed CMake directory")

    local manifest_path =
        fs.joinpath(root, ".project.json")

    local targets_path =
        fs.joinpath(root, "cmake/targets.cmake")

    local manifest = read_regular(manifest_path)
    local targets = read_regular(targets_path)

    local current = vim.json.decode(manifest)

    model.validate(current)

    assert(vim.deep_equal(current, old_model),
        "Project manifest has changed")

    assert(targets == generator.targets(old_model),
        "Generated targets.cmake was modified manually")

    local names = vim.tbl_keys(files)

    table.sort(names)

    for _, relative in ipairs(names) do
        assert(model.valid_path(relative),
            "Invalid file path: " .. relative)

        assert(type(files[relative]) == "string",
            "Invalid file content")

        local parent =
            fs.dirname(relative) or "."

        local directory = root

        if parent ~= "." then
            for part in parent:gmatch("[^/]+") do
                directory = fs.joinpath(directory, part)

                local entry = lstat(directory)

                if entry then
                    assert(entry.type == "directory",
                        "Invalid parent directory: "
                        .. directory)
                end
            end
        end

        assert(
            not lstat(fs.joinpath(root, relative)),
            "File already exists: " .. relative
        )
    end

    return {
        root = root,
        names = names,

        manifest_path = manifest_path,
        manifest = manifest,

        targets_path = targets_path,
        targets = targets,
    }
end

function M.check_update(root, old_model, files)
    local ok, err = pcall(
        inspect_update,
        root,
        old_model,
        files
    )

    if not ok then
        return nil, tostring(err)
    end

    return true
end

-- ==========================================
-- Project update transaction
-- ==========================================

function M.update(
    root,
    old_model,
    new_model,
    files,
    validate,
    permit,
    transfer
)
    local tx = {
        files = {},
        directories = {},
    }

    local replacements = {}

    local function replace(path, previous, next_content)
        local e=J.check(tx.journal,path)
        atomic_replace(path,previous,next_content,e.stamp)

        replacements[#replacements + 1] = {
            path = path,
            previous = previous,
            current = next_content,
        }
        J.written(tx.journal,path)
    end

    local ok, result = pcall(function()
        model.validate(old_model)
        model.validate(new_model)

        local info = inspect_update(
            root,
            old_model,
            files
        )

        local generator =
            require("core.project.generator")

        local new_manifest =
            model.encode(new_model)

        local new_targets =
            generator.targets(new_model)

        assert(not permit or type(validate)=="function","Managed edits require probe validation")
        require("core.project.ownership").intent(
            root,old_model,new_model,permit,new_manifest,new_targets
        )

        local originals={[".project.json"]=info.manifest,["cmake/targets.cmake"]=info.targets}
        local writes=vim.tbl_extend("error",files,{[".project.json"]=new_manifest,["cmake/targets.cmake"]=new_targets})
        tx.journal=J.start(info.root,"managed",writes,originals)
        tx.created={}
        -- Create new source files exclusively.
        for _, relative in ipairs(info.names) do
            ensure_relative_directory(
                info.root,
                fs.dirname(relative) or ".",
                tx
            )

            create_file(
                fs.joinpath(info.root, relative),
                files[relative],
                tx
            )
        end

        -- Update only managed configuration files.
        replace(
            info.manifest_path,
            info.manifest,
            new_manifest
        )

        replace(
            info.targets_path,
            info.targets,
            new_targets
        )

        J.stage(tx.journal,"probe")
        -- Optional validation before commit.
        if validate then
            assert(
                validate(info.root),
                "Project validation failed"
            )
        end

        if permit then
            require("core.project.ownership").validated(permit,info.root)
        end

        if transfer then
            assert(permit,"Reviewed managed removal requires a permit")
            transfer.apply(tx.journal)
        end
        J.commit(tx.journal,permit)
        return {
            root = info.root,
            files_created = #tx.files,
        }
    end)

    if ok then
        return result
    end

    if tx.journal and tx.journal.committed then return nil,tostring(result) end
    -- Restore managed configuration in reverse order.
    local errors = {}
    if transfer and transfer.restore then
        local restored,why=pcall(transfer.restore)
        if not restored then
            errors[#errors+1]="Check recovery at "..transfer.path..". "..tostring(why)
        end
    end

    for i = #replacements, 1, -1 do
        local item = replacements[i]

        local restored, err = pcall(
            atomic_replace,
            item.path,
            item.current,
            item.previous,
            tx.journal.files[item.path:sub(#tx.journal.root+2)].written
        )

        if not restored then
            errors[#errors + 1] = tostring(err)
        end
    end

    if #errors == 0 then
        vim.list_extend(errors, rollback(tx))
    else
        -- Preserve new sources if restoring the
        -- manifest or CMake configuration failed.
        errors[#errors + 1] =
            "New source files preserved for recovery."
    end
    J.finish(tx.journal,#errors>0 and "recovery_required" or "rolled_back")

    local message = tostring(result)

    if #errors > 0 then
        message = message
            .. "\nRollback incomplete:\n"
            .. table.concat(errors, "\n")
    end

    return nil, message
    end

    -- ==========================================
-- Recoverable project removal
-- ==========================================

local function collect_project_files(project)
    local files = {}

    for _, target in ipairs(project.targets) do
        for _, path in ipairs(target.sources) do
            files[path] = true
        end

        for _, path in ipairs(target.headers) do
            files[path] = true
        end
    end

    return files
end

function M.remove(
    root,
    old_model,
    new_model,
    paths,
    validate,
    permit
)
    if permit and paths and #paths>0 then return nil,"Physical removal is disabled" end
    local recovery = nil
    local moved = {}

    local recovery_tx = {
        files = {},
        directories = {},
    }

    local function stage_removal(project_root)
        local old_files =
            collect_project_files(old_model)

        local remaining =
            collect_project_files(new_model)

        local candidates = {}
        local seen = {}

        -- Validate every requested path before moving
        -- any file.
        for _, relative in ipairs(paths or {}) do
            assert(
                model.valid_path(relative),
                "Invalid removal path: " .. relative
            )

            assert(
                old_files[relative],
                "File does not belong to project: "
                    .. relative
            )

            assert(
                not remaining[relative],
                "File is still used by a target: "
                    .. relative
            )

            assert(
                not seen[relative],
                "Duplicate removal path: "
                    .. relative
            )

            seen[relative] = true

            local parent =
                fs.dirname(relative) or "."

            local directory = project_root

            -- Reject symlinked parent directories.
            if parent ~= "." then
                for part in parent:gmatch("[^/]+") do
                    directory =
                        fs.joinpath(directory, part)

                    local stat = lstat(directory)

                    if stat then
                        assert(
                            stat.type == "directory",
                            "Unsafe parent directory: "
                                .. directory
                        )
                    end
                end
            end

            local source =
                fs.joinpath(project_root, relative)

            local stat = lstat(source)

            if stat then
                assert(
                    stat.type == "file",
                    "Not a regular file: " .. source
                )

                candidates[#candidates + 1] =
                    relative
            end
        end

        if #candidates == 0 then
            return
        end

        local err

        recovery, err = uv.fs_mkdtemp(
            fs.joinpath(
                project_root,
                ".project-trash-XXXXXX"
            )
        )

        assert(
            recovery,
            "Cannot create recovery directory: "
                .. tostring(err)
        )

        recovery_tx.directories[
            #recovery_tx.directories + 1
        ] = recovery

        for _, relative in ipairs(candidates) do
            ensure_relative_directory(
                recovery,
                fs.dirname(relative) or ".",
                recovery_tx
            )

            local source =
                fs.joinpath(project_root, relative)

            local destination =
                fs.joinpath(recovery, relative)

            assert(
                not lstat(destination),
                "Recovery destination exists"
            )

            local ok, move_error =
                uv.fs_rename(source, destination)

            assert(
                ok,
                "Cannot move file: "
                    .. relative
                    .. ": "
                    .. tostring(move_error)
            )

            moved[#moved + 1] = {
                source = source,
                destination = destination,
            }
        end
    end

    -- Reuse the existing managed configuration
    -- transaction.
    local ok, result, err = pcall(
        M.update,
        root,
        old_model,
        new_model,
        {},
        function(project_root)
            stage_removal(project_root)

            if validate then
                return validate(project_root)
            end

            return true
        end,
        permit
    )

    if not ok then
        err = result
        result = nil
    end

    if result then
        result.recovery = recovery
        result.files_moved = #moved

        return result
    end

    -- The configuration transaction failed.
    -- Restore all physically moved files.
    local errors = {}

    for i = #moved, 1, -1 do
        local item = moved[i]

        local restored, restore_error =
            pcall(function()
                assert(
                    not lstat(item.source),
                    "Original path already exists: "
                        .. item.source
                )

                local renamed, rename_error =
                    uv.fs_rename(
                        item.destination,
                        item.source
                    )

                assert(
                    renamed,
                    tostring(rename_error)
                )
            end)

        if not restored then
            errors[#errors + 1] =
                tostring(restore_error)
        end
    end

    -- Remove only empty recovery directories.
    if #errors == 0 then
        vim.list_extend(
            errors,
            rollback(recovery_tx)
        )
    end

    local message = tostring(err)

    if #errors > 0 then
        message = message
            .. "\nRecovery incomplete:\n"
            .. table.concat(errors, "\n")
            .. "\nRecovery directory: "
            .. tostring(recovery)
    end

    return nil, message
end

-- ==========================================
-- Entire project import transaction
-- ==========================================

local function path_inside(root, path)
    return path == root
        or root == "/"
        or path:sub(1, #root + 1) == root .. "/"
end

local function excluded_entry(name)
    local excluded = {
        [".git"] = true,
        [".cache"] = true,
        [".idea"] = true,

        ["build"] = true,
        ["CMakeFiles"] = true,

        ["CMakeCache.txt"] = true,
        ["compile_commands.json"] = true,
        ["cmake_install.cmake"] = true,
        ["CTestTestfile.cmake"] = true,
        ["build.ninja"] = true,
        [".ninja_log"] = true,
        [".ninja_deps"] = true,

        ["CMakeUserPresets.json"] = true,

        ["perf.data"] = true,
    }

    return excluded[name]
        or name:match("^%.project%-trash%-")
        or name:match("^perf%.data%.")
        or name:match("%.sw[op]$")
end

local function clone_roots(source, destination)
    assert(
        type(source) == "string"
        and vim.trim(source) ~= "",
        "Source project is required"
    )

    local src = uv.fs_realpath(fs.normalize(source))
    assert(src==fs.normalize(vim.fn.fnamemodify(source,":p")),"Unsafe source alias")

    assert(src and src ~= "/",
        "Invalid source directory")

    local source_stat = lstat(src)

    assert(
        source_stat
        and source_stat.type == "directory",
        "Invalid source directory"
    )

    local cmake_file = lstat(
        fs.joinpath(src, "CMakeLists.txt")
    )

    assert(
        cmake_file
        and cmake_file.type == "file",
        "Source is not a CMake project"
    )

    local dst = absolute_root(destination)

    assert(
        not path_inside(src, dst)
        and not path_inside(dst, src),
        "Source and destination must not overlap"
    )

    check_root(dst)

    return src, dst
end

function M.check_clone(source, destination)
    local ok, src, dst = pcall(
        clone_roots,
        source,
        destination
    )

    if not ok then
        return nil, tostring(src)
    end

    return {
        source = src,
        destination = dst,
    }
end

-- ==========================================
-- Project tree discovery
-- ==========================================

local function clone_inventory(source)
    local count=0
    local inventory = {
        files = {},
        directories = {},
        skipped = 0,
        stamps={},hashes={},modes={},bytes = 0,
    }

    local function scan(directory, relative)
        local s=assert(lstat(directory))
        assert(s.type=="directory" and uv.fs_realpath(directory)==directory,"Changed directory")
        inventory.stamps[relative]=IO.stamp(s)
        inventory.modes[relative]=bit.band(s.mode,493)
        local handle, err = uv.fs_scandir(directory)

        assert(handle,
            "Cannot scan: "
                .. directory
                .. ": "
                .. tostring(err))

        while true do
            local name = uv.fs_scandir_next(handle)

            if not name then
                break
            end

            local path = fs.joinpath(
                directory, name
            )

            local rel = relative == ""
                and name
                or relative .. "/" .. name

            count=count+1
            assert(count<=8192 and #rel<=4096 and select(2,rel:gsub("/",""))<48,"Clone scan limit")
            if excluded_entry(name) then
                inventory.skipped =
                    inventory.skipped + 1
            else
                assert(
                    not name:find("%c")
                    and not name:find("\\", 1, true),
                    "Unsupported filename: " .. rel
                )

                local stat = lstat(path)

                assert(stat,
                    "Source entry disappeared: " .. path)

                if stat.type == "directory" then
                    -- Also exclude custom CMake build trees.
                    local cache = lstat(
                        fs.joinpath(path, "CMakeCache.txt")
                    )

                    if cache then
                        inventory.skipped =
                            inventory.skipped + 1
                    else
                        inventory.directories[
                            #inventory.directories + 1
                        ] = rel

                        scan(path, rel)
                    end

                elseif stat.type == "file" then
                    inventory.files[
                        #inventory.files + 1
                    ] = rel

                    inventory.bytes =
                        inventory.bytes + stat.size
                    assert(inventory.bytes<=128*1024^2,"Clone byte limit")
                    local bytes,why,s=IO.read(source,path,32*1024^2)
                    assert(bytes,"Unsafe clone input: "..tostring(why))
                    assert(IO.stamp(stat)==IO.stamp(s),"Changed input")
                    inventory.stamps[rel]=IO.stamp(s)
                    inventory.hashes[rel]=J.digest(bytes)
                    inventory.modes[rel]=bit.band(s.mode,493)

                else
                    error(
                        "Unsupported source entry: "
                            .. rel
                            .. " ("
                            .. stat.type
                            .. ")",
                        0
                    )
                end
            end
        end
    end

    scan(source, "")
    assert(#inventory.files+#inventory.directories<=512,"Clone entry limit (512)")

    table.sort(inventory.directories)
    table.sort(inventory.files)

    return inventory
end

-- ==========================================
-- Copy project without overwriting files
-- ==========================================

M.inventory=clone_inventory

local function copy_child(p,tx)
    local dst,src,inv=p.destination,p.source,p.inventory
    local function mkdir(path,rel)
        assert(not lstat(path),"Directory collision")
        make_directory(path,tx,true)
        local stat=assert(lstat(path))
        assert(IO.identity(stat)==tx.journal.dirs[path:sub(#p.root+2)]
            and uv.fs_realpath(path)==path,"Replaced child directory")
        assert(uv.fs_chmod(path,bit.bor(inv.modes[rel],448)))
    end
    mkdir(dst,"")
    for _,rel in ipairs(inv.directories) do mkdir(dst.."/"..rel,rel) end
    for _,rel in ipairs(inv.files) do
        local data,_,st=IO.read(src,src.."/"..rel,32*1024^2)
        assert(data and IO.stamp(st)==inv.stamps[rel] and J.digest(data)==inv.hashes[rel],
            "Child changed during copy: "..rel)
        create_file(dst.."/"..rel,data,tx,inv.modes[rel])
    end
end

function M.check_children(p)
    for path,inv in pairs(p.inventories) do
        assert(vim.deep_equal(clone_inventory(path),inv),"Child inventory changed: "..path)
    end
    if p.mode=="copy" then
        local copied,inv=clone_inventory(p.destination),p.inventory
        assert(copied.skipped==0 and vim.deep_equal(copied.hashes,inv.hashes)
            and vim.deep_equal(copied.directories,inv.directories),"Unexpected destination contents")
        for rel,mode in pairs(inv.modes) do
            assert(copied.modes[rel]==(inv.hashes[rel] and mode or bit.bor(mode,448)),
                "Unexpected destination mode")
        end
    end
end

-- One parent journal for both the copy and the declaration edits. Member
-- reservations span the real refresh. No standalone clone commit.
function M.compose(p,reservation,check,validate,metrics)
    local tx={files={},directories={}}
    local stage="reservation"
    local ok,why=pcall(function()
        local registry=require("core.project.subproject_registry")
        local data,code=registry.render(p.registry)
        assert(p.files[1].path==registry.file and p.files[1].content==data
            and p.files[2].path==registry.fragment and p.files[2].content==code
            and p.destination==p.root.."/"..registry.path(p.path) and p.roots[p.root]
            and p.roots[p.source] and p.roots[p.destination],"Incomplete transaction scope")
        local suffix=p.files[3]
        if suffix then
            assert(#p.files==3 and suffix.path=="CMakeLists.txt" and suffix.content==suffix.original
                ..(vim.endswith(suffix.original,"\n") and "" or "\n")..registry.hook,
                "Only the exact reviewed include can be appended")
        end
        local files,originals={},{}
        for _,edit in ipairs(p.files) do
            assert(edit.path=="CMakeLists.txt" or edit.path=="cmake/subprojects.json"
                or edit.path=="cmake/subprojects.cmake","Invalid integration edit")
            files[edit.path],originals[edit.path]=edit.after,edit.original
        end
        if p.mode=="copy" then
            for rel,hash in pairs(p.inventory.hashes) do files[p.path.."/"..rel]=hash end
        end
        local start=uv.hrtime()
        tx.journal=J.compound(p.root,p.roots,files,originals)
        local j=tx.journal
        metrics.journal=(uv.hrtime()-start)/1e6
        stage="stale"
        check()
        if p.mode=="copy" then
            stage="copy"
            start=uv.hrtime()
            copy_child(p,tx)
            metrics.copy=(uv.hrtime()-start)/1e6
        end
        stage="write"
        local dir=p.root.."/cmake"
        local s=lstat(dir)
        assert((s and IO.identity(s) or false)==p.cmakeDirectory,"Changed integration directory")
        make_directory(dir,tx,not p.cmakeDirectory)
        for _,e in ipairs(p.files) do
            local path=p.root.."/"..e.path
            if e.original then
                assert(J.check(j,path).stamp==e.stamp,"File changed after preview")
                atomic_replace(path,e.original,e.content,e.stamp)
                J.written(j,path)
            else create_file(path,e.content,tx) end
        end
        M.check_children(p)
        stage="probe"
        J.stage(j,"probe")
        validate()
        M.check_children(p)
        stage="commit"
        J.commit(j,reservation)
    end)
    if ok then return true end
    local j=tx.journal
    if j and j.committed then return nil,"commit_uncertain",why end
    if j then
        local restored,reason=J.abort(j)
        if not restored then
            return nil,"recovery_required",tostring(why).." / ProjectRecover: "..tostring(reason)
        end
        return nil,stage.."_rolled_back",why
    end
    return nil,tostring(why):find("reserved") and "reservation_conflict" or "journal_failed",why
end

function M.clone(source, destination, extra_files)
    local tx = {
        created={},
        files = {},
        directories = {},
    }

    local ok, result = pcall(function()
        local src, dst = clone_roots(
            source,
            destination
        )

        -- Complete discovery before writing.
        assert(not J.pending(src),"Resolve source transaction before cloning")
        local inventory = clone_inventory(src)

        -- Extra files are generated configuration
        -- files that must not already exist.
        for name, content in pairs(extra_files or {}) do
            assert(
                name == "CMakePresets.json",
                "Unsupported generated import file"
            )

            assert(type(content) == "string",
                "Invalid generated file content")

            assert(
                not lstat(fs.joinpath(src, name)),
                "Source configuration already exists"
            )
        end

        check_root(dst)
        local hashes=vim.deepcopy(inventory.hashes)
        for name,data in pairs(extra_files or {}) do
            assert(#data<=1048576,"Generated preset limit")
            hashes[name]=J.digest(data)
        end
        tx.journal=J.start(dst,"clone",hashes,nil,true)
        local function mkdir(path,rel)
            if rel then assert(not lstat(path),"Directory collision") end
            make_directory(path,tx)
            if rel or tx.journal.created[1]=="." then
                assert(uv.fs_chmod(path,bit.bor(inventory.modes[rel or ""] or 448,448)))
            end
        end
        mkdir(dst)

        -- Preserve the directory structure.
        for _, relative in ipairs(
            inventory.directories
        ) do
            mkdir(fs.joinpath(dst,relative),relative)
        end

        -- Copy regular files, including binary resources.
        for _, relative in ipairs(inventory.files) do
            local from = fs.joinpath(src, relative)
            local to = fs.joinpath(dst, relative)

            local data,_,st=IO.read(src,from,32*1024^2)
            assert(data and IO.stamp(st)==inventory.stamps[relative]
                and J.digest(data)==inventory.hashes[relative],"Clone source changed: "..relative)
            create_file(to,data,tx,inventory.modes[relative])
        end

        -- Generate missing integration files only.
        for name, content in pairs(extra_files or {}) do
            create_file(
                fs.joinpath(dst, name),
                content,
                tx
            )
        end

        -- Always create a fresh build directory.
        mkdir(fs.joinpath(dst,"build"),"build")
        assert(not J.pending(src) and vim.deep_equal(clone_inventory(src),inventory),"Source changed during clone")
        for rel in pairs(tx.journal.dirs) do
            assert(rel=="build" or inventory.modes[rel],"Unexpected directory")
        end
        local function verify(rel)
            local it=assert(uv.fs_scandir(fs.joinpath(dst,rel)))
            while true do
                local name=uv.fs_scandir_next(it)
                if not name then break end
                local path=rel=="" and name or rel.."/"..name
                if tx.journal.dirs[path] then
                    assert(uv.fs_realpath(dst.."/"..path)==dst.."/"..path,"Changed clone directory")
                    verify(path)
                else assert(hashes[path],"Unexpected clone destination: "..path) end
            end
        end
        verify("")
        J.commit(tx.journal)

        return {
            root = dst,
            source = src,

            files_copied = #inventory.files,
            directories_created = #tx.directories,

            bytes_copied = inventory.bytes,
            skipped = inventory.skipped,
        }
    end)

    if ok then
        return result
    end

    if tx.journal and tx.journal.committed then return nil,tostring(result) end
    local errors = rollback(tx)
    J.finish(tx.journal,#errors==0 and "rolled_back" or "recovery_required")

    local message = tostring(result)

    if #errors > 0 then
        message = message
            .. "\nRollback incomplete:\n"
            .. table.concat(errors, "\n")
    end

    return nil, message
end

return M
