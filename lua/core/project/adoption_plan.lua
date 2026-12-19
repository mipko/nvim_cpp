-- Read-only compatibility and evidence projection. No process or approval API.
local M={}
local IO=require("core.project.observation_io")
local S=require("core.project.snapshot")
local R=require("core.project.reconciliation")
local N=require("core.project.reconciliation_model")
local model=require("core.project.model")
local policy=require("core.project.ownership_policy")
local uv,sha=vim.uv,vim.fn.sha256
local fragment,support,marker="cmake/targets.cmake","cmake/ide-extension.cmake","cmake/ide-review-required"
local hook='include("${CMAKE_CURRENT_LIST_DIR}/cmake/ide-extension.cmake")\n'

local function get(root,path)
    local bytes,reason,st=IO.read(root,root.."/"..path,2097152)
    if reason=="missing" then return nil end
    assert(bytes and not bytes:find("%z"),path..": "..(reason or "invalid bytes"))
    return bytes,IO.stamp(st)
end

local function need(value,err)
    if not value then error(err.message or err.code,0) end
    return value
end

-- A closed subset for appending at EOF. Admit only complete, independent
-- one-line commands. Never search and splice arbitrary CMake programs.
local allowed={}
for word in ([[
cmake_minimum_required project option add_library add_executable add_subdirectory
target_link_libraries target_compile_features target_compile_definitions
target_compile_options target_include_directories target_sources
]]):gmatch("%S+") do allowed[word]=true end
local function placement(text)
    local projects=0
    for line in (text.."\n"):gmatch("([^\n]*)\n") do
        line=vim.trim(line)
        if line~="" and not line:match("^#") then
            local command,args=line:match("^([%a_]+)%s*%(([^()]*)%)$")
            if not command or not allowed[command] or args:find('[%[%]\\#;]')
                or select(2,args:gsub('"',''))%2~=0 then return false end
            if command=="project" then projects=projects+1 end
        elseif line:match("^#%[=*%[") then return false end
    end
    return projects==1 and not text:find("ide-extension.cmake",1,true)
        and not text:find("project_options",1,true)
end

M.placement=placement

local function preset_ok(bytes,name)
    local p=IO.decode(bytes)
    assert(not p.include and vim.islist(p.configurePresets) and vim.islist(p.buildPresets))
    local configure,build
    for _,item in ipairs(p.configurePresets) do
        if item.name==name then
            assert(not configure and not item.inherits and not item.condition and not item.hidden
                and item.generator=="Ninja" and (item.binaryDir=="${sourceDir}/build/${presetName}"
                or item.binaryDir=="${sourceDir}/build/"..name))
            configure=item
        end
    end
    for _,item in ipairs(p.buildPresets) do
        if item.name==name then
            assert(not build and item.configurePreset==name and not item.inherits
                and not item.condition and not item.configuration and not item.hidden)
            build=item
        end
    end
    assert(configure and build and (name=="clang-debug" or name=="gcc-debug"))
end

function M.peers(c)
    local list=need(S.related(c))
    local revisions={}
    for i,r in ipairs(list) do revisions[i]=r.revision end
    return N.hash(revisions),list
end

