-- Private, bounded observations. No persisted authorization or synchronized BASE.
local M = {}
local fs = require("core.project.observation_io")
local graph = require("core.project.snapshot_graph")
local uv = vim.uv
local hash = vim.fn.sha256
local MAX_SIZE, MAX_KEYS = 16*1024^2, 16
local function require_ok(ok,code)
    if not ok then error({code=code,stage="snapshot",message="Observation state: "..code},0) end
    return ok
end

local function guard(fn,...)
    local ok,value=pcall(fn,...)
    if ok then return value end
    if type(value)=="table" and value.code then return nil,value end
    return nil,{code="invalid_state",stage="snapshot",message="Invalid observation or filesystem failure"}
end

local function directory(path)
    assert(type(path)=="string" and path:sub(1,1)=="/" and not path:find("%z"))
    local st=uv.fs_stat(path)
    require_ok(st and st.type=="directory" and uv.fs_realpath(path)==path,"identity_mismatch")
    return fs.identity(st)
end

local function label(value)
    assert(value==nil or type(value)=="string")
    return value~=nil and value or false
end

local function context(result,configuration)
    local c=result.context
    local v=result.cmakeVersion
    local g=result.generator
    local selected,why=require("core.project.discovery").select(result,configuration)
    if not selected then error(why,0) end
    return {root=c.root,build_dir=c.build_dir,preset=c.preset,configuration=selected.name,
        generator=g.name,platform=g.platform,multi=g.multiConfig,cmake=v.string,
        discovery=result.schema,minor=result.codemodelVersion.minor,
        rootIdentity=directory(c.root),buildIdentity=directory(c.build_dir)}
end

-- Ordered JSON tuples keep empty labels distinct from unknown (false).
local function bucket(c)
    return hash(vim.json.encode({1,c.root,c.build_dir,label(c.preset)}))
end

-- A stored key identifies the context tuple only. Never use it to
-- establish that either directory still exists or belongs to this session.
local function stored_key(c)
    assert(type(c.generator)=="string" and type(c.multi)=="boolean" and type(c.cmake)=="string"
        and c.discovery==1 and type(c.minor)=="number")
    assert(fs.valid_identity(c.rootIdentity) and fs.valid_identity(c.buildIdentity))
    return hash(vim.json.encode({bucket(c),c.rootIdentity,c.buildIdentity,label(c.configuration),
        c.generator,label(c.platform),c.multi,c.cmake,c.discovery,2,c.minor}))
end

local function key(c)
    require_ok(c.rootIdentity==directory(c.root) and c.buildIdentity==directory(c.build_dir),"identity_mismatch")
    return stored_key(c)
end

