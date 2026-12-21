local M={}
local P=require("core.project.subproject_plan")
local Graph=require("core.project.subproject_graph")
local IO=require("core.project.observation_io")
local S=require("core.project.snapshot")
local C=require("core.project.change_detection")
local N=require("core.project.reconciliation_model")
local R=require("core.project.reconciliation")
local A=require("core.project.adoption_plan")
local Store=require("core.project.ownership_store")
local O=require("core.project.ownership")
local tx=require("core.project.transactions")
local J=require("core.project.journal")
local engine=require("core.cmake")
local uv=vim.uv
local ticket,epoch=nil,0

local function message(e)
    if type(e)=="table" then return e.message or e.code or "Invalid integration evidence" end
    return tostring(e)
end
local function need(v,e) if v then return v end error(message(e),0) end
local function guarded(fn,...)
    local ok,v=pcall(fn,...)
    if ok then return v end
    return nil,message(v)
end

function M.invalidate()
    ticket=nil
    epoch=epoch+1
end

function M.inspect(root,preset,parent)
    return guarded(P.inspect,root,preset,parent)
end

local function workspace()
    local c=engine.project_context()
    assert(c and c.root==uv.cwd() and c.root==vim.fn.getcwd() and c.ready and not c.busy
        and c.observation_storage=="recorded","Activate the parent root and explicitly configure it first")
    return c
end

local function safe()
    local manager=package.loaded["core.project"] or require("core.project.init")
    need(manager.workspace_ready())
end

function M.prepare(options)
    M.invalidate()
    return guarded(function()
        safe()
        local c=workspace()
        local metrics,start={},uv.hrtime()
        local p=P.make(c,options,metrics)
        metrics.prepare=(uv.hrtime()-start)/1e6
        ticket={plan=p,hash=N.hash(p),epoch=epoch,operation=c.epoch,metrics=metrics,
            tab=vim.api.nvim_get_current_tabpage()}
        return p
    end)
end

-- Reuse the exact validated projection only after checking state bytes,
-- configuration inputs and all File API objects against the ticket.
local function evidence(v,edits)
    local ctx=v.context
    assert(S.revision(ctx)==v.revision and Store.load(ctx,v.approval).revision==v.approval
        and A.peers(ctx)==v.peers,"Snapshot, approval or peer revision changed")
    local o=need(S.load(ctx)).latest
    local report=need(C.check(ctx,o))
    assert(not report.generation,"Reply generation changed")
    if edits then
        local planned={}
        for _,edit in ipairs(edits) do planned[ctx.root.."/"..edit.path]=true end
        for _,change in ipairs(report.changes) do
            assert(planned[change.path],"Unexpected input change: "..change.path)
        end
    else
        assert(N.hash(need(C.capture(ctx,o.inputs)).files)==v.inputs,"Configuration changed")
    end
end

local function recheck(p,t,operation,held)
    safe()
    local c=workspace()
    assert(not O.unmanaged(p.root) and epoch==t.epoch and t.tab==vim.api.nvim_get_current_tabpage()
        and N.hash(p)==t.hash and c.root==p.root and c.epoch==operation and c.preset==p.preset
        and c.target==p.target and c.launch==p.launch,"Stale workspace or superseded preview")
    if not held then
        for path in pairs(p.roots) do assert(not J.pending(path),"Project reserved. Use ProjectRecover") end
    end
    evidence(p.parent)
    if p.child then evidence(p.child) end
    assert(not p.ctestTemplate or p.ctestTemplate==P.template_digest(),"CMake template changed")
    P.locations(p)
    for _,edit in ipairs(p.files) do
        local bytes,why,s=IO.read(p.root,p.root.."/"..edit.path,2097152)
        assert(edit.original and bytes==edit.original and IO.stamp(s)==edit.stamp
            or not edit.original and why=="missing","Integration edit changed")
    end
end

