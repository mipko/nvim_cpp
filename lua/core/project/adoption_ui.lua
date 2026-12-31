-- Directory and field editing use the Project Manager dialog. Longer
-- compatibility lists and exact proposed bytes use a paged scratch window.
local M={}
local api,uv=vim.api,vim.uv
local A=require("core.project.adoption")
local engine=require("core.cmake")
local dialog=require("core.project.dialog")
local serial=0

local function manager()
    -- Startup loads core.project. Headless clients may use its init path.
    return package.loaded["core.project"] or require("core.project.init")
end

local function warn(msg) require("core.project.dialog").notify(tostring(msg),vim.log.levels.WARN) end
local function invalidate()
    serial=serial+1
    A.invalidate()
end

local show,close,current=require("core.project.review_pages")(
    "Adopt Existing CMake Project",function() return serial end,invalidate)

local function outcome(status,detail)
    require("core.project.dialog").notify("ProjectExtend • "..status.."\n"..(detail or ""))
    if status=="committed_review_required" then
        return warn("Changes applied. Use ProjectReviewDeclarations before editing generated declarations.")
    elseif status:match("^committed") then
        warn("Source committed. Inspect files and repair evidence, then configure and review via ProjectReviewDeclarations.")
    end
end

local function preview(v,options)
    local p,reason=A.prepare(v.root,v.preset,options)
    if not p then return warn("Ineligible: "..reason) end
    if p.mode=="extension" then
        local request=vim.deepcopy(options)
        return require("core.project.extension_review").open(p,function(fresh)
            if fresh then return preview({root=p.root,preset=p.preset},request) end
            M.review(p.root,p.preset)
        end)
    end
    local lines={p.root.."  /  "..p.mode,p.preset.."   selection retained: "..(p.selection or "none"),
        p.steps,p.rollback,p.coverage,"a  apply changes    q  cancel"}
    if p.context then
        table.insert(lines,"Configuration "..p.context.configuration)
        table.insert(lines,"Existing presets unchanged. No physical ownership. All builds include the new main, if added.")
        if p.soleLaunch then table.insert(lines,"Run with all will launch the new sole executable.") end
        table.insert(lines,"Managed declarations (pending separate review)")
        for _,t in ipairs(p.model.targets) do table.insert(lines,t.name.."   "..t.type) end
        table.insert(lines,"Preserve external targets")
        local names=vim.tbl_keys(p.external)
        table.sort(names)
        vim.list_extend(lines,names)
    end
    for _,e in ipairs(p.files) do
        table.insert(lines,(e.original and (e.path=="CMakeLists.txt" and "APPEND " or "UPDATE ") or "CREATE ")..e.path)
        local text=e.path=="CMakeLists.txt" and p.append or e.content
        vim.list_extend(lines,vim.split(text,"\n",{plain=true}))
    end
    show(lines,{a=function()
        local old=current()
        if old~=current() or old.serial~=serial then return warn("Stale adoption confirmation") end
        close()
        A.decide(p,true,outcome)
    end})
end

