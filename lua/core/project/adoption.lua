local M={}
local P=require("core.project.adoption_plan")
local S=require("core.project.snapshot")
local C=require("core.project.change_detection")
local R=require("core.project.reconciliation")
local N=require("core.project.reconciliation_model")
local IO=require("core.project.observation_io")
local engine=require("core.cmake")
local uv=vim.uv
local ticket,epoch=nil,0

local function message(e)
    if type(e)=="table" then return e.message or e.code or "Invalid adoption evidence" end
    return tostring(e)
end

local function need(value,err)
    if not value then error(message(err),0) end
    return value
end

local function guarded(fn,...)
    local ok,value=pcall(fn,...)
    if ok then return value end
    return nil,message(value)
end

function M.invalidate()
    epoch=epoch+1
    ticket=nil
end

function M.inspect(path,preset)
    return guarded(P.inspect,path,preset)
end

local function workspace(root)
    assert(uv.fs_realpath(uv.cwd())==root,"Switch to the selected root before adoption")
    local c=engine.project_context()
    return c or {}
end

local function safe(p)
    local manager=package.loaded["core.project"] or require("core.project.init")
    if p.mode=="setup" then return need(manager.workspace_ready()) end
    local protected={}
    for _,e in ipairs(p.files) do protected[e.path]=true end
    if p.candidate then protected[p.candidate]=true end
    for path,item in pairs(p.inputs.files) do
        if item.scope=="workspace" then protected[path:sub(#p.root+2)]=true end
    end
    need(manager.mutation_ready(protected))
end

local function prepare(root,preset,options)
    M.invalidate()
    local v=P.inspect(root,preset)
    local c=workspace(v.root)
    if options.mode~="setup" then
        assert(c.root==v.root and c.preset==preset and c.ready and not c.busy
            and c.observation_storage=="recorded" and v.generation and c.last_generation==v.generation.name,
            "Explicitly configure the selected preset first. "..v.reason)
    end
    local plan=P.make(v,options,c.target)
    safe(plan)
    plan.launch=c.launch
    plan.fingerprint=N.hash(plan)
    ticket={plan=plan,hash=N.hash(plan),options=vim.deepcopy(options),epoch=epoch,operation=c.epoch}
    return plan
end

function M.prepare(root,preset,options)
    return guarded(prepare,root,preset,options)
end

local function recheck(p,t,expected)
    local c=workspace(p.root)
    assert(epoch==t.epoch and t.hash==N.hash(p) and c.epoch==expected,"Stale adoption decision")
    if p.mode=="extension" then need(engine.verify_review(p.root,p.identity,p.preset)) end
    local fresh=P.make(P.inspect(p.root,p.preset),t.options,c.target)
    fresh.launch=c.launch
    assert(N.hash(fresh)==p.fingerprint,"Adoption evidence changed. Review again.")
    safe(p)
end

-- Read-only check at explicit review boundaries. It cannot grant a
-- permit. decide consumes the same ticket and repeats all checks.
function M.current(plan)
    return guarded(function()
        local t=ticket
        assert(t and t.plan==plan,"Superseded review")
        recheck(plan,t,t.operation)
        return true
    end)
end

function M.dismiss(plan)
    if ticket and ticket.plan==plan then M.invalidate() end
end

local function unchanged(p)
    assert(S.revision(p.context)==p.revision and P.peers(p.context)==p.peers,
        "Snapshot or peer changed")
    local prior=require("core.project.ownership_store").load(p.context)
    assert(not prior.revision and not prior.missingRecord,"Ownership history changed")
    local previous=need(S.load(p.context)).latest
    local report=need(C.check(p.context,previous))
    assert(not report.generation,"Real reply changed during probe")
    local planned={}
    for _,edit in ipairs(p.files) do planned[p.root.."/"..edit.path]=true end
    for _,change in ipairs(report.changes) do
        assert(planned[change.path],"Unexpected tracked input change: "..change.path)
    end
    if p.candidate then
        local bytes,_,st=IO.read(p.root,p.root.."/"..p.candidate,2097152)
        assert(bytes==p.manifest and IO.stamp(st)==p.candidateStamp,"Recovery candidate changed")
    end
end

local function verified(p,op)
    local c=workspace(p.root)
    assert(op.valid() and c.ready and c.preset==p.preset and c.target==p.selection and c.launch==p.launch,
        "Adoption workspace or selection changed")
    local v=need(R.inspect_evidence(p.context))
    assert(v.bytes==p.manifest and v.record.revision~=p.revision
        and not v.report.build and not v.report.managed and P.peers(p.context)==p.peers,
        "Current post-adoption evidence unavailable")
    for _,edit in ipairs(p.files) do
        local bytes=IO.read(p.root,p.root.."/"..edit.path,2097152)
        assert(bytes==edit.content,"Committed file changed during refresh: "..edit.path)
    end
    P.verify(p,p.context,v.record.latest)
end

-- done(status, detail, metrics) fires once. Only a subsequent ProjectReviewDeclarations
-- decision can establish authority. The plan never contains the permit.
function M.decide(plan,confirmed,done)
    local t=ticket
    local finished,committed=false,false
    local reservation={}
    local metrics={}
    local function finish(status,detail)
        if finished then return end
        finished=true
        require("core.project.journal").finish(reservation.journal,
            status=="committed_review_required" and "completed" or "refresh_failed")
        if done then
            local ok,err=pcall(done,status,detail,metrics)
            if not ok then require("core.project.dialog").notify(message(err),vim.log.levels.ERROR) end
        end
        return status
    end
    if not t or t.plan~=plan then return finish("stale","Superseded review") end
    ticket=nil
    if confirmed~=true then return finish("cancelled") end
    local function apply()
        local started=uv.hrtime()
        recheck(plan,t,t.operation)
        local tx=require("core.project.transactions")
        if plan.mode=="setup" then
            local ok,kind,reason=tx.adopt(plan)
            if not ok then return finish(kind,reason) end
            return finish("presets_created","Configure explicitly to obtain adoption evidence.")
        end
        local op,why=engine.begin_adoption(plan.root,plan.preset,plan.mode)
        if not op then return finish("denied",why) end
        metrics.epoch=op.epoch
        recheck(plan,t,op.epoch)
        assert(op.valid(),"Adoption authorization expired")
        metrics.revalidate=(uv.hrtime()-started)/1e6
        -- Use an isolated copy even if editor callbacks alter the preview.
        local p=vim.deepcopy(plan)
        local start=uv.hrtime()
        local ok,kind,reason=tx.adopt(p,function()
            local probe=uv.hrtime()
            op.probe(function(result)
                metrics.configure=(uv.hrtime()-probe)/1e6
                local ctx=need(S.context(result))
                local inputs=need(C.capture(ctx,result))
                -- CMake embeds the temporary build path in rpath fragments.
                -- Relocate that exact prefix before the shared redaction step.
                assert(#result.configurations==1 and not ctx.multi,"Ambiguous probe configuration")
                for _,target in ipairs(result.configurations[1].targets) do
                    for _,f in ipairs(target.link and target.link.commandFragments or {}) do
                        f.fragment=f.fragment:gsub(vim.pesc(ctx.build_dir),function() return p.context.build_dir end)
                    end
                end
                local side=need(R.project(ctx,result,inputs,"verified"))
                P.verify(p,ctx,side.observation)
            end)
            metrics.probe=(uv.hrtime()-probe)/1e6
            assert(epoch==t.epoch and op.valid() and workspace(p.root).launch==p.launch,
                "Review superseded during probe")
            unchanged(p)
            safe(p)
        end,reservation)
        if not ok then return finish(kind,reason) end
        committed=true
        metrics.transaction=(uv.hrtime()-start)/1e6-metrics.probe
        local refresh=uv.hrtime()
        op.refresh(function(status,detail)
            if finished then return end
            metrics.refresh=(uv.hrtime()-refresh)/1e6
            if status=="observation_failed" then return finish("committed_observation_failed",detail) end
            if status~="completed" then return finish("committed_refresh_failed",detail or status) end
            local ctx=engine.project_context()
            if ctx and ctx.observation_storage=="unavailable" then
                return finish("committed_observation_failed","Configured. Observation not saved.")
            end
            local check=uv.hrtime()
            local success,problem=pcall(verified,p,op)
            metrics.discovery=(uv.hrtime()-check)/1e6
            if not success then return finish("committed_verification_failed",message(problem)) end
            return finish("committed_review_required","Verified source transition. Approve separately in ProjectReviewDeclarations.")
        end)
        return finished and "completed" or "scheduled"
    end
    local ok,result=pcall(apply)
    if ok then return result end
    return finish(committed and "committed_refresh_failed" or "preconditions_changed",message(result))
end

return M
