local M={}
local api,uv=vim.api,vim.uv
local S=require("core.project.subprojects")
local dialog=require("core.project.dialog")
local engine=require("core.cmake")
local serial=0
local function invalidate()
    serial=serial+1
    S.invalidate()
end
local show,close,current=require("core.project.review_pages")(
    "Manage CMake Subprojects",function() return serial end,invalidate)
local function warn(text) require("core.project.dialog").notify(text,vim.log.levels.WARN) end

local function describe(lines,v)
    local c=v.context
    local function add(s) table.insert(lines,s) end
    add(v.name.."   "..c.root)
    add(c.preset.." / "..c.configuration.."   "..c.generator.."   "..v.tool.compiler.."   "..c.build_dir)
    add("Partial project view ("..#v.coverage.." gaps)")
    add("Aliases, tests, installation, cache effects and conditions may be hidden. Child options are preserved.")
    for _,h in ipairs(v.hierarchy) do add("Project / directory  "..h) end
    for _,x in ipairs(v.targets) do
        local d=x.declaration
        add(x.identity.name.."  "..x.identity.type.."   "..(d and (d.file.."@"..tostring(d.line)) or "unknown")
            ..(x.identity.imported and " imported" or "")..(x.identity.abstract and " abstract" or ""))
        for _,path in ipairs(v.includes[x.identity.name] or {}) do add("    include "..path) end
        for _,item in ipairs(x.details.membership) do
            add("    "..item.path..(item.generated and " (generated)" or ""))
        end
        for _,kind in ipairs(vim.fn.sort(vim.tbl_keys(x.relations))) do
            for _,name in ipairs(x.relations[kind]) do add("    "..kind.." → "..name) end
        end
    end
end

local function outcome(status,detail)
    if status=="completed" or status=="detached" or status=="committed_review_required" then
        return dialog.notify("Changes applied. Child files preserved.")
    end
    if status:match("^committed") or status=="recovery_required" then
        return warn("Source changes retained. Check ProjectRecover. "..(detail or ""))
    end
    warn(detail or "Could not update the subproject")
end

function M.preview(p)
    local action=p.mode=="detach" and "Detach and remove listed links only" or "Integrate"
    local lines={action.."   "..p.mode.."    a apply    q cancel","Parent  "..p.root.."  "..p.preset,
        "Child  "..p.source,"Location  "..p.path.." → "..p.entry.binary,
        "Parent probe + refresh can execute child code. No sandbox. Other configurations remain unverified.",
        "Single parent journal. Inspect ProjectRecover on interruption. Committed edits survive refresh failure.",
        "Child declarations remain external. Detach retains every child file."}
    for _,link in ipairs(p.entry.links) do
        table.insert(lines,action.."   "..link.parent.." PRIVATE "..link.library)
    end
    for _,e in ipairs(p.files) do
        table.insert(lines,(e.original and "Modify " or "Create ")..e.path)
        local content=e.content
        if e.path=="CMakeLists.txt" then
            table.insert(lines,"Exact suffix "..vim.json.encode(p.hook))
            content=p.hook
        end
        vim.list_extend(lines,vim.split(content,"\n",{plain=true}))
    end
    if p.mode=="copy" then
        local inv=p.inventory
        table.insert(lines,"Copy "..#inv.files.." files, "..inv.bytes.." bytes, skipped "..inv.skipped)
        table.insert(lines,"512 entries / 128 MiB total / 32 MiB each. Mask modes. No Git, builds, private presets or IDE cache.")
        for _,d in ipairs(inv.directories) do table.insert(lines,"Create directory "..p.path.."/"..d) end
        for _,f in ipairs(inv.files) do table.insert(lines,"Create "..p.path.."/"..f) end
    end
    describe(lines,p.parent)
    if p.child then describe(lines,p.child) end
    show(lines,{a=function()
        local old=current()
        if old~=current() or old.serial~=serial then return warn("Expired confirmation") end
        close()
        S.decide(p,true,outcome)
    end})
end

function M.open(source,mode)
    if dialog.active() then return end
    close()
    invalidate()
    local ctx=engine.project_context()
    if not ctx or not ctx.ready or uv.cwd()~=ctx.root then return warn("Configure the parent project with F4 first.") end
    local parent,err=S.inspect(ctx.root,ctx.preset,true)
    if not parent then return warn(err..". Check the parent configuration with F4.") end
    local tag,tab,root=serial,api.nvim_get_current_tabpage(),ctx.root
    local function valid() return tag==serial and tab==api.nvim_get_current_tabpage() and uv.cwd()==root end
    local modes={{label="Copy project",value="copy"},{label="Register nested project",value="nested"}}
    local entries,links={},{}
    for _,entry in ipairs(parent.registry and parent.registry.children or {}) do
        table.insert(entries,entry.path)
        links[entry.path]=entry.links
    end
    if #entries>0 then table.insert(modes,{label="Detach",value="detach"}) end
    local function adding(v) return v.mode~="detach" end
    local function linking(v) return adding(v) and v.link and parent.canLink end
    local child,presets,libraries,plan=nil,{},{},nil
    local function inspect(v,name)
        if name and name~="source" and name~="childPreset" and name~="mode" then return end
        child,presets,libraries=nil,{},{}
        if not adding(v) or v.source=="" then return end
        local ok,list=pcall(require("core.project.configuration").choices,v.source)
        if not ok then return end
        presets=list
        if not vim.tbl_contains(list,v.childPreset) then v.childPreset=list[1] or "" end
        child=S.inspect(v.source,v.childPreset)
        libraries=child and child.linkChoices or {}
        if not vim.tbl_contains(libraries,v.library) then v.library=libraries[1] or "" end
    end
    local function options(v)
        if not adding(v) then return {mode="detach",path=v.entry,removeLinks=true} end
        local opts={mode=v.mode,source=v.source,path=v.path,childPreset=v.childPreset,links={}}
        if v.mode=="nested" then
            if not vim.startswith(v.source,root.."/") then return nil,"Select a nested project inside "..parent.name end
            opts.path=v.source:sub(#root+2)
        end
        if linking(v) then
            if not vim.tbl_contains(libraries,v.library) then return nil,"Choose a standalone static library" end
            table.insert(opts.links,{parent=v.parent,library=v.library})
            for _,pair in ipairs(vim.split(v.pairs or "",",",{trimempty=true})) do
                local host,lib=vim.trim(pair):match("^([%w_-]+)=([%w_-]+)$")
                if not vim.tbl_contains(parent.linkChoices,host) or not vim.tbl_contains(libraries,lib) then
                    return nil,"Use an eligible executable=library pair"
                end
                table.insert(opts.links,{parent=host,library=lib})
            end
        end
        return opts
    end
    dialog.open({
        title="CMake Subprojects",subtitle=parent.name.."   •   "..ctx.preset,on_change=inspect,
        submit_label=function(v) return adding(v) and "Add Subproject" or "Detach" end,
        hint="e Edit   b Browse   Tab Next   Esc Cancel",
        fields={
            {type="radio",name="mode",label="Action",options=modes,default=mode or "copy"},
            {type="directory",name="source",label="Source project",visible=adding,default=source,required=true},
            {type="select",name="childPreset",label="Child preset",visible=adding,default=ctx.preset,
                options=function() return presets end},
            {type="input",name="path",label="Folder inside parent",required=true,
                visible=function(v) return v.mode=="copy" end},
            {type="checkbox",name="link",label="Link a child library",
                visible=function(v) return adding(v) and parent.canLink and #parent.linkChoices>0 end},
            {type="select",name="parent",label="Parent executable",visible=linking,options=parent.linkChoices},
            {type="select",name="library",label="Child library",visible=linking,options=function() return libraries end},
            {type="input",name="pairs",label="Additional links",visible=linking,placeholder="Optional executable=library pairs"},
            {type="select",name="entry",label="Subproject",visible=function(v) return not adding(v) end,options=entries},
        },
        preview=function(v)
            if adding(v) and not child then return {"Choose a project configured separately with F4."} end
            local opts,why=options(v)
            if not opts then return {why} end
            local result={adding(v) and (child.name.."   →   "..opts.path.."   •   "..#child.targets..(#child.targets==1 and " target" or " targets"))
                or "Detach "..opts.path..". All child files stay on disk."}
            for _,link in ipairs(opts.links or links[opts.path]) do
                table.insert(result,(adding(v) and "Link " or "Unlink ")..link.parent.."   →   "..link.library)
            end
            return result
        end,
        validate=function(v)
            if not valid() then return "Parent changed. Reopen Subprojects." end
            if adding(v) and not child then return "Configure the selected child preset separately with F4." end
            local opts,why=options(v)
            if not opts then return why end
            plan,why=S.prepare(opts)
            if not plan then return why end
        end,
        on_cancel=invalidate,
        on_submit=function()
            if not valid() or not plan then return warn("Stale form. Reopen Subprojects.") end
            serial=serial+1
            S.decide(plan,true,outcome)
        end,
    })
end

function M.setup()
    if vim.fn.exists(":ProjectSubprojects")==0 then api.nvim_create_user_command("ProjectSubprojects",function() M.open() end,{}) end
    if vim.fn.maparg("<leader>jS","n")=="" then
        vim.keymap.set("n","<leader>jS",M.open,{silent=true,desc="Manage CMake Subprojects"})
    end
    api.nvim_create_autocmd("DirChanged",{group=api.nvim_create_augroup("ProjectSubprojects",{clear=true}),
        callback=invalidate})
end
return M
