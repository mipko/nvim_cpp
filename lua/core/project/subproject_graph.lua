-- Compare the selected redacted graphs. All IDs are resolved locally.
local M={}
local G=require("core.project.subproject_registry")
local N=require("core.project.reconciliation_model")
local relationships={"dependencies","linkLibraries","interfaceLinkLibraries","orderDependencies",
    "objectDependencies","compileDependencies","interfaceCompileDependencies"}

local function under(base,path)
    if path==base then return "." end
    if vim.startswith(path,base.."/") then return path:sub(#base+2) end
end

local function normalized(value,src,bin)
    if type(value)=="string" then
        local b=under(bin,value)
        if b then return "@build/"..b end
        local s=under(src,value)
        return s and "@source/"..s or value
    end
    if type(value)~="table" then return value end
    local out={}
    for k,v in pairs(value) do
        if k~="backtrace" and k~="backtraces" and k~="absolutePath" then
            out[k]=normalized(v,src,bin)
        end
    end
    return out
end

local function index(g)
    local ids,names={},{}
    for _,list in ipairs({g.targets,g.abstractTargets}) do
        for _,t in ipairs(list) do
            assert(not names[t.name] and not ids[t.id],"Ambiguous target "..t.name)
            names[t.name],ids[t.id]=t,t
        end
    end
    return names,ids
end
M.index=index

-- Partition by declaration directory, never by target-name similarity.
-- Compare the child relative to its own source and binary prefixes.
function M.project(ctx,obs,reg,entry)
    local graph=obs.graph
    local proof=G.proof(reg,ctx,obs)
    local names,ids=index(graph)
    local parent={targets={},directories={}}
    local child={targets={},directories={}}
    local source,binary=entry.path,entry.binary
    local function domain(path) return under(source,path) and child or parent end
    local function relative(set,path,prefix)
        if set==parent then return path end
        return assert(under(prefix,path),"Unsupported mapping of "..path)
    end
    for _,d in ipairs(graph.directories) do
        local set=domain(d.source)
        local path=relative(set,d.source,source)
        local project=graph.projects[d.projectIndex+1]
        local up=d.parentIndex and graph.directories[d.parentIndex+1]
        assert(not set.directories[path],"Duplicate source directory")
        if set==child and path=="." then
            assert(up and up.source=="." and project.parentIndex==0,"Expected independent child project")
        end
        set.directories[path]={build=relative(set,d.build,binary),project=project.name,
            parent=path~="." and relative(set,up.source,source) or false,
            owner=path~="." and project.parentIndex and not (set==child and project.parentIndex==0)
                and graph.projects[project.parentIndex+1].name or false}
    end
    for name,t in pairs(names) do
        local set=domain(t.paths.source)
        local copy=vim.deepcopy(t)
        local src,bin=ctx.root,ctx.build_dir
        if set==child then src,bin=src.."/"..source,bin.."/"..binary end
        copy.id,copy.directoryIndex,copy.projectIndex,copy.backtraceGraph=nil,nil,nil,nil
        copy.paths.source=relative(set,copy.paths.source,source)
        copy.paths.build=relative(set,copy.paths.build,binary)
        copy.declaration=G.origin(t,t.backtrace)
        if copy.declaration.file then copy.declaration.file=relative(set,copy.declaration.file,source) end
        for _,list in ipairs({copy.artifacts,copy.sources,copy.interfaceSources}) do
            for _,a in ipairs(list) do
                if a.location=="unknown" or (a.location=="external" and set==child) then
                    error("Unverified child or generated path: "..a.path)
                end
                if a.location=="build" then
                    assert(under(bin,a.absolutePath),"Artifact outside mapped build")
                elseif set==child then
                    assert(under(src,a.absolutePath),"Source outside child")
                elseif under(ctx.root.."/"..source,a.absolutePath) then
                    error("Parent already references child source: "..a.path)
                end
                a.path=a.absolutePath
            end
        end
        local archives={}
        for _,kind in ipairs(relationships) do
            local edges={}
            for _,e in ipairs(copy[kind] or {}) do
                local dest=e.id and assert(ids[e.id],"Unresolved relationship")
                if dest and domain(dest.paths.source)~=set then
                    assert(set==parent and proof[name] and proof[name][dest.name]
                        and G.origin(t,e.backtrace).file==G.fragment and not e.fromDependency
                        and (kind=="dependencies" or kind=="compileDependencies" or kind=="linkLibraries"),
                        "External reference crossing child boundary: "..name.." → "..dest.name)
                    if kind=="linkLibraries" then
                        assert(#dest.artifacts==1,"Ambiguous static archive")
                        archives[vim.fn.sha256(dest.artifacts[1].path)]=true
                    end
                else
                    if dest then e.id=dest.name end
                    if e.fromDependency then e.fromDependency.id=assert(ids[e.fromDependency.id]).name end
                    edges[#edges+1]=e
                end
            end
            copy[kind]=edges
        end
        if copy.link then
            local commands={}
            for _,f in ipairs(copy.link.commandFragments or {}) do
                if f.role=="libraries" and archives[f.fragmentDigest] and G.origin(t,f.backtrace).file==G.fragment then
                    archives[f.fragmentDigest]=nil
                else commands[#commands+1]=f end
            end
            copy.link.commandFragments=commands
        end
        assert(not next(archives),"Missing archive link effect")
        local clean=normalized(copy,src,bin)
        set.targets[name]=N.hash(clean)
    end
    return parent,child
end

function M.same(actual,expected,side)
    assert(vim.deep_equal(actual.directories,expected.directories),side.." hierarchy changed")
    for name,hash in pairs(expected.targets) do
        assert(hash==actual.targets[name],side.." target missing or changed: "..name)
    end
    for name in pairs(actual.targets) do
        assert(expected.targets[name],"Unexpected "..side.." target: "..name)
    end
end

function M.verify(p,c,o)
    assert(c.root==p.root and c.preset==p.preset and c.rootIdentity==p.context.rootIdentity
        and c.configuration==p.context.configuration and c.generator==p.context.generator
        and not c.multi and o.capabilities.cmakeFiles and o.capabilities.linkLibraries,
        "Unexpected composition context")
    local parent,child=M.project(c,o,p.registry,p.entry)
    M.same(parent,p.expected,"parent")
    if p.mode=="detach" then
        assert(not next(child.directories) and not next(child.targets),"Child still integrated")
    else
        M.same(child,p.childExpected,"child")
    end
    local files=o.inputs.files
    for path,hash in pairs(p.required) do
        local f=files[path]
        assert(f and f.reported and f.digest==hash,"Changed or missing configuration input: "..path)
    end
    for path,f in pairs(files) do
        if f.scope=="workspace" and f.reported then
            assert(p.required[path],"Unexpected configuration input: "..path)
        end
    end
end
return M
