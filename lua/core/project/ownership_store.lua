-- One current and one previous decision for each approved exact context.
-- A project-wide slot prevents a preset switch from restoring legacy access.
local S=require("core.project.snapshot")
local IO=require("core.project.observation_io")
local N=require("core.project.reconciliation_model")
local policy=require("core.project.ownership_policy")
local R=require("core.project.reconciliation")
local sha=vim.fn.sha256
local check=N.check
local M={}
local limit=16*1024^2
local name="decision.json"

local function digest(value)
    check(type(value)=="string" and #value==64 and value:match("^%x+$"),"invalid_decision")
end

function M.pair(d)
    return {schema=1,agreed=true,id=d.id,manifestHash=d.manifestHash,indexHash=d.indexHash,
        ours={context=d.context,bytes=d.bytes},
        theirs={context=d.context,state="historical",observation=d.observation}}
end

local function decision_id(d)
    return N.hash({d.schema,d.kind,d.parent,d.timestamp,d.context,d.key,d.manifestHash,
        d.indexHash,d.snapshot,d.plan,d.scope,d.evidence,d.peers,N.hash(d.observation)})
end

function M.decision(view,kind)
    local o=view.record.latest
    local current=view.store.current
    local d={schema=1,kind=kind,timestamp=os.time(),context=view.context,key=assert(S.key(view.context)),
        parent=current and current.id or false,bytes=view.bytes,manifestHash=sha(view.bytes),
        snapshot=view.record.revision,indexHash=o.index.hash,observation=o,
        plan=view.plan.fingerprint,scope=view.scope,evidence=view.binding,peers=view.peers}
    d.id=decision_id(d)
    return d
end

local function validate(d,c)
    check(d.schema==1 and type(d.timestamp)=="number" and d.timestamp>0
        and (d.kind=="review" or d.kind=="controlled" and d.parent)
        and type(d.snapshot)=="string" and #d.snapshot>64,"invalid_decision")
    check(d.context.root==c.root and d.context.rootIdentity==c.rootIdentity,"identity_mismatch")
    N.context(d.context)
    digest(d.key)
    digest(d.plan)
    digest(d.evidence)
    digest(d.peers)
    if d.parent~=false then digest(d.parent) end
    check(decision_id(d)==d.id,"invalid_decision")
    local _,fragment=policy.manifest(d.bytes)
    local o=d.observation
    S.validate_observation(d.context,o)
    local pair=M.pair(d)
    N.pair(pair,d.context,o.capabilities)
    local f=o.inputs.files[c.root.."/cmake/targets.cmake"]
    check(f and f.reported and f.digest==sha(fragment),"invalid_fragment")
    local plan=assert(R.compare(nil,pair.ours,{context=d.context,state="verified",observation=o}))
    local proof=require("core.project.subproject_registry").proof(d.scope.composition,d.context,o)
    check(vim.deep_equal(policy.scope(plan,fragment,d.scope.composition),d.scope)
        and policy.classify(plan,fragment,proof).eligible,"invalid_scope")
end

-- Read v1 without publishing a migration. All keys are exact snapshot
-- identities. Historical lineage is local to each context in v2.
-- Cache one validated encoding, never a decision about the live project.
-- Callers still perform private-path checks and read every byte. Neither
-- the decoded cache nor its mutable child tables escape to consumers.
local memo
local function decode(bytes,c)
    if memo and memo.bytes==bytes and memo.root==c.root and memo.identity==c.rootIdentity then
        local data=vim.deepcopy(memo.value)
        local key=c.rootIdentity and assert(S.key(c))
        local selected=data.contexts[key]
        data.current,data.previous=nil,nil
        if selected then
            check(vim.deep_equal(c,selected.current.context),"identity_mismatch")
            data.current,data.previous=selected.current,selected.previous
        end
        return data
    end
    local outer=IO.decode(bytes)
    check(outer.schema==1 or outer.schema==2,"unsupported_schema")
    check(type(outer.payload)=="string" and sha(outer.payload)==outer.checksum,"corrupt_decision")
    local data=IO.decode(outer.payload)
    if outer.schema==1 then
        local d=data.current
        data={contexts={[d.key]=data},shared=d.key,pending=vim.empty_dict(),legacy=true}
    end
    check(type(data.contexts)=="table" and vim.tbl_count(data.contexts)<=12,"context_limit")
    check(data.contexts[data.shared] and type(data.pending)=="table"
        and vim.tbl_count(data.pending)<=16,"invalid_collection")
    for key,item in pairs(data.contexts) do
        local d=item.current
        validate(d,c)
        check(key==d.key,"invalid_context_key")
        if item.previous~=false then validate(item.previous,c) end
        check(d.parent==(item.previous and item.previous.id or false),"invalid_lineage")
    end
    for key,revision in pairs(data.pending) do digest(key) digest(revision) end
    if data.migration then
        local m=data.migration
        validate(m.current,c)
        if m.previous~=false then validate(m.previous,c) end
        check(m.current.parent==(m.previous and m.previous.id or false),"invalid_lineage")
    end
    local key=c.rootIdentity and assert(S.key(c))
    local selected=data.contexts[key]
    if selected then
        check(vim.deep_equal(c,selected.current.context),"identity_mismatch")
        data.current,data.previous=selected.current,selected.previous
    end
    data.schema=outer.schema
    memo={root=c.root,identity=c.rootIdentity,bytes=bytes,value=vim.deepcopy(data)}
    return data
end

local function folder(c,create)
    local dir,err=S.ownership_dir(c,create)
    if not dir and not create and err.code=="missing" then return end
    if not dir then error(err,0) end
    return dir
end

function M.load(c,expected)
    local dir=folder(c,false)
    if not dir then return {revision=false} end
    local bytes,why,st=IO.read(dir,dir.."/"..name,limit,true)
    if why=="missing" then return {revision=false,missingRecord=true} end
    check(bytes,why)
    local revision=IO.stamp(st)..":"..sha(bytes)
    if expected and revision==expected then return {revision=revision} end
    local data=decode(bytes,c)
    data.revision=revision
    return data
end

function M.encode(prior,decision,pending)
    local contexts=vim.tbl_extend("force",prior.contexts or {},{
        [decision.key]={current=decision,previous=prior.current or false}})
    check(vim.tbl_count(contexts)<=12,"context_limit")
    local waiting=vim.deepcopy(pending or prior.pending or vim.empty_dict())
    waiting[decision.key]=nil
    local data={contexts=contexts,shared=decision.key,pending=waiting}
    -- Preserve the entire original pair even after advancing its current slot.
    if prior.legacy then data.migration=prior.contexts[prior.shared]
    elseif prior.migration then data.migration=prior.migration end
    local payload=vim.json.encode(data)
    local bytes=vim.json.encode({schema=2,payload=payload,checksum=sha(payload)})
    check(#bytes<=limit,"resource_limit")
    return bytes
end

function M.save(prior,decision,revalidate,pending)
    local c=decision.context
    local bytes=M.encode(prior,decision,pending)
    decode(bytes,c)
    check(S.key(c)==decision.key,"identity_mismatch")
    local dir=folder(c,true)
    IO.replace(dir,name,bytes,prior.revision,limit,check,revalidate)
    return #bytes
end

return M