local function classify(v)
    local root=v.root
    local bytes,stamp=get(root,"CMakeLists.txt")
    assert(bytes,"Missing root CMakeLists.txt")
    v.listHash,v.listStamp=sha(bytes),stamp
    local p,stamp=get(root,".project.json")
    if require("core.project.metadata").external(p) then v.auto,v.autoStamp=p,stamp p=nil end
    local frag=get(root,fragment)
    v.fragment=frag and sha(frag) or false
    local presets,pstamp=get(root,"CMakePresets.json")
    v.presetHash=presets and sha(presets) or false
    v.presetStamp=pstamp
    local other=get(root,"CMakeUserPresets.json")
    v.manifest="absent"
    if p then
        local ok,_,expected=pcall(policy.manifest,p)
        v.manifest=not ok and "invalid or unsupported" or expected==frag and "managed" or "incomplete"
        return "Manifest "..v.manifest..". Preserve existing metadata and use ProjectReviewDeclarations."
    end
    local prior=require("core.project.ownership_store").load({root=root,build_dir=root.."/build/"..v.preset})
    if prior.revision or prior.missingRecord or get(root,marker) then
        return "Ownership history or prior transition exists. Review manually with ProjectReviewDeclarations."
    end
    if other then return "User presets present. Separate preset resolution required." end
    if not presets then
        v.setup=true
        return "Presetless project. Preview compatible presets before explicit configure."
    end
    if not pcall(preset_ok,presets,v.preset) then
        return "Need direct matching clang-debug or gcc-debug Ninja presets under build/<preset>."
    end
    v.configure=true
    local ctx={root=root,preset=v.preset,build_dir=root.."/build/"..v.preset}
    local e,err=R.inspect_evidence(ctx)
    if not e then return "Explicit configure required or evidence unavailable: "..err.code end
    local plan,c=e.plan,e.record.context
    v.context,v.revision,v.generation=c,e.record.revision,e.record.latest.index
    v.inputs,v.evidence=e.inputs,plan.fingerprint
    v.name=e.record.latest.graph.projects[1].name
    v.targets,v.hierarchy=plan.observed,plan.hierarchy
    v.peers,v.other=M.peers(c)
    v.names,v.shared,v.launchable={},{},0
    for _,x in ipairs(v.targets) do
        local name=x.identity.name
        if v.names[name] or x.issues.unresolved_relationship then
            return "Ambiguous target or unresolved relationship: "..name
        end
        v.names[name]=x.localKey
        if x.declaration and x.declaration.file==fragment then
            v.recoverable=v.recoverable or {}
            v.recoverable[name]=true
        end
        if name=="project_options" and x.identity.type=="INTERFACE_LIBRARY" and not x.identity.imported then
            v.optionsTarget=true
        end
        for _,s in ipairs(x.details.membership) do
            v.shared[s.path]=(v.shared[s.path] or 0)+1
        end
    end
    for _,t in ipairs(e.record.latest.graph.targets) do
        if t.type=="EXECUTABLE" and not t.imported and not t.symbolic and #t.artifacts==1
            and not ("/"..t.artifacts[1].path.."/"):find("/../",1,true) and not t.name:match("^%-")
            and not t.name:match("_tests$") and t.name~="benchmarks" then
            v.launchable=v.launchable+1
        end
    end
    if e.report.build or e.report.managed or plan.freshness~="verified" then
        return "Stale evidence. Explicitly configure again."
    end
    if c.generator~="Ninja" or c.multi or c.configuration~="Debug" or not model.valid_name(v.name)
        or not plan.capabilities.linkLibraries or not plan.capabilities.cmakeFiles then
        return "Unsupported context, name or File API coverage"
    end
    for _,item in pairs(v.inputs.files) do
        if item.reported and item.scope=="workspace" and item.state~="present" then
            return "Unavailable reported workspace input"
        end
    end
    local st,_,why=uv.fs_lstat(root.."/cmake")
    assert(why=="ENOENT" or st and st.type=="directory","Unsafe cmake directory")
    v.cmakeDirectory=st and IO.identity(st) or false
    if frag then
        if not v.recoverable or not v.optionsTarget then
            return "Fragment collision or missing declaration provenance / project_options interface"
        end
        v.recovery=true
        return "Fragment exists. Recovery needs a complete matching schema-1 candidate."
    end
    local list=uv.fs_lstat(root.."/CMakeLists.txt")
    if not list or list.uid~=uv.getuid() or list.mode%4096>=512 then
        return "Unsupported root list ownership or mode"
    end
    if #bytes>2097152-#hook-1 then return "Insufficient root file size allowance for hook" end
    if v.names.project_options or get(root,support) then return "Support declaration or file collision" end
    if #v.other>0 then return "Other recorded contexts cannot attest the new scope. Manual review required." end
    if not placement(bytes) then return "Unsafe or unsupported hook placement, control flow or duplicate support" end
    v.extension=true
    return "Choose a unique new managed main executable. Existing declarations remain external."
end

