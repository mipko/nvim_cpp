-- Review plans only. No apply, ownership, trust or baseline-promotion path.
local M={}
local N=require("core.project.reconciliation_model")
local Match=require("core.project.reconciliation_match")
local check=N.check
local function guard(fn,...)
    local ok,value=pcall(fn,...)
    if ok then return value end
    local code=type(value)=="table" and value.code or "invalid_input"
    return nil,{stage="reconciliation",code=code,
        message=code=="configure_required" and "No verified observation. Explicit configure required"
            or "Reconciliation unavailable: "..code}
end

local function state(name,value) return {state=name,value=value} end
local unknown=state("unknown")
local absent=state("absent")
local unobserved=state("not_observed")
local na=state("not_applicable")
local unavailable=state("unavailable")
local function known(v)
    if v==nil then return unknown end
    return state(type(v)=="table" and next(v)==nil and "empty" or "known",v)
end
local function certain(v)
    return v.state=="known" or v.state=="empty"
end
local equal=vim.deep_equal

local function classify(b,o,t)
    if not (certain(o) and certain(t)) then return "uncertain" end
    if not certain(b) then return equal(o,t) and "agreement" or "difference" end
    if equal(o,t) then return equal(b,o) and "unchanged" or "convergent" end
    if equal(b,o) then return "evaluated_side" end
    if equal(b,t) then return "managed_side" end
    return "conflict"
end

-- Sorted multisets. A minus sign means fewer registrations in this view.
local function delta(before,after)
    local change=vim.empty_dict()
    for _,v in ipairs(before) do change[v]=(change[v] or 0)-1 end
    for _,v in ipairs(after) do change[v]=(change[v] or 0)+1 end
    for k,v in pairs(change) do if v==0 then change[k]=nil end end
    return change
end

