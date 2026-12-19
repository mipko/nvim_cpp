-- Schema 1 semantic projection. Whitelist fields instead of copying arbitrary
-- extensions, lookup maps, command strings or compiler definition values.
local M = {}
local function pick(src, names)
    local dst=vim.empty_dict()
    for key in names:gmatch("%S+") do
        if src[key]~=nil then dst[key]=src[key] end
    end
    return dst
end

local function map(list, fn)
    local out={}
    for i,item in ipairs(list or {}) do out[i]=fn(item) end
    return out
end

local function trace(graph)
    if not graph then return end
    return {files=graph.files,commands=graph.commands,nodes=map(graph.nodes,function(node)
        return pick(node,"file line command parent")
    end)}
end

local function entry(e)
    local item=pick(e,"path isSystem role backtrace backtraces id languages")
    if e.fromDependency then item.fromDependency={id=e.fromDependency.id} end
    for _,key in ipairs({"fragment","define","header"}) do
        if e[key] then item[key.."Digest"]=vim.fn.sha256(e[key]) end
    end
    return item
end

local function group(g)
    local out=pick(g,"language sourceIndexes lto")
    if g.languageStandard then out.languageStandard=pick(g.languageStandard,"standard backtraces") end
    if g.sysroot then out.sysroot=g.sysroot.path end
    for _,key in ipairs({"includes","frameworks","defines","compileCommandFragments",
        "precompileHeaders","commandFragments"}) do
        if g[key] then out[key]=map(g[key],entry) end
    end
    return out
end

local function source(s)
    return pick(s,"path absolutePath location generated compileGroupIndex sourceGroupIndex fileSetIndex fileSetIndexes backtrace backtraces")
end

local function target(t)
    local out=pick(t,"name id type directoryIndex projectIndex imported abstract symbolic local isGeneratorProvided backtrace")
    out.paths=pick(t.paths,"source build")
    out.backtraceGraph=trace(t.backtraceGraph)
    out.sources=map(t.sources,source)
    out.interfaceSources=map(t.interfaceSources,source)
    out.artifacts=map(t.artifacts,function(a) return pick(a,"path absolutePath location") end)
    out.fileSets=map(t.fileSets,function(s) return pick(s,"name type visibility baseDirectories") end)
    out.sourceGroups=map(t.sourceGroups,function(g) return pick(g,"name sourceIndexes interfaceSourceIndexes") end)
    out.compileGroups=map(t.compileGroups,group)
    for _,key in ipairs({"dependencies","linkLibraries","interfaceLinkLibraries","orderDependencies",
        "objectDependencies","compileDependencies","interfaceCompileDependencies","interfaceIncludes"}) do
        if t[key] then out[key]=map(t[key],entry) end
    end
    if t.link then out.link=group(t.link) end
    if t.archive then out.archive=group(t.archive) end
    return out
end

function M.project(config)
    local function member(node)
        return pick(node,"parentIndex childIndexes targetIndexes abstractTargetIndexes")
    end
    return {
        name=config.name, targets=map(config.targets,target), abstractTargets=map(config.abstractTargets,target),
        projects=map(config.projects,function(p)
            local out=member(p)
            out.name,out.directoryIndexes=p.name,p.directoryIndexes
            return out
        end),
        directories=map(config.directories,function(d)
            local out=member(d)
            out.source,out.build,out.projectIndex=d.source,d.build,d.projectIndex
            out.backtraceGraph=trace(d.backtraceGraph)
            return out
        end),
    }
end

