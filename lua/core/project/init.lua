local M = {}

local api = vim.api
local uv = vim.uv
local fs = vim.fs

local dialog = require("core.project.dialog")
local model = require("core.project.model")
local generator = require("core.project.generator")
local tx = require("core.project.transactions")

local creating = false

local function notify(message, level)
    require("core.project.dialog").notify(message, level or vim.log.levels.INFO, {
        title = "Project Manager",
    })
end

local function clean_error(err)
    return tostring(err):gsub("^.-:%d+: ", "")
end

-- ==========================================
-- Workspace validation
-- ==========================================

local function workspace_ready(wizard)
    if creating then
        return false, "Project creation is in progress."
    end

    if vim.bo.buftype ~= "" then
        return false, "Open a normal editor buffer first."
    end

    local allowed, reason =
        require("core.cmake").can_switch_project()

    if not allowed then
        return false, reason
    end

    if require("core.performance").is_busy() then
        return false, "Performance analysis is running."
    end

    if wizard and (require("core.project.session").active or require("core.execution").root()) then return true end
    -- With no project preserve the original independent-document guard.
    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf)
            and vim.bo[buf].buftype == ""
            and vim.bo[buf].modified
        then
            return false,
                "Save modified files before switching project."
        end
    end

    return true
end

local function default_location()
    local preferred =
        vim.fn.expand("~/projects/cpp")

    local stat = uv.fs_stat(preferred)

    if stat and stat.type == "directory" then
        return preferred
    end

    return uv.os_homedir() or uv.cwd()
end

-- ==========================================
-- Git initialization
-- ==========================================

local function initialize_git(root)
    local ok, result = pcall(function()
        return vim.system({
            "git",
            "init",
        }, {
            cwd = root,
            text = true,
        }):wait(5000)
    end)

    if not ok then
        notify(
            "Project created, but Git initialization failed:\n"
            .. tostring(result),
            vim.log.levels.WARN
        )

        return
    end

    if result.code ~= 0 then
        notify(
            "Project created, but Git initialization failed:\n"
            .. (result.stderr or ""),
            vim.log.levels.WARN
        )

        return
    end

    notify("Git repository initialized.")
end

-- ==========================================
-- Activate the new workspace
-- ==========================================

