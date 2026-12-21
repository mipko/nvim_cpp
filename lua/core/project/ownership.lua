-- Generated declaration decisions are separate from snapshot history.
local M={}
local S=require("core.project.snapshot")
local R=require("core.project.reconciliation")
local N=require("core.project.reconciliation_model")
local policy=require("core.project.ownership_policy")
local store=require("core.project.ownership_store")
local IO=require("core.project.observation_io")
local execution=require("core.execution")
local check=N.check
local sha=vim.fn.sha256
local equal=vim.deep_equal
local unmanaged,seen={},{}
local health=""
local active
local permits=setmetatable({},{__mode="k"})

function M.status() return health end
function M.invalidate() health="" active=nil end
function M.unmanaged(root) return unmanaged[root]==true end
local function publish(root,state)
    health=unmanaged[root] and "CMAKE" or state
end
function M.stale(root)
    active=nil
    publish(root,"STALE")
end

local function guard(fn,...)
    local ok,value=pcall(fn,...)
    if ok then return value end
    local code=type(value)=="table" and value.code or "invalid_evidence"
    return nil,{code=code,message="ProjectReviewDeclarations: "..code..". Check evidence and configure explicitly if needed."}
end

local function must(value,err)
    if not value then error(err,0) end
    return value
end

-- At most one review may commit. Tie even a delayed response to the operation
-- epoch, target and directory that produced the visible review.
local function current(ticket)
    local c=require("core.cmake").project_context()
    check(active==ticket and c and not c.busy and c.root==ticket.root and c.preset==ticket.preset
        and c.target==ticket.target and c.epoch==ticket.epoch
        and execution.identity(ticket.root)==ticket.identity,"superseded_review")
end

local registry=require("core.project.subproject_registry")