function M.inspect(path,preset)
    assert(type(path)=="string" and path:sub(1,1)=="/","Select an absolute project path")
    local root=assert(uv.fs_realpath(path),"Project directory unavailable")
    assert(root~="/" and not root:find("%c") and (preset=="clang-debug" or preset=="gcc-debug"),
        "Select a project and supported debug preset")
    local v={root=root,identity=IO.identity(uv.fs_stat(root)),preset=preset,targets={},other={},
        coverage="Selected configuration only. Environment, dynamic and external inputs may be unknown."}
    v.reason=classify(v)
    v.status=(v.extension or v.recovery or v.setup) and "needs_input" or "inspection_only"
    return v
end

local function scope(c,observation,manifest,frag)
    local plan=need(R.compare(nil,{context=c,bytes=manifest},
        {context=c,state="verified",observation=observation}))
    local report=policy.classify(plan,frag)
    assert(report.eligible and not next(report.incoming) and #plan.conflicts==0,
        report.reasons[1] or "External reference or ownership conflict")
    local item=observation.inputs.files[c.root.."/"..fragment]
    assert(item and item.reported and item.digest==sha(frag),"Missing or changed evaluated fragment")
    return plan
end

-- Deterministic object order for proposed files. Only used on validated IDE
-- data. Recovery preserves the supplied bytes including whitespace.
local function encode(value)
    if type(value)~="table" then return vim.json.encode(value) end
    local parts={}
    if vim.islist(value) then
        for i,v in ipairs(value) do parts[i]=encode(v) end
        return "["..table.concat(parts,",").."]"
    end
    local keys=vim.tbl_keys(value)
    table.sort(keys)
    for i,k in ipairs(keys) do parts[i]=vim.json.encode(k)..":"..encode(value[k]) end
    return "{"..table.concat(parts,",").."}"
end

function M.make(v,options,selection)
    local root,mode=v.root,options.mode
    assert((mode=="extension" or mode=="recovery" or mode=="setup") and v[mode],v.reason)
    local out={schema=1,mode=mode,status="candidate",root=root,preset=v.preset,identity=v.identity,
        selection=selection,cmakeDirectory=v.cmakeDirectory,context=v.context,revision=v.revision,
        inputs=v.inputs,generation=v.generation,evidence=v.evidence,peers=v.peers,files={},
        listStamp=v.listStamp,coverage=v.coverage,external=vim.deepcopy(v.names or {}),
        hierarchy=v.hierarchy,steps="Probe, verify graph, refresh, then explicit ProjectReviewDeclarations approval",
        rollback="Reverse unchanged edits on failure before commitment. Preserve conflicts for manual recovery."}
    local function add(path,content,original)
        if path==".project.json" then original=v.auto end
        local current,stamp
        if original then
            current,stamp=get(root,path)
            assert(current==original and stamp==(path==".project.json" and v.autoStamp or v.listStamp),"Changed file: "..path)
        else
            local _,_,code=uv.fs_lstat(root.."/"..path)
            assert(code=="ENOENT","Collision or unsafe destination: "..path)
        end
        table.insert(out.files,{path=path,content=content,after=sha(content),original=original,
            before=original and sha(original) or false,stamp=stamp})
    end
    if mode=="setup" then
        local json=require("core.project.whole_project").generate_presets()
        add("CMakePresets.json",encode(IO.decode(json)).."\n")
        out.steps="Only create six generic presets. Configure with F4."
        return out
    end
    -- A checkout on a different workstation must also fail closed without
    -- private ownership history. Install first, remove last on rollback.
    add(marker,"This project requires explicit ProjectReviewDeclarations approval before managed edits.\n")
    if mode=="extension" then
        local name=options.target
        assert(model.valid_name(name) and not v.names[name],"Invalid or occupied target name")
        local m=model.new({name=v.name,standard=options.standard or 20,compiler=v.preset:match("^%a+")})
        local source=name..".cpp"
        assert(not v.shared[root.."/"..source],"Destination already registered externally")
        if selection=="all" and v.launchable==0 then
            assert(options.soleLaunch==true,"Explicitly allow the new sole run target or select an existing target")
            out.soleLaunch=true
        end
        m.main_target,m.targets[1]=name,model.target(name,"executable",{source},{})
        model.validate(m)
        out.manifest=encode(m).."\n"
        out.model,out.fragment=policy.manifest(out.manifest)
        out.support=("add_library(project_options INTERFACE)\n"
            .."target_compile_features(project_options INTERFACE cxx_std_%d)\n"
            ..'include("${CMAKE_CURRENT_LIST_DIR}/targets.cmake")\n'):format(m.cpp_standard)
        local original=get(root,"CMakeLists.txt")
        assert(sha(original)==v.listHash,"CMakeLists changed")
        out.append=(original:sub(-1)=="\n" and "" or "\n")..hook
        add(source,"int main() { return 0; }\n")
        add(fragment,out.fragment)
        add(support,out.support)
        add(".project.json",out.manifest)
        add("CMakeLists.txt",original..out.append,original)
    else
        local path=options.candidate
        assert(model.valid_path(path) and path:match("%.json$") and not ("/"..path):find("/%.")
            and path~="CMakePresets.json" and path~="CMakeUserPresets.json",
            "Supply a project-relative candidate JSON file")
        out.manifest,out.candidateStamp=get(root,path)
        assert(out.manifest,"Complete candidate required")
        out.candidate=path
        out.model,out.fragment=policy.manifest(out.manifest)
        assert(out.model.name==v.name and out.model.default_preset==v.preset and sha(out.fragment)==v.fragment,
            "Candidate name, preset or exact generated bytes disagree")
        local record=need(S.load(v.context))
        assert(record.revision==v.revision,"Stale recovery evidence")
        scope(v.context,record.latest,out.manifest,out.fragment)
        for _,r in ipairs(v.other) do scope(r.context,r.latest,out.manifest,out.fragment) end
        for name in pairs(v.recoverable) do
            assert(model.find_target(out.model,name),"Unrepresented declaration in generated scope")
        end
        out.recovered={}
        for _,t in ipairs(out.model.targets) do
            out.recovered[t.name]=out.external[t.name]
            out.external[t.name]=nil
        end
        add(".project.json",out.manifest)
    end
    return out