local function activate_project(root, project, files, switched)
    local source = fs.joinpath(root, "main.cpp")
    local tab=api.nvim_get_current_tabpage()
    vim.t.cpp_creating=root

    if not switched then
        vim.cmd("tcd " .. vim.fn.fnameescape(root))
        vim.cmd("hide edit " .. vim.fn.fnameescape(source))
        local session=require("core.project.session")
        if not session.active then session.begin(root,require("core.execution").identity(root)) end
    end

    local cmake = require("core.cmake")

    notify(
        "Project created: " .. project.name
        .. (#api.nvim_list_uis()==0 and "\nConfiguring "..project.default_preset.."..." or "")
    )

    local baseline=require("core.project.baseline")
    local verification=require("core.project.verification")
    local initial=baseline.inspect(root)
    for _,rel in ipairs({".project.json","CMakeLists.txt","CMakePresets.json","cmake/targets.cmake"}) do
        assert(files[rel]==initial.files[rel],"Generated project changed before activation")
    end
    cmake.use_preset(
        project.default_preset,
        false,
        function(p)
            local ok,why=pcall(function()
                verification.check(p)
                assert(initial.state=="missing" and not initial.revision,"Review the previous baseline with :ProjectSync")
                baseline.publish(initial,p,"create")
            end)
            if not ok then
                p.ready=false
                p.verification={code="initialization",message=type(why)=="table" and why.code or tostring(why)}
                error("Project verification required",0)
            end
            notify(
                project.name
                .. " configured successfully.\n"
                .. "F6: Run | F5: Debug | F8: Test"
            )
        end,
        function(status, err)
            if api.nvim_tabpage_is_valid(tab) then vim.t[tab].cpp_creating=nil end
            if status ~= "completed" then
                local ctx=cmake.project_context()
                if ctx and ctx.root==root and ctx.verification and tab==api.nvim_get_current_tabpage() then
                    return verification.open(ctx,project.default_preset,ctx.verification)
                end
                notify("Project files preserved. Configure " .. status .. ": " .. tostring(err),
                    vim.log.levels.WARN)
            end
        end,
        root, initial
    )
end

-- ==========================================
-- Project creation
-- ==========================================

local function create_project(values)
    local allowed, reason = workspace_ready(true)

    if not allowed then
        return notify(
            reason,
            vim.log.levels.WARN
        )
    end

    local ok, err = pcall(function()
        local project = model.new(values)
        local files, directories = generator.plan(project)
        local root=assert(tx.check_destination(values.location))
        local function create()
            creating=true
            local success,result,why=pcall(tx.create,root,files,directories)
            creating=false
            if not success then error(result,0) end
            assert(result,why)
        end
        local function after(switched)
            if values.git then initialize_git(root) end
            local activated,why=pcall(activate_project,root,project,files,switched)
            if not activated then
                vim.t.cpp_creating=nil
                notify("Project preserved at "..root..". Activation failed: "..tostring(why),vim.log.levels.WARN)
            end
        end
        require("core.project.switch").request({root=root,name=project.name},create,nil,after)
    end)
    if not ok then notify(clean_error(err),vim.log.levels.ERROR) end
end

-- ==========================================
-- Shared project dialog
-- ==========================================

local function destination(v)
    if not v.create then return v.location end
    return fs.joinpath(v.location,v.folder~="" and v.folder or v.name)
end

local function open_dialog(demo)
    dialog.open({
        title = demo
            and "Project Dialog Demo"
            or "New C++ Project",

        hint = "e Edit   b Browse   Tab Next   Esc Cancel",

        width = 78,

        submit_label = "Create Project",

        fields = {
            {
                type = "input",
                name = "name",
                label = "Project name",
                default = "MyProject",
                required = true,
            },

            {
                type = "directory",
                name = "location",
                label = "Parent directory",
                default = default_location(),
                required = true,

                selected = function(v,created) if created then v.create=false end end,
                new_directory_default = function(values)
                    return values.name
                end,
            },

            {type="checkbox",name="create",label="Create project directory",default=true},
            {type="input",name="folder",label="Folder name",placeholder=function(v) return v.name end,
                visible=function(v) return v.create end},
            {
                type = "radio",
                name = "standard",
                label = "C++ standard",
                default = 23,

                options = {
                    { label = "C++17", value = 17 },
                    { label = "C++20", value = 20 },
                    { label = "C++23", value = 23 },
                    { label = "C++26", value = 26 },
                },
            },

            {
                type = "select",
                name = "compiler",
                label = "Default compiler",
                default = "clang",

                options = {
                    { label = "Clang", value = "clang" },
                    { label = "GCC", value = "gcc" },
                },
            },

            {
                type = "checkbox",
                name = "tests", group="Project features",
                label = "Enable Google Test",
                default = true,
            },

            {
                type = "checkbox",
                name = "benchmarks",
                label = "Enable Google Benchmark",
                default = false,
            },

            {
                type = "checkbox",
                name = "git",
                label = "Initialize Git repository",
                default = true,
            },
        },

        preview_hl="IdeOk",
        preview=function(v) return {"Destination     "..destination(v)} end,
        validate = function(values)
            if values.create and (values.folder:find("[/%c]") or values.folder=="." or values.folder=="..") then
                return "Use a single folder name"
            end
            values.location=destination(values)
            -- Validate the complete project model.
            local ok, result =
                pcall(model.new, values)

            if not ok then
                return clean_error(result)
            end

            if demo then
                return nil
            end

            -- Validate the destination without creating files.
            local root, err =
                tx.check_destination(values.location)

            if not root then
                if err:find(
                    "Project directory is not empty",
                    1, true
                ) then
                    return "Select an empty or new project folder."
                end

                return clean_error(err)
            end

            return nil
        end,

        on_submit = function(values)
            if demo then
                notify(vim.inspect(values))
            else
                create_project(values)
            end
        end,
    })
end

-- ==========================================
-- Public commands
-- ==========================================

function M.demo()
    open_dialog(true)
end

function M.new()
    local allowed, reason = workspace_ready(true)

    if not allowed then
        return notify(
            reason,
            vim.log.levels.WARN
        )
    end

    open_dialog(false)
end
-- ==========================================
-- Project mutation guard
-- ==========================================

local function canonical_path(path)
    path = fs.normalize(path)

    local resolved = uv.fs_realpath(path)

    if resolved then
        return resolved
    end

    -- Resolve existing ancestors even if
    -- the destination file does not exist yet.
    local parent = fs.dirname(path)

    if not parent or parent == path then
        return path
    end

    return fs.joinpath(
        canonical_path(parent),
        fs.basename(path)
    )
end

M.workspace_ready = workspace_ready

local function project_mutation_ready(new_files)
    if creating then
        return false, "Project creation is in progress."
    end

    local cmake = require("core.cmake")

    local allowed, reason =
        cmake.can_switch_project()

    if not allowed then
        return false, reason
    end

    if require("core.performance").is_busy() then
        return false, "Performance analysis is running."
    end

    local context = cmake.project_context()

    if not context then
        return false, "No active CMake project."
    end

    local root = canonical_path(context.root)

    if require("core.project.ownership").unmanaged(root) then
        return false, "Read-only unmanaged mode. Use ProjectReviewDeclarations to leave."
    end

    local protected = {
        [fs.joinpath(root, ".project.json")] = true,

        [fs.joinpath(root, "CMakePresets.json")] = true,

        [fs.joinpath(root, "CMakeUserPresets.json")] = true,

        [fs.joinpath(root, "cmake/targets.cmake")] = true,
    }

    -- Compare lexical paths too. A linked preset may resolve outside the root.
    protected[fs.joinpath(root, "CMakeLists.txt")] = true
    for _, path in ipairs(vim.tbl_keys(protected)) do
        protected[canonical_path(path)] = true
    end

    -- Protect files that the transaction intends
    -- to create.
    for relative in pairs(new_files or {}) do
        protected[
            canonical_path(fs.joinpath(root, relative))
        ] = true
    end

    for _, buf in ipairs(api.nvim_list_bufs()) do
        if api.nvim_buf_is_loaded(buf)
            and vim.bo[buf].buftype == ""
            and vim.bo[buf].modified
        then
            local name = api.nvim_buf_get_name(buf)

            if name ~= "" then
                local path = canonical_path(name)

                for _, candidate in ipairs({ path, fs.normalize(name) }) do
                    local basename = fs.basename(candidate)
                    local is_cmake = basename == "CMakeLists.txt" or basename:match("%.cmake$")
                    if protected[candidate] or (is_cmake and vim.startswith(candidate, root .. "/")) then
                        return false, "Save this file first: " .. basename
                    end
                end
            end
        end
    end

    return true
end

M.mutation_ready = project_mutation_ready

function M.add()
    local allowed, reason =
        project_mutation_ready()

    if not allowed then
        return notify(
            reason,
            vim.log.levels.WARN
        )
    end

    require("core.project.items").open(
        project_mutation_ready
    )
end

function M.remove()
    local allowed, reason =
        project_mutation_ready()

    if not allowed then
        return notify(
            reason,
            vim.log.levels.WARN
        )
    end

    require("core.project.remove").open(
        project_mutation_ready
    )
end

-- ==========================================
-- Entire project import
-- ==========================================

function M.import_entire()
    local allowed, reason = workspace_ready(true)

    if not allowed then
        return notify(
            reason,
            vim.log.levels.WARN
        )
    end

    require("core.project.whole_project").open({
        source = default_location(),

        guard = function() return workspace_ready(true) end,

        initialize_git = initialize_git,
    })
end

-- ==========================================
-- Existing file import
-- ==========================================

function M.import_files()
    local allowed, reason =
        project_mutation_ready()

    if not allowed then
        return notify(
            reason,
            vim.log.levels.WARN
        )
    end

    require("core.project.import").open(
        project_mutation_ready
    )
end

-- ==========================================
-- Import operation selector
-- ==========================================

function M.import()
    local cmake = require("core.cmake")

    local context = cmake.project_context()

    -- No active project: allow direct import
    -- into an empty workspace.
    if not context then
        return M.import_entire()
    end

    return M.import_files()
end

function M.setup()
    require("core.project.synchronization").setup()
    require("core.project.adoption_ui").setup()
    require("core.project.subproject_ui").setup()
    require("core.project.navigation").setup()
    require("core.project.journal").setup()
    api.nvim_create_user_command(
        "ProjectImportEntire",
        M.import_entire,
        {}
    )

    api.nvim_create_user_command(
        "ProjectImportFiles",
        M.import_files,
        {}
    )

    vim.keymap.set(
        "n",
        "<leader>jI",
        M.import_entire,
        {
            silent = true,
            desc = "Import entire CMake project",
        }
    )

    api.nvim_create_user_command(
    "ProjectImport",
    M.import,
    {}
    )

    vim.keymap.set(
        "n",
        "<leader>ji",
        M.import,
        {
            silent = true,
            desc = "Import existing files or directories",
        }
    )


    api.nvim_create_user_command(
    "ProjectRemove",
    M.remove,
    {}
    )

    vim.keymap.set(
        "n",
        "<leader>jr",
        M.remove,
        {
            silent = true,
            desc = "Remove from project",
        }
    )

    local function contextual_add()
        local ok,why=pcall(require("core.project.structure").add)
        if not ok then notify(why,vim.log.levels.WARN) end
    end
    api.nvim_create_user_command(
        "ProjectAdd",
        contextual_add,
        {}
    )

    vim.keymap.set(
        "n",
        "<leader>ja",
        contextual_add,
        {
            silent = true,
            desc = "Add item to project",
        }
    )

    api.nvim_create_user_command(
        "ProjectDialogDemo",
        M.demo,
        {}
    )

    api.nvim_create_user_command(
        "ProjectNew",
        M.new,
        {}
    )

    vim.keymap.set(
        "n",
        "<leader>jd",
        M.demo,
        {
            silent = true,
            desc = "Project dialog demonstration",
        }
    )

    vim.keymap.set(
        "n",
        "<leader>jn",
        M.new,
        {
            silent = true,
            desc = "Create new C++ project",
        }
    )
end

return M
