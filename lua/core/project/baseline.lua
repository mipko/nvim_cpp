-- A private immutable record is published by one journaled metadata pointer.
-- Ordinary F4 observations can never advance this pointer.
local M={}
local api,uv,sha=vim.api,vim.uv,vim.fn.sha256
local io=require("core.project.observation_io")
local C=require("core.project.configuration")
local J=require("core.project.journal")
local E=require("core.execution")
local meta=require("core.project.metadata")
local hash=require("core.project.reconciliation_model").hash
local manifest=".project.json"
local limit=2097152
local roots={"CMakeLists.txt","CMakePresets.json"}
local function read(root,rel)
    local bytes,why,st=io.read(root,root.."/"..rel,limit)
    assert(bytes or why=="missing","Cannot safely read "..rel)
    return bytes or false,st and io.stamp(st)
end
local function current(root,extra)
    local files={}
    for _,rel in ipairs({manifest,"CMakeLists.txt","CMakePresets.json","CMakeUserPresets.json","cmake/targets.cmake"}) do
        files[rel]=read(root,rel)
    end
    for rel in pairs(extra or {}) do files[rel]=read(root,rel) end
    return files
end
-- Restrict automatic reconstruction to the closed native template.
-- This proves representation only, never authority to edit or execute.
function M.native(root)
    local ok,match=pcall(function()
        local files=current(root)
        local m,fragment=require("core.project.ownership_policy").manifest(files[manifest])
        local g=require("core.project.generator")
        return files["CMakeLists.txt"]==g.cmake_lists(m) and files["cmake/targets.cmake"]==fragment
            and not files["CMakeUserPresets.json"]
            and vim.deep_equal(C.decode(files["CMakePresets.json"]),C.decode(g.presets(m)))
    end)
    return ok and match
end

local function private(data)
    local dir=C.directory(true)
    local bytes=vim.json.encode(data)
    local id=sha(bytes)
    local name="cmake-"..id..".json"
    local prior,why=io.read(dir,dir.."/"..name,12*1024^2,true)
    if not prior and why=="missing" then
        io.replace(dir,name,bytes,false,12*1024^2,assert,nil,true)
    else assert(prior==bytes,"Private project record is unavailable") end
    return id,dir.."/"..name
end
local function load(root,id)
    local dir=C.directory(false)
    if not dir or type(id)~="string" or #id~=64 or not id:match("^%x+$") then return end
    local data=io.read(dir,dir.."/cmake-"..id..".json",12*1024^2,true)
    if not data or sha(data)~=id then return end
    local b=io.decode(data)
    if b.root==root and b.identity==E.identity(root) and b.schema==1 then return b end
end

