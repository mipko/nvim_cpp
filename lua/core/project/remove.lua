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

local function notify(message, level)
    require("core.project.dialog").notify(message, level or vim.log.levels.INFO, {
        title = "Project Manager",
    })
end

local function clean_error(err)
    return tostring(err):gsub("^.-:%d+: ", "")
end

local function sorted_keys(t)
    local keys = vim.tbl_keys(t)

    table.sort(keys)

    return keys
end

-- ==========================================
-- File ownership
-- ==========================================

local function file_owners(project)
    local owners = {}

    local function add(path, target)
        owners[path] = owners[path] or {}

        owners[path][#owners[path] + 1] =
            target.name
    end

    for _, target in ipairs(project.targets) do
        for _, path in ipairs(target.sources) do
            add(path, target)
        end

        for _, path in ipairs(target.headers) do
            add(path, target)
        end
    end

    return owners
end

-- ==========================================
-- Pure removal plan
-- ==========================================

function M.plan(old_model, request)
    model.validate(old_model)

    local remove_targets = request.targets or {}
    local remove_files = request.files or {}

    assert(
        next(remove_targets) or next(remove_files),
        "Select at least one target or file"
    )

    local original_files = file_owners(old_model)

    for name in pairs(remove_targets) do
        assert(
            model.find_target(old_model, name),
            "Unknown target: " .. name
        )

        assert(
            name ~= old_model.main_target,
            "Cannot remove main executable"
        )
    end

    for path in pairs(remove_files) do
        assert(
            original_files[path],
            "Unknown file: " .. path
        )
    end

    local project = vim.deepcopy(old_model)

    local kept = {}
    local candidates = {}
    local links = {}

    local removed_test = false
    local removed_benchmark = false

    local has_tests = false
    local has_benchmark = false

    local function filter_files(paths)
        local result = {}

        for _, path in ipairs(paths) do
            if remove_files[path] then
                candidates[path] = true
            else
                result[#result + 1] = path
            end
        end

        return result
    end

    for _, target in ipairs(project.targets) do
        if remove_targets[target.name] then
            -- Collect files that may become orphaned.
            for _, path in ipairs(target.sources) do
                candidates[path] = true
            end

            for _, path in ipairs(target.headers) do
                candidates[path] = true
            end

            if target.role == "test" then
                removed_test = true

            elseif target.role == "benchmark" then
                removed_benchmark = true
            end

        else
            target.sources =
                filter_files(target.sources)

            target.headers =
                filter_files(target.headers)

            assert(
                #target.sources > 0,
                "Cannot remove last source of "
                    .. target.name
            )

            local dependencies = {}

            for _, dep in ipairs(
                target.dependencies
            ) do
                if remove_targets[dep] then
                    links[#links + 1] =
                        target.name .. " -> " .. dep
                else
                    dependencies[
                        #dependencies + 1
                    ] = dep
                end
            end

            target.dependencies = dependencies

            if target.role == "test" then
                has_tests = true

            elseif target.role == "benchmark" then
                has_benchmark = true
            end

            kept[#kept + 1] = target
        end
    end

    project.targets = kept

    if removed_test and not has_tests then
        project.features.testing = false
    end

    if removed_benchmark and not has_benchmark then
        project.features.benchmarking = false
    end

    local remaining_files =
        file_owners(project)

    local orphaned = {}
    local shared = {}

    for _, path in ipairs(
        sorted_keys(candidates)
    ) do
        if remaining_files[path] then
            shared[#shared + 1] = path
        else
            orphaned[#orphaned + 1] = path
        end
    end

    table.sort(links)

    model.validate(project)

    return {
        project = project,

        removed_targets = remove_targets,
        target_names = sorted_keys(remove_targets),

        explicit_files = sorted_keys(remove_files),

        orphaned = orphaned,
        shared = shared,
        links = links,

        disable_tests =
            removed_test and not has_tests,

        disable_benchmarks =
            removed_benchmark and not has_benchmark,
    }
end

-- ==========================================
-- Validation and buffer protection
-- ==========================================

local function protected_files(plan, physical)
    local files = {}

    if physical then
        for _, path in ipairs(plan.orphaned) do
            files[path] = true
        end
    end

    return files
end

local function validate_request(
    root, old_model, plan, physical, guard
)
    if guard then
        local allowed, reason = guard(
            protected_files(plan, physical)
        )

        if not allowed then
            return nil, reason
        end
    end

    return tx.check_update(
        root,
        old_model,
        {}
    )
end

local function buffers_to_close(root, paths)
    local wanted = {}
    local buffers = {}

    for _, relative in ipairs(paths) do
        wanted[fs.joinpath(root, relative)] = true
    end

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf)
            and vim.bo[buf].buftype == ""
        then
            local name = api.nvim_buf_get_name(buf)

            local path = uv.fs_realpath(name)
                or fs.normalize(name)

            if wanted[path] then
                assert(
                    not vim.bo[buf].modified,
                    "Save this file first: " .. name
                )

                buffers[#buffers + 1] = buf
            end
        end
    end

    return buffers
end

-- ==========================================
-- Execute removal transaction
-- ==========================================

local function apply(
    root, old_model, plan, physical, guard
)
    if physical then
        return notify("Physical removal is disabled. Exclusive ownership is unknown.",
            vim.log.levels.WARN)
    end
    if busy then
        return notify(
            "Project removal is in progress."
        )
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

    local valid, validation_error =
        validate_request(
            root, old_model, plan,
            physical, guard
        )

    if not valid then
        return notify(
            clean_error(validation_error),
            vim.log.levels.WARN
        )
    end

    local preset =
        context.preset or old_model.default_preset

    local paths = physical
        and plan.orphaned
        or {}

    local permit
    busy = true

    local ok, result, buffers = pcall(function()
        permit = cmake.begin_mutation(root, preset, "Detach from managed configuration")

        assert(validate_request(root, old_model, plan, false, guard))
        local closing =
            buffers_to_close(root, paths)

        if #vim.api.nvim_list_uis()==0 then notify("Validating project removal...") end

        local updated, err = tx.remove(
            root,
            old_model,
            plan.project,
            paths,

            function(project_root)
                return items.probe_configure(
                    project_root,
                    preset, permit
                )
            end,
            permit
        )

        assert(updated, err)

        return updated, closing
    end)

    busy = false

    if not ok then
        return notify(
            clean_error(result),
            vim.log.levels.ERROR
        )
    end

    -- Close only unmodified buffers whose files
    -- were removed from their original paths.
    for _, buf in ipairs(buffers) do
        if api.nvim_buf_is_valid(buf)
            and not vim.bo[buf].modified
        then
            local closed, err = pcall(
                api.nvim_buf_delete,
                buf,
                { force = false }
            )

            if not closed then
                notify(
                    "Could not close removed file buffer:\n"
                        .. tostring(err),
                    vim.log.levels.WARN
                )
            end
        end
    end


    local message = string.format(
        "Removed %d target(s), detached %d file(s).",
        #plan.target_names,
        #plan.orphaned
    )

    if result.recovery then
        message = message
            .. "\nFiles moved: "
            .. result.files_moved
            .. "\nRecovery: "
            .. result.recovery

    else
        message = message
            .. "\nSource files preserved."
    end

    notify(message)

    cmake.refresh_mutation(root, permit, plan.removed_targets)

end

-- ==========================================
-- Display consequences in the selection form before the sole Remove action.
local function consequences(plan)
    local summary = {}

    local function emit(line)
        summary[#summary + 1] = line
    end

    for _, name in ipairs(plan.target_names) do
        emit("Remove target: " .. name)
    end

    for _, path in ipairs(plan.explicit_files) do
        emit("Detach file: " .. path)
    end

    for _, link in ipairs(plan.links) do
        emit("Unlink: " .. link)
    end

    if plan.disable_tests then
        emit("Disable managed testing")
    end

    if plan.disable_benchmarks then
        emit("Disable managed benchmarking")
    end

    for _, path in ipairs(plan.shared) do
        emit("Preserve shared file: " .. path)
    end

    emit("")

    for _, path in ipairs(plan.orphaned) do
        emit("Preserve on disk: " .. path)
    end
    return summary
end

-- ==========================================
-- Remove Item selection dialog
-- ==========================================

function M.open(guard)
    if busy then
        return notify(
            "Project removal is in progress."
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

    local targets,files={},{}
    for _,target in ipairs(project.targets) do
        if target.name~=project.main_target then
            table.insert(targets,{label=target.name.."  ("..target.type..")",value=target.name})
        end
    end
    local owners=file_owners(project)
    for _,path in ipairs(sorted_keys(owners)) do
        table.insert(files,{label=path.."   •   "..table.concat(owners[path],", "),value=path})
    end
    local function make_plan(v)
        return M.plan(project,{targets=v.targets or {},files=v.files or {}})
    end
    dialog.open({
        title="Remove Item",subtitle=project.name.."   •   All source files stay on disk",
        submit_label="Remove",hint="Space Toggle   / Filter   Tab Next",
        fields={
            {type="radio",name="mode",label="Remove from project",default=#targets>0 and "targets" or "files",
                options={{label="Target",value="targets"},{label="File registration",value="files"}}},
            {type="list",name="targets",options=targets,label="Targets",empty="The main target is protected",
                visible=function(v) return v.mode=="targets" end},
            {type="list",name="files",options=files,label="Files and affected targets",
                visible=function(v) return v.mode=="files" end},
        },
        preview=function(values)
            local ok,plan=pcall(make_plan,values)
            if ok then return consequences(plan) end
            return {clean_error(plan)}
        end,
        validate = function(values)
            local planned, plan = pcall(
                make_plan,
                values
            )

            if not planned then
                return clean_error(plan)
            end

            local valid, err =
                validate_request(
                    root,
                    project,
                    plan,
                    false,
                    guard
                )

            if not valid then
                return clean_error(err)
            end

            return nil
        end,

        on_submit = function(values)
            local plan = make_plan(values)

            apply(
                root,
                project,
                plan,
                false,
                guard
            )
        end,
    })
end

return M
