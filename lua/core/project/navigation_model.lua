-- Navigation consumes verified disk observations without promoting them.
local M={}
local uv=vim.uv
local IO=require("core.project.observation_io")
local E=require("core.execution")
local config=require("core.project.configuration")
local S=require("core.project.snapshot")
local C=require("core.project.change_detection")
local G=require("core.project.subproject_registry")
local O=require("core.project.ownership")
local J=require("core.project.journal")

local headers={h=true,hh=true,hpp=true,hxx=true,H=true,inl=true}
local sources={c=true,cc=true,cpp=true,cxx=true,C=true,cu=true}
function M.kind(path)
    local ext=path:match("%.([^./]+)$")
    return headers[ext] and "header" or sources[ext] and "source" or nil
end

function M.regular(path)
    if type(path)~="string" or #path>4096 or path:find("%c") or path:sub(1,1)~="/"
        or path~=vim.fs.normalize(path,{expand_env=false}) or uv.fs_realpath(path)~=path then return end
    local s=uv.fs_lstat(path)
    if s and s.type=="file" and s.nlink==1 then return IO.identity(s) end
end

local function exists(path)
    local s,err,code=uv.fs_lstat(path)
    assert(s or code=="ENOENT",err)
    return s~=nil
end

local function registration(root)
    for parent in vim.fs.parents(root) do
        if exists(parent.."/CMakeLists.txt") then
            local ok,reg=pcall(G.read,parent)
            for _,e in ipairs(ok and reg and reg.children or {}) do
                if parent.."/"..e.path==root then return parent,"registered" end
            end
            return parent,"nested"
        end
    end
end

function M.describe(root)
    local id=E.identity(root)
    assert(id and root~="/" and not root:find("%c"),"Select a canonical project directory")
    local file=root.."/CMakeLists.txt"
    local stamp=M.regular(file)
    assert(stamp,"Select the project root itself with a regular CMakeLists.txt")
    local v={root=root,identity=id,entry=stamp,kind="Standard",name=vim.fs.basename(root)}
    v.parent,v.nested=registration(root)
    local manifest=root.."/.project.json"
    local present=exists(manifest)
    if present then v.external=require("core.project.metadata").external(IO.read(root,manifest,2097152)) end
    if present and not v.external then
        local ok,m=pcall(require("core.project.model").load,root)
        assert(ok,"Invalid or unsafe managed metadata. Preserve .project.json and review manually.")
        v.manifest=m
        v.name=m.name
        v.kind="Managed"
        if exists(root.."/cmake/ide-review-required") then
            v.kind=exists(root.."/cmake/ide-extension.cmake") and "Adopted extension" or "Recovered scope"
        end
        local generated=require("core.project.generator").targets(m)
        v.incomplete=IO.read(root,root.."/cmake/targets.cmake",2097152)~=generated
    end
    local ok,pending=pcall(J.pending,root)
    v.recovery=not ok or pending
    v.presets=exists(root.."/CMakePresets.json")
    return v
end

function M.root()
    local root=vim.fs.root(vim.fn.getcwd(),"CMakeLists.txt")
    root=root and uv.fs_realpath(root)
    assert(root,"No CMake project at the current location")
    assert(require("core.project.session").allows(root),"Return to the active project first")
    local opened=vim.t.cpp_open_root
    assert(not opened or opened.path~=vim.fn.getcwd() or root==opened.path,"Opened project root unavailable")
    assert(not opened or opened.path~=root or opened.identity==E.identity(root),"Opened project directory replaced")
    return root
end

-- No attachment to the engine for an inactive child.
local function preferences(root)
    local p={root=root,identity=E.identity(root)}
    local ok=pcall(config.load,p)
    if ok then return {preset=p.preset,target=p.target,launch=p.launch} end
    return {invalid_selection=true}
end

function M.context(root,verify)
    return require("core.cmake").navigation_context(root,verify) or {}
end

local function supports(root,preset)
    if preset then return pcall(config.preset,root,preset,false) end
    local ok,any=pcall(config.supported,root)
    return ok and any