local function emit(plan,domain,name,field,b,o,t,class,reason,extra)
    check(#plan.entries<20000,"resource_limit")
    local conflict=class=="conflict" or class=="related_conflict"
    local review=class~="unchanged" and class~="agreement"
    local id=vim.fn.sha256(vim.json.encode({domain,name,field}))
    local e={id=id,domain=domain,entity=name,field=field,
        base=state(b.state,b.value),ours=state(o.state,o.value),theirs=state(t.state,t.value),
        classification=class,reason=reason,review=review,evidence=extra or false,
        severity=conflict and "conflict" or review and "review" or "info"}
    plan.entries[#plan.entries+1]=e
    plan.summary[class]=(plan.summary[class] or 0)+1
    if conflict then table.insert(plan.conflicts,id) end
end

local function managed_changes(plan,old,now)
    for _,field in ipairs(Match.names(old.metadata,now.metadata)) do
        local a,b=old.metadata[field],now.metadata[field]
        if a~=b then
            emit(plan,"managed","@project",field,known(a),known(b),na,"managed_only_metadata","manifest_metadata")
        end
    end
    for _,name in ipairs(Match.names(old.targets,now.targets)) do
        local a,b=old.targets[name],now.targets[name]
        if not a or not b then
            emit(plan,"managed",name,"registration",a and known(a) or absent,b and known(b) or absent,na,
                "managed_side","target_registration_only")
        else
            for _,field in ipairs({"role","type","sources","headers","dependencies"}) do
                if not equal(a[field],b[field]) then
                    emit(plan,"managed",name,field,known(a[field]),known(b[field]),na,
                        field=="role" and "managed_only_metadata" or "managed_side","manifest_change")
                end
            end
        end
    end
end

local function evaluated_changes(plan,origin,old,now)
    if not equal(old.hierarchy,now.hierarchy) then
        emit(plan,origin,"@project","hierarchy",known(old.hierarchy),na,known(now.hierarchy),
            "unrepresentable_evaluated_change","directory_or_project_structure")
    end
    local hints=Match.index(now)
    local matches={}
    for _,name in ipairs(Match.names(old.names,now.names)) do
        local a,b=Match.one(old,name),Match.one(now,name)
        local confidence,candidates=Match.history(old,now,name,hints)
        matches[name]=confidence
        if confidence~="high" then
            local class=confidence=="ambiguous" and "ambiguous_target_identity"
                or not now.names[name] and "conditional_absence"
                or not old.names[name] and "new_observation" or "identity_uncertain"
            emit(plan,origin,name,"correspondence",a and known(a.identity) or old.names[name] and unknown or unobserved,
                na,b and known(b.identity) or now.names[name] and unknown or unobserved,class,confidence,
                {candidates=candidates or {},before=a and a.decl,after=b and b.decl})
        else
            for _,field in ipairs(Match.names(a.fields,b.fields)) do
                local v,w=a.fields[field],b.fields[field]
                if not equal(v,w) then
                    local missing=v==nil or w==nil
                    local change=field=="membership" and delta(v,w) or false
                    emit(plan,origin,name,field,missing and v==nil and unavailable or known(v),na,
                        missing and w==nil and unavailable or known(w),
                        missing and "unsupported_capability" or field=="membership" and "evaluated_change"
                            or "unrepresentable_evaluated_change",
                        "configuration_observations",{confidence=confidence,change=change})
                end
            end
        end
    end
    return matches
end

local function comparable(m,x,view,field,scope,prior,compatible)
    if not x then return unobserved end
    if field=="dependencies" then
        if not view.caps.linkLibraries then return unavailable end
        if x.issues.unknown_link then return unknown end
        local links={}
        for _,dep in ipairs(x.dependencies) do
            if scope[dep] then
                if not compatible[dep] then return unknown end
                table.insert(links,dep)
            end
        end
        local references=vim.list_extend({},m.dependencies)
        if prior then vim.list_extend(references,prior.dependencies) end
        for _,dep in ipairs(references) do
            local target=Match.one(view,dep)
            if not compatible[dep] or not target or not target.root or target.identity.imported or target.identity.abstract
                or (target.type~="STATIC_LIBRARY" and target.type~="SHARED_LIBRARY") then
                return unknown
            end
        end
        return known(links)
    end
    if x.issues.unknown_source_identity then return unknown end
    for _,file in ipairs(m[field]) do if x.excluded[file] then return unknown end end
    if prior then
        for _,file in ipairs(prior[field]) do if x.excluded[file] then return unknown end end
    end
    if field=="headers" then
        local seen={}
        for _,file in ipairs(x.headers) do seen[file]=true end
        for _,file in ipairs(m.headers) do if not seen[file] then return unobserved end end
        if prior then
            for _,file in ipairs(prior.headers) do if not seen[file] then return unobserved end end
        end
    end
    return known(x[field])
end

local function common(plan,ours,now,old,prior,matches)
    local scope={}
    for name in pairs(ours.targets) do scope[name]=true end
    if old then for name in pairs(old.targets) do scope[name]=true end end
    local aligned,previously={},{}
    for name in pairs(scope) do
        aligned[name]=Match.common(ours,now,name)=="high"
        if old then
            previously[name]=Match.common(old,prior,name)=="high"
            if old.targets[name] and matches[name]~="high" then aligned[name]=false end
        end
    end
    for _,name in ipairs(Match.names(scope,now.names)) do
        local m,x=ours.targets[name],Match.one(now,name)
        local a,b=old and old.targets[name],prior and Match.one(prior,name)
        local confidence=Match.common(ours,now,name)
        local baseMatch=old and Match.common(old,prior,name)=="high"
        local comparableTarget=baseMatch and matches[name]=="high"
        local mstate=m and known(m.type) or ours.state=="missing" and na or absent
        local xstate=x and known(x.type) or now.names[name] and unknown or unobserved
        local class=confidence=="high" and "agreement" or confidence=="ambiguous" and "ambiguous_target_identity"
            or not now.names[name] and "conditional_absence" or not m and "evaluated_observation" or "identity_uncertain"
        if baseMatch and confidence~="ambiguous" and ((not m and x and b.key~=x.key)
            or (m and not x and not equal(a,m))
            or (m and x and m.type~=a.type and b.key~=x.key)
            or (m and x and x.type~=b.type and not equal(a,m))) then
            class="related_conflict"
        end
        emit(plan,"common",name,"identity",baseMatch and known(a.type) or unknown,mstate,xstate,
            class,confidence,{matches=now.names[name] and #now.names[name] or 0,
                historical=matches[name] or "unknown"})
        if m then
            emit(plan,"metadata",name,"role",a and known(a.role) or unknown,known(m.role),na,
                "managed_only_metadata","role_not_observable")
        end
        if confidence=="high" then
            for _,field in ipairs({"sources","headers","dependencies"}) do
                local o,t=known(m[field]),comparable(m,x,now,field,scope,a,aligned)
                local base=unknown
                if comparableTarget then
                    local previous=comparable(a,b,prior,field,scope,nil,previously)
                    if equal(previous,known(a[field])) then base=previous end
                end
                local kind,reason,details=classify(base,o,t),"comparable_projection",{}
                if not certain(t) then
                    kind=t.state=="unavailable" and "unsupported_capability" or "uncertain"
                    reason=t.state
                elseif not certain(base) then
                    reason=old and "no_agreed_unit" or "missing_base"
                else
                    details.ours=delta(base.value,o.value)
                    details.theirs=delta(base.value,t.value)
                    if kind=="conflict" then
                        local overlap=false
                        for k in pairs(details.ours) do if details.theirs[k] then overlap=true end end
                        if not overlap then kind="potentially_compatible_disjoint" end
                    end
                end
                emit(plan,"common",name,field,base,o,t,kind,reason,details)
            end
        end
        if m then
            for _,dep in ipairs(m.dependencies) do
                local match=Match.common(ours,now,dep)
                if match~="high" then
                    emit(plan,"reference",name,dep,unknown,known(dep),unknown,
                        baseMatch and "related_conflict" or "uncertain","referenced_identity_"..match)
                end
            end
        end
        if a and x and b then
            local existing={}
            for _,dep in ipairs(b.dependencies) do existing[dep]=true end
            for _,dep in ipairs(x.dependencies) do
                if old.targets[dep] and not ours.targets[dep] and not existing[dep] then
                    existing[dep]=true
                    emit(plan,"reference",name,"detached:"..dep,known(dep),absent,known(dep),
                        "related_conflict","evaluated_link_to_detached_registration")
                end
            end
        end
    end
end
local function sorted_gaps(gaps)
    local out=vim.list_extend({},gaps)
    table.sort(out)
    return out
end


local function inventory(view)
    local out={}
    for i,x in ipairs(view.targets) do
        local fields=vim.tbl_extend("force",{},x.fields)
        fields.membership={}
        for j,encoded in ipairs(x.fields.membership) do
            local v=vim.json.decode(encoded)
            fields.membership[j]={path=v[1],generated=v[2],location=v[3]}
        end
        out[i]={identity=x.identity,declaration=x.decl,details=fields,
            issues=x.issues,relations=x.relations,localKey=x.key,directLibraries=x.dependencies}
    end
    return out
end

local function reference(o)
    return {generation=o.index.name,index=o.index.hash,objects=N.hash(o.objects),
        inputs=N.hash(o.inputs),graph=N.hash(o.graph)}
end

local function prepare(inputs)
    -- Bound raw work before traversing arbitrary tables or validating models.
    local inputHash=N.hash(inputs)
    check(inputs.revision==nil or type(inputs.revision)=="string")
    local side,ours,base=inputs.theirs,inputs.ours,inputs.base
    local c=side.context
    local key=N.context(c)
    local observation=N.observation(side,c)
    local managed=N.managed(ours,c)
    local current=side.state=="verified" and not (inputs.check and inputs.check.build)
    if base~=nil then check(type(base)=="table" and type(base.id)=="string","invalid_base") end
    local plan={
        schema=1,context=vim.deepcopy(c),manifest=managed.state,
        baseline=base and "paired" or "missing",applicable=false,
        status=not current and "stale_evidence" or not base and "missing_base" or "review",
        evidence={context=key,inputs=inputHash,manifest=managed.digest or false,
            toolchain=N.toolchain(observation),latest=reference(observation),revision=inputs.revision or false,baseline=base and vim.fn.sha256(check(base.id,"invalid_base")) or false,
            history={},diverged=inputs.diverged==true},
        freshness=current and "verified" or "historical",coverage=observation.inputs.coverage,
        capabilities=vim.deepcopy(observation.capabilities),entries={},conflicts={},summary=vim.empty_dict(),
        requirements={"review_only","incomplete_coverage","toolchain_coverage_unknown"},
    }
    if base and managed.state~="valid" then check(false,"invalid_base") end
    local now=N.evaluate(observation,c)
    plan.observed=inventory(now)
    plan.hierarchy=now.hierarchy
    plan.inputFreshness=observation.inputs.freshness
    plan.observationFreshness=observation.freshness
    if inputs.check then
        plan.generationStatus=inputs.check.generation and "unverified" or "matching"
        plan.trackedStatus=inputs.check.build and "stale" or inputs.check.managed and "metadata_changed" or "within_coverage"
    end
    plan.metadata=managed.metadata or state(na.state)
    plan.managedTargets=managed.targets
    plan.coverageGaps=sorted_gaps(observation.inputs.gaps)
    if not current then table.insert(plan.requirements,"explicit_configure") end
    if not base then table.insert(plan.requirements,"missing_synchronized_base") end
    for _,name in ipairs(Match.names(observation.capabilities)) do
        if not observation.capabilities[name] then
            emit(plan,"capability","@project",name,unknown,na,unavailable,
                "unsupported_capability","file_api_version")
        end
    end
    for i,x in ipairs(now.targets) do
        for _,issue in ipairs(Match.names(x.issues)) do
            emit(plan,"observation",x.name,issue..":"..i,unknown,na,unknown,issue,"limited_projection")
        end
    end
    local history=inputs.history or {}
    for name in pairs(history) do check(name=="protected" or name=="beforeDrift") end
    for _,name in ipairs({"protected","beforeDrift"}) do
        if history[name] then
            check(history[name].state=="historical")
            local previous=N.observation(history[name],c)
            plan.evidence.history[name]=reference(previous)
            if N.toolchain(previous)~=plan.evidence.toolchain then
                plan.evidence.history[name].context="toolchain_changed"
                table.insert(plan.requirements,"limited_history_"..name)
            end
            evaluated_changes(plan,name,N.evaluate(previous,c),now)
        end
    end
    local old,prior,matches=nil,nil,{}
    if base then
        local ok,a,b=pcall(N.pair,base,c,observation.capabilities)
        if not ok and type(a)=="table" and (a.code=="incompatible_context" or a.code=="resource_limit") then
            error(a,0)
        end
        check(ok,"invalid_base")
        check(N.toolchain(b)==plan.evidence.toolchain,"incompatible_context")
        old,prior=a,equal(b.graph,observation.graph) and now or N.evaluate(b,c)
        if current then
            managed_changes(plan,old,managed)
            matches=evaluated_changes(plan,"evaluated",prior,now)
        end
    end
    if current then common(plan,managed,now,old,prior,matches) end
    if #plan.conflicts>0 then plan.status="conflicts" end
    return plan
end

local function finish(inputs)
    local plan=prepare(inputs)
    plan.semanticFingerprint=N.hash({plan.context,plan.entries,plan.observed,plan.metadata,
        plan.capabilities,plan.manifest,plan.status,plan.hierarchy,plan.managedTargets})
    plan.fingerprint=N.hash({plan.schema,plan.semanticFingerprint,plan.evidence})
    check(#vim.json.encode(plan)<=16777216,"resource_limit")
    return plan
end

function M.prepare(inputs) return guard(finish,inputs) end

function M.compare(base,ours,theirs,options)
    return guard(function()
        local args=vim.tbl_extend("force",{},options or {},{ours=ours,theirs=theirs})
        args.base=base
        return finish(args)
    end)
end

-- Use the exact same redaction projection for a caller's live, correlated
-- observation. Only the orchestration layer can attest current file checks.
function M.project(c,result,inputs,status)
    return guard(function()
        N.context(c)
        check(result.freshness=="observed_after_configure","stale_evidence")
        check(result.schema==1 and result.codemodelVersion.major==2,"incompatible_context")
        check(result.context.root==c.root and result.context.build_dir==c.build_dir
            and result.context.preset==c.preset and result.generator.name==c.generator
            and result.generator.multiConfig==c.multi and result.generator.platform==c.platform
            and result.cmakeVersion.string==c.cmake and result.codemodelVersion.minor==c.minor,
            "incompatible_context")
        local config=check(require("core.project.discovery").select(result,c.configuration),"incompatible_context")
        local side={context=c,state=status or "historical",observation={
            graph=require("core.project.snapshot_graph").project(config),capabilities=result.capabilities,
            inputs=inputs,freshness=result.freshness,objects=result.fingerprints,
            index={name=result.index.name,hash=result.index.hash}}}
        N.observation(side,c)
        return side
    end)
end

local function inspect(c,options,with_evidence)
    local S=require("core.project.snapshot")
    local C=require("core.project.change_detection")
    local IO=require("core.project.observation_io")
    local record,err
    if c.rootIdentity then record,err=S.load(c) else record,err=S.find(c) end
    if not record then check(false,err.code=="missing" and "configure_required" or err.code) end
    local exact=record.context
    for _,key in ipairs({"root","build_dir","preset","configuration","generator","platform","multi",
        "rootIdentity","buildIdentity","cmake","minor","discovery"}) do
        check(c[key]==nil or c[key]==exact[key],"incompatible_context")
    end
    local ctx={root=exact.root,build_dir=exact.build_dir,preset=exact.preset}
    local path=ctx.root.."/.project.json"
    local function read()
        local bytes,reason,st=IO.read(ctx.root,path,2097152)
        if reason=="missing" then return {state="missing",context=exact} end
        check(bytes,"manifest_unavailable")
        return {bytes=bytes,context=exact,stamp=IO.stamp(st)}
    end
    local ours=read()
    local inputs,issue=C.capture(ctx,record.latest.inputs)
    if not inputs then error(issue,0) end
    check((ours.bytes and vim.fn.sha256(ours.bytes) or nil)==inputs.files[path].digest
        and ours.stamp==inputs.files[path].stamp,"stale_evidence")
    local external=require("core.project.metadata").external(ours.bytes)
    local report,why=C.check(ctx,record.latest)
    if not report then error(why,0) end
    inputs.gaps=sorted_gaps(inputs.gaps)
    local args={ours=external and {state="missing",context=exact} or ours,base=options and options.base,history={},revision=record.revision,
        diverged=record.diverged,tracked=N.hash(inputs),check=report,
        theirs={context=exact,state=report.build and "stale" or "verified",observation=record.latest}}
    for _,name in ipairs({"protected","beforeDrift"}) do
        if record[name] then args.history[name]={context=exact,state="historical",observation=record[name]} end
    end
    -- An exact, verified paired observation has no historical delta to
    -- recompute during preflight. Still build and classify the current
    -- scope and verify all disk evidence. Review always retains history.
    if with_evidence and options and options.preflight and args.base and ours.bytes
        and not report.build and not report.managed then
        local _,prior=N.pair(args.base,exact,record.latest.capabilities)
        if ours.bytes==args.base.ours.bytes and equal(prior,record.latest) then
            args.history,args.base={},nil
        end
    end
    local plan=finish(args)
    check(S.revision(exact)==record.revision and equal(ours,read()),"stale_evidence")
    local again=C.capture(ctx,record.latest.inputs)
    check(again,"stale_evidence")
    again.gaps=sorted_gaps(again.gaps)
    check(equal(inputs,again) and equal(report,C.check(ctx,record.latest)),
        "stale_evidence")
    if with_evidence then
        return {plan=plan,record=record,bytes=not external and ours.bytes or nil,inputs=inputs,report=report}
    end
    return plan
end

-- Preserve inspect's public return shape while sharing the same validated read.
function M.inspect_evidence(c,options) return guard(inspect,c,options,true) end

function M.inspect(c,options) return guard(inspect,c,options) end

function M.validate_plan(plan,inputs,options)
    return guard(function()
        check(not (inputs and options))
        local current=inputs and finish(inputs) or inspect(plan.context,options)
        check(equal(plan,current),"stale_plan")
        check(current.status~="stale_evidence","stale_evidence")
        return true
    end)
end

return M
