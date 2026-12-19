-- Evidence about a bounded set of files, never a claim of semantic freshness.
local M = {}
local fs = require("core.project.observation_io")
local uv = vim.uv
local MAX_INPUTS, MAX_BYTES = 2048, 16 * 1024^2
local defaults = {
    ["CMakeLists.txt"]="cmake", ["CMakePresets.json"]="preset",
    ["CMakeUserPresets.json"]="preset", [".project.json"]="manifest",
    ["cmake/targets.cmake"]="fragment",
}

local function absolute(base, raw)
    if type(raw) ~= "string" or raw == "" or #raw > 4096 or raw:find("%z") then
        error("invalid_path",0)
    end
    local path = raw:sub(1,1)=="/" and raw or base.."/"..raw
    return vim.fs.normalize(path,{expand_env=false})
end

local function capture(ctx, source)
    local root, build = ctx.root, ctx.build_dir
    if uv.fs_realpath(root) ~= root or uv.fs_realpath(build) ~= build then error("identity_mismatch",0) end
    if source and source.context then
        local c=source.context
        if c.root~=root or c.build_dir~=build or c.preset~=ctx.preset then error("identity_mismatch",0) end
    end
    local previous = source and source.files and source
    local reported = not previous and source and source.cmakeFiles
    local out = {
        root=root, build=build, preset=ctx.preset or false,
        generation=source and source.index and source.index.name or false,
        indexHash=source and source.index and source.index.hash or false,
        rootIdentity=fs.identity(uv.fs_stat(root)),
        buildIdentity=fs.identity(uv.fs_stat(build)), files=vim.empty_dict(), bytes=0, count=0,
        coverage="incomplete", freshness="unknown", gaps={"environment_and_dynamic_inputs"},
        cmakeFiles=reported and reported.version.minor or previous and previous.cmakeFiles or false,
        globs=reported and #(reported.globsDependent or {}) or previous and previous.globs or 0,
    }
    if not out.cmakeFiles then table.insert(out.gaps,"cmakeFiles_unavailable") end
    if out.globs > 0 then table.insert(out.gaps,"glob_membership_unchecked") end
    local queue = {}
    local function add(base, raw, role, flags)
        local path = absolute(base,raw)
        local item = out.files[path]
        if not item then
            if #queue >= MAX_INPUTS or #path > 4096 then error("resource_limit",0) end
            local scope = fs.inside(build,path) and "build" or fs.inside(root,path) and "workspace" or "external"
            item = {role=role,scope=scope}
            out.files[path] = item
            table.insert(queue,path)
        end
        if role=="preset" then item.preset=true end
        if role=="preset" and not defaults[raw] then item.included=true end
        -- Never grant read permission from a reported flag or prior record.
        if flags then
            item.reported=true
            for _, key in ipairs({"isExternal","isCMake","isGenerated"}) do
                if flags[key] then item[key]=true end
            end
        end
        if ("/"..raw.."/"):find("/../",1,true) then item.parentPath=true end
    end
    for rel, role in pairs(defaults) do add(root,rel,role) end
    local registry="cmake/subprojects.json"
    if vim.uv.fs_lstat(root.."/"..registry) or previous and previous.files[root.."/"..registry] then
        add(root,registry,"cmake")
    end
    if reported then
        if #reported.inputs > 16384 then error("resource_limit",0) end
        for _, file in ipairs(reported.inputs) do add(root,file.path,"cmake",file) end
    elseif previous then
        for path, file in pairs(previous.files) do
            if file.reported then
                add(root,path,"cmake",file)
                if file.parentPath then out.files[path].parentPath=true end
            end
        end
    end

    local includeCount=0
    local function include_presets(path,bytes)
        local ok, data = pcall(fs.decode,bytes)
        if not ok or type(data)~="table" or vim.islist(data) then
            table.insert(out.gaps,"invalid_preset")
        elseif data.include ~= nil then
            if type(data.include)~="table" or not vim.islist(data.include) then
                table.insert(out.gaps,"unsupported_includes")
                return
            end
            includeCount=includeCount+#data.include
            if includeCount>4096 then error("resource_limit",0) end
            for _, inc in ipairs(data.include) do
                if type(inc)=="string" and not inc:find("$",1,true) then
                    add(vim.fs.dirname(path),inc,"preset")
                else
                    table.insert(out.gaps,"dynamic_include")
                end
            end
        end
    end

    -- ipairs visits newly appended literal preset includes. Deduplication
    -- also prevents recursive includes from expanding without bound.
    for _, path in ipairs(queue) do
        local item = out.files[path]
        local relative=path:sub(#(item.scope=="build" and build or root)+1)
        local private=relative:match("/%.[^/]+") and relative~="/.project.json"
        if private or item.scope=="external" or item.isExternal or item.isCMake or item.parentPath then
            item.state="restricted"
        else
            local base = item.scope=="build" and build or root
            local bytes, reason, st = fs.read(base,path,math.min(2*1024^2,MAX_BYTES-out.bytes))
            if reason=="resource_limit" or reason=="concurrent_change" then error(reason,0) end
            item.state = reason or "present"
            if bytes then
                out.bytes = out.bytes + #bytes
                item.identity,item.stamp = fs.identity(st),fs.stamp(st)
                item.digest,item.size = vim.fn.sha256(bytes),#bytes
                if item.preset then include_presets(path,bytes) end
            end
        end
        if item.state~="present" and (item.reported or item.state~="missing"
            or path==root.."/CMakeLists.txt" or item.included) then
            table.insert(out.gaps,item.state..":"..path)
        end
    end
    out.count=#queue
    for path,item in pairs(out.files) do
        if item.stamp then
            local st=uv.fs_lstat(path)
            if not st or fs.stamp(st)~=item.stamp then error("concurrent_change",0) end
        elseif item.state=="missing" then
            local base=item.scope=="build" and build or root
            local _,reason=fs.read(base,path,0)
            if reason~="missing" then error("concurrent_change",0) end
        end
    end
    return out
end

function M.capture(ctx, source)
    local ok, result = pcall(capture,ctx,source)
    if ok then return result end
    return nil,{code=tostring(result),stage="fingerprint",message="Input capture failed: "..tostring(result)}
end

local function difference(a,b)
    if not a then return "newly_reported" end
    if not b then return "no_longer_reported" end
    if a.state~=b.state then
        if b.state=="missing" then return "missing" end
        if b.state=="present" then return "appeared" end
        return "inaccessible"
    end
    if b.state~="present" and b.state~="missing" and b.state~="restricted" then return "inaccessible" end
    if a.digest~=b.digest then return "content" end
    if a.identity~=b.identity then return "replacement" end
    if a.reported~=b.reported then return b.reported and "newly_reported" or "no_longer_reported" end
    if a.stamp~=b.stamp then return "metadata" end
end

-- Pure comparison. Generated build inputs may change during generation.
-- A manifest is supplemental unless CMake itself reports reading it.
function M.compare(old, now, configuring)
    local r = {changes={},build=false,managed=false,coverage="incomplete",status="unchanged_within_coverage"}
    if old.preset~=now.preset or old.root~=now.root or old.build~=now.build or old.rootIdentity~=now.rootIdentity
        or old.buildIdentity~=now.buildIdentity then
        r.status,r.build,r.managed="identity_mismatch",true,true
        return r
    end
    local keys = {}
    for path in pairs(old.files) do keys[path]=true end
    for path in pairs(now.files) do keys[path]=true end
    local ordered=vim.tbl_keys(keys)
    table.sort(ordered)
    for _, path in ipairs(ordered) do
        local a,b = old.files[path],now.files[path]
        local kind = difference(a,b)
        if kind then
            local file=b or a
            local generated = file.isGenerated and file.scope=="build"
            local supplemental = file.role=="manifest" and not file.reported
            local inventory = kind=="newly_reported" or kind=="no_longer_reported"
            local relevant = kind~="metadata" and not (configuring and (generated or inventory))
            table.insert(r.changes,{path=path,kind=kind,role=file.role,generated=generated or false,
                replaced=a and b and a.identity~=b.identity or false})
            if relevant then
                -- A rollback can replace both managed files with their original
                -- bytes. Record identity churn without inferring content drift.
                if kind~="replacement" then r.managed=true end
                if not supplemental then r.build=true end
            end
        end
    end
    if #r.changes>0 then r.status="differences" end
    return r
end

function M.check(ctx, previous)
    local now, err=M.capture(ctx,previous.inputs)
    if not now then return nil,err end
    local report=M.compare(previous.inputs,now)
    if report.status=="identity_mismatch" then return report end
    local discovery=require("core.project.discovery")
    local descriptor, why=discovery.inspect_index(ctx)
    if not descriptor or descriptor.kind=="error" or descriptor.name~=previous.index.name
        or descriptor.hash~=previous.index.hash then
        report.generation=why and why.code or descriptor.kind=="error" and "failed" or "changed"
        report.build,report.managed,report.status=true,true,"generation_changed"
    else
        local ok,err=discovery.verify(ctx,{index=descriptor,fingerprints=previous.objects,
            freshness=previous.freshness})
        if not ok then
            report.generation=err.code
            report.build,report.managed,report.status=true,true,"generation_changed"
        end
    end
    return report
end

return M