local function probe(p,result,metrics)
    local start=uv.hrtime()
    local c=need(S.context(result))
    assert(#result.configurations==1 and not c.multi,"Ambiguous probe configuration")
    local inputs=need(C.capture(c,result))
    for _,target in ipairs(result.configurations[1].targets) do
        for _,f in ipairs(target.link and target.link.commandFragments or {}) do
            f.fragment=f.fragment:gsub(vim.pesc(c.build_dir),function() return p.context.build_dir end)
        end
    end
    Graph.verify(p,c,need(R.project(c,result,inputs,"verified")).observation)
    metrics.semantic=(uv.hrtime()-start)/1e6
end

local function verified(p,op)
    local c=workspace()
    assert(require("core.project.configuration").environment()==p.environment,"Configure environment changed")
    assert(op.valid() and c.root==p.root and c.target==p.target and c.launch==p.launch
        and c.preset==p.preset,"Selection changed during refresh")
    local v=need(R.inspect_evidence(p.context))
    assert(not v.report.build and not v.report.managed and v.record.revision~=p.parent.revision
        and A.peers(p.context)==p.parent.peers and Store.load(p.context).revision==p.parent.approval,
        "Unexpected changes during refresh")
    Graph.verify(p,p.context,v.record.latest)
    tx.check_children(p)
    assert(not p.ctestTemplate or p.ctestTemplate==P.template_digest(),"CMake template changed")
    P.histories(p)
    if p.child then evidence(p.child) end
end

function M.decide(plan,confirmed,done)
    local t=ticket
    local metrics,hold={},{}
    local outcome,committed
    local function finish(status,detail)
        if outcome then return outcome end
        outcome=status
        local success=status=="completed" or status=="detached" or status=="committed_review_required"
        J.finish(hold.journal,success and "completed" or "refresh_failed")
        local readable,pending=pcall(function() return hold.journal and J.pending(hold.journal.root) end)
        if not readable or pending then
            outcome,status,detail="committed_recovery_required","committed_recovery_required",
                "Source committed. Inspect retained ProjectRecover evidence. Refresh outcome: "..status
        end
        if done then
            local ok,why=pcall(done,status,detail and message(detail),metrics)
            if not ok then require("core.project.dialog").notify(message(why),vim.log.levels.ERROR) end
        end
        return status
    end
    if not t or t.plan~=plan then return finish("stale","Superseded preview") end
    ticket=nil
    if confirmed~=true then return finish("cancelled") end
    metrics=t.metrics
    local function apply()
        local start=uv.hrtime()
        recheck(plan,t,t.operation)
        metrics.revalidate=(uv.hrtime()-start)/1e6
        local op,why=engine.begin_integration(plan.root,plan.preset,plan.mode,plan.source,plan.sourceIdentity,plan.path)
        if not op then return finish("denied",why) end
        recheck(plan,t,op.epoch)
        assert(op.valid(),"Expired integration permission")
        local p=vim.deepcopy(plan)
        local ok,kind,reason=tx.compose(p,hold,function()
            recheck(p,t,op.epoch,true)
            assert(op.valid(),"Expired permission at reservation")
        end,function()
            local before=uv.hrtime()
            op.probe(function(result)
                metrics.configure=(uv.hrtime()-before)/1e6
                probe(p,result,metrics)
            end)
            assert(epoch==t.epoch and op.valid(),"Superseded during probe")
            assert(require("core.project.configuration").environment()==p.environment,"Configure environment changed")
            safe()
            assert(not p.ctestTemplate or p.ctestTemplate==P.template_digest(),"CMake template changed")
            P.histories(p)
            evidence(p.parent,p.files)
            if p.child then evidence(p.child) end
        end,metrics)
        if not ok then return finish(kind,reason) end
        committed=true
        O.stale(p.root)
        start=uv.hrtime()
        op.refresh(function(status,detail)
            if outcome then return end
            metrics.refresh=(uv.hrtime()-start)/1e6
            if status=="observation_failed" then return finish("committed_observation_failed",detail) end
            if status~="completed" then return finish("committed_refresh_failed",detail or status) end
            local ctx=engine.project_context()
            if ctx and ctx.observation_storage=="unavailable" then
                return finish("committed_observation_failed","Configure again. Observation not saved.")
            end
            local valid,err=pcall(verified,p,op)
            if not valid then return finish("committed_verification_failed",err) end
            if p.parent.managed then
                return finish("committed_review_required","Review the refreshed scope separately in ProjectReviewDeclarations.")
            end
            return finish(p.mode=="detach" and "detached" or "completed")
        end)
        return outcome or "scheduled"
    end
    local ok,result=pcall(apply)
    if ok then return result end
    return finish(committed and "committed_refresh_failed" or "stale",result)
end
return M