-- Compare tokens of top-level commands only for a declaration summary.
-- Conditional effects and actual target membership come from the codemodel.
local function declarations(bytes)
    local parser=vim.treesitter.get_string_parser(bytes,"cmake")
    local tree=parser:parse()[1]:root()
    assert(not tree:has_error())
    local tokens,targets={},{}
    local function visit(node)
        if node:type():find("comment") then return end
        if node:child_count()==0 then tokens[#tokens+1]=vim.treesitter.get_node_text(node,bytes) end
        for child in node:iter_children() do visit(child) end
    end
    for node in tree:iter_children() do
        local start=#tokens+1
        visit(node)
        if node:type()=="normal_command" then
            local cmd=tokens[start]:lower()
            local name=tokens[start+2]
            if cmd=="project" then targets.project=name end
            if (cmd=="add_library" or cmd=="add_executable" or cmd=="add_custom_target" or cmd=="target_sources")
                and name and name:match("^[%w_.+-]+$") then
                targets[name]=(targets[name] or "")..table.concat(tokens," ",start)
            end
        end
    end
    return tokens,targets
end
local function presets(root)
    local ok,cat=pcall(C.catalog,root)
    if not ok then return {},nil,tostring(cat) end
    local values={}
    for id,s in pairs(cat.entries) do
        values[id]={generator=s.generator,configuration=s.configuration,compiler=s.compilerPath,
            directory=s.dir,sanitizers=s.sanitizers,toolchain=s.toolchain}
    end
    return values,cat
end
local function diff_keys(a,b,fn)
    local keys=vim.tbl_keys(vim.tbl_extend("force",a,b))
    table.sort(keys)
    for _,key in ipairs(keys) do if not vim.deep_equal(a[key],b[key]) then fn(key,a[key],b[key]) end end
end
local function model_digest(m)
    local copy=vim.deepcopy(m)
    copy.ide_baseline,copy.revision=nil,nil
    return hash(copy)
end
local function summary(v)
    local b=v.base
    local changes=v.changes
    local function add(msg) changes[#changes+1]=msg end
    local comparable=true
    if b.model and b.model~=model_digest(v.model) then
        add("~ IDE project data changed")
        v.unavailable="Project metadata differs from the approved model"
    end
    local found,cache=pcall(C.cache,v.root,b.dir)
    if not found or not cache or b.cache and b.cache~=cache.digest then
        comparable=false
        table.insert(v.details,"Build cache is missing or changed for "..b.name)
    end
    diff_keys(b.presets,v.presets,function(id,a,z)
        if not a or not z then return add((a and "- Removed preset   " or "+ Added preset   ")..id) end
        diff_keys(a,z,function(k,x,y)
            add("~ "..id.." / "..k.."    "..tostring(x or "default").." → "..tostring(y or "default"))
        end)
    end)
    for _,rel in ipairs(roots) do
        local old,now=b.files[rel],v.files[rel]
        if old~=now then
            if not old or not now then v.unavailable="Missing original or current "..rel
            else v.restore[rel]=old end
            if rel=="CMakeLists.txt" then
                local ok,a,aa=pcall(declarations,old)
                local ok2,z,zz=pcall(declarations,now)
                if not ok or not ok2 then comparable=false
                elseif not vim.deep_equal(a,z) then
                    comparable=false
                    diff_keys(aa,zz,function(id,x,y)
                        add((id=="project" and "~ Project declaration   " or not x and "+ Added declaration   "
                            or not y and "- Removed declaration   " or "~ Changed declaration   ")..id)
                    end)
                end
            else
                local ok,same=pcall(function() return vim.deep_equal(io.decode(old),io.decode(now)) end)
                if not ok or not same then comparable=false end
            end
        end
    end
    for rel,digest in pairs(b.inputs) do
        local data=v.files[rel]
        if (data and sha(data) or false)~=digest then
            v.unavailable=rel.." is outside the two-file restore scope"
            comparable=false
            table.insert(v.details,"Changed input  "..rel)
        end
    end
    if not next(v.restore) then v.unavailable=v.unavailable or "No approved CMake files differ" end
    if b.environment~=C.environment() then comparable=false table.insert(v.details,"Compiler environment changed") end
    if not v.catalog then comparable=false end
    if #changes>0 then return "changed" end
    if comparable and not b.uncertain then return "clean" end
    return "validate"
end

-- Generated manifests are part of the checked fragment authoring scope.
-- Keep their approved view private so its publication cannot itself cause drift.
local function generated(v)
    local dir=C.directory(false)
    v.pointer="generated-"..sha(v.root..":"..v.identity)..".json"
    v.revision=false
    if not dir then return end
    local id,why,st=io.read(dir,dir.."/"..v.pointer,64,true)
    if not id and why=="missing" then return end
    assert(id and #id==64 and id:match("^%x+$"),"Invalid private project reference")
    v.revision=io.stamp(st)..":"..sha(id)
    return load(v.root,id)
end

function M.inspect(root)
    local v={root=root,identity=assert(E.identity(root)),tab=api.nvim_get_current_tabpage(),
        name=vim.fs.basename(root),changes={},details={},restore={},ctx=require("core.cmake").project_context() or {}}
    if J.pending(root) then v.state="recover" v.reason="Interrupted project operation. Inspect :ProjectRecover." return v end
    local raw=read(root,manifest)
    if raw then
        v.external=meta.external(raw)
        local ok,m=pcall(require("core.project.model").load,root)
        if not v.external and not ok then
            v.state="recover" v.reason="Cannot read .project.json. Preserve it and inspect the original." return v
        end
        v.model=v.external or m
        v.name=v.model.name
        if v.external then v.base=load(root,v.model.ide_baseline)
        else v.base=generated(v) end
    end
    v.files=current(root,v.base and v.base.inputs)
    v.presets,v.catalog,v.issue=presets(root)
    v.catalogHash=v.catalog and v.catalog.hash
    if not raw then
        v.state="external"
        local ok,_,names=pcall(declarations,v.files["CMakeLists.txt"])
        if ok and names.project then v.name=names.project end
    elseif v.base then
        v.state=summary(v)
    else
        v.unavailable="No verified prior CMake configuration exists"
        v.state="missing"
    end
    return v
end

function M.recheck(v,files)
    assert(v.tab==api.nvim_get_current_tabpage() and E.root()==v.root and E.identity(v.root)==v.identity,
        "Workspace changed. Reopen the project review.")
    if not files and v.catalogHash then
        assert(C.catalog(v.root).hash==v.catalogHash,"Preset inputs changed after preview. Review again.")
    end
    local now=current(v.root,v.base and v.base.inputs)
    for rel,value in pairs(files or v.files) do
        assert(value==now[rel],rel.." changed after preview. Review the new changes.")
    end
    for _,buf in ipairs(api.nvim_list_bufs()) do
        local name=api.nvim_buf_get_name(buf)
        if vim.bo[buf].modified and io.inside(v.root,uv.fs_realpath(name) or name) then
            error("Save "..name.." before applying project changes.",0)
        end
    end
end

local function replace(j,rel,bytes)
    local path=j.root.."/"..rel
    local e=J.check(j,path)
    if e.before then require("core.project.transactions").restore_checked(path,e.bytes,bytes,e.stamp)
    else
        local fd,tmp=uv.fs_mkstemp(j.root.."/.metadata-XXXXXX")
        assert(fd,tmp)
        local identity=io.identity(uv.fs_fstat(fd))
        local ok,why=pcall(function()
            assert(uv.fs_write(fd,bytes,0)==#bytes)
            assert(uv.fs_fsync(fd))
            assert(uv.fs_close(fd))
            fd=nil
            assert(io.read(j.root,tmp,limit,true)==bytes)
            J.check(j,path)
            assert(uv.fs_link(tmp,path))
        end)
        if fd then uv.fs_close(fd) end
        if (uv.fs_lstat(tmp) and io.identity(uv.fs_lstat(tmp)))==identity then assert(uv.fs_unlink(tmp)) end
        assert(ok,why)
    end
    J.written(j,path)
end
function M.restore(v,s)
    M.recheck(v)
    assert(v.base and not v.unavailable and next(v.restore),"Restore unavailable")
    local _,backup=private({root=v.root,files=vim.tbl_map(function(x) return v.files[x] end,roots),names=roots})
    v.backup=backup
    v.journal=J.start(v.root,"restore",v.restore,v.files)
    for rel,data in pairs(v.restore) do replace(v.journal,rel,data) end
    v.expected=vim.tbl_extend("force",v.files,v.restore)
    M.recheck(v,v.expected)
    if not s.tree then
        local latest=C.preset(v.root,s.name)
        assert(latest.dir==s.dir,"Restored preset location differs from the plan")
        for k in pairs(s) do s[k]=nil end
        for k,val in pairs(latest) do s[k]=val end
    end
    s.selected=v.base.configuration
end

local function graph(p)
    local view=meta.project(p.root,p.last_discovery,p.configuration)
    local targets={}
    for _,t in ipairs(view.targets) do targets[t.directory.." / "..t.name]=hash(t) end
    return view,targets
end
function M.publish(v,p,mode)
    M.recheck(v,v.expected)
    local view,targets=graph(p)
    local b=v.base
    if mode=="restore" or mode=="validate" then
        assert(b and b.dir==p.dir and b.name==p.preset and b.configuration==p.configuration,"Different validation context")
        diff_keys(b.targets,targets,function(name,x,y)
            table.insert(v.changes,(not x and "+ Added target   " or not y and "- Removed target   " or "~ Changed target   ")..name)
        end)
        if mode=="restore" then
            assert(#v.changes==v.initial and b.generator==p.last_discovery.generator.name
                and b.environment==C.environment(),"Restored graph or environment differs from approved project")
            J.commit(v.journal)
            return
        end
        v.state=#v.changes>0 and "changed" or "verified"
        return
    end
    local record={root=v.root,identity=v.identity,schema=1,files={},inputs={},targets=targets,
        name=p.preset,configuration=p.configuration,dir=p.dir,tree=p.tree,
        generator=p.last_discovery.generator.name,environment=C.environment(),presets=presets(v.root)}
    for _,key in ipairs(roots) do record.files[key]=v.files[key] end
    for file,entry in pairs(p.last_inputs.files) do
        local rel=file:sub(#v.root+2)
        if entry.scope=="workspace" and rel~=manifest and record.files[rel]==nil then
            record.inputs[rel]=entry.digest or false
        end
        assert(rel~=manifest or not entry.reported,"CMake consumes .project.json. Cannot safely replace it.")
    end
    record.uncertain=p.last_inputs.globs>0 or not p.last_inputs.cmakeFiles
    record.cache=p.cache and p.cache.digest
    if v.pointer then
        record.model=model_digest(v.model)
        local id=private(record)
        io.replace(C.directory(true),v.pointer,id,v.revision,64,assert,function() M.recheck(v) end,true)
        return
    end
    for k,x in pairs(v.external or {}) do if view[k]==nil and k~="revision" then view[k]=x end end
    record.model=model_digest(view)
    view.ide_baseline=private(record)
    if view.schema_version==2 then view.revision=hash(view) end
    local bytes=vim.json.encode(view).."\n"
    assert(#bytes<=limit,"Project metadata too large")
    M.recheck(v)
    v.journal=J.start(v.root,"integration",{[manifest]=bytes},v.files)
    replace(v.journal,manifest,bytes)
    J.commit(v.journal)
end

function M.after_edit(p)
    local v=M.inspect(p.root)
    if not v.pointer or not v.base or v.base.name~=p.preset or v.base.dir~=p.dir then return end
    for _,path in ipairs(roots) do if v.base.files[path]~=v.files[path] then return end end
    for rel,digest in pairs(v.base.inputs) do
        if rel~="cmake/targets.cmake" and (v.files[rel] and sha(v.files[rel]) or false)~=digest then return end
    end
    M.publish(v,p,"edit")
end
return M