end

local function observation(v,ctx)
    v.selection=ctx
    v.state="unknown"
    if not v.presets and not ctx.preset then v.state="no presets" return end
    local ok,cfg=true,{}
    if not ctx.tree then ok,cfg=supports(v.root,ctx.preset) end
    if not ok then v.state="unsupported presets" return end
    if ctx.invalid_selection then v.state="invalid selection" return end
    if not ctx.preset then return end
    local requested={root=v.root,preset=ctx.preset,configuration=ctx.configuration,build_dir=ctx.dir or v.root.."/build/"..ctx.preset}
    local r,why=S.find(requested)
    if not r then
        v.state=why.code=="missing" and "unknown" or "stale or unavailable"
        return
    end
    local c=r.context
    v.configuration=c.configuration
    if not c.multi and (cfg.configuration and cfg.configuration~=c.configuration) then
        v.state="unsupported configuration"
        return
    end
    local report=C.check(c,r.latest)
    if not report or report.build or ctx.discovery=="stale" or
        (ctx.ready and (ctx.last_generation~=r.latest.index.name or ctx.observation_storage~="recorded")) then
        v.state="stale"
        return
    end
    v.record=r
    v.metadataChanged=report.managed
    v.state=ctx.ready and "ready" or "verified observation / not ready"
    local graph=r.latest.graph
    if graph.projects[1] then v.name=graph.projects[1].name end
    local target,launch=not ctx.target or ctx.target=="all",not ctx.launch
    for _,t in ipairs(graph.targets) do
        if t.name==ctx.target then target=true end
        if t.name==ctx.launch and t.type=="EXECUTABLE" then launch=true end
    end
    if not (target and launch) then v.state="invalid selection" v.invalid=true end
end

function M.summary(v,ctx)
    observation(v,ctx)
    v.authority=v.manifest and "review required" or "External"
    if not v.manifest and not v.record then v.name=v.name.." (directory)" end
    return v
end

function M.label(v)
    local ctx=v.selection
    return v.kind..(v.nested and " / "..v.nested or "").." • "..v.name
        ..(v.incomplete and " • incomplete fragment" or "")
        .." • "..(ctx.preset or "no active preset").." / "..(v.configuration or "?").." • "..v.state
        ..(v.recovery and " • ProjectRecover" or "")
end

local function child(root,rel,registered)
    local path=root.."/"..rel
    local item={root=path,rel=rel,registered=registered}
    if not IO.inside(root,path) or vim.fs.normalize(path,{expand_env=false})~=path
        or not E.identity(path) then item.label="unsafe or missing root" return item end
    local ok,val=pcall(function()
        return M.summary(M.describe(path),preferences(path))
    end)
    if ok then
        item.identity,item.entry=val.identity,val.entry
        if val.record and not val.invalid then
            val.state="verified observation / standalone session unknown"
        end
        item.label=M.label(val)
    else item.label="standalone evidence unavailable" end
    return item
end

