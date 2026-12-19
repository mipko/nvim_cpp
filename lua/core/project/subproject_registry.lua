-- The entire additive scope is regenerated from a closed, canonical registry.
local M={file="cmake/subprojects.json",fragment="cmake/subprojects.cmake",
    hook='include("${CMAKE_CURRENT_LIST_DIR}/cmake/subprojects.cmake")\n'}
local IO=require("core.project.observation_io")
local sha=vim.fn.sha256
local function keys(t,n)
    assert(type(t)=="table" and vim.tbl_count(t)==n,"Unexpected integration fields")
end

function M.path(rel)
    assert(type(rel)=="string" and #rel<=240 and rel:match("^[%a_][%w_./%-]*$")
        and not rel:find("//",1,true) and not rel:find("/$"),"Unsafe child path")
    for s in rel:gmatch("[^/]+") do
        assert(s:match("^[%w_][%w_.%-]*$") and s~="build" and s~="cmake" and s~="CMakeFiles",
            "Reserved or unsafe child path")
    end
    return rel
end

function M.entry(path,mode,links)
    local id="child_"..sha(M.path(path)):sub(1,20)
    return {id=id,path=path,mode=mode,binary="ide-children/"..id,links=links or {},excludeFromAll=false}
end

local function target(name)
    return type(name)=="string" and #name<=100 and not ({debug=true,optimized=true,general=true})[name] and name:match("^[%a_][%w_%-]*$")
end
local function pair(link) return link.parent.." "..link.library end
function M.render(reg)
    keys(reg,2)
    assert(reg.schema==1 and vim.islist(reg.children) and #reg.children<=16,"Invalid subproject registry")
    local lines={"# IDE subprojects v1. Review changes through ProjectSubprojects."}
    local entries,seen,index={},{},{}
    for _,e in ipairs(reg.children) do
        keys(e,6)
        local expected=M.entry(e.path,e.mode)
        assert(e.id==expected.id and e.binary==expected.binary and e.excludeFromAll==false
            and (e.mode=="copy" or e.mode=="nested") and not seen[e.id],"Duplicate or invalid registration")
        for _,path in pairs(seen) do
            assert(not IO.inside(path,e.path) and not IO.inside(e.path,path),"Overlapping child paths")
        end
        seen[e.id]=e.path
        assert(vim.islist(e.links) and #e.links<=32,"Unsupported integration links")
        lines[#lines+1]=('add_subdirectory("%s" "%s")'):format(e.path,e.binary)
        local links={}
        for _,link in ipairs(e.links) do
            keys(link,2)
            assert(target(link.parent) and target(link.library) and not index[pair(link)],
                "Invalid or duplicate library connection")
            lines[#lines+1]=("target_link_libraries(%s PRIVATE %s)"):format(link.parent,link.library)
            index[pair(link)]={line=#lines,path=e.path}
            links[#links+1]=('{"parent":"%s","library":"%s"}'):format(link.parent,link.library)
        end
        entries[#entries+1]=('{"id":"%s","path":"%s","mode":"%s","binary":"%s","excludeFromAll":false,"links":[%s]}')
            :format(e.id,e.path,e.mode,e.binary,table.concat(links,","))
    end
    return '{"schema":1,"children":['..table.concat(entries,",")..']}\n',table.concat(lines,"\n").."\n",index
end

function M.read(root)
    local function read(rel)
        local data,why,s=IO.read(root,root.."/"..rel,131072)
        assert(data or why=="missing","Unsafe integration file "..rel)
        return data,s and IO.stamp(s)
    end
    local bytes,a=read(M.file)
    local code,b=read(M.fragment)
    if not bytes and not code then return end
    assert(bytes and code,"Incomplete integration metadata")
    local reg=IO.decode(bytes)
    local expected,fragment=M.render(reg)
    assert(bytes==expected and code==fragment,"Changed or unsupported integration bytes")
    return reg,a,b
end

function M.origin(t,ref)
    local g=t.backtraceGraph
    local node=ref and g and g.nodes[ref+1]
    if not node then return {} end
    return {file=g.files[node.file+1],command=node.command and g.commands[node.command+1],line=node.line}
end

-- Used for both historical decisions and live review. Only edges proven to
-- come from an exact integration declaration receive a separate allowance.
function M.proof(reg,ctx,obs)
    local files=obs.inputs.files
    local f,r=files[ctx.root.."/"..M.fragment],files[ctx.root.."/"..M.file]
    if not reg then
        assert(not (r and r.digest or f and f.reported),"Integration evidence required")
        return {}
    end
    local bytes,code,expected=M.render(reg)
    assert(r and r.digest==sha(bytes) and f and f.reported and f.digest==sha(code),
        "Integration input mismatch. Configure explicitly")
    local dirs,ids,names,allowed={},{},{},{}
    local lines={}
    for _,d in ipairs(obs.graph.directories) do dirs[d.source]=d end
    for _,e in ipairs(reg.children) do
        local d=dirs[e.path]
        assert(d and d.build==e.binary and d.parentIndex==0,"Missing child or wrong binary mapping")
        local root=files[ctx.root.."/"..e.path.."/CMakeLists.txt"]
        assert(root and root.reported and root.digest,"Unverified child root input")
    end
    for _,t in ipairs(obs.graph.targets) do
        assert(not names[t.name],"Ambiguous target "..t.name)
        names[t.name],ids[t.id]=t,t
    end
    for name,t in pairs(names) do
        for _,edge in ipairs(t.linkLibraries or {}) do
            local dest=ids[edge.id]
            local src=M.origin(t,edge.backtrace)
            local k=dest and name.." "..dest.name
            local x=expected[k]
            if x or src.file==M.fragment or allowed[name] and dest and allowed[name][dest.name] then
                assert(x and src.file==M.fragment and src.command=="target_link_libraries" and src.line==x.line
                    and not edge.fromDependency and t.type=="EXECUTABLE" and t.directoryIndex==0
                    and dest.type=="STATIC_LIBRARY" and dest.paths.source==x.path
                    and not (dest.imported or dest.abstract),"Unverified integration link")
                expected[k]=nil
                allowed[name]=allowed[name] or {}
                allowed[name][dest.name]=true
                lines[k]=x.line
            end
        end
    end
    assert(not next(expected),"Missing direct integration link")
    for name,links in pairs(allowed) do
        local t=names[name]
        for _,kind in ipairs({"compileDependencies","dependencies"}) do
            for _,edge in ipairs(t[kind] or {}) do
                local dest=ids[edge.id]
                if dest and links[dest.name] then
                    local origin=M.origin(t,edge.backtrace)
                    assert(origin.file==M.fragment and origin.command=="target_link_libraries"
                        and origin.line==lines[name.." "..dest.name],"Unverified integration dependency")
                end
            end
        end
    end
    return allowed
end
return M