function M.review(root,preset)
    invalidate()
    local v,why=A.inspect(root,preset)
    if not v then return warn("Inspection failed: "..why) end
    local tag=serial
    local lines={v.root,(v.name or "?").."   "..v.preset.."   "..(v.context and v.context.configuration or "?"),
        "Manifest "..v.manifest.."    fragment "..(v.fragment and "present" or "absent"),
        v.reason,v.coverage}
    local actions={}
    if v.setup then
        table.insert(lines,"p  preview six generic presets without running CMake")
        actions.p=function() close() preview(v,{mode="setup"}) end
    end
    if v.configure then
        table.insert(lines,"c  configure")
        actions.c=function()
            close()
            local fresh=A.inspect(v.root,v.preset)
            if uv.cwd()~=v.root or not fresh or fresh.identity~=v.identity or not fresh.configure
                or fresh.presetStamp~=v.presetStamp or fresh.listStamp~=v.listStamp then
                return warn("Project changed. Inspect again before configure.")
            end
            local allowed,reason=manager().mutation_ready()
            if not allowed then return warn(reason) end
            engine.refresh_project(v.root,v.preset,nil,nil,function(status,err)
                require("core.project.dialog").notify("Initial configure • "..status.." "..(err or ""))
                if status=="completed" and serial==tag then M.review(v.root,v.preset) end
            end)
        end
    end
    if v.extension or v.recovery then
        local key=v.extension and "e" or "r"
        table.insert(lines,v.extension and "e  extension with a new executable (recovery needs a fragment)"
            or "r  recover whole fragment (extension blocked by existing file)")
        actions[key]=function()
            close()
            dialog.open({title=v.extension and "New managed main" or "Complete recovery model",
                submit_label="Preview only",fields=v.extension and {
                    {type="checkbox",name="soleLaunch",label="Allow new sole Run target if none exists",default=false},
                    {type="input",name="target",label="Unique executable",required=true},
                    {type="select",name="standard",label="Managed C++",default=20,options={
                        {label="17",value=17},{label="20",value=20},{label="23",value=23}}}
                } or {{type="input",name="candidate",label="Project-relative JSON",required=true}},
                on_submit=function(values)
                    if tag~=serial then return warn("Stale adoption form") end
                    serial=serial+1
                    values.mode=v.extension and "extension" or "recovery"
                    preview(v,values)
                end})
        end
    end
    if v.context then
        table.insert(lines,"Observed "..v.generation.name.."   peer contexts "..#v.other)
    end
    for _,x in ipairs(v.targets) do
        local d=x.declaration
        if v.recoverable and v.recoverable[x.identity.name] then
            table.insert(lines,"Fragment origin • requires whole-model verification")
        end
        table.insert(lines,x.identity.name.."  "..x.identity.type.."  "..(d and (d.file.."@"..tostring(d.line)) or "unknown")
            .."   "..#x.details.membership.." registrations")
        for _,s in ipairs(x.details.membership) do
            table.insert(lines,"  "..s.path..(s.generated and " (generated)" or "")
                ..((v.shared[s.path] or 0)>1 and " (shared)" or ""))
        end
        for _,name in ipairs(x.directLibraries) do table.insert(lines,"  links "..name) end
    end
    show(lines,actions)
end

function M.open()
    if vim.w.cpp_dialog then return warn("Finish the active dialog first.") end
    close()
    invalidate()
    local tag=serial
    local ctx=engine.project_context()
    dialog.open({title="Adopt Existing CMake Project",submit_label="Switch and inspect",
        fields={{type="directory",name="root",label="Existing project",required=true,
            default=ctx and ctx.root or uv.cwd()},
            {type="select",name="preset",label="Compatible preset",
                default=ctx and ctx.preset=="gcc-debug" and "gcc-debug" or "clang-debug",
                options={{label="Clang Debug",value="clang-debug"},{label="GCC Debug",value="gcc-debug"}}}},
        on_submit=function(values)
            if tag~=serial then return warn("Stale root selection") end
            local root=uv.fs_realpath(values.root)
            if not root or not uv.fs_lstat(root.."/CMakeLists.txt") then return warn("Select a CMake root") end
            require("core.project.navigation").open(root,function()
                -- This explicit inspection replaces the automatic welcome sheet.
                vim.t.cpp_pending=nil
                vim.t.cpp_assessed=root..":"..require("core.execution").identity(root)
                M.review(root,values.preset)
            end)
        end})
end

function M.setup()
    local function review() require("core.project.integration").open() end
    api.nvim_create_user_command("ProjectExtend",M.open,{force=true})
    api.nvim_create_user_command("ProjectAdopt",review,{force=true})
    if vim.fn.maparg("<leader>jA","n")=="" then
        vim.keymap.set("n","<leader>jA",review,{silent=true,desc="Convert Existing CMake Project"})
    end
    api.nvim_create_autocmd("DirChanged",{group=api.nvim_create_augroup("ProjectAdoption",{clear=true}),
        callback=invalidate})
end

return M