local function children(v)
    local known={}
    local function add(path,entry)
        if known[path] or path=="." then return end
        if #v.children>=64 then v.childLimit=true return end
        known[path]=true
        v.children[#v.children+1]=child(v.root,path,entry)
    end
    local ok,reg=pcall(G.read,v.root)
    if not ok then v.registryIssue="Invalid or incomplete subproject registry" end
    if ok and reg then
        v.registry=reg
        v.proven=v.record and pcall(G.proof,reg,v.record.context,v.record.latest) or false
        for _,entry in ipairs(reg.children) do add(entry.path,entry) end
    end
    if v.record then
        local g=v.record.latest.graph
        for _,project in ipairs(g.projects) do
            local d=g.directories[project.directoryIndexes[1]+1]
            if d and d.source~="." and not d.source:match("^/") then add(d.source) end
        end
    end
end

local function member(v,row,path,generated,origin)
    local f=v.files[path]
    if not f then
        f={path=path,kind=M.kind(path),observed={},declared={},external=not IO.inside(v.root,path)}
        v.files[path]=f
    end
    if generated or (v.record and IO.inside(v.record.context.build_dir,path)) then f.generated=true end
    local key=origin=="observed" and "observed" or "declared"
    f[key][row.name]=true
    row.files[#row.files+1]=f
    v.memberships=v.memberships+1
end

local function index(v,full)
    local record=v.record
    local classifications
    if v.manifest and record and full and not (v.recovery or v.metadataChanged or v.incomplete or v.invalid) then
        local ok,verified,status=pcall(O.navigation,record)
        if ok then classifications=verified v.authority=status
        else v.authority="Unknown • review required" end
    end
    local managed={}
    for _,m in ipairs(v.manifest and v.manifest.targets or {}) do managed[m.name]=m end
    local function row(t,scope)
        local r={name=t.name,type=t.type,scope=scope,files={},edges={}}
        v.targets[#v.targets+1]=r
        return r
    end
    if record then
        local graph=record.latest.graph
        local ids={}
        for _,list in ipairs({graph.targets,graph.abstractTargets}) do
            for _,t in ipairs(list) do ids[t.id]=t.name end
        end
        for _,list in ipairs({graph.targets,graph.abstractTargets}) do
            for _,t in ipairs(list) do
                local proof=classifications and classifications[t.name]
                local scope=proof and proof.state or (managed[t.name] and "Unreviewed" or "External")
                local r=row(t,scope)
                r.directory=t.paths.source
                r.project=graph.projects[t.projectIndex+1].name
                r.imported=t.imported
                r.role=managed[t.name] and managed[t.name].role
                for _,set in ipairs({t.sources,t.interfaceSources}) do
                    for _,s in ipairs(set) do member(v,r,s.absolutePath,s.generated,"observed") end
                end
                for _,kind in ipairs({"dependencies","linkLibraries","interfaceLinkLibraries","compileDependencies",
                    "interfaceCompileDependencies","objectDependencies","orderDependencies"}) do
                    for _,e in ipairs(t[kind] or {}) do
                        table.insert(r.edges,kind.." → "..(ids[e.id] or "Unknown"))
                    end
                end
            end
        end
    end
    if v.manifest then
        for _,t in ipairs(v.manifest.targets) do
            local r=row(t,"Manifest")
            r.role=t.role
            for _,list in ipairs({t.sources,t.headers}) do
                for _,rel in ipairs(list) do member(v,r,v.root.."/"..rel,false,"manifest") end
            end
            for _,name in ipairs(t.dependencies) do table.insert(r.edges,"declared → "..name) end
        end
    end
    table.sort(v.targets,function(a,b)
        if a.name==b.name then return a.scope<b.scope end
        return a.name<b.name
    end)
end

function M.prepare(full,verified)
    local root=M.root()
    local v=M.summary(M.describe(root),verified or M.context(root,true))
    v.targets,v.files,v.children,v.memberships={},{},{},0
    if full then children(v) end
    index(v,full)
    return v
end

function M.current(v,browsing)
    if M.root()~=v.root or E.identity(v.root)~=v.identity then return false end
    local ctx=M.context(v.root,false)
    -- Build/review epochs and target preferences do not change file identity.
    -- Keep the full check for commands and project transitions.
    local keys=browsing and {"preset","configuration","dir","last_generation","ready"}
        or {"preset","epoch","target","launch","last_generation","ready"}
    for _,key in ipairs(keys) do
        if ctx[key]~=v.selection[key] then return false end
    end
    if v.record then
        local c=v.record.context
        local report=C.check(c,v.record.latest)
        if not report or report.build or S.revision(c)~=v.record.revision then return false end
    end
    local now=M.describe(v.root)
    if now.entry~=v.entry or now.presets~=v.presets then return false end
    if v.registry and not vim.deep_equal(v.registry,(G.read(v.root))) then return false end
    return vim.deep_equal(v.manifest,now.manifest)
end
return M