end

-- Compare the existing redacted projection after relocating only known
-- absolute build artifacts of the temporary build. Other differences fail
-- closed, including ambiguous changes to generated inputs or compile flags.
function M.verify(p,c,obs)
    for k,value in pairs(p.context) do
        if k~="build_dir" and k~="buildIdentity" then
            assert(c[k]==value,"Changed "..k)
        end
    end
    local plan=scope(c,obs,p.manifest,p.fragment)
    assert(vim.deep_equal(plan.hierarchy,p.hierarchy),"Project hierarchy changed")
    local files=obs.inputs.files
    if p.support then
        local input=files[p.root.."/"..support]
        assert(input and input.reported and input.digest==sha(p.support),"Extension hook not evaluated")
    end
    local before=p.inputs.files
    for path,item in pairs(before) do
        if item.scope=="workspace" and item.reported and path~=p.root.."/CMakeLists.txt" then
            assert(files[path] and files[path].reported and item.digest==files[path].digest,
                "Original configuration input changed: "..path)
        end
    end
    for path,item in pairs(files) do
        if item.scope=="workspace" and item.reported and not (before[path] and before[path].reported) then
            assert(p.support and (path==p.root.."/"..support or path==p.root.."/"..fragment),
                "Unexpected workspace input: "..path)
        end
    end
    local copy=vim.deepcopy(obs)
    for _,t in ipairs(copy.graph.targets) do
        for _,a in ipairs(t.artifacts) do
            if IO.inside(c.build_dir,a.absolutePath) then
                a.absolutePath=p.context.build_dir..a.absolutePath:sub(#c.build_dir+1)
            end
        end
    end
    local view=N.evaluate(copy,c)
    for name,key in pairs(vim.tbl_extend("error",p.external,p.recovered or {})) do
        local list=view.names[name]
        assert(list and #list==1 and list[1].key==key,"External target changed: "..name)
    end
    for name,list in pairs(view.names) do
        assert(#list==1 and (p.external[name] or plan.managedTargets[name]
            or (p.support and name=="project_options" and list[1].identity.type=="INTERFACE_LIBRARY")),
            "Unplanned or ambiguous declaration: "..name)
    end
    return true
end

return M
