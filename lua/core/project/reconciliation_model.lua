-- Pure input validation and semantic projection. No cwd or filesystem lookup.
local M = {}
local model = require("core.project.model")
local graph = require("core.project.snapshot_graph")
local sha = vim.fn.sha256
local function check(ok, code)
    if not ok then error({code=code or "invalid_input"},0) end
    return ok
end
M.check = check

-- Length framing and sorted map keys. Lists retain order. Never return this
-- encoding to consumers: even the input hash can cover private metadata.
function M.hash(value)
    local parts, visiting, count, bytes = {}, {}, 0, 0
    local function add(s)
        bytes = bytes + #s
        check(bytes <= 33554432,"resource_limit")
        parts[#parts+1] = s
    end
    local function visit(v,depth)
        count = count + 1
        check(count<=1200000 and depth<=48,"resource_limit")
        if type(v)=="string" then
            add(#v..":"..v)
        elseif type(v)=="boolean" then
            add(v and "T" or "F")
        elseif type(v)=="number" then
            check(v==v and math.abs(v)<math.huge)
            add("N"..string.format("%.17g",v)..";")
        elseif v==vim.NIL then
            add("Z")
        else
            check(type(v)=="table" and not visiting[v])
            visiting[v]=true
            if vim.islist(v) then
                add("[")
                for _,item in ipairs(v) do visit(item,depth+1) end
                add("]")
            else
                add("{")
                local keys=vim.tbl_keys(v)
                table.sort(keys)
                for _,k in ipairs(keys) do
                    check(type(k)=="string")
                    visit(k,depth+1)
                    visit(v[k],depth+1)
                end
                add("}")
            end
            visiting[v]=nil
        end
    end
    visit(value,0)
    return sha(table.concat(parts))
end

local function string_field(s)
    return type(s)=="string" and s~="" and #s<=4096 and not s:find("%z")
end

function M.context(c)
    check(type(c)=="table" and c.discovery==1 and type(c.minor)=="number"
        and c.minor>=0 and c.minor%1==0 and type(c.multi)=="boolean","incompatible_context")
    for _,key in ipairs({"root","build_dir","rootIdentity","buildIdentity","generator","cmake"}) do
        check(string_field(c[key]),"incompatible_context")
    end
    for _,path in ipairs({c.root,c.build_dir}) do
        check(path:sub(1,1)=="/" and vim.fs.normalize(path,{expand_env=false})==path,"incompatible_context")
    end
    check(type(c.configuration)=="string" and (c.preset==nil or string_field(c.preset))
        and (c.platform==nil or type(c.platform)=="string"),"incompatible_context")
    local fields={root=true,build_dir=true,rootIdentity=true,buildIdentity=true,preset=true,
        configuration=true,cmake=true,generator=true,platform=true,multi=true,discovery=true,minor=true}
    for k in pairs(c) do check(fields[k],"incompatible_context") end
    return M.hash(c)
end

local function sorted(values)
    local copy=vim.list_extend({},values)
    table.sort(copy)
    return copy
end

local types={executable="EXECUTABLE",static="STATIC_LIBRARY",shared="SHARED_LIBRARY"}
function M.managed(ours,c)
    check(vim.deep_equal(c,ours.context),"incompatible_context")
    if ours.state=="missing" then
        check(ours.model==nil and ours.bytes==nil)
        return {state="missing",targets={}}
    end
    check(ours.state==nil or ours.state=="valid","invalid_manifest")
    local p=ours.model
    if ours.bytes~=nil then
        check(type(ours.bytes)=="string" and #ours.bytes<=2097152,"resource_limit")
        local ok,decoded=pcall(require("core.project.observation_io").decode,ours.bytes)
        check(ok and (not p or vim.deep_equal(p,decoded)),"invalid_manifest")
        p=decoded
    end
    check(type(p)=="table" and type(p.targets)=="table","invalid_manifest")
    check(#p.targets<=2048,"resource_limit")
    check(pcall(model.validate,p),"invalid_manifest")
    local out={state="valid",name=p.name,targets={},metadata={
        name=p.name,version=M.hash({p.version or false}),standard=p.cpp_standard,main=p.main_target,
        testing=p.features.testing,benchmarking=p.features.benchmarking,preset=p.default_preset}}
    local total=0
    for _,t in ipairs(p.targets) do
        total=total+#t.sources+#t.headers+#t.dependencies
        check(total<=100000,"resource_limit")
        out.targets[t.name]={name=t.name,type=types[t.type],role=t.role,
            sources=sorted(t.sources),headers=sorted(t.headers),dependencies=sorted(t.dependencies)}
    end
    out.digest=ours.bytes and sha(ours.bytes) or M.hash(p)
    return out
end

local function digest(s)
    return type(s)=="string" and #s==64 and s:match("^%x+$")
end

function M.observation(side,c)
    check(vim.deep_equal(side.context,c),"incompatible_context")
    local o=side.observation
    check(side.state=="verified" or side.state=="historical" or side.state=="stale")
    check(o.graph.name==c.configuration and o.freshness=="observed_after_configure","incompatible_context")
    local a=o.inputs
    check(a.root==c.root and a.build==c.build_dir and a.preset==(c.preset or false)
        and a.rootIdentity==c.rootIdentity and a.buildIdentity==c.buildIdentity,"incompatible_context")
    check(a.coverage=="incomplete" and a.freshness=="unknown" and vim.islist(a.gaps))
    check(a.generation==o.index.name and a.indexHash==o.index.hash and digest(o.index.hash)
        and o.index.name:match("^index%-[%w_.+%-]+%.json$") and o.objects[o.index.name]==o.index.hash)
    for _,value in pairs(o.objects) do check(digest(value)) end
    check(type(o.capabilities)=="table")
    for _,v in pairs(o.capabilities) do check(type(v)=="boolean") end
    for k,since in pairs({languageStandard=2,directoryObjects=3,fileSets=5,abstractTargets=9,
        imported=9,symbolic=9,linkLibraries=9,interfaceSources=10,fileSetIndexes=11,
        sourceBacktraces=11,interfaceIncludes=12}) do
        check(o.capabilities[k]==(c.minor>=since),"incompatible_context")
    end
    for _,gap in ipairs(a.gaps) do check(type(gap)=="string") end
    check(#o.graph.targets+#o.graph.abstractTargets<=2048,"resource_limit")
    graph.validate(o.graph)
    check(type(a.files)=="table" and a.count==vim.tbl_count(a.files) and a.count<=2048)
    return o
end

-- Compare only recorded toolchain evidence. Other, dynamically chosen
-- compilers may have left no comparable record.
function M.toolchain(o)
    local items=vim.empty_dict()
    for path,input in pairs(o.inputs.files) do
        local name=path:match("([^/]+)$")
        if name and (name:match("^CMake%w+Compiler%.cmake$") or name=="CMakeSystem.cmake"
            or name:lower():find("toolchain",1,true)) then
            items[path]={input.state,input.digest or false}
        end
    end
    return M.hash(items)
end

-- Both components must be supplied independently and agree on exact bytes,
-- generation, context and explicit pairing. A historical slot is insufficient.
function M.pair(base,c,capabilities)
    check(base.schema==1 and base.agreed==true and string_field(base.id)
        and type(base.ours.bytes)=="string" and base.theirs.state=="historical","invalid_base")
    local ours=M.managed(base.ours,c)
    local obs=M.observation(base.theirs,c)
    local f=obs.inputs.files[c.root.."/.project.json"]
    check(ours.state=="valid" and f and f.state=="present" and f.digest==ours.digest
        and base.manifestHash==ours.digest and base.indexHash==obs.index.hash,"invalid_base")
    check(vim.deep_equal(obs.capabilities,capabilities),"incompatible_context")
    return ours,obs
end

local function declaration(t,index)
    if index==nil then return false end
    local g=t.backtraceGraph
    local n=g.nodes[index+1]
    check(string_field(g.files[n.file+1]) and (not n.command or string_field(g.commands[n.command+1])))
    check(n.line==nil or type(n.line)=="number")
    return {file=g.files[n.file+1],command=n.command and g.commands[n.command+1] or false,
        line=n.line or false}
end

M.declaration=declaration

local function descriptor(t,g)
    local d=g.directories[t.directoryIndex+1]
    local project=g.projects[t.projectIndex+1].name
    local decl=declaration(t,t.backtrace)
    local id={name=t.name,type=t.type,project=project,directory=d.source,build=d.build,
        imported=t.imported==true,abstract=t.abstract==true,symbolic=t.symbolic==true}
    check(string_field(id.name) and string_field(id.type) and string_field(project)
        and t.paths.source==d.source and t.paths.build==d.build)
    check(string_field(id.directory) and string_field(id.build))
    local supported=id.type=="EXECUTABLE" or id.type=="STATIC_LIBRARY" or id.type=="SHARED_LIBRARY"
    local issues={}
    if not supported or id.imported or id.abstract or id.symbolic then issues.evaluated_only_target=true end
    return {name=t.name,type=t.type,identity=id,decl=decl,root=t.projectIndex==0 and t.directoryIndex==0 and d.source=="." and d.build==".",
        fields={},sources={},headers={},dependencies={},issues=issues,relations={},excluded={}}
end

local extensions={cpp="sources",cc="sources",cxx="sources",h="headers",hpp="headers",hh="headers",hxx="headers"}
local function source_info(t,x,c)
    local observations,byIndex,details={},{},{}
    for i,s in ipairs(t.sources) do
        local path=s.absolutePath
        check(string_field(path) and string_field(s.path))
        check(s.location=="workspace" or s.location=="build" or s.location=="external" or s.location=="unknown")
        local entry={path,s.generated,s.location}
        local rel=path:sub(#c.root+2)
        local field=extensions[rel:match("%.([^%.]+)$")]
        local raw=s.path:sub(1,1)=="/" and s.path or c.root.."/"..s.path
        if s.location=="unknown" or path:sub(1,1)~="/" or path:find("//",1,true)
            or (path.."/"):find("/%.%.?/") or (raw~=path and vim.fs.normalize(raw,{expand_env=false})~=path) then
            x.issues.unknown_source_identity=true
        elseif s.generated or s.location=="build" or s.location=="external" then
            x.issues.nonmanaged_source=true
            if vim.startswith(path,c.root.."/") then x.excluded[rel]=true end
        elseif s.location=="workspace" and vim.startswith(path,c.root.."/") and model.valid_path(rel) and field then
            table.insert(x[field],rel)
        else
            x.issues.unknown_source_identity=true
        end
        byIndex[i]=vim.json.encode(entry)
        observations[i]=byIndex[i]
        if s.fileSetIndex or s.fileSetIndexes or s.backtrace or s.backtraces then
            details[#details+1]=M.hash({path,s.fileSetIndexes or s.fileSetIndex or false,
                s.backtraces or s.backtrace or false})
        end
    end
    table.sort(x.sources)
    table.sort(x.headers)
    table.sort(observations)
    table.sort(details)
    x.fields.sourceDetails=details
    x.fields.membership=observations
    local function members(indices)
        local result={}
        for _,idx in ipairs(indices or {}) do result[#result+1]=byIndex[idx+1] end
        table.sort(result)
        return result
    end
    local groups={}
    for _,group in ipairs(t.compileGroups) do
        local copy=vim.deepcopy(group)
        if copy.defines then
            local defines={}
            for _,definition in ipairs(copy.defines) do defines[#defines+1]=M.hash(definition) end
            table.sort(defines)
            copy.defines=defines
        end
        copy.sourceIndexes=members(group.sourceIndexes)
        groups[#groups+1]=M.hash(copy)
    end
    table.sort(groups)
    x.fields.compileGroups=groups
    local sourceGroups={}
    for _,group in ipairs(t.sourceGroups) do
        sourceGroups[#sourceGroups+1]=M.hash({group.name,members(group.sourceIndexes),
            group.interfaceSourceIndexes or false})
    end
    table.sort(sourceGroups)
    x.fields.sourceGroups=sourceGroups
end

local relations={"dependencies","linkLibraries","interfaceLinkLibraries","compileDependencies",
    "interfaceCompileDependencies","orderDependencies","objectDependencies"}
local function relationships(t,x,view,caps)
    for _,key in ipairs(relations) do
        if key=="dependencies" or caps.linkLibraries then
            local normalized,labels={},{}
            for _,edge in ipairs(t[key] or {}) do
                view.edgeCount=view.edgeCount+1
                check(view.edgeCount<=100000,"resource_limit")
                local function resolve(id)
                    local dest=view.ids[id]
                    if not dest or #view.names[dest.name]~=1 then
                        x.issues.unresolved_relationship=true
                        if key=="linkLibraries" then x.issues.unknown_link=true end
                        return {state=dest and "ambiguous" or "unresolved"}
                    end
                    return dest.identity
                end
                local dest=edge.id and resolve(edge.id)
                if key=="linkLibraries" and (edge.fragmentDigest or edge.fromDependency) then
                    x.issues.unknown_link=true
                end
                if edge.fragmentDigest then check(digest(edge.fragmentDigest)) end
                labels[#labels+1]=dest and (dest.name or dest.state) or "fragment"
                if key=="linkLibraries" and dest and dest.name and not dest.imported and not dest.abstract
                    and (dest.type=="STATIC_LIBRARY" or dest.type=="SHARED_LIBRARY")
                    and view.ids[edge.id].root and not edge.fromDependency then
                    table.insert(x.dependencies,dest.name)
                end
                local from=edge.fromDependency and resolve(edge.fromDependency.id)
                normalized[#normalized+1]=M.hash({dest or false,from or false,edge.fragmentDigest or false})
            end
            if key~="linkLibraries" and key~="interfaceLinkLibraries" then
                table.sort(normalized)
                table.sort(labels)
            end
            x.relations[key]=labels
            x.fields[key]=normalized
        end
    end
    table.sort(x.dependencies)
end

function M.evaluate(o,c)
    local g=o.graph
    local view={ids={},names={},edgeCount=0,sourceCount=0,targets={},caps=o.capabilities}
    local hierarchy={}
    for _,d in ipairs(g.directories) do
        local parent=d.parentIndex and g.directories[d.parentIndex+1]
        local project=g.projects[d.projectIndex+1]
        local owner=project.parentIndex and g.projects[project.parentIndex+1]
        check(string_field(project.name) and string_field(d.source) and string_field(d.build))
        hierarchy[#hierarchy+1]=vim.json.encode({project.name,d.source,d.build,
            parent and parent.source or false,owner and owner.name or false})
    end
    table.sort(hierarchy)
    view.hierarchy=hierarchy
    local originals={}
    for _,items in ipairs({g.targets,g.abstractTargets}) do
        for _,t in ipairs(items) do
            local x=descriptor(t,g)
            view.ids[t.id]=x
            view.names[x.name]=view.names[x.name] or {}
            table.insert(view.names[x.name],x)
            table.insert(view.targets,x)
            originals[x]=t
        end
    end
    for _,x in ipairs(view.targets) do
        local t=originals[x]
        view.sourceCount=view.sourceCount+#t.sources+#t.interfaceSources
        check(view.sourceCount<=50000,"resource_limit")
        source_info(t,x,c)
        relationships(t,x,view,o.capabilities)
        x.fields.identity=M.hash(x.identity)
        x.fields.declaration=M.hash(x.decl)
        x.fields.provenance=M.hash(t.backtraceGraph)
        for _,field in ipairs({"link","archive","interfaceIncludes","artifacts","fileSets","interfaceSources"}) do
            local gated=field=="fileSets" or field=="interfaceSources" or field=="interfaceIncludes"
            if not gated or o.capabilities[field] then
                x.fields[field]=t[field] and M.hash(t[field]) or false
            end
        end
        x.key=M.hash(x.fields)
    end
    table.sort(view.targets,function(a,b)
        return a.name<b.name or (a.name==b.name and a.key<b.key)
    end)
    return view
end

return M
