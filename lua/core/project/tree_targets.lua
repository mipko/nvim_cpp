-- A target shown by CMake can be inspected without a mutation permit.
-- Only a fresh whole-fragment check can enable registration in this view.
local M={}
local api=vim.api
local V=require("core.project.navigation_model")
local IO=require("core.project.observation_io")
local O=require("core.project.ownership")
local sheet=require("core.project.sheet")
local fit=require("core.project.surface").fit
local ui=require("core.project.dialog")
local types={EXECUTABLE="Executable",STATIC_LIBRARY="Static library",SHARED_LIBRARY="Shared library",
    INTERFACE_LIBRARY="Interface",OBJECT_LIBRARY="Object library",UTILITY="Utility"}
local function authorized(c)
    local p,r=c.ctx,c.view.record
    assert(c.m and not c.reason,c.reason or "External project")
    assert(p.ready and r and not c.view.invalid and not p.invalid_selection and p.observation_storage=="recorded",
        "Configure with F4 to verify this selection.")
    assert(not p.variant and not p.tree and p.dir==c.root.."/build/"..p.preset,
        "Choose the original managed preset in F4.")
    require("core.project.configuration").managed(c.root,p.preset)
    O.verify(r.context)
end

local function location(c,t)
    if not t.backtrace then return end
    local ok,d=pcall(require("core.project.reconciliation_model").declaration,t,t.backtrace)
    if not ok or not d or not d.line or d.line<1 then return end
    local path=d.file:sub(1,1)=="/" and d.file or c.root.."/"..d.file
    local input=c.view.record.latest.inputs.files[path]
    if not input or input.scope~="workspace" or not input.digest or not IO.inside(c.root,path)
        or not (vim.fs.basename(path)=="CMakeLists.txt" or path:match("%.cmake$")) then return end
    local id=V.regular(path)
    if id and not IO.inside(c.view.record.context.build_dir,path) then return {path=path,id=id,line=d.line,digest=input.digest} end
end