local function peer_evidence(c,bytes,fragment,saved,transition)
    local ids,issues,labels,known={},{},{},{}
    local peers=must(S.related(c))
    for _,r in ipairs(peers) do
        ids[#ids+1]=r.revision
        local key=r.key
        known[key]=r.revision
        local slot=saved and saved.contexts and saved.contexts[key]
        local pending=transition or (saved and saved.pending)
        local label=(r.context.preset or "?").." / "..vim.json.encode(r.context.configuration)
        local state=slot and "historical approval" or "unreviewed history"
        if r.retired then
            state="previous generation (history only)"
        elseif pending and pending[key]==r.revision then
            -- Exactly this graph was checked before the authorized change.
            -- It cannot authorize a mutation in its own context until refreshed.
            state="pending explicit configure"
        else
            local p=must(R.compare(nil,{context=r.context,bytes=bytes},
                {context=r.context,state="verified",observation=r.latest}))
            local ok,proof=pcall(registry.proof,registry.read(c.root),r.context,r.latest)
            local other=policy.classify(p,fragment,ok and proof)
            if not ok then
                state="integration changed"
                issues[#issues+1]="Explicitly configure peer "..label.." for the current integrations"
            elseif not other.eligible or next(other.incoming) then
                state="conflict"
                issues[#issues+1]="Check other configuration "..label..": "
                    ..(other.reasons[1] or "external dependency")
            elseif slot then
                local d=slot.current
                state=d.snapshot:sub(-64)==r.revision and d.manifestHash==sha(bytes)
                    and "matching approval" or "stale approval"
            end
        end
        labels[#labels+1]=label.."  "..r.latest.index.name.."  "..state
            ..(r.diverged and "  historical drift" or "")
    end
    for key in pairs(saved and saved.contexts or {}) do
        if key~=S.key(c) and not known[key] then
            issues[#issues+1]="Missing recorded peer. Restore history and configure explicitly."
        end
    end
    return N.hash(ids),issues,labels,known
end

local function inspect(ctx,record,saved,transition,pause,preflight,intent)
    local loader=ctx.rootIdentity and S.load or S.find
    record=record or must(loader(ctx))
    local c=record.context
    if pause then pause() end
    local prior=saved or store.load(c)
    if pause then pause() end
    local d=prior.current
    if d then seen[c.root]=true end
    local same=d and equal(d.context,c)
    local options=same and {base=store.pair(d)} or nil
    if preflight and options and d.snapshot==record.revision then options.preflight=true end
    local evidence,err=R.inspect_evidence(c,options)
    if not evidence and options and (err.code=="incompatible_context" or err.code=="invalid_base") then
        options=nil
        evidence,err=R.inspect_evidence(c)
    end
    local v=must(evidence,err)
    if pause then pause() end
    check(record.revision==v.record.revision,"stale_evidence")
    local plan=v.plan
    v.context,v.store=c,prior
    local fragment=""
    local model
    if v.bytes then model,fragment=policy.manifest(v.bytes) end
    v.composition=registry.read(c.root)
    local proof=registry.proof(v.composition,c,record.latest)
    -- A reviewed removal supplies positive intent independent of absence
    -- in one graph. The original paired plan and all conflicts stay intact.
    local controlled=intent and options and options.base and v.bytes
        and sha(v.bytes)==intent.manifest and sha(fragment)==intent.fragment
    local scope=policy.classify(plan,fragment,proof,controlled)
    v.targets,v.incoming,v.reasons=scope.targets,scope.incoming,scope.reasons
    v.eligible=scope.eligible
    v.peers=N.hash({})
    local function block(reason)
        v.reasons[#v.reasons+1]=reason
        v.eligible=false
    end
    if model then
        for _,entry in ipairs(v.composition and v.composition.children or {}) do
            for _,target in ipairs(model.targets) do
                for _,list in ipairs({target.sources,target.headers}) do
                    for _,path in ipairs(list) do
                        if IO.inside(entry.path,path) then block("Managed registration inside child: "..path) end
                    end
                end
            end
            for _,link in ipairs(entry.links) do
                if not plan.managedTargets[link.parent] then block("Link requires a managed executable") end
            end
        end
        local inputs=record.latest.inputs.files
        local f=inputs[c.root.."/cmake/targets.cmake"]
        local m=inputs[c.root.."/.project.json"]
        local actual=IO.read(c.root,c.root.."/cmake/targets.cmake",2097152)
        if not actual or actual~=fragment then block("Generated fragment differs from the manifest") end
        if not f or not f.reported or f.digest~=sha(fragment) or not m or m.digest~=sha(v.bytes) then
            block("Observed manifest or fragment differs. Reconfigure after manual review")
        end
        if #plan.conflicts>0 then
            block("Unresolved historical relationship or declaration conflict. Review changes manually")
        end
        if not plan.capabilities.cmakeFiles or not plan.capabilities.linkLibraries then
            block("Required input or link evidence unavailable")
        end
        for _,item in pairs(inputs) do
            if item.scope=="workspace" and item.reported and item.state~="present" then
                block("Workspace configuration input unavailable")
                break
            end
        end
        for target,refs in pairs(scope.incoming) do
            block("External reference to "..target.." from "..table.concat(refs,", "))
        end
        local peers,issues,labels,known=peer_evidence(c,v.bytes,fragment,prior,transition)
        v.peerRevisions=known
        v.peerLabels=labels
        v.peers=peers
        for _,issue in ipairs(issues) do block(issue) end
        v.scope=policy.scope(plan,fragment,v.composition)
        if plan.freshness~="verified" then block("Current configured evidence required") end
        if v.report.build or v.report.managed then block("Tracked inputs changed. Reconfigure explicitly") end
    end
    table.sort(v.reasons)
    v.approved=v.eligible and same and options~=nil and d.snapshot==record.revision
        and d.key==S.key(c) and equal(d.scope,v.scope) and not prior.pending[d.key]
        and d.manifestHash==plan.evidence.manifest and equal(d.observation,record.latest) or false
    v.binding=N.hash({plan.fingerprint,prior.revision,v.peers,v.scope or false,v.reasons})
    v.state=not model and "CMAKE" or plan.freshness~="verified" and "STALE"
        or not v.eligible and "CONFLICT" or v.approved and "SYNC" or d and "STALE" or "REVIEW"
    for name,t in pairs(v.targets) do
        if plan.managedTargets[name] then
            if v.approved then t.state,t.registration="Managed","Managed"
            elseif v.incoming[name] then t.state="Conflicted" end
        end
    end
    return v
end

-- Recheck the exact validated bytes, tracked stamps, peer records and reply
-- objects before the write. No need to reconstruct the same semantic graph.
local function unchanged(v)
    local c=v.context
    check(S.revision(c)==v.record.revision,"stale_snapshot")
    local changes=require("core.project.change_detection")
    local captured=must(changes.capture(c,v.record.latest.inputs))
    table.sort(captured.gaps)
    check(equal(captured,v.inputs) and equal(must(changes.check(c,v.record.latest)),v.report),"stale_inputs")
    local ids={}
    for i,peer in ipairs(must(S.related(c))) do ids[i]=peer.revision end
    check(N.hash(ids)==v.peers,"stale_peers")
end

-- Review returns display data only. Never give UI code the stored bytes,
-- a permit, or a mutable decision to commit.
local function request(pause)
    active=nil
    local ctx=require("core.cmake").project_context()
    if not ctx then
        local root=vim.fs.root(vim.uv.cwd(),"CMakeLists.txt")
        check(root,"missing_project")
        root=vim.uv.fs_realpath(root)
        local managed=vim.uv.fs_lstat(root.."/.project.json")
        health=managed and "REVIEW" or "CMAKE"
        return {root=root,state=health,standalone=true,eligible=false,
            reasons={"No supported presets. Supply compatible presets manually, then select one with F4."}}
    end
    check(not ctx.tree,"Choose a native preset in F4 before reviewing declarations")
    check(not ctx.busy,"busy_project")
    check(not require("core.project.journal").pending(ctx.root),"use_ProjectRecover")
    local ticket={root=ctx.root,preset=ctx.preset,target=ctx.target,epoch=ctx.epoch,
        identity=execution.identity(ctx.root)}
    active=ticket
    local root=ctx.root
    local v,err
    if ctx.preset then
        v,err=guard(inspect,{root=root,preset=ctx.preset,build_dir=root.."/build/"..ctx.preset},nil,nil,nil,pause)
    end
    current(ticket)
    local view={root=root,preset=ctx.preset,unmanaged=M.unmanaged(root),eligible=false,
        state="STALE",reasons={err and err.message or "Select a preset and configure explicitly"}}
    if v then
        for _,k in ipairs({"context","targets","incoming","plan","state","approved","reasons","peerLabels","composition"}) do
            view[k]=v[k]
        end
        if pause then unchanged(v) end
        ticket.binding=v.binding
        -- Keep the validated input private. The displayed tables can be
        -- mutated by UI clients without affecting the reviewed decision.
        ticket.evidence=v
        view=vim.deepcopy(view)
        view.eligible=v.eligible and not v.approved and not view.unmanaged
        view.renew=v.store.current~=nil or v.record.diverged
        view.hasPrior=v.store.current~=nil
        local previous=v.store.current
        if previous and equal(previous.context,v.context) then
            local changes=require("core.project.change_detection")
            view.changes=changes.compare(previous.observation.inputs,v.inputs).changes
        else
            view.changes=v.report.changes
        end
    end
    ticket.view=view
    publish(root,view.state)
    return view
end
function M.request() return guard(request) end

-- No review ticket, health update or execution permit during inspection.
-- Display classification only. No review ticket or mutable authority
-- escapes. The exact-current fast path retains all approval checks.
function M.navigation(record)
    local c=record.context
    if unmanaged[c.root] then return nil,"unmanaged session" end
    local saved=store.load(c)
    if not saved.current then return nil,"review required" end
    local v=inspect(c,record,saved,nil,nil,true)
    return v.approved and v.targets or nil,v.state
end

function M.integration(ctx)
    assert(not unmanaged[ctx.root],"Leave unmanaged mode through ProjectReviewDeclarations first")
    return inspect(ctx)
end

-- Yield only between bounded stages. No partial evidence reaches the UI.
function M.staged(callback)
    local co=coroutine.create(function() return guard(request,coroutine.yield) end)
    local cancelled,finished=false,false
    local function finish(v,err)
        if finished then return end
        finished=true
        callback(v,err)
    end
    local function step()
        if cancelled or vim.v.exiting~=vim.NIL then
            return finish(nil,{code="cancelled",message="Review cancelled"})
        end
        local ok,v,err=coroutine.resume(co)
        if not ok then return finish(nil,{code="review_failed",message="Review failed"}) end
        if coroutine.status(co)=="dead" then return finish(v,err) end
        vim.schedule(step)
    end
    step()
    return function() cancelled=true end
end

local function decide(view,action)
    if action=="cancel" and view and view.standalone then return true end
    local ticket=active
    check(ticket and ticket.view==view,"superseded_review")
    current(ticket)
    active=nil
    if action=="cancel" then return true end
    local root=ticket.root
    if action=="unmanaged" or action=="leave" then
        check((action=="leave")==M.unmanaged(root),"invalid_transition")
        unmanaged[root]=action=="unmanaged" or nil
        publish(root,"REVIEW")
        return true
    end
    if action=="refresh" then
        if ticket.preset then
            return check(require("core.cmake").refresh_project(root,ticket.preset),"refresh_rejected")
        end
        require("core.cmake").select_preset()
        return true
    end
    check(action=="approve" and ticket.binding and not unmanaged[root],"approval_unavailable")
    local v=ticket.evidence
    check(v.eligible and not v.approved and v.binding==ticket.binding,"stale_review")
    check(pcall(unchanged,v) and store.load(v.context,v.store.revision).revision==v.store.revision,"stale_review")
    check(not require("core.project.journal").pending(root),"use_ProjectRecover")
    local decision=store.decision(v,"review")
    store.save(v.store,decision,function()
        check(active==nil and not require("core.project.journal").pending(root),"superseded_review")
        local ctx=require("core.cmake").project_context()
        check(ctx and not ctx.busy and ctx.root==root and ctx.epoch==ticket.epoch
            and ctx.target==ticket.target and ctx.preset==ticket.preset
            and execution.identity(root)==ticket.identity,"superseded_review")
        unchanged(v)
    end)
    seen[root]=true
    publish(root,"SYNC")
    return true
end

function M.decide(view,action)
    local ok,err=guard(decide,view,action)
    if not ok and action=="approve" and err.code~="superseded_review" then health="STALE" end
    return ok,err
end

-- Called only from an explicit project edit. An approval cannot create an op.
local function authority(c,prior)
    local root=c.root
    assert(not unmanaged[root],"Read-only unmanaged mode. Use ProjectReviewDeclarations to leave")
    assert(not require("core.project.journal").pending(root),"ProjectRecover required before ProjectReviewDeclarations")
    local saved=store.load(prior and prior.context or c)
    local approved=saved.current
    if not approved then
        assert(not registry.read(root),"Subprojects require ProjectReviewDeclarations approval")
        assert(not saved.revision,"Context needs independent ProjectReviewDeclarations approval")
        local _,_,code=vim.uv.fs_lstat(root.."/cmake/ide-review-required")
        assert(code=="ENOENT","Adoption requires explicit ProjectReviewDeclarations approval")
        for _,peer in ipairs(must(S.related(prior and prior.context or c))) do
            assert(not peer.diverged,"Historical divergence in another configuration. Use ProjectReviewDeclarations")
        end
        assert(not saved.missingRecord and not seen[root],"Approval unavailable. Review required")
    end
    local view
    if approved or prior and prior.latest.inputs.files[root.."/.project.json"].state=="present" then
        assert(prior,"Historical evidence unavailable. Review required")
        view=inspect(prior.context,prior,saved,nil,nil,true)
        publish(root,view.state)
        -- A rolled-back legacy probe atomically restores both original
        -- byte strings. Preserve the pre-existing legacy retry path for
        -- identity churn only, without granting current approval/readiness.
        local restored=not approved and view.report.build and not view.report.managed
            and not view.report.generation and not prior.diverged
        for _,change in ipairs(view.report.changes) do
            if change.kind~="metadata" and not (change.kind=="replacement" and
                (change.role=="manifest" or change.role=="fragment")) then restored=false end
        end
        if restored then
            local historical=must(R.compare(nil,{context=prior.context,bytes=view.bytes},
                {context=prior.context,state="verified",observation=prior.latest}))
            local _,fragment=policy.manifest(view.bytes)
            local scope=policy.classify(historical,fragment)
            local _,issues=peer_evidence(prior.context,view.bytes,fragment)
            restored=scope.eligible and not next(scope.incoming) and #issues==0
        end
        assert(view.eligible or restored,"Managed divergence. "..(view.reasons[1] or "ProjectReviewDeclarations review required"))
        assert(not approved or view.approved,"Stale ownership approval. Use ProjectReviewDeclarations")
    end
    return approved~=nil,view,saved
end

function M.verify(c)
    local prior=must(S.load(c))
    local approved=authority(c,prior)
    assert(approved or not prior.diverged,"Review external changes with :ProjectReviewDeclarations")
    return true
end

local function begin(op,c,prior)
    local approved,view,saved=authority(c,prior)
    permits[op]={ctx=c,view=view,revision=saved.revision}
    return approved
end

function M.begin(op,c,prior)
    local ok,value=pcall(begin,op,c,prior)
    if ok then return value end
    if type(value)=="table" then
        error("Ownership evidence unavailable: "..tostring(value.code)..". Use ProjectReviewDeclarations.",0)
    end
    error(value,0)
end

-- Last preflight in the transaction, before creating or replacing files.
function M.intent(root,old,new,permit,manifest,fragment)
    assert(not unmanaged[root],"Read-only unmanaged mode")
    if not permit then
        assert(not registry.read(root),"Integration requires a managed permit")
        local ctx={root=root,build_dir=root}
        assert(#must(S.related(ctx))==0,"Observed projects require a managed permit")
        local saved=store.load(ctx)
        assert(not saved.revision and not saved.missingRecord and not seen[root],"Managed permit required")
        return
    end
    M.stale(root)
    local item=permits[permit]
    assert(item and not item.intent and permit.phase=="probe" and execution.valid(permit)
        and root==permit.root,"Expired mutation permit")
    local v=item.view
    if v then
        unchanged(v)
        local prior=store.load(v.context,v.store.revision)
        assert(prior.revision==v.store.revision and equal(old,IO.decode(v.bytes)),"Review evidence changed")
        for _,key in ipairs({"schema_version","name","version","cpp_standard","default_preset","main_target"}) do
            assert(old[key]==new[key],"Edit outside approved fragment scope")
        end
        for _,child in ipairs(v.composition and v.composition.children or {}) do
            local retained={}
            for _,target in ipairs(new.targets) do
                retained[target.name]=true
                for _,paths in ipairs({target.sources,target.headers}) do
                    for _,path in ipairs(paths) do
                        assert(not IO.inside(child.path,path),"Child registration is outside managed scope")
                    end
                end
            end
            for _,link in ipairs(child.links) do
                assert(retained[link.parent],"Detach the subproject link before removing its parent")
            end
        end
        for _,target in ipairs(new.targets) do
            local prior=v.targets[target.name]
            local declaration=v.plan.managedTargets[target.name]
            assert(not prior or declaration,"Would adopt an external declaration")
            if declaration then
                local types={static="STATIC_LIBRARY",shared="SHARED_LIBRARY",executable="EXECUTABLE"}
                assert(declaration.type==types[target.type] and declaration.role==target.role,
                    "Changing a declaration type or role requires review")
            end
        end
        item.effects=policy.effects(v.record,v.plan)
    else
        local saved=store.load(item.ctx)
        local _,issues=peer_evidence(item.ctx,require("core.project.model").encode(old),
            require("core.project.generator").targets(old))
        assert(#issues==0,"Conflict in another recorded configuration")
        assert(not saved.revision and not saved.missingRecord,"Review changed")
    end
    item.intent={manifest=sha(manifest),fragment=sha(fragment)}
end

function M.probe(op,inputs)
    local item=permits[op]
    if item and item.intent then
        local files=inputs.files
        assert(files[op.root.."/.project.json"].digest==item.intent.manifest
            and files[op.root.."/cmake/targets.cmake"].digest==item.intent.fragment,"Unexpected managed bytes")
        item.probed=true
    end
end

function M.validated(permit,root)
    local item=permits[permit]
    assert(item and item.probed and permit.phase=="refresh" and not unmanaged[root]
        and execution.valid(permit),"Managed probe did not complete")
    item.validated=true
end

local function advance(op,item)
    check(item.validated and execution.valid(op),"superseded_transition")
    local old=item.view
    local v=inspect(old.context,nil,nil,old.peerRevisions,nil,nil,item.intent)
    local root=op.root
    check(v.eligible and v.record.latest.origin=="managed" and v.peers==old.peers
        and v.store.revision==item.revision and equal(v.context,old.context),"unexpected_transition")
    check(equal(v.composition,old.composition),"integration_changed")
    check(sha(v.bytes)==item.intent.manifest and v.scope.fragment==item.intent.fragment,"unexpected_bytes")
    local after=policy.effects(v.record,v.plan)
    check(equal(after.external,item.effects.external) and equal(after.hierarchy,item.effects.hierarchy),
        "external_graph_changed")
    for name,hash in pairs(after.managed) do
        check(not item.effects.managed[name] or item.effects.managed[name]==hash,"unexpected_compile_change")
        check(not item.effects.link[name] or item.effects.link[name]==after.link[name],"unexpected_link_change")
    end
    local changes=require("core.project.change_detection").compare(old.record.latest.inputs,v.record.latest.inputs)
    for _,change in ipairs(changes.changes) do
        -- Compiler detection modules often disappear on the second configure.
        -- This permits only loss of a restricted installation observation.
        local f=old.record.latest.inputs.files[change.path]
        local bootstrap=change.kind=="no_longer_reported" and f and f.isCMake
            and f.scope=="external" and f.state=="restricted"
        check(bootstrap or change.role=="manifest" or change.role=="fragment" or change.kind=="metadata",
            "other_inputs_changed")
    end
    store.save(v.store,store.decision(v,"controlled"),function()
        unchanged(v)
        check(execution.valid(op) and not unmanaged[root],"superseded_transition")
    end,old.peerRevisions)
    publish(root,"SYNC")
    return true
end

function M.completed(op)
    local item=permits[op]
    permits[op]=nil
    if not item or not item.revision then return true end
    local ok,err=guard(advance,op,item)
    if not ok then publish(op.root,"STALE") end
    return ok,err
end

-- Only a new authorized configure may refresh a previously approved slot.
-- A pending peer must agree with the shared managed intent, its own original
-- external graph and its own compile/link effects.
function M.rebind(c,switched,valid)
    local function bind()
        local saved=store.load(c)
        local old=saved.current
        if not old or unmanaged[c.root] then return end
        local pending=saved.pending[old.key]
        if not switched and not pending then return end
        local shared=saved.contexts[saved.shared].current
        if pending and old.snapshot:sub(-64)~=pending then return end
        local intent=pending and shared.kind=="controlled"
            and {manifest=shared.manifestHash,fragment=shared.scope.fragment}
        local v=inspect(c,nil,saved,nil,nil,nil,intent)
        if not v.eligible or v.approved or not equal(v.scope,shared.scope)
            or sha(v.bytes)~=shared.manifestHash then return end
        if not pending and (old.bytes~=v.bytes or not equal(v.scope,old.scope)) then return end
        local previous=must(R.compare(nil,{context=c,bytes=old.bytes},
            {context=c,state="verified",observation=old.observation}))
        local before=policy.effects({latest=old.observation},previous)
        local after=policy.effects(v.record,v.plan)
        if not equal(before.external,after.external) or not equal(before.hierarchy,after.hierarchy) then return end
        for name,hash in pairs(before.managed) do
            if after.managed[name] and (hash~=after.managed[name] or before.link[name]~=after.link[name]) then return end
        end
        local delta=require("core.project.change_detection").compare(old.observation.inputs,v.record.latest.inputs)
        for _,change in ipairs(delta.changes) do
            local f=old.observation.inputs.files[change.path]
            if not (pending and (change.role=="manifest" or change.role=="fragment"))
                and not (change.kind=="no_longer_reported" and f and f.isCMake
                    and f.scope=="external" and f.state=="restricted") then return end
        end
        store.save(saved,store.decision(v,"controlled"),function()
            unchanged(v)
            check(valid(),"superseded_transition")
        end)
        publish(c.root,"SYNC")
        return true
    end
    return guard(bind)
end

function M.configured(root,inputs)
    active=nil
    local state=inputs.files[root.."/.project.json"].state
    publish(root,state=="missing" and "CMAKE" or seen[root] and "STALE" or "REVIEW")
end
return M