local function entries(dir,limit)
    local stream=assert(uv.fs_opendir(dir,nil,limit+1))
    local result={}
    repeat
        local batch,err=stream:readdir()
        if err then stream:closedir() error("Cannot enumerate observations") end
        if not batch then break end
        vim.list_extend(result,batch)
    until #result>limit
    assert(stream:closedir())
    require_ok(#result<=limit,"record_limit")
    return result
end

local function walk(c,endpoint,create)
    local state=vim.fn.stdpath("state")
    require_ok(state:sub(1,1)=="/" and state==vim.fs.normalize(state,{expand_env=false})
        and not fs.inside(c.root,state) and not fs.inside(c.build_dir,state),"unsafe_state")
    local path="/"
    require_ok(not fs.inside(c.root,endpoint) and not fs.inside(c.build_dir,endpoint),"unsafe_state")
    for part in endpoint:gmatch("[^/]+") do
        path=vim.fs.joinpath(path,part)
        local st,_,code=uv.fs_lstat(path)
        if not st and code=="ENOENT" then
            if not create then return nil end
            if path==endpoint then
                require_ok(#entries(vim.fs.dirname(endpoint),256)<256,"record_limit")
            end
            require_ok(uv.fs_mkdir(path,448),"mkdir_failed")
            st=uv.fs_lstat(path)
        end
        require_ok(st and st.type=="directory","unsafe_state")
        if path:len()>state:len() then
            require_ok(st.uid==uv.getuid() and st.mode%64==0,"permissions")
        end
    end
    require_ok(uv.fs_realpath(path)==path,"unsafe_state")
    return path
end

-- Keep v1 addresses stable, even if space later opens in the flat store.
-- Only new buckets spill over. A second history must never win by priority.
local function locations(c,ownership,peer)
    local base=vim.fn.stdpath("state")..(ownership and "/cpp-ownership-v1" or "/cpp-observations-v1")
    local id=ownership and hash(c.root) or peer or bucket(c)
    return base.."/"..id,base.."-shards/"..id:sub(1,2).."/"..id
end

local function folder(c,create,ownership,peer)
    local flat,overflow=locations(c,ownership,peer)
    local first=walk(c,flat,false)
    local other=walk(c,overflow,false)
    require_ok(not (first and other),"ambiguous_state")
    if first or other then return first or other end
    require_ok(create,"missing")
    local parent=vim.fs.dirname(flat)
    if walk(c,parent,false) and #entries(parent,256)==256 then
        return walk(c,overflow,true)
    end
    return walk(c,flat,true)
end

function M.observation_paths(c) return locations(c) end

local function names(dir)
    local files=entries(dir,MAX_KEYS)
    for _,entry in ipairs(files) do
        require_ok(#entry.name==69 and entry.name:match("^%x+%.json$"),"unexpected_state")
    end
    return files
end

local function digest(value)
    assert(type(value)=="string" and #value==64 and value:match("^%x+$"))
end

local function validate_observation(c,o)
    assert(type(o.index)=="table" and type(o.objects)=="table" and not vim.islist(o.objects))
    assert(type(o.timestamp)=="number" and (o.origin=="configure" or o.origin=="managed"))
    assert(o.freshness=="observed_after_configure" and o.graph.name==c.configuration)
    assert(type(o.capabilities)=="table" and not vim.islist(o.capabilities) and vim.islist(o.diagnostics))
    assert(o.index.name:match("^index%-[%w_.+%-]+%.json$"))
    digest(o.index.hash)
    assert(o.objects[o.index.name]==o.index.hash)
    for name,d in pairs(o.objects) do
        assert(name:match("^[%w_@.+%-]+%.json$"))
        digest(d)
    end
    local a=o.inputs
    assert(a.root==c.root and a.build==c.build_dir and a.rootIdentity==c.rootIdentity
        and a.buildIdentity==c.buildIdentity and a.coverage=="incomplete" and a.freshness=="unknown")
    assert(type(a.files)=="table" and not vim.islist(a.files) and vim.islist(a.gaps))
    assert(a.generation==o.index.name and a.indexHash==o.index.hash and a.preset==label(c.preset))
    assert(({unknown=true,changed=true,new_inputs=true,tracked_unchanged=true})[o.correlation]
        and vim.islist(o.newInputs))
    local states={present=true,missing=true,restricted=true,unreadable=true,unsafe_path=true,close_failed=true}
    local roles={cmake=true,manifest=true,preset=true,fragment=true}
    local count,bytes=0,0
    for path,f in pairs(a.files) do
        count=count+1
        assert(path:sub(1,1)=="/" and #path<=4096 and roles[f.role] and states[f.state] and not path:find("%z"))
        if f.state=="present" then
            digest(f.digest)
            assert(type(f.identity)=="string" and type(f.stamp)=="string" and f.size>=0)
            bytes=bytes+f.size
        end
    end
    assert(a.files[c.root.."/CMakeLists.txt"] and count==a.count and count<=2048
        and bytes==a.bytes and bytes<=16*1024^2)
    graph.validate(o.graph)
end

local memo
local function decode(data,name,requested,id)
    id=id or bucket(requested)
    if memo and memo.data==data and memo.name==name then
        local cached=memo.record.context
        require_ok(cached.root==requested.root and bucket(cached)==id
            and stored_key(cached)..".json"==name,"identity_mismatch")
        return vim.deepcopy(memo.record)
    end
    -- A schema-1 envelope is flat. Reject deeply nested or extremely
    -- dense untrusted JSON before allowing the decoder to allocate it.
    local envelope=fs.decode(data)
    assert(type(envelope)=="table" and not vim.islist(envelope))
    require_ok(envelope.schema==1,"unsupported_schema")
    assert(type(envelope.payload)=="string" and hash(envelope.payload)==envelope.checksum)
    local record=fs.decode(envelope.payload)
    -- Never probe a directory named only by untrusted state.
    require_ok(record.context.root==requested.root and bucket(record.context)==id,"identity_mismatch")
    require_ok(stored_key(record.context)..".json"==name,"identity_mismatch")
    assert(record.synchronized==false and type(record.diverged)=="boolean")
    validate_observation(record.context,record.latest)
    if record.beforeDrift~=false then validate_observation(record.context,record.beforeDrift) end
    if record.protected~=false then validate_observation(record.context,record.protected) end
    memo={data=data,name=name,record=vim.deepcopy(record)}
    return record
end

local function read(dir,name,c)
    local data,reason,st=fs.read(dir,dir.."/"..name,MAX_SIZE,true)
    require_ok(data,reason)
    local record=decode(data,name,c)
    record.size=#data
    record.revision=fs.stamp(st)..":"..hash(data)
    return record
end

local function load(c)
    local name=key(c)..".json"
    local record=read(folder(c,false),name,c)
    require_ok(vim.deep_equal(record.context,c),"identity_mismatch")
    return record
end

-- Read the complete bounded bucket without dereferencing paths from disk.
-- A missing bucket is distinct from a listed file disappearing mid-read.
local function history(c)
    local dir,err=guard(folder,c,false)
    if not dir and err.code~="missing" then error(err,0) end
    local records,revisions,total={},{},0
    for _,entry in ipairs(dir and names(dir) or {}) do
        local r,why=guard(read,dir,entry.name,c)
        if not r and why.code=="missing" then require_ok(false,"concurrent_state") end
        if not r then error(why,0) end
        total=total+r.size
        require_ok(total<=64*1024^2,"record_limit")
        revisions[entry.name]=r.revision
        records[#records+1]=r
    end
    return {records=records,revisions=revisions}
end

local function find(c,inventory)
    local root=directory(c.root)
    inventory=inventory or history(c)
    if #inventory.records==0 then require_ok(false,"missing") end
    local build=directory(c.build_dir)
    local candidates,stale={},false
    for _,r in ipairs(inventory.records) do
        local x=r.context
        if not c.configuration or x.configuration==c.configuration then
            if x.rootIdentity==root and x.buildIdentity==build then
                candidates[#candidates+1]=r
            else stale=true end
        end
    end
    if #candidates==0 then require_ok(false,stale and "identity_mismatch" or "missing") end
    if #candidates==1 then return candidates[1] end
    -- Multiple tool versions may share the same live directories. Only a
    -- unique matching generation can disambiguate them, never file order.
    for i=2,#candidates do
        require_ok(candidates[i].context.configuration==candidates[1].context.configuration,"ambiguous_history")
    end
    local index=require("core.project.discovery").inspect_index(c)
    local found
    for _,r in ipairs(candidates) do
        if index and index.name==r.latest.index.name and index.hash==r.latest.index.hash then
            require_ok(not found,"ambiguous_history")
            found=r
        end
    end
    return require_ok(found,"ambiguous_history")
end

local function replace(dir,name,data,expected,c,options)
    require_ok(#data<=MAX_SIZE,"resource_limit")
    decode(data,name,c)
    fs.replace(dir,name,data,expected,MAX_SIZE,require_ok,function()
        require_ok(key(c)..".json"==name and folder(c,false)==dir,"identity_mismatch")
        if options.current then require_ok(options.current(),"concurrent_change") end
    end)
end

local known={}
local function record(c,result,inputs,options)
    options=options or {}
    require_ok(result.freshness=="observed_after_configure","uncorrelated")
    require_ok(vim.deep_equal(c,context(result,c.configuration)),"identity_mismatch")
    local selected=assert(require("core.project.discovery").select(result,c.configuration))
    local old,err=guard(load,c)
    if not old and err.code~="missing" then error(err,0) end
    local expected=old and old.revision or false
    if options.expected~=nil then require_ok(expected==options.expected,"concurrent_state") end
    require_ok(inputs.generation==result.index.name and inputs.indexHash==result.index.hash,"uncorrelated")
    local stable,why=require("core.project.discovery").verify(result.context,result)
    if not stable then
        why.observationInvalid=true
        error(why,0)
    end
    local started=uv.hrtime()
    local latest={
        graph=graph.project(selected),inputs=inputs,capabilities=result.capabilities,
        diagnostics={},index={name=result.index.name,hash=result.index.hash},
        objects=result.fingerprints,timestamp=os.time(),freshness=result.freshness,
        origin=options.managed and "managed" or "configure",
        correlation=options.correlation or "unknown",newInputs=options.newInputs or {},
    }
    for _,d in ipairs(result.diagnostics) do table.insert(latest.diagnostics,d.code) end
    local protected=old and (old.protected or old.latest) or false
    local drift=old and require("core.project.change_detection").compare(old.latest.inputs,inputs,true)
    local diverged=options.diverged or (old and old.diverged) or (drift and drift.managed and not options.managed)
    -- Keep the immediately preceding clean observation as well when the
    -- first detected drift occurs after earlier authorized edits.
    local prior=old and old.beforeDrift or false
    if diverged and old and not old.diverged and old.protected then prior=old.latest end
    local payload=vim.json.encode({context=c,latest=latest,protected=protected,beforeDrift=prior,synchronized=false,
        diverged=diverged or false})
    local bytes=vim.json.encode({schema=1,payload=payload,checksum=hash(payload)})
    if options.timings then options.timings.serialize=(uv.hrtime()-started)/1e6 end
    local dir=folder(c,true)
    local name=key(c)..".json"
    local entries=names(dir)
    require_ok(old or #entries<MAX_KEYS,"record_limit")
    if options.revisions then
        require_ok(vim.deep_equal(options.revisions,history(c).revisions),"concurrent_state")
    end
    replace(dir,name,bytes,expected,c,options)
    known[c.root]=known[c.root] or {}
    known[c.root][bucket(c)]=true
    return #bytes
end

-- Query only the active project. Snapshot directories are opaque hashes.
-- Include every configuration in this bucket, native preset build siblings
-- and any additional layout observed by this session. Never inspect another
-- project's state or follow a path supplied by an old observation.
local function related(c)
    local active=c.rootIdentity and key(c)..".json" or false
    local ids=vim.deepcopy(known[c.root] or {})
    ids[bucket(c)]=true
    local build=c.root.."/build"
    local st,_,code=uv.fs_lstat(build)
    require_ok(st and st.type=="directory" or code=="ENOENT","unsafe_build")
    if st then
        for _,entry in ipairs(entries(build,256)) do
            local dir=build.."/"..entry.name
            ids[bucket({root=c.root,build_dir=dir,preset=entry.name})]=true
            ids[bucket({root=c.root,build_dir=dir})]=true
        end
    end
    local result,bytes={},0
    local rootIdentity=directory(c.root)
    for id in pairs(ids) do
        local dir,err=guard(folder,c,false,false,id)
        if not dir and err.code~="missing" then error(err,0) end
        for _,entry in ipairs(dir and names(dir) or {}) do
            if entry.name~=active then
                local data,why=fs.read(dir,dir.."/"..entry.name,MAX_SIZE,true)
                require_ok(data,why)
                bytes=bytes+#data
                require_ok(bytes<=64*1024^2 and #result<16,"record_limit")
                local other=decode(data,entry.name,c,id)
                local peer=other.context
                -- A verified replacement in this exact logical configuration
                -- supersedes the old generation, never a different preset.
                local retired=active and id==bucket(c) and peer.configuration==c.configuration
                    and peer.generator==c.generator and peer.multi==c.multi and peer.platform==c.platform
                require_ok(retired or peer.rootIdentity==rootIdentity or active and id~=bucket(c),
                    "identity_mismatch")
                result[#result+1]={context=peer,latest=other.latest,revision=hash(data),
                    key=stored_key(peer),retired=retired,diverged=other.diverged}
            end
        end
    end
    table.sort(result,function(a,b) return a.revision<b.revision end)
    return result
end

function M.related(c) return guard(related,c) end

-- Reuse an already validated record only while its complete byte identity holds.
function M.revision(c)
    return guard(function()
        local dir=folder(c,false)
        local data,why,st=fs.read(dir,dir.."/"..key(c)..".json",MAX_SIZE,true)
        require_ok(data,why)
        return fs.stamp(st)..":"..hash(data)
    end)
end
function M.ownership_dir(c,create) return guard(folder,c,create,true) end
M.validate_observation=validate_observation

function M.context(...) return guard(context,...) end
function M.key(...) return guard(key,...) end
function M.load(...) return guard(load,...) end
function M.find(c) return guard(find,c) end
function M.history(c) return guard(history,c) end
function M.stored_key(c) return guard(stored_key,c) end
function M.previous(c)
    local inventory,err=M.history(c)
    if not inventory then return nil,err end
    local r,why=guard(find,c,inventory)
    return r,why,inventory
end
function M.record(...) return guard(record,...) end
function M.compare_reference(c)
    local rec,err=M.load(c)
    if not rec then return nil,err end
    return rec.protected or rec.latest
end

return M
