-- Pure review of the entire generated fragment. No physical-file authority.
local M={}
local model=require("core.project.model")
local generator=require("core.project.generator")
local N=require("core.project.reconciliation_model")
local IO=require("core.project.observation_io")
local check=N.check
local sha=vim.fn.sha256

-- Only retain bytes from the closed, supported schema. All valid schema-1
-- strings here are simple names, paths or versions. Reject opaque extensions,
-- escapes and duplicate members even if the decoder would hide them.
function M.manifest(bytes)
    check(type(bytes)=="string" and #bytes<=2097152,"invalid_manifest")
    local p=IO.decode(bytes)
    model.validate(p)
    local count=0
    local function keys(value,allowed)
        for name in pairs(value) do
            check(allowed[name],"unsupported_manifest")
            count=count+1
        end
    end
    keys(p,{schema_version=true,name=true,version=true,cpp_standard=true,default_preset=true,
        main_target=true,features=true,targets=true})
    keys(p.features,{testing=true,benchmarking=true})
    for _,t in ipairs(p.targets) do
        keys(t,{name=true,type=true,role=true,sources=true,headers=true,dependencies=true})
    end
    local _,members=bytes:gsub(":","")
    check(members==count and not bytes:find("\\",1,true) and type(p.version)=="string"
        and p.version:match("^%d+%.%d+%.%d+$"),"unsupported_manifest")
    return p,generator.targets(p)
end

local supported={EXECUTABLE=true,STATIC_LIBRARY=true,SHARED_LIBRARY=true,
    INTERFACE_LIBRARY=true,OBJECT_LIBRARY=true,MODULE_LIBRARY=true,UTILITY=true}
-- CMake 4.5 injects these compiler interfaces for the C++26 template.
-- Recognize the pair only from the verified inventory. They remain external
-- and their effects still participate in the post-edit comparison.
local function standard_modules(plan,observed)
    if plan.metadata.standard~=26 then return {} end
    local std,synth="@cmake_cxx_std","@cmake_cxx_std@synth_0"
    local sets=N.hash({{name="CXX_MODULES",type="CXX_MODULES",visibility="PUBLIC",baseDirectories={"/"}}})
    local function matches(name,imported)
        local x=observed[name]
        if not x or x.issues.unresolved_relationship or x.details.fileSets~=sets then return false end
        local id,decl,files=x.identity,x.declaration,x.details.membership
        if id.type~="INTERFACE_LIBRARY" or id.imported~=imported or id.abstract~=imported
            or id.directory~="." or id.build~="." or id.project~=plan.metadata.name or id.symbolic
            or not decl or decl.file~="CMakeLists.txt" or decl.command or decl.line or #files~=2 then return false end
        local path=files[1].path:match("^(/usr/include/c%+%+/%d+/bits/)std%.cc$")
        if not path or files[2].path~=path.."std.compat.cc" then return false end
        for _,file in ipairs(files) do
            if file.generated or file.location~="external" then return false end
        end
        for kind,names in pairs(x.relations) do
            if #names>0 and (imported or kind~="compileDependencies" or #names~=1 or names[1]~=std) then
                return false
            end
        end
        return imported or vim.deep_equal(x.relations.compileDependencies,{std})
    end
    if matches(std,true) and matches(synth,false) then return {[std]=true,[synth]=true} end
    return {}
end

local function edge_reason(target,managed,links,modules)
    local permitted={project_options=true}
    for _,name in ipairs(managed.dependencies) do permitted[name]=true end
    if managed.role=="test" then permitted["GTest::gtest_main"]=true end
    if managed.role=="benchmark" then permitted["benchmark::benchmark"]=true end
    if target.issues.unknown_link or target.issues.unresolved_relationship then
        return "unsupported relationship"
    end
    for kind,edges in pairs(target.relations) do
        for _,name in ipairs(edges) do
            local explicit=links and links[name] and
                (kind=="linkLibraries" or kind=="dependencies" or kind=="compileDependencies")
            local module=modules[name] and (kind=="dependencies" or kind=="compileDependencies"
                or kind=="linkLibraries" or kind=="interfaceLinkLibraries" or kind=="interfaceCompileDependencies")
            if (not permitted[name] and not explicit and not module) or kind=="orderDependencies" or kind=="objectDependencies" then
                return "unexpected "..kind.." to "..name
            end
        end
    end
end

-- Reconciliation deliberately leaves a missing historical header uncertain.
-- For an exact controlled transition only, check that the new declaration
-- is a strict subset of the agreed list and the entire remaining set is seen.
local function detached(item,m,x,root)
    if item.theirs.state~="not_observed" or item.base.state~="known"
        or #m.headers>=#item.base.value then return false end
    local prior={}
    for _,path in ipairs(item.base.value) do prior[path]=true end
    for _,path in ipairs(m.headers) do if not prior[path] then return false end end
    local expected={}
    for _,paths in ipairs({m.sources,m.headers}) do
        for _,path in ipairs(paths) do expected[root.."/"..path]=true end
    end
    for _,file in ipairs(x.details.membership) do
        if file.location~="workspace" or file.generated or not expected[file.path] then return false end
        expected[file.path]=nil
    end
    return not next(expected)
end

local function declaration_reason(x,m,fields,lines,links,modules,controlledRoot)
    if not x then return "conditional or unavailable declaration" end
    if not fields or fields.identity.reason~="high" then return "ambiguous or incompatible declaration" end
    local d=x.declaration
    local command=m.type=="EXECUTABLE" and "add_executable" or "add_library"
    local expected=command.."("..m.name
    if m.type=="STATIC_LIBRARY" then expected=expected.." STATIC"
    elseif m.type=="SHARED_LIBRARY" then expected=expected.." SHARED"
    elseif m.role=="benchmark" then expected=expected.." EXCLUDE_FROM_ALL" end
    if not d or d.file~="cmake/targets.cmake" or d.command~=command
        or not d.line or vim.trim(lines[d.line] or "")~=expected then
        return "declaration outside expected generated line"
    end
    if x.issues.nonmanaged_source or x.issues.unknown_source_identity then
        return "generated, external or unknown membership"
    end
    for _,field in ipairs({"sources","headers","dependencies"}) do
        local item=fields[field]
        if not item or (item.theirs.state~="known" and item.theirs.state~="empty")
            or not vim.deep_equal(item.ours,item.theirs) then
            if not (controlledRoot and field=="headers" and item and detached(item,m,x,controlledRoot)) then
                return field.." inconsistent or unavailable"
            end
        end
    end
    return edge_reason(x,m,links,modules)
end

-- Managed is assigned only by the service after validating an exact decision.
function M.classify(plan,fragment,proof,controlled)
    local out={targets={},reasons={},incoming={},eligible=plan.manifest=="valid"
        and plan.freshness=="verified",physical=false}
    local lines=vim.split(fragment or "","\n",{plain=true})
    local common,observed={},{}
    for _,e in ipairs(plan.entries) do
        if e.domain=="common" then
            common[e.entity]=common[e.entity] or {}
            common[e.entity][e.field]=e
        end
    end
    for _,x in ipairs(plan.observed) do
        local name=x.identity.name
        local dup=observed[name]~=nil
        observed[name]=x
        if not plan.managedTargets[name] then
            local unknown=dup or not supported[x.identity.type] or x.issues.unresolved_relationship
            out.targets[name]={state=unknown and "Unknown" or "External",registration="outside scope"}
            for kind,edges in pairs(x.relations) do
                for _,dep in ipairs(edges) do
                    if plan.managedTargets[dep] then
                        out.incoming[dep]=out.incoming[dep] or {}
                        table.insert(out.incoming[dep],name.." ("..kind..")")
                    end
                end
            end
        end
    end
    local modules=standard_modules(plan,observed)
    for _,name in ipairs(require("core.project.reconciliation_match").names(plan.managedTargets)) do
        local m=plan.managedTargets[name]
        local reason=declaration_reason(observed[name],m,common[name],lines,proof and proof[name],modules,controlled and plan.context.root)
        local unknown=not observed[name] or plan.freshness~="verified"
        if reason then
            out.eligible=false
            table.insert(out.reasons,name..": "..reason)
        end
        out.targets[name]={state=unknown and "Unknown" or reason and "Conflicted" or "Unreviewed",
            registration="unapproved",sources=m.sources,headers=m.headers,dependencies=m.dependencies}
    end
    return out
end

function M.scope(plan,fragment,composition)
    return {composition=composition,kind="whole_generated_fragment",path="cmake/targets.cmake",
        fragment=sha(fragment),members=N.hash(plan.managedTargets),physical=false,
        fields={"declaration","sources","headers","direct_managed_links"}}
end

-- Unexpressed compiler/link effects must not drift through a managed edit.
-- Exclude membership indexes and backtrace numbering, which change with edits.
local function effects(t)
    local groups={}
    for _,g in ipairs(t.compileGroups) do
        local copy=vim.deepcopy(g)
        copy.sourceIndexes=nil
        for _,list in pairs(copy) do
            if type(list)=="table" then
                list.backtraces=nil
                for _,e in ipairs(list) do
                    if type(e)=="table" then e.backtrace,e.backtraces=nil,nil end
                end
            end
        end
        groups[N.hash(copy)]=true
    end
    return N.hash({groups,t.artifacts,t.fileSets,t.interfaceSources,t.interfaceIncludes or false})
end

function M.effects(record,plan)
    local out={external={},managed={},link={},hierarchy=plan.hierarchy}
    for _,x in ipairs(plan.observed) do
        if not plan.managedTargets[x.identity.name] then table.insert(out.external,x.localKey) end
    end
    for _,t in ipairs(record.latest.graph.targets) do
        if plan.managedTargets[t.name] then
            out.managed[t.name]=effects(t)
            local fragments={}
            for _,step in ipairs({t.link or {},t.archive or {}}) do
                for _,e in ipairs(step.commandFragments or {}) do
                    if e.role~="libraries" then
                        fragments[#fragments+1]={e.role or false,e.fragmentDigest}
                    end
                end
            end
            out.link[t.name]=N.hash(fragments)
        end
    end
    return out
end
return M