function M.inspect(c)
    local r=c.view.record
    local managed={}
    for _,m in ipairs(c.m and c.m.targets or {}) do managed[m.name]=m end
    local native=c.m and require("core.project.baseline").native(c.root)
    local ok,why=pcall(authorized,c)
    c.targets,c.eligible={},{}
    if not ok and c.m then
        c.blocked=type(why)=="string" and why:gsub("^.-%.lua:%d+: ","") or "Review with ProjectReviewDeclarations."
        if not c.reason and not c.ctx.variant and not c.ctx.ready and native then
            local preset=c.ctx.preset or c.m.default_preset
            c.retry=require("core.project.verification").problem(c.ctx,preset)
                or {code="initialization",message="Verify this configuration before registration."}
        end
    end
    local function add(t,observed)
        local m=managed[t.name]
        local enabled=observed and ok and m~=nil and not t.imported and not t.abstract
        local kind=types[t.type] or t.type
        local status=enabled and "IDE managed" or m and "Needs verification"
            or (t.imported or t.abstract or t.isGeneratorProvided) and "Unavailable" or "External CMake"
        local path=observed and t.paths.source or t.directory or "Unknown"
        local row={name=t.name,kind=kind,type=m and m.type or t.type,path=path,status=status,enabled=enabled,
            declaration=observed and location(c,t),reason=m and (c.blocked or "Verify the managed declaration.")
                or status=="Unavailable" and "Imported or auxiliary target. Choose a managed target."
                or "External CMake controls registration. Choose a managed target."}
        c.targets[#c.targets+1]=row
        if enabled then c.eligible[#c.eligible+1]=row end
        if not m and not native then c.mixed=true end
    end
    local seen={}
    if r then
        for _,list in ipairs({r.latest.graph.targets,r.latest.graph.abstractTargets}) do
            for _,t in ipairs(list) do add(t,true) seen[t.name]=true end
        end
    end
    for _,m in ipairs(c.m and c.m.targets or {}) do
        if not seen[m.name] then add(m,false) end
    end
    local function order(a,b)
        if a.enabled~=b.enabled then return a.enabled end
        return a.name<b.name
    end
    table.sort(c.targets,order)
    table.sort(c.eligible,order)
    if not c.m and r and c.ctx.ready and not c.ctx.variant and not c.ctx.tree
        and (c.ctx.preset=="gcc-debug" or c.ctx.preset=="clang-debug") and vim.uv.cwd()==c.root then
        local v=require("core.project.adoption").inspect(c.root,c.ctx.preset)
        c.extension=v and v.extension and v.generation and v.generation.name==c.ctx.last_generation
    end
end

function M.choose(c,selected,done)
    ui.select(c.targets,{prompt="Choose CMake Target",tree=true,registration=true,active=selected,
        subtitle="Only verified, editable targets can receive registrations.",
        format_item=function(t) return t.name.." "..t.kind.." "..t.status end,
        preview=function(t)
            return t.name.."   "..t.path,t.enabled and "Enter selects this target without writing." or t.reason
        end},done)
end

local function open(c,t)
    c.check()
    assert(V.current(c.view),"Target information changed. Refresh with F4.")
    local d=t.declaration
    local bytes=IO.read(c.root,d.path,2097152)
    assert(bytes and vim.fn.sha256(bytes)==d.digest,"Declaration changed. Refresh with F4.")
    local b=vim.fn.bufnr(d.path)
    assert(b<0 or not vim.bo[b].modified,"Review your unsaved CMake edits first.")
    api.nvim_set_current_win(require("core.workspace").ensure_source())
    require("core.project.navigation").edit(d.path,d.id)
    api.nvim_win_set_cursor(0,{d.line,0})
end

function M.review(c)
    local index=1
    sheet.open({title="CMake Target Management",width=86,focus=#c.targets>0 and "targets" or "back",
        cancel=c.back,move=function(d,delta)
            if #c.targets==0 then return end
            index=(index-1+delta)%#c.targets+1
            d.focus="targets"
        end,draw=function(d)
            local t=c.targets[index]
            d:line("Project: "..vim.fs.basename(c.root).."  |  Configuration: "..(c.ctx.preset or "None")..
                (c.ctx.configuration and " "..c.ctx.configuration or ""),"IdeAccent")
            d:gap()
            if t then
                local function columns(name,kind,status)
                    return fit(name,d.w-42,true).."  "..fit(kind,14,true).."  "..status
                end
                d:line(columns("Target","Type","Registration control"),"IdeLabel")
                local function first()
                    d.focus=t.declaration and "open" or c.extension and "extend" or "back"
                    d.render()
                end
                d:control("targets",first)
                local limit=d.compact and 3 or 8
                local start=math.max(1,math.min(index-1,#c.targets-limit+1))
                for i=start,math.min(start+limit-1,#c.targets) do
                    local row=c.targets[i]
                    d:line(columns(row.name,row.kind,row.status),
                        i==index and "IdeStrong" or "IdeLabel",d.focus=="targets" and i==index)
                end
                d:line(("%d/%d  %s   |   Source directory: %s"):format(index,#c.targets,t.name,t.path),"IdeLabel")
                d:gap()
                d:line(t.enabled and "Choose this managed target when registering files."
                    or t.status=="External CMake" and "The IDE cannot safely edit this target's existing declaration."
                    or t.reason,t.enabled and "IdeOk" or "IdeWarn")
            else d:line("No verified targets here. Use F4 to configure and refresh.","IdeWarn") end
            d:gap() d:line("Available actions","IdeAccent") d:gap()
            if t and t.declaration then
                d:line("Open CMake declaration...","IdeStrong",d.focus=="open")
                d:line("    Inspect the original file at line "..t.declaration.line..".","IdeLabel")
                d:control("open",function() d:close(function() open(c,t) end) end)
            end
            if c.extension then
                d:line("Review adding a managed target...","IdeStrong",d.focus=="extend")
                d:line("    Review a new executable and the CMake hook separately.","IdeLabel")
                d:control("extend",function() d:close(function()
                    c.check()
                    require("core.project.adoption_ui").review(c.root,c.ctx.preset)
                end) end)
            elseif not c.m then
                d:line("This configuration cannot be extended here. Use files only or edit CMake manually.","IdeLabel")
            elseif c.blocked then
                d:line("Review the configuration and generated scope with ProjectReviewDeclarations.","IdeLabel")
            end
            d:line("Return to Add Project Item","IdeStrong",d.focus=="back")
            d:control("back",function() d:close(c.back) end)
            d:gap() d:line("Existing targets will not be silently rewritten.","IdeOk")
            d.hint="Tab Move   Up/Down Target   Enter Select   Esc Back"
        end})
end
return M