local function list(seq)
    assert(type(seq)=="table" and vim.islist(seq) and #seq<=100000)
    return seq
end

local function at(seq,i)
    assert(type(i)=="number" and i>=0 and i%1==0 and i<#seq)
    return seq[i+1]
end

local function refs(seq, indices)
    if indices~=nil then for _,i in ipairs(list(indices)) do at(seq,i) end end
end

local function chain(seq,node,key)
    for _=1,128 do
        if node[key]==nil then return end
        node=at(seq,node[key])
    end
    error("invalid parent chain")
end

local function graph(g)
    list(g.files)
    list(g.commands)
    for _,node in ipairs(list(g.nodes)) do
        at(g.files,node.file)
        if node.command~=nil then at(g.commands,node.command) end
        chain(g.nodes,node,"parent")
    end
end

function M.validate(c)
    assert(type(c.name)=="string" and #list(c.projects)>0 and #list(c.directories)>0)
    list(c.targets)
    list(c.abstractTargets)
    for _,seq in ipairs({c.projects,c.directories}) do
        for i,node in ipairs(seq) do
            assert((i==1)==(node.parentIndex==nil))
            chain(seq,node,"parentIndex")
            for _,child in ipairs(node.childIndexes or {}) do
                assert(at(seq,child).parentIndex==i-1)
            end
            refs(seq,node.childIndexes)
            refs(c.targets,node.targetIndexes)
            refs(c.abstractTargets,node.abstractTargetIndexes)
            if seq==c.projects then
                assert(type(node.name)=="string" and #list(node.directoryIndexes)>0)
                for _,d in ipairs(node.directoryIndexes) do assert(at(c.directories,d).projectIndex==i-1) end
            else
                at(c.projects,node.projectIndex)
                assert(type(node.source)=="string" and type(node.build)=="string")
                if node.backtraceGraph then graph(node.backtraceGraph) end
            end
        end
    end
    local ids={}
    for _,seq in ipairs({c.targets,c.abstractTargets}) do
        local indices=seq==c.targets and "targetIndexes" or "abstractTargetIndexes"
        local owners={}
        for _,nodes in ipairs({c.directories,c.projects}) do
            local field=nodes==c.projects and "projectIndex" or "directoryIndex"
            for i,node in ipairs(nodes) do
                for _,j in ipairs(node[indices] or {}) do
                    assert(at(seq,j)[field]==i-1)
                    owners[j]=(owners[j] or 0)+1
                end
            end
        end
        for index,t in ipairs(seq) do
            assert(owners[index-1]==2 and (t.abstract==true)==(seq==c.abstractTargets))
            assert(type(t.paths.source)=="string" and type(t.paths.build)=="string")
            assert(type(t.name)=="string" and type(t.type)=="string" and type(t.id)=="string" and not ids[t.id])
            ids[t.id]=true
            assert(at(c.directories,t.directoryIndex).projectIndex==t.projectIndex)
            graph(t.backtraceGraph)
            local function provenance(item)
                if item.backtrace~=nil then at(t.backtraceGraph.nodes,item.backtrace) end
                refs(t.backtraceGraph.nodes,item.backtraces)
            end
            provenance(t)
            list(t.fileSets)
            for _,a in ipairs(list(t.artifacts)) do
                assert(type(a.path)=="string" and type(a.absolutePath)=="string")
            end
            for _,name in ipairs({"dependencies","linkLibraries","interfaceLinkLibraries",
                "orderDependencies","objectDependencies","compileDependencies","interfaceCompileDependencies"}) do
                for _,edge in ipairs(list(t[name] or {})) do
                    assert(type(edge.id)=="string" or type(edge.fragmentDigest)=="string")
                    provenance(edge)
                end
            end
            for _,step in ipairs({t.link or {},t.archive or {}}) do
                for _,fragment in ipairs(list(step.commandFragments or {})) do
                    assert(type(fragment.fragmentDigest)=="string")
                    provenance(fragment)
                end
            end
            for _,sources in ipairs({list(t.sources),list(t.interfaceSources)}) do
                for _,s in ipairs(sources) do
                    assert(type(s.path)=="string" and type(s.absolutePath)=="string" and type(s.generated)=="boolean")
                    provenance(s)
                    if s.compileGroupIndex~=nil then at(t.compileGroups,s.compileGroupIndex) end
                    if s.sourceGroupIndex~=nil then at(t.sourceGroups,s.sourceGroupIndex) end
                    if s.fileSetIndex~=nil then at(t.fileSets,s.fileSetIndex) end
                    refs(t.fileSets,s.fileSetIndexes)
                end
            end
            for _,g in ipairs(list(t.compileGroups)) do
                assert(type(g.language)=="string")
                refs(t.sources,list(g.sourceIndexes))
                if g.languageStandard then provenance(g.languageStandard) end
                for _,name in ipairs({"includes","frameworks","defines","compileCommandFragments","precompileHeaders"}) do
                    for _,e in ipairs(list(g[name] or {})) do provenance(e) end
                end
            end
            for _,g in ipairs(list(t.sourceGroups)) do
                refs(t.sources,list(g.sourceIndexes))
                refs(t.interfaceSources,g.interfaceSourceIndexes)
            end
        end
    end
end

return M
