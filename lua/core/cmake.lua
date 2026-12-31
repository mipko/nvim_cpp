local M = {}
local uv = vim.uv
local projects = {}
local active_job
-- Index existing project objects by tab. Never resolve paths during redraw.
local status_tabs={}
local function remember(p)
    status_tabs[vim.api.nvim_get_current_tabpage()]=p
    return p
end
local function cached()
    local p=status_tabs[vim.api.nvim_get_current_tabpage()]
    if p and projects[p.root]==p and require("core.project.session").allows(p.root) and not vim.b.cpp_outside_project
        and (not vim.b.cpp_source_root or vim.b.cpp_source_root==p.root) then return p end
end
local execution = require("core.execution")
local saves=require("core.save")
local output_dock=require("core.build_output")

local function notify(message, level)
    require("core.project.dialog").notify(message, level or vim.log.levels.INFO, {
        title = "CMake",
    })
end

local config=require("core.project.configuration")
local driver_identity=require("core.project.compiler_identity")

local function project(silent)
    local root = execution.root()

    if not root then
        remember(nil)
        if not silent then
            notify("No CMake project found",
                vim.log.levels.WARN)
        end
        return
    end

    local identity = execution.identity(root)
    if projects[root] and projects[root].identity == identity then
        return remember(projects[root])
    end

    local p = {
        root = root,
        name = vim.fs.basename(root),
        identity = identity,
        preset = nil,
        target = "all",
        launch = nil,
        ready = false,
        busy = false,
    }

    local loaded,err=pcall(config.load,p)
    if loaded and p.revision and p.dir then pcall(driver_identity.restore,p) end
    if not loaded then
        p.invalid=true
        p.preference_error=tostring(err)
    end

    remember(p)
    projects[root] = p
    local ok,pending=pcall(require("core.project.journal").pending,root)
    if not ok or pending then notify("Check ProjectRecover for "..root,vim.log.levels.WARN) end
    return p
end

local function redraw()
    local line=package.loaded.lualine
    if line and line.refresh then line.refresh({place={"statusline"}}) end
    vim.cmd("redrawstatus")
end

local function save(p,verified)
    if not p.invalid or verified then
        local ok,why=pcall(config.save,p)
        if ok then
            p.invalid,p.preference_error=nil,nil
        else
            p.invalid,p.preference_error=true,tostring(why)
            if not verified then notify("Could not save the selection. Check project preferences.",vim.log.levels.WARN) end
        end
    end
    redraw()
    local tree=package.loaded["core.project.structure"]
    if tree then tree.refresh(p.root) end
end

local compilers=require("core.project.compilers")
local recipes=require("core.project.preset_recipes")
local presets=require("core.project.presets")
local setup=require("core.project.build_setup")
local IO=require("core.project.observation_io")
local function build_dir(p,preset)
    if not preset or preset==p.preset then
        if p.dir then return p.dir end
    end
    return config.preset(p.root,preset or p.preset).dir
end

-- Asynchronous process execution
local function outcome(done, status, err)
    if done then
        local ok, reason = pcall(done, status, err)
        if not ok then notify(tostring(reason), vim.log.levels.ERROR) end
    elseif err then
        notify(err, vim.log.levels.WARN)
    end
    if err then return nil, err end
    return true, status
end

local function current(op)
    if execution.valid(op) then return true end
    notify("Cancelled: project, preset, target or operation changed", vim.log.levels.WARN)
    return false
end

-- A job owns only its activity in the bar and its own output surface.
-- Never post an unpaired progress echo on the shared command line. In
-- particular, finishing a job must not erase a later editor/LSP message.
local function result_state(op,status,reason)
    local p=op.project
    if p.operation~=op or p.busy then return end
    p.activity=status=="cancelled" and "Cancelled" or "Failed"
    if status=="completed" then p.activity=nil end
    p.last_issue=reason and tostring(reason) or nil
    redraw()
end

local revalidate
local function execute(p, args, callback, diagnostics, done, spec)
    local op = p.operation
    local function rejected(status,why)
        if op then result_state(op,status,why) end
        return outcome(done,status,why)
    end
    local phase=args[2]=="--build" and "Building" or args[1]=="ctest" and "Testing" or "Configuring"
    if op and op.inputs and not saves.current(op) then return rejected("cancelled",saves.changed) end
    if args[2]=="--build" or args[1]=="ctest" then
        local valid,err=pcall(function()
            if p.variant then
                local live=compilers.restore(p)
                assert(live.hash==p.settings.hash,"Preset changed. Configure again")
                compilers.check(p.root,live,p.cache)
            elseif not p.tree then
                local spec=config.preset(p.root,p.preset)
                assert(spec.hash==p.settings.hash and spec.dir==p.dir,"Preset changed. Configure again")
            end
            if p.cache then assert(config.cache(p.root,p.dir).digest==p.cache.digest,"Build cache changed") end
            assert(p.environment==config.environment(),"Configuration environment changed. Configure again")
        end)
        if not valid then
            if op and op.kind and phase=="Building" and execution.valid(op) then
                output_dock.failure(op,phase,tostring(err))
            end
            return rejected("rejected",tostring(err))
        end
    end
    if p.busy or not op or not execution.valid(op) then
        return rejected("rejected", "CMake busy or project changed")
    end
    if active_job then return rejected("rejected","Another build is active") end
    local job={op=op}
    active_job=job
    p.busy = true
    local target=op.effective_target or op.build_target or p.target
    local activity=args[2]=="--build" and ("Building "..(target=="all" and p.name or target))
        or args[1]=="cmake" and ("Configuring "..op.requested)
        or args[1]=="ctest" and "Running tests" or "Checking code"
    p.activity,p.last_issue,p.qf,p.output=phase,nil,nil,nil
    if args[1]~="cmake" and args[1]~="ctest" then p.activity="Checking" end
    p.last_action=activity
    redraw()
    if #vim.api.nvim_list_uis()==0 then
        notify(activity.."..."..(op.saved_files and " Using saved files." or ""))
    end
    local stream
    local finished = false
    local function finish(status, err)
        if not finished then
            finished = true
            if active_job~=job then return end
            active_job=nil
            p.busy=false
            result_state(op,status,err)
            if stream then
                stream.finish(status=="cancelled" and "Cancelled" or "Failed")
                if phase=="Building" and status~="cancelled" and execution.valid(op) then
                    output_dock.failure(op,phase,err,stream)
                end
            end
            if done or execution.valid(op) or op.tab==vim.api.nvim_get_current_tabpage()
                and p.operation==op and execution.root()==op.root then
                return outcome(done, status, err)
            end
        end
    end
    if not execution.valid(op) then
        return finish("cancelled", "Cancelled: operation changed")
    end
    if op.inputs and not spec then
        local ok,result=pcall(output_dock.start,op,phase)
        if not ok then return finish("failed",tostring(result)) end
        stream=result
        op.output,p.output=stream,stream
        if not execution.valid(op) or not saves.current(op) then return finish("cancelled",saves.changed) end
    end
    local env={LC_ALL="C"}
    local isolated=args[1]=="/usr/bin/python3"
    if isolated then env.PATH="/usr/bin:/bin"
    elseif (p.variant or p.settings and p.settings.recipe and not vim.tbl_contains(args,"--preset"))
        and (phase=="Building" or phase=="Testing") then
        -- Build/test presets bind to the original binaryDir. Invoke the
        -- selected tree directly and carry its configure environment.
        env=vim.tbl_extend("force",vim.fn.environ(),env)
        for k,v in pairs(p.settings.buildEnv or {}) do
            if v==vim.NIL then env[k]=nil else env[k]=v end
        end
        isolated=true
    end
    local log=spec and require("core.configure_output")
    local attempt
    if log then
        local ok,value=pcall(log.start,op,spec,args,op.fresh~=nil)
        if not ok then return finish("rejected","Cannot open Configure Output: "..tostring(value)) end
        attempt=value
    end
    if attempt then p.last_configure=attempt.id end
    if not execution.valid(op) then return finish("cancelled","Workspace changed before launch") end
    if op.fresh and spec then
        local ok,err=pcall(require("core.project.fresh").dispatch,op.fresh)
        if not ok then return finish("cancelled",tostring(err)) end
    end
    local started, process = pcall(vim.system, args, {
        stdout=attempt and log.reader(attempt,"out") or stream and stream.read,
        stderr=attempt and log.reader(attempt,"err") or stream and stream.read,
        cwd = p.root,
        timeout = 900000,
        text = true,
        clear_env = isolated, env = env,
    }, function(result)
        vim.schedule(function()
            if finished then return end
            local transcript=attempt and log.exit(attempt,result)
            if not execution.valid(op) then
                return finish("cancelled", "Cancelled: stale CMake operation")
            end
            local output
            local ok, err = pcall(function()
                redraw()

                output = transcript or stream and stream.text~="" and stream.text or
                    (result.stdout or "") .. "\n" .. (result.stderr or "")

                if result.signal and result.signal~=0 then error("Process terminated by signal "..result.signal) end
                if diagnostics or result.code ~= 0 then
                    vim.fn.setqflist({}, " ", {
                        title = activity,

                        lines = vim.split(output, "\n", {
                            plain = true,
                            trimempty = true,
                        }),

                        efm = table.concat({
                            "%E%f:%l:%c: fatal error: %m",
                            "%E%f:%l:%c: error: %m",
                            "%W%f:%l:%c: warning: %m",
                            "%I%f:%l:%c: note: %m",
                            vim.o.errorformat,
                        }, ","),
                    })
                    p.qf={id=vim.fn.getqflist({id=0}).id,tab=op.tab}
                end

                if result.code ~= 0 then
                    if not attempt and not stream and not op.inline_diagnostics then
                        local origin=vim.api.nvim_get_current_win()
                        vim.cmd("botright copen")
                        if vim.api.nvim_win_is_valid(origin) then vim.api.nvim_set_current_win(origin) end
                    end

                    local detail=output:match("(%d+%% tests passed[^\n]*)")
                        or output:match("([^\n]*error:[^\n]*)") or output:match("CMake Error[^\n]*\n%s*([^\n]+)") or output:match("(CMake Error[^\n]*)")
                        or output:match("([^\n]+)") or "See quickfix"
                    detail=detail:gsub(vim.pesc(p.root.."/"),"")
                    if (op.compiler or p.variant) and (output:find("unknown argument") or output:find("unrecognized command")
                        or output:find("unsupported option") or output:find("unknown option")) then
                        detail="Compiler rejected a flag. Choose another preset or compiler in F4. "..detail
                    end
                    error("Failed: exit code "..result.code.." • "..detail,0)
                end
            end)
            -- Release before chaining another process. Never release a newer job.
            if not ok then return finish("failed", tostring(err)) end
            if stream then
                if phase~="Testing" and not saves.current(op) then
                    if p.ready then pcall(revalidate,p) end
                    return finish("cancelled",saves.changed)
                end
                stream.finish(phase=="Building" and "Built" or "Completed")
            end
            finished = true
            if active_job~=job then return end
            active_job=nil
            p.busy,p.activity=false,nil
            if not execution.valid(op) then
                return rejected("cancelled","Cancelled: stale CMake operation")
            end
            if callback then
                ok, err = pcall(callback, output)
                if not ok then return rejected("failed",tostring(err)) end
            end
            redraw()
            return outcome(done, "completed")
        end)
    end)

    job.handle=process
    if not started or not process then
        return finish("rejected", "Failed to start " .. args[1] .. ": "
            .. tostring(process))
    end
    return true, "scheduled"
end

local function request_query(dir, name)
    local query = dir .. "/.cmake/api/v1/query/client-nvim-cpp"

    vim.fn.mkdir(query, "p")
    local file = query .. "/" .. name
    local st = uv.fs_lstat(file)
    if st then
        assert(st.type=="file" and st.nlink==1 and st.uid==uv.getuid(), "Unsafe CMake query")
    else
        assert(uv.fs_close(assert(uv.fs_open(file, "wx", 420))))
    end
end

local discovery = require("core.project.discovery")
local changes = require("core.project.change_detection")
local snapshot = require("core.project.snapshot")
local ownership = require("core.project.ownership")
local buildable = {
    EXECUTABLE=true, STATIC_LIBRARY=true, SHARED_LIBRARY=true,
    MODULE_LIBRARY=true, OBJECT_LIBRARY=true, INTERFACE_LIBRARY=true, UTILITY=true,
}

local function discovery_context(p, preset)
    return { root=p.root, build_dir=build_dir(p, preset), preset=preset }
end

-- Only concrete, uniquely named targets can cross the legacy name boundary.
local function project_targets(p, ctx, evidence, selected, observed)
    local result,err=observed,nil
    if not result then result,err=discovery.read(ctx,evidence) end
    local function reject(message)
        p.ready = false
        error(message, 0)
    end
    if not result then
        if err.code=="invalid_reference" then
            vim.fn.setqflist({{text=err.code..": "..err.message}},"a")
            reject("CMake returned an invalid project model. See build output with Space b q.")
        end
        reject(err.code .. ": " .. err.message)
    end
    local config, why = discovery.select(result,selected)
    if not config then reject(why.message) end
    local available = {}
    for _, t in ipairs(config.targets) do
        if buildable[t.type] and not (t.abstract or t.symbolic or t.imported)
            and #config.byName[t.name] == 1 and t.name ~= "all"
            and t.name:match("^[%w_][%w+_.%-]*$") and #t.name<=200 then
            local executable
            if t.type == "EXECUTABLE" and #t.artifacts == 1
                and not ("/"..t.artifacts[1].path.."/"):find("/../", 1, true) then
                executable = t.artifacts[1].absolutePath
            end
            available[t.name] = { name=t.name, type=t.type, executable=executable, source=t.paths.source }
        end
    end
    return available, result, config
end

-- Recheck at explicit command and async boundaries, never on redraw.
revalidate=function(p)
    assert(p.ready and p.last_discovery, "No verified generation")
    if config.environment()~=p.environment then
        p.ready=false
        ownership.stale(p.root)
        error("Configuration environment changed. Configure again",0)
    end
    if p.cache then
        local cache=config.cache(p.root,p.dir)
        if not cache or cache.digest~=p.cache.digest then
            p.ready=false
            error("Build cache changed. Press F4 to select the build tree.")
        end
    end
    if p.attached then return end
    local ok, err = discovery.verify(discovery_context(p, p.preset), p.last_discovery)
    if not ok then
        p.refresh=err.code=="stale_generation" and discovery.inspect_index(discovery_context(p,p.preset)) or nil
        ownership.stale(p.root)
        p.ready = false
        error(err.code .. ": " .. err.message, 0)
    end
    local inputs, problem = changes.capture(discovery_context(p,p.preset),p.last_inputs)
    local report = inputs and changes.compare(p.last_inputs,inputs)
    if not report or report.build then
        p.refresh=report and report.status~="identity_mismatch" and {kind="index"} or nil
        ownership.stale(p.root)
        p.ready = false
        error(problem and problem.message or "Tracked build input changed. Configure again",0)
    end
    if report.managed then ownership.stale(p.root) end
    assert(p.target == "all" or p.available[p.target], "Selected target unavailable")
    return report
end

-- A review ticket is not evidence about the live graph. Revoke readiness
-- only on an independent check of the selected generation and observation.
-- Never run this on redraw or use a historical plan to restore readiness.
function M.verify_review(root,identity,preset)
    local p=project(true)
    if not p or p.root~=root or p.identity~=identity or p.preset~=preset
        or p.busy or p.tree or p.variant then return nil,"Selection changed or busy" end
    local ok,why=pcall(function()
        if not p.ready then error(p.last_issue or "No verified configuration",0) end
        local report=revalidate(p)
        if report.managed then error("Project declarations changed",0) end
        if p.invalid or p.persistence~="recorded" or p.verification then
            error(p.preference_error or "Saved configuration unavailable",0)
        end
        local c,err=snapshot.context(p.last_discovery,p.configuration)
        if not c then error(err,0) end
        local record,issue=snapshot.load(c)
        if not record then error(issue,0) end
        local latest=record.latest
        local delta=changes.compare(latest.inputs,p.last_inputs)
        if latest.index.name~=p.last_discovery.index.name or latest.index.hash~=p.last_discovery.index.hash
            or delta.build or delta.managed then error("Saved observation no longer matches the configuration",0) end
    end)
    if ok then return true end
    local message=type(why)=="table" and (why.message or why.code) or tostring(why)
    p.ready=false
    p.verification=p.verification or {code=type(why)=="table" and why.code or "review",message=message}
    p.last_issue=message
    ownership.stale(root)
    redraw()
    return false,message
end

local function safe_preset(name)
    return type(name) == "string" and name:match("^[%w_.+-]+$")
        and name ~= "." and name ~= ".."
end

local function check_database_destination(destination,ownedLink)
    local existing, err, code = uv.fs_lstat(destination)
    if not existing and code ~= "ENOENT" then
        error("Cannot inspect " .. destination .. ": " .. tostring(err))
    end
    if existing and existing.type ~= "link" then
        error("Refusing to overwrite non-symlink: " .. destination)
    end
    if existing then
        local root=vim.fs.dirname(destination)
        local link=assert(uv.fs_readlink(destination))
        local preset=vim.fs.basename(vim.fs.dirname(link))
        -- Legacy local dangling placeholders can be repaired. Never follow
        -- an arbitrary target or mistake an inaccessible entry for absence.
        local placeholder=false
        if safe_preset(link) then
            local _,_,code=uv.fs_lstat(root.."/"..link)
            placeholder=code=="ENOENT"
        end
        local routed=safe_preset(preset) and link==root.."/build/"..preset.."/compile_commands.json"
        assert(existing.uid==uv.getuid() and existing.nlink==1 and (routed or placeholder or link==ownedLink),
            "Refusing to replace unrelated compilation database symlink")
    end
    return existing
end

local function database_digest(p,preset)
    local bytes=require("core.project.observation_io").read(build_dir(p,preset),
        build_dir(p,preset).."/compile_commands.json",8*1024^2)
    if bytes and not bytes:find("%z") then return vim.fn.sha256(bytes) end
end

-- Compiler analysis is pinned to the authorized configure's active database.
function M.analysis_database(root,path,digest)
    local p=project(true)
    if not p or not p.ready or p.root~=root or not digest or digest~=p.database_digest
        or path~=build_dir(p).."/compile_commands.json"
        or uv.fs_readlink(root.."/compile_commands.json")~=path then return false end
    return pcall(revalidate,p)
end

-- Atomic compilation database symlink replacement
local function update_database(p, preset)
    local source = build_dir(p, preset) ..
        "/compile_commands.json"

    local destination =
        p.root .. "/compile_commands.json"

    local database=uv.fs_lstat(source)
    assert(database and database.type=="file" and database.nlink==1 and database.uid==uv.getuid()
        and uv.fs_realpath(source)==source,"Missing or unsafe compile_commands.json")

    local existing = check_database_destination(destination,p.link)

    if not existing then
        -- Creation is exclusive: do not overwrite a newly created file.
        assert(uv.fs_symlink(source, destination))
        return
    end

    if uv.fs_readlink(destination) == source then
        return
    end

    local temporary = destination ..
        ".nvim-" .. uv.os_getpid() .. "-" .. tostring(uv.hrtime())

    assert(uv.fs_symlink(source, temporary))
    local id=require("core.project.observation_io").identity
    local token=id(assert(uv.fs_lstat(temporary)))
    local function owned()
        local st=uv.fs_lstat(temporary)
        return st and st.type=="link" and id(st)==token and uv.fs_readlink(temporary)==source
    end
    local function cleanup() if owned() then uv.fs_unlink(temporary) end end

    -- Recheck immediately before replacing an existing link.
    local checked, current = pcall(check_database_destination, destination,p.link)
    if not checked or not current or id(existing)~=id(current) or not owned() then
        cleanup()
        error("Database destination or link changed")
    end
    local ok,err=uv.fs_rename(temporary,destination)
    if not ok then cleanup() error(err) end
end

-- Configure
local function capture(ctx,source)
    local inputs,err=changes.capture(ctx,source)
    if not inputs then error(err.message,0) end
    return inputs
end

local function before_configure(ctx,op,selected)
    local record,err,inventory=snapshot.previous(vim.tbl_extend("force",ctx,{configuration=selected}))
    local previous=record and record.latest.inputs
    if not previous and op.project.preset==ctx.preset and op.project.dir==ctx.build_dir then
        local last=op.project.last_inputs
        if last and last.rootIdentity==execution.identity(ctx.root)
            and last.buildIdentity==execution.identity(ctx.build_dir) then previous=last end
    end
    local before=capture(ctx,previous)
    local drift=previous and changes.compare(previous,before).managed
    if op.probed then
        assert((record and record.revision or false)==op.revision and (not err or err.code=="missing"),
            "Historical evidence changed during managed edit")
        local after=capture(op.mutation_ctx,op.probed)
        local change=changes.compare(op.probed,after)
        assert(not change.managed and not change.build,"Configuration changed after managed probe")
        drift=false
    end
    return {inputs=before,record=record,drift=drift,inventory=inventory,problem=not inventory and err or nil}
end

local function observe_inputs(ctx,result,prior)
    local now=capture(ctx,result)
    -- Also re-read known inputs dropped by the new configuration. A dropped
    -- reference alone is not a deletion.
    local known=capture(ctx,prior.inputs)
    local change=changes.compare(prior.inputs,known,true)
    assert(not change.build,"Tracked build inputs changed during configure. Configure again")
    local additions={}
    for path,item in pairs(now.files) do
        if not prior.inputs.files[path] then table.insert(additions,path) end
        if item.reported and item.scope=="workspace" then
            assert(item.state=="present" or item.state=="restricted",
                "Reported CMake input is unavailable: "..path)
        end
    end
    table.sort(additions)
    local ok,err=discovery.verify(ctx,result)
    if not ok then error(err.message,0) end
    return now,{newInputs=additions,diverged=prior.drift or change.managed,
        correlation=change.managed and "changed" or #additions>0 and "new_inputs" or "tracked_unchanged"}
end

-- Changed directory or tool version: the old graph is never a live
-- reference. Compare only workspace evidence, retaining unresolved drift.
local function rollover(c,prior,details,op)
    local inventory=prior.inventory
    local name=assert(snapshot.key(c))..".json"
    details.revisions=inventory.revisions
    details.expected=inventory.revisions[name] or false
    details.current=function()
        return execution.valid(op) and execution.identity(c.build_dir)==c.buildIdentity
            and discovery.verify(op.project.last_discovery.context,op.project.last_discovery)
    end
    if details.expected then return end
    assert(not op.probed or not prior.record,"Configuration identity changed after probe")
    local previous,matching=false,false
    for _,r in ipairs(inventory.records) do
        if r.context.configuration==c.configuration then
            previous=true
            if r.diverged then details.diverged=true end
            local was=r.latest.inputs
            local now=capture(c,was)
            local same=true
            for path,item in pairs(was.files) do
                if item.scope=="workspace" then
                    local f=now.files[path]
                    if not f or f.scope~="workspace" or f.state~=item.state or f.digest~=item.digest
                        or (f.state~="missing" and f.state~="present") then same=false end
                end
            end
            -- An unrelated directory with matching declarations cannot
            -- inherit the legacy editor for arbitrary CMake programs.
            if same and r.context.rootIdentity~=c.rootIdentity and not op.creation then
                same=require("core.project.baseline").native(c.root)
            end
            matching=matching or same
        end
    end
    if previous and not matching and not op.creation then details.diverged=true end
end

local function persist(p,result,inputs,prior,details,op)
    local c,err=snapshot.context(result,p.configuration)
    local problem=prior.problem or err
    local managed=inputs.files[p.root.."/.project.json"].state=="present"
        and not require("core.project.metadata").external(IO.read(p.root,p.root.."/.project.json",2097152))
    p.verification=nil
    if not problem then
        rollover(c,prior,details,op)
        details.managed=op.phase=="used" and op.mutation==op.requested
        local size
        size,problem=snapshot.record(c,result,inputs,details)
        if size then
            p.diverged=p.diverged or details.diverged or (prior.record and prior.record.diverged) or false
            p.persistence="recorded"
            save(p,true)
            if not p.invalid then p.ready=true return end
            problem={code="preferences",message=p.preference_error}
        end
    end
    if problem.code~="preferences" then p.persistence="unavailable" end
    if problem.observationInvalid then
        p.ready=false
        error(problem.message,0)
    end
    if managed then
        p.ready=false
        p.verification=problem
        op.observation_failed=p.persistence=="unavailable"
        error("Project verification required. Check saved project information before editing.",0)
    end
    p.ready=true
    notify("CMake configured. Observation not saved: "..problem.message,vim.log.levels.WARN)
end

local function cross_compiled(dir,result)
    local file=dir.."/CMakeFiles/"..result.cmakeVersion.string.."/CMakeSystem.cmake"
    local text=IO.read(dir,file,1048576)
    return text and text:find('set(CMAKE_CROSSCOMPILING "TRUE")',1,true)~=nil
end

-- clangd can use a verified database without replacing a foreign root file.
function M.clangd_directory(root)
    local p=projects[root]
    if p and p.ready and p.index_digest and p.index_digest==database_digest(p,p.preset)
        and pcall(revalidate,p) then return p.dir end
end

local function index_database(p)
    p.database_digest,p.index_digest=nil,nil
    if not uv.fs_lstat(p.dir.."/compile_commands.json") then
        p.indexing="No compile database"
        return
    end
    p.index_digest=database_digest(p,p.preset)
    local ok,why=pcall(update_database,p,p.preset)
    if ok then
        p.link=p.dir.."/compile_commands.json"
        p.database_digest=p.index_digest
        p.indexing=p.multi and "Shared multi-config database" or nil
    else
        p.indexing="Database link unchanged"
        notify(tostring(why),vim.log.levels.WARN)
    end
end

local function activate(p,op,s,cache,result,graph,available,inputs,removed)
    local target,launch=p.target,p.launch
    local function absent(name) return not available[name] or (removed and removed[name]) end
    if target~="all" and absent(target) then target="all" end
    if launch and (absent(launch) or not available[launch].executable) then launch=nil end
    if s.pendingRecipe then recipes.choice(s,graph.name,s.pendingRecipe) end
    p.name=graph.projects[1] and graph.projects[1].name or p.name
    p.configuration,p.multi=graph.name,result.generator.multiConfig
    presets.associate(s,graph.name)
    if s.pendingRecipe then
        recipes.remember(p,s,graph.name,s.pendingRecipe)
        s.pendingRecipe=nil
    end
    recipes.apply(p,s,graph.name)
    p.drivers,p.driverGraph=nil,nil
    p.grants=s.chosen or (p.dir==s.dir and p.preset==s.name and p.settings and (s.hash==p.settings.hash or p.direct) and p.grants or nil)
    p.variant,p.compiler=s.variant,s.compiler
    p.settings,p.environment=s,config.environment()
    p.dir,p.tree,p.cache,p.attached=s.dir,s.tree,cache,nil
    p.cross=cross_compiled(s.dir,result)
    p.last_inputs,p.last_discovery,p.available=inputs,result,available
    p.preset,p.target,p.launch,p.ready=s.name,target,launch,false
    index_database(p)
    local lost_launch=(op.kind=="run" or op.kind=="debug") and op.previous_launch and p.launch~=op.previous_launch
    if (target~=op.target or lost_launch) and op.requires_target then
        op.cancelled="Selected target unavailable. Select a build target."
    end
    op.preset,op.target=p.preset,target
end

local function bind_drivers(p,graph,refresh,update,once)
    if not p.ready or not p.last_discovery then return end
    p.driverGraph=graph
    local function active() return projects[p.root]==p and status_tabs[vim.api.nvim_get_current_tabpage()]==p end
    local ok,s=pcall(function()
        return driver_identity.bind(p,graph,active,refresh,update,once)
    end)
    if ok and update then update(s) end
    if not ok then p.driverIssue="Optional driver details unavailable" end
end

function M.refresh_compiler(snapshot,once)
    local p=cached()
    if not p or not p.ready or not p.driverGraph or p.busy then return end
    if snapshot and p.drivers~=snapshot then return end
    if pcall(revalidate,p) then bind_drivers(p,p.driverGraph,true,nil,once) end
end

local function matches_generator(s,cache)
    if not s.generator then return true end
    local name=cache.CMAKE_GENERATOR
    local extra=cache.CMAKE_EXTRA_GENERATOR
    if not s.tree and extra and extra~="" then name=extra.." - "..name end
    return s.generator==name
end

local function configure(p,preset,callback,done,removed,choice)
    local op=p.operation
    if p.busy or not execution.valid(op) then return outcome(done,"rejected","Project changed or busy") end
    if op.inputs and not done then
        done=function(status,why)
            if why then
                notify(why,vim.log.levels.ERROR)
                if not op.attempt and status~="cancelled" and execution.valid(op) then
                    output_dock.failure(op,"Configuring",why,op.output)
                end
            end
        end
    end
    local log=require("core.configure_output")
    local fresh=require("core.project.fresh")
    local tool=fresh.tool()
    op.attempt=nil
    local switched=p.preset~=preset
    local old=p.ready
    p.refresh=nil
    op.requested=preset
    ownership.stale(p.root)
    local s,prior,before,ctx,environment,selected
    local ok,args=pcall(function()
        s=choice or (p.variant and p.preset==preset and compilers.restore(p))
            or (p.tree and p.preset==preset and config.tree(p.root,p.dir,preset) or config.preset(p.root,preset))
        switched=switched or p.dir~=s.dir
        op.compiler=s.variant
        assert(s.dir and not s.problem,s.problem or "Choose a build directory first")
        assert(s.dir~=p.root and not IO.inside(s.dir,p.root),"Choose a separate build directory")
        ctx={root=p.root,build_dir=s.dir,preset=preset}
        config.check_path(s.dir.."/.cmake/api/v1/query/client-nvim-cpp")
        local existing=uv.fs_stat(s.dir) and config.cache(p.root,s.dir)
        if s.nativeSwitch then
            assert(require("core.project.baseline").native(p.root),"Native declarations changed. Reopen F4.")
        end
        if s.draft then
            assert(s.draft==compilers.inspect(p.root,s),"Configuration changed. Reopen F4.")
            s.draft=nil
        elseif s.variant then
            assert(existing,"Independent build missing. Review the configuration in F4.")
        end
        if existing then
            assert(not s.new,"Directory already configured. Use the existing build tree.")
            assert(matches_generator(s,existing),"Cached generator differs. Choose another directory.")
        elseif (s.new or s.variant) and uv.fs_stat(s.dir) then
            assert(not uv.fs_scandir_next(assert(uv.fs_scandir(s.dir))),"Choose an empty build directory")
        end
        if s.variant then
            local live=compilers.restore({root=p.root,preset=preset,variant=s.variant,dir=s.dir})
            assert(live.hash==s.hash and live.tag==s.tag,"Preset changed. Reopen F4.")
        elseif not s.tree then
            local live=config.preset(p.root,preset)
            assert(live.hash==s.hash and live.dir==s.dir,"Preset changed. Reopen the picker.")
        elseif s.hash then
            assert(existing and existing.digest==s.hash,"Build cache changed. Reopen the picker.")
        end
        if not s.tree or s.variant or s.new then compilers.check(p.root,s,existing) end
        if op.creation then require("core.project.baseline").recheck(op.creation) end
        if op.fresh then
            assert(vim.deep_equal(op.fresh,fresh.plan(p,projects)),"Reset scope changed. Review again.")
        end
        environment=config.environment()
        for _,q in ipairs({"codemodel-v2","cmakeFiles-v1","cache-v2","toolchains-v1"}) do request_query(s.dir,q) end
        selected=s.selected or (not switched and p.configuration or nil)
        prior=before_configure(ctx,op,selected)
        local priorIndex,why=discovery.inspect_index(ctx)
        if not priorIndex and why.code~="missing_reply" then error(why.message,0) end
        before=priorIndex or false
        if s.variant then
            local live=config.cache(p.root,s.dir)
            assert(not existing and not live or existing and live and existing.digest==live.digest,
                "Build cache changed before configure. Reopen F4.")
            return compilers.args(p.root,s,not op.fresh and existing)
        end
        if s.tree then return vim.list_extend({"cmake","-S",p.root,"-B",s.dir},op.fresh and p.direct or s.args or {}) end
        return {"cmake","--preset",preset}
    end)
    if not ok then
        result_state(op,"rejected",args)
        return outcome(done,"rejected",tostring(args))
    end
    if op.fresh then
        local stable,current=pcall(fresh.plan,p,projects)
        if not stable or not vim.deep_equal(op.fresh,current) then return outcome(done,"rejected","Reset scope changed. Review again.") end
        table.insert(args,2,"--fresh")
        p.drivers,p.index_digest,p.database_digest=nil,nil,nil
        for _,client in ipairs(vim.lsp.get_clients({name="clangd"})) do
            if client.root_dir==p.root and client.stop then
                p.pausedLsp={config=client.config,buffers={}}
                for buf in pairs(client.attached_buffers or {}) do
                    p.pausedLsp.buffers[buf]=vim.api.nvim_buf_get_name(buf)
                end
                pcall(client.stop,client)
            end
        end
    end
    if p.drivers and p.drivers.restored then p.drivers=nil end
    p.ready=false
    p.verification=nil
    local function complete(status,reason)
        if status=="completed" and not execution.valid(op) then status,reason="cancelled",op.cancelled or "Workspace changed" end
        if status~="completed" and p.operation==op and old and switched and p.dir~=s.dir and p.preset~=preset then
            p.ready=true
            if not pcall(revalidate,p) then p.ready=false end
        end
        if status=="completed" and p.persistence=="recorded" then
            ownership.configured(p.root,p.last_inputs)
            if not s.tree and not op.mutation and p.last_inputs.files[p.root.."/.project.json"].state=="present" then
                local c=snapshot.context(p.last_discovery,p.configuration)
                if c and not c.multi and c.generator=="Ninja" and c.build_dir==p.root.."/build/"..preset then
                    ownership.rebind(c,switched,function() return execution.valid(op) end)
                end
            end
        end
        local a=op.attempt
        if a then
            if status=="completed" then a.generator,a.configuration=p.last_discovery.generator.name,p.configuration end
            log.finish(a,status,reason)
            if status=="failed" then reason=tostring(reason).."  View Output: :CMakeConfigureOutput" end
        end
        if status~="completed" then result_state(op,status,reason) end
        if not done and status=="failed" and p.verification and execution.valid(op) then
            return require("core.project.verification").open(M.project_context(),preset,p.verification)
        end
        return outcome(done,status,reason)
    end
    local choosing=false
    return execute(p,args,function()
        local result,why=discovery.read(ctx,{context=ctx,operation=op,current=p.operation,before=before,success=true})
        if not result then
            vim.fn.setqflist({{text=why.code..": "..why.message}},"a")
            if why.code=="invalid_reference" then error("CMake returned an invalid project model. See Space b q.",0) end
            error(why.message,0)
        end
        local cache=config.cache(p.root,s.dir)
        if uv.fs_stat(p.root.."/CMakeLists.txt") then assert(cache,"CMake did not produce a build cache") end
        if cache then
            assert(cache.CMAKE_GENERATOR==result.generator.name and matches_generator(s,cache),
                "Generator differs from the configured tree")
            s.compiler=compilers.verify(p.root,s,cache,result)
        end
        local function publish(cfg)
            assert(execution.valid(op),"Project changed")
            local available,_,graph=project_targets(p,ctx,nil,cfg,result)
            assert(result.generator.multiConfig or not s.configuration or graph.name==s.configuration,
                "Evaluated configuration differs from selected preset")
            assert(config.environment()==environment and (s.tree or config.preset(p.root,preset).hash==s.hash),
                "Preset or environment changed during configure")
            if s.variant then
                compilers.restore({root=p.root,preset=preset,variant=s.variant,dir=s.dir})
                assert(config.cache(p.root,s.dir).digest==cache.digest,"Compiler cache changed")
                compilers.check(p.root,s,cache)
            end
            if result.generator.multiConfig and prior.inventory then
                local exact=assert(snapshot.context(result,cfg))
                prior.record,prior.drift=nil,false
                for _,r in ipairs(prior.inventory.records) do
                    if vim.deep_equal(r.context,exact) then
                        prior.record=r
                        prior.drift=changes.compare(r.latest.inputs,capture(ctx,r.latest.inputs),true).managed
                    end
                end
            end
            if op.creation then require("core.project.baseline").recheck(op.creation) end
            local inputs,details=observe_inputs(ctx,result,prior)
            assert(execution.valid(op),"Workspace changed")
            assert(inputs.rootIdentity==prior.inputs.rootIdentity and inputs.buildIdentity==prior.inputs.buildIdentity,
                "Project or build directory changed during configuration")
            p.cmakeTool=tool
            p.direct=s.new and vim.deepcopy(s.args or {}) or not switched and p.direct or nil
            activate(p,op,s,cache,result,graph,available,inputs,removed)
            persist(p,result,inputs,prior,details,op)
            bind_drivers(p,graph,false,function(snapshot) if op.attempt then op.attempt.drivers=snapshot.details end end)
            for _,client in ipairs(vim.lsp.get_clients({name="clangd"})) do
                if client.root_dir==p.root and client._restart then
                    local restarted=pcall(client._restart,client,client.exit_timeout)
                    if not restarted then notify("Restart clangd to refresh compiler flags.",vim.log.levels.WARN) end
                end
            end
            if p.pausedLsp and p.ready and execution.valid(op) then
                local old=p.pausedLsp
                p.pausedLsp=nil
                for buf,path in pairs(old.buffers) do
                    if vim.api.nvim_buf_is_loaded(buf) and vim.api.nvim_buf_get_name(buf)==path then
                        pcall(vim.lsp.start,old.config,{bufnr=buf})
                    end
                end
            end
            if callback and execution.valid(op) then callback(p) end
            if not done and p.ready and p.persistence=="recorded" and not p.busy
                and execution.valid(op) and #vim.api.nvim_list_uis()==0 then
                notify("Configured "..preset..(p.indexing and " • "..p.indexing or ""))
            end
        end
        if not result.generator.multiConfig then return publish() end
        if selected and discovery.select(result,selected) then return publish(selected) end
        choosing=true
        setup.configurations(s,result,nil,function(cfg)
            if not cfg then return complete("cancelled","Configuration selection cancelled") end
            local ok,err=pcall(publish,cfg)
            return complete(ok and "completed" or "failed",err)
        end)
    end,true,function(status,why)
        if not choosing or status~="completed" then complete(status,why) end
    end,s)
end

local function begin(action, disk_only, only, selecting)
    local p = project(true)
    local op, err = execution.begin(p, action, disk_only, only, selecting)
    if not op then notify(err, vim.log.levels.WARN) return end
    return p
end

-- A UI provider may deliver a delayed or duplicate answer.
local function select_once(op, choices, options, callback)
    local answered = false
    op.selecting=true
    local ok,err=pcall(vim.ui.select,choices, options, function(choice)
        if answered then return end
        answered = true
        op.selecting=false
        if not current(op) then return end
        if not choice then return end
        if not vim.tbl_contains(choices, choice) then
            return notify("Cancelled: unknown selection", vim.log.levels.WARN)
        end
        local ok, err = pcall(callback, choice)
        if not ok then notify(tostring(err), vim.log.levels.ERROR) end
    end)
    if not ok then
        op.selecting=false
        answered=true
        notify(tostring(err),vim.log.levels.ERROR)
    end
end

local sanitizer_names={["address,undefined"]="ASan + UBSan",address="ASan",undefined="UBSan",thread="TSan"}
local function select_preset(p,callback,compiler)
    local op=p.operation
    setup.choose(p,function(s)
        if not current(op) then return end
        if not callback and not s.attach then
            local ok,why,saved=execution.prepare(p.root,function() return execution.valid(op) end)
            if not ok then return notify(why,vim.log.levels.WARN) end
            op.saved_files=saved
        end
        if s.attach then return M.attach(p,s,callback) end
        if not s.pendingRecipe and p.ready and p.multi and s.dir==p.dir and s.name==p.preset and p.settings.hash==s.hash and pcall(revalidate,p) then
            return M.choose_configuration(callback)
        end
        configure(p,s.name,callback,nil,nil,s)
    end,false,compiler)
end

function M.choose_configuration(callback)
    local p=begin("Select build configuration",true,nil,true)
    if not p then return end
    if not p.ready or not p.multi then return select_preset(p,callback) end
    local op=p.operation
    setup.configurations(p.settings,p.last_discovery,p.configuration,function(cfg)
        if not cfg or not current(op) then return end
        local ok,err=pcall(function()
            revalidate(p)
            local ctx=discovery_context(p,p.preset)
            local available,_,graph=project_targets(p,ctx,nil,cfg,p.last_discovery)
            local prior=before_configure(ctx,op,cfg)
            local inputs,details=observe_inputs(ctx,p.last_discovery,prior)
            activate(p,op,p.settings,p.cache,p.last_discovery,graph,available,inputs)
            persist(p,p.last_discovery,inputs,prior,details,op)
            bind_drivers(p,graph)
            if callback then callback(p) end
        end)
        if not ok then notify(err,vim.log.levels.ERROR) end
    end)
end

function M.attach(p,s,callback)
    local op=p.operation
    local cache=assert(config.cache(p.root,s.dir),"Missing build cache")
    local result=discovery.read({root=p.root,build_dir=s.dir,preset=s.name})
    if result and result.generator.name~=cache.CMAKE_GENERATOR then
        return notify("Generator and File API disagree. Refresh the build directory first.")
    end
    local function attach(cfg)
        if not current(op) then return end
        local ok,now=pcall(config.cache,p.root,s.dir)
        if not ok or not now or now.digest~=cache.digest then return notify("Build cache changed. Select the directory again.") end
        if not cfg and cache.CMAKE_CONFIGURATION_TYPES then return end
        p.drivers,p.driverGraph,p.grants,p.direct,p.last_configure=nil,nil,nil,nil,nil
        p.variant,p.compiler=nil,nil
        p.preset,p.dir,p.tree,p.settings=s.name,s.dir,true,s
        p.target,p.launch,p.available="all",nil,{}
        p.multi,p.configuration=cache.CMAKE_CONFIGURATION_TYPES~=nil,cfg or ""
        p.cache,p.environment,p.attached=cache,config.environment(),true
        p.last_discovery,p.last_inputs,p.ready=nil,nil,false
        op.target,op.preset=p.target,p.preset
        save(p)
        if callback then
            return configure(p,s.name,callback)
        end
        notify((result and "Build tree selected." or "No verified target graph.").." Use :CMakeConfigure to refresh targets.")
    end
    if cache.CMAKE_CONFIGURATION_TYPES then
        return vim.ui.select(vim.split(cache.CMAKE_CONFIGURATION_TYPES,";"),{prompt="Select Build Configuration"},attach)
    end
    attach(cache.CMAKE_BUILD_TYPE)
end

local function use_configuration(p,callback,preset)
    p.operation.requires_target=true
    if preset and preset~=p.preset then return configure(p,preset,callback) end
    if not p.preset then return select_preset(p,callback) end
    if not p.ready or p.operation.reconfigure then return configure(p,p.preset,callback) end
    local valid,err=pcall(revalidate,p)
    if not valid then
        if p.refresh and p.refresh.kind=="index" then return configure(p,p.preset,callback) end
        return notify(tostring(err),vim.log.levels.ERROR)
    end
    local ok,why=pcall(callback,p)
    if not ok then notify(tostring(why),vim.log.levels.ERROR) end
end

-- After restart a verified graph can supply choices without starting CMake.
-- It cannot make a build ready or supply a launch artifact.
local function target_choices(p)
    if p.ready then revalidate(p) return p.available end
    if not p.preset or p.last_discovery then return end
    local ctx=discovery_context(p,p.preset)
    local record=snapshot.find(vim.tbl_extend("force",ctx,{configuration=p.configuration}))
    if not record then return end
    local report=changes.check(ctx,record.latest)
    if not report or report.build then return end
    local available,result=project_targets(p,ctx,{previous={freshness=record.latest.freshness,
        index=discovery.inspect_index(ctx),fingerprints=record.latest.objects}},p.configuration)
    if result.index.name~=record.latest.index.name then return end
    return available,{result=result,inputs=record.latest.inputs}
end

local function with_ready(callback,action,only,kind,restart,preset)
    if vim.w.cpp_dialog then return notify("Finish the active dialog first.") end
    local p=project(true)
    local op,why=execution.begin(p,action or "Build",false,only,kind~=nil,restart)
    if not op then return notify(why,vim.log.levels.WARN) end
    local function ready() return use_configuration(p,callback,preset) end
    if not kind then return ready() end
    op.previous_launch=p.launch
    if not p.ready and not p.last_discovery and p.preset and p.dir then
        local ok,_,prior=pcall(target_choices,p)
        if ok then op.prior=prior end
    end
    return saves.prepare(op,kind,restart,ready)
end

function M.select_preset(initial)
    local p=begin("Select CMake preset",true,nil,true)
    if p then return select_preset(p,nil,type(initial)=="string" and initial or true) end
end

function M.configure_output()
    local p=project(true)
    if not p then return notify("Open a CMake project first.") end
    local log=require("core.configure_output")
    local latest=log.find(p.root,p.last_configure)
    log.open(p,false,nil,(not p.ready or latest and not latest.final) and latest or nil)
end

function M.reconfigure_fresh(parent,leave)
    local p=project(true)
    local fresh=require("core.project.fresh")
    if parent and parent~=p then return notify("Project changed. Reopen F4.") end
    local ok,plan=pcall(fresh.plan,p,projects)
    if not ok then
        local why=tostring(plan):gsub("^.-%.lua:%d+: ","")
        return require("core.project.preset_pages").lines("Fresh Unavailable",{why})
    end
    local epoch,operation=p.review_epoch,p.operation
    fresh.ask(p,plan,function()
        local valid,live=pcall(fresh.plan,p,projects)
        if not valid or not vim.deep_equal(plan,live) or p~=project(true) or epoch~=p.review_epoch
            or operation~=p.operation then return notify("Project changed. Review Fresh again.",vim.log.levels.WARN) end
        if leave and not leave() then return end
        local op,err=execution.begin(p,"Reconfigure Fresh",true,nil,true)
        if not op then return notify(err,vim.log.levels.WARN) end
        op.fresh=plan
        configure(p,p.preset)
    end)
end

function M.configure()
    local p = begin("Configure project",false,nil,true)
    if not p then return end
    if not p.preset then return select_preset(p) end
    local op=p.operation
    local ok,why,saved=execution.prepare(p.root,function() return execution.valid(op) end)
    if not ok then return notify(why,vim.log.levels.WARN) end
    op.saved_files=saved
    return configure(p,p.preset)
end

local function roles(p)
    local ok,m=pcall(require("core.project.model").load,p.root)
    local result={}
    for _,t in ipairs(ok and m.targets or {}) do result[t.name]=t.role end
    return result,ok and m.main_target
end

local function special(name,known)
    if known[name] then return known[name]~="normal" and known[name] or nil end
    if name=="benchmarks" or name:match("_benchmarks?$") then return "benchmark" end
    if name=="tests" or name:match("_tests$") then return "test" end
end

local function target_preview(available,known)
    return function(name)
        local t=available[name]
        if not t then return "Default build scope", "Run/debug uses a separate executable" end
        local canLaunch=t.executable and not special(name,known)
        return "Location  "..vim.fn.strtrans(t.source),
            (canLaunch and "Run/debug" or "Build only").."  "..t.type
    end
end

function M.select_target()
    local p=begin("Select build target",true,nil,true)
    if not p then return end
    local ok,available=pcall(target_choices,p)
    if not ok or not available then
        return notify("No configured preset. Press F4 to configure.",vim.log.levels.WARN)
    end
    local names=vim.tbl_keys(available)
    table.sort(names)
    table.insert(names,1,"all")
    local known=roles(p)
    select_once(p.operation,names,{
        prompt="Select Build Target",active=p.target,preview=target_preview(available,known),
        subtitle=p.name.."   •   "..p.preset..(p.multi and (" / "..p.configuration.." / "..(p.settings and p.settings.generator or "CMake")) or ""),
        detail=function(name)
            local t=available[name]
            if not t then return "All targets" end
            local kind=t.type=="EXECUTABLE" and special(name,known) or t.type:lower():gsub("_"," ")
            local location=t.source=="." and "" or "  "..vim.fn.strtrans(t.source)
            return kind:gsub("^%l",string.upper)..location
        end,
    },function(choice)
        assert(vim.deep_equal(target_choices(p),available),"Targets changed. Press F4 to configure.")
        p.target=choice
        save(p)
    end)
end

local function build_args(p,target)
    target=recipes.targets(p,target)
    local b=p.settings.buildPreset
    local args=b and {"cmake","--build","--preset",b} or {"cmake","--build",build_dir(p)}
    if p.multi then vim.list_extend(args,{"--config",p.configuration}) end
    if target=="all" and b and p.operation.kind then
        -- A preset can restrict "targets". Override that subset for all
        -- and for tests so a previous test executable cannot stand in.
        local g=p.settings.generator or p.cache and p.cache.CMAKE_GENERATOR or ""
        target=(g:find("Visual Studio",1,true) or g=="Xcode") and "ALL_BUILD" or "all"
        vim.list_extend(args,{"--target",target})
    elseif target and target~="all" then vim.list_extend(args,{"--target",target}) end
    return args
end

-- Build
local function build(p, callback, target)
    local op = p.operation

    saves.before_build(op)
    op.build_target=target or p.target
    local ok,args=pcall(build_args,p,op.build_target)
    if not ok then
        p.activity="Check build preset"
        p.last_issue=tostring(args)
        redraw()
        return notify(p.last_issue,vim.log.levels.WARN)
    end
    op.effective_target=recipes.scope(p.settings,p.configuration,op.build_target)
    op.build_recipe=p.settings.buildPreset
    execute(p,args,function()
        if not p.attached then revalidate(p)
        else assert(config.cache(p.root,p.dir).digest==p.cache.digest,"Cache changed. Reattach the tree.") end
        if op.save_warning then notify(op.save_warning,vim.log.levels.WARN)
        elseif #vim.api.nvim_list_uis()==0 then notify("Build successful") end

        if callback and current(op) then
            callback(p)
        end
    end, true)
end

function M.build()
    with_ready(function(p) build(p) end,"Build",nil,"build")
end

-- Executable resolution
local function resolve_executable(p, callback)
    local op = p.operation
    local available = p.available

    local known,main=roles(p)
    local function eligible(name)
        return available[name] and available[name].executable and not special(name,known)
    end
    if eligible(p.target) then return callback(available[p.target].executable,p.target) end
    if eligible(p.launch) then return callback(available[p.launch].executable,p.launch) end
    if eligible(main) then return callback(available[main].executable,main) end
    local executables = {}
    for name in pairs(available) do
        if eligible(name) then
            executables[#executables + 1] = name
        end
    end

    table.sort(executables)

    if #executables == 0 then
        notify("No executable targets",
            vim.log.levels.WARN)
        return
    end

    if #executables == 1 then
        callback(
            available[executables[1]].executable,executables[1]
        )
        return
    end

    select_once(op, executables, {
        prompt="Select Executable",active=p.launch,subtitle=p.name.."   •   "..p.preset..(p.multi and (" / "..p.configuration.." / "..(p.settings and p.settings.generator or "CMake")) or ""),
        preview=target_preview(available,known),
        action=op.launch_action or "Run",detail=function() return "Executable" end,
    }, function(choice)
        revalidate(p)
        p.launch = choice
        if op.built then op.built.launch=choice end
        save(p)
        if current(op) then callback(available[choice].executable,choice) end
    end)
end

-- ==========================================
-- Reusable program output terminal
-- ==========================================

local runtime = {
    buf = nil,
    job = nil,
    counter = 0,
    run = nil,
}

local function runtime_valid()
    return runtime.buf
        and vim.api.nvim_buf_is_valid(runtime.buf)
end

local function runtime_window()
    if not runtime_valid() then
        return nil
    end

    for _, win in ipairs(vim.api.nvim_list_wins()) do
        if vim.api.nvim_win_get_buf(win) == runtime.buf then
            return win
        end
    end

    return nil
end

local function runtime_running()
    return runtime.job
        and runtime.job > 0
        and vim.fn.jobwait({ runtime.job }, 0)[1] == -1
end


-- The observations below refer to reported argv fragments, never runtime activation.
local function flag_evidence(p,executable)
    local c=p.last_discovery and discovery.select(p.last_discovery,p.configuration)
    local r={requested=p.preset,configured=p.settings and p.settings.sanitizers or "unknown",
        compile="unknown",link="unknown",optimization="unknown",runtime="unverified"}
    if not c then return r end
    local selected=p.target~="all" and p.target or p.launch
    if executable then
        selected=nil
        for name,t in pairs(p.available) do
            if t.executable==executable then
                if selected then return r end
                selected=name
            end
        end
        r.artifact=M.artifact_stamp(executable) or false
    end
    local targets=c.byName[selected]
    if not targets or #targets~=1 then return r end
    local target=targets[1]
    r.target=target.name
    local function flags(fragments)
        if not fragments or #fragments==0 then return "unknown","unknown" end
        local san,opt={},"unknown"
        for _,f in ipairs(fragments) do
            for a in f.fragment:gmatch("%S+") do
                if a:find("^%-fno%-sanitize=") or a:match("^@") then return "unknown","unknown" end
                local list=a:match("^%-fsanitize=([%a,]+)$")
                if list then
                    for key in list:gmatch("[^,]+") do
                        if key~="address" and key~="undefined" and key~="thread" then return "unknown","unknown" end
                        san[key]=true
                    end
                end
                if a:match("^%-O[0123sgz]$") or a=="-Ofast" then opt=a end
            end
        end
        local names=vim.tbl_keys(san)
        table.sort(names)
        return #names>0 and table.concat(names,",") or "none seen",opt
    end
    for i,g in ipairs(target.compileGroups) do
        local s,o=flags(g.compileCommandFragments)
        r.compile=i==1 and s or s==r.compile and s or "mixed"
        r.optimization=i==1 and o or o==r.optimization and o or "mixed"
    end
    r.link=flags(target.link and target.link.commandFragments)
    return r
end

function M.build_evidence(executable)
    local p=project(true)
    if p and p.ready then return flag_evidence(p,executable) end
end

local function active_sanitizers(p,executable)
    local r=flag_evidence(p,executable)
    if (r.configured=="" or r.configured=="unknown") and r.compile=="none seen" and r.link=="none seen" then
        return "OFF"
    end
    if r.compile==r.link and sanitizer_names[r.compile] then return sanitizer_names[r.compile] end
    return "compile "..r.compile.." / link "..r.link
end

-- Escape special winbar/statusline characters
local function bar_escape(value)
    return (tostring(value):gsub("%%", "%%%%"))
end

-- Generate the runtime header
local function runtime_header()
    local r = runtime.run

    if not r then
        return " PROGRAM OUTPUT"
    end

    local status
    local status_hl

    if r.debug then
        local state=r.exit_code~=nil and "EXIT "..r.exit_code or r.ended and "ENDED" or "DEBUGGING"
        return ("%s Runtime Output  |  Debug #%d %%= %s "):format("%#IdeTitle#",r.id,state)
    end

    if r.failed then
        status = "START FAILED"
        status_hl = "DiagnosticError"

    elseif r.exit_code == nil then
        status = "RUNNING"
        status_hl = "DiagnosticWarn"

    elseif r.exit_code == 0 then
        status = "EXIT 0"
        status_hl = "DiagnosticOk"

    else
        status = "EXIT " .. r.exit_code
        status_hl = "DiagnosticError"
    end

    if r.elapsed_ms then
        status = status .. string.format(
            " | %.2f ms", r.elapsed_ms
        )
    end

    if vim.o.columns<=92 then
        return ("%%#IdeTitle# Runtime RUN #%d SAN: %s %%=%%#%s# %s %%*"):format(
            r.id,bar_escape(r.sanitizers),status_hl,status)
    end
    if vim.o.columns<140 then
        return ("%s Runtime RUN #%d  %s  %s  SAN: %s %%=%%#%s# %s %%*"):format(
            "%#IdeTitle#",r.id,r.started:sub(-8),bar_escape(r.preset),bar_escape(r.sanitizers),status_hl,status)
    end
    local san_hl = "DiagnosticWarn"

    if r.sanitizers == "OFF" then
        san_hl = "Comment"
    end

    return table.concat({
        vim.g.cpp_ascii and "%#IdeTitle# Runtime | " or "%#IdeTitle# Runtime  •  ",
        "RUN #" .. r.id,
        "%#WinBar#",
        " | " .. bar_escape(r.started),
        "%#Special#",
        " | " .. bar_escape(r.preset),
        "%#" .. san_hl .. "#",
        " | SAN: " .. bar_escape(r.sanitizers),
        "%*",
        "%=",
        "%#" .. status_hl .. "#",
        bar_escape(status) .. " ",
        "%*",
    })
end

-- Update the visible runtime window
local function refresh_runtime_header()
    local win = runtime_window()

    if win and vim.api.nvim_win_is_valid(win) then
        vim.wo[win].winbar = runtime_header()
        vim.schedule(require("core.workspace").paint)
        redraw()
    end
end


local function configure_runtime_window(win)
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].foldcolumn = "0"
    vim.wo[win].colorcolumn = ""
    vim.wo[win].list = false
    vim.wo[win].winfixheight = true

--    vim.wo[win].winbar = " PROGRAM OUTPUT"
    vim.wo[win].winbar = runtime_header()
        vim.schedule(require("core.workspace").paint)
end


-- Find the editor window without treating an output buffer as source.
local function source_window()
    local api = vim.api
    local current = api.nvim_get_current_win()

    local function is_source(win)
        if not api.nvim_win_is_valid(win) then return false end
        if api.nvim_win_get_tabpage(win) ~= api.nvim_get_current_tabpage() then
            return false
        end
        local buf = api.nvim_win_get_buf(win)
        return vim.bo[buf].buftype == ""
            and api.nvim_buf_get_name(buf) ~= ""
    end

    if is_source(current) then return current end

    local previous = vim.fn.win_getid(vim.fn.winnr("#"))
    if is_source(previous) then return previous end

    for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
        if is_source(win) then return win end
    end
end

local function focus_source()
    local win = source_window()
    if not win then
        notify("Open a source file first", vim.log.levels.WARN)
        return false
    end
    vim.api.nvim_set_current_win(win)
    return true
end

function M.artifact_stamp(path)
    local s=uv.fs_lstat(path)
    if not s or s.type~="file" or s.nlink~=1 or s.uid~=uv.getuid()
        or s.mode%4096>=512 or bit.band(s.mode,18)~=0
        or uv.fs_realpath(path)~=path or vim.fn.executable(path)~=1 then return end
    return require("core.project.observation_io").stamp(s)
end

local function launch(p, executable)
    local op = p.operation
    local api = vim.api

    if vim.fn.executable(executable) ~= 1 then
        return notify(
            "Executable not found: " .. executable,
            vim.log.levels.ERROR
        )
    end

    if runtime_running() then
        return notify(
            "Previous program is still running",
            vim.log.levels.WARN
        )
    end

    local editor_win = source_window()
    local old_buf = runtime.buf
    local win = runtime_window()

    -- A previous result may still be visible in another project tab.
    -- Never enter that workspace during a new launch.
    if win and api.nvim_win_get_tabpage(win)~=api.nvim_get_current_tabpage() then
        if not pcall(api.nvim_win_hide,win) then
            return notify("Close the previous program output panel first",vim.log.levels.WARN)
        end
        win=nil
    end
    -- Reuse existing output window
    if win then
        api.nvim_set_current_win(win)
    else
        require("core.workspace").bottom(math.min(runtime.height or 12,math.floor(vim.o.lines*0.42)))
        win = api.nvim_get_current_win()
    end

    -- Create terminal buffer for the new process
    local buf = api.nvim_create_buf(false, true)

    api.nvim_win_set_buf(win, buf)

    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false

    -- Delete previous execution buffer
    if old_buf and api.nvim_buf_is_valid(old_buf) then
        api.nvim_buf_delete(old_buf, {
            force = true,
        })
    end

    runtime.buf = buf
    runtime.job = nil

    -- Create execution metadata
    runtime.counter = runtime.counter + 1

    local run = {
        id = runtime.counter,root=p.root,identity=p.identity,
        tab = op.tab,
        started = os.date("%Y-%m-%d %H:%M:%S"),
        preset = p.preset,dir=p.dir,configuration=p.configuration,tree=p.tree,multi=p.multi,
        generator=p.settings and p.settings.generator,attached=p.attached,
        target = p.target,
        sanitizers = active_sanitizers(p,executable),
        executable = executable,

        exit_code = nil,
        elapsed_ms = nil,
        failed = false,
    }

    runtime.run = run

    configure_runtime_window(win)

    -- Monotonic high-resolution clock
    run.start_ns = vim.uv.hrtime()

    -- Window events can change the active project during split creation.
    if not current(op) or not saves.current(op) or not M.can_switch_project() or not op.artifact or op.artifact~=M.artifact_stamp(executable) then
        notify("Cancelled: runtime context or executable changed",vim.log.levels.ERROR)
        run.failed = true
        refresh_runtime_header()
        if editor_win and api.nvim_win_is_valid(editor_win) then
            api.nvim_set_current_win(editor_win)
        end
        return
    end
    -- Start program and monitor its lifetime
    local ok, job = pcall(vim.fn.jobstart, {
        executable,
    }, {
        term = true,
        cwd = p.root,

        on_exit = function(_, exit_code, _)
            local elapsed_ms =
                (vim.uv.hrtime() - run.start_ns)
                / 1000000

            vim.schedule(function()
                -- Ignore callbacks from older runs
                if runtime.run ~= run then
                    return
                end

                run.exit_code = exit_code
                run.elapsed_ms = elapsed_ms

                runtime.job = nil

                refresh_runtime_header()
            end)
        end,
    })

    if not ok or not job or job <= 0 then
        run.failed = true

        refresh_runtime_header()
        if editor_win and api.nvim_win_is_valid(editor_win) then
            api.nvim_set_current_win(editor_win)
        end

        return notify(
            "Failed to start executable",
            vim.log.levels.ERROR
        )
    end

    runtime.job = job
    require("core.context").attach(buf,"Runtime Output")

    vim.bo[buf].buflisted = false

    refresh_runtime_header()

    -- Hide output without destroying it
    vim.keymap.set("n", "q", function()
        M.toggle_output()
    end, {
        buffer = buf,
        silent = true,
        desc = "Hide program output",
    })

    -- Leave the output visible, but keep editing shortcuts in the source.
    if editor_win and api.nvim_win_is_valid(editor_win) then
        api.nvim_set_current_win(editor_win)
    end
end


-- LLDB's internal console sends program streams as DAP output events.
-- Keep them in the same runtime slot and toggle as normal program runs.
function M.debug_start(session)
    local api=vim.api
    if runtime_running() or runtime.session==session then return end
    local win=runtime_window()
    if win and api.nvim_win_get_tabpage(win)~=api.nvim_get_current_tabpage() then
        api.nvim_win_hide(win)
    end
    if not runtime_valid() or not runtime.run.debug then
        local old=runtime.buf
        if runtime_window() then api.nvim_win_hide(runtime_window()) end
        if runtime_valid() then api.nvim_buf_delete(old,{force=true}) end
        runtime.buf=api.nvim_create_buf(false,true)
        local bo=vim.bo[runtime.buf]
        bo.bufhidden="hide"
        bo.undolevels=-1
        bo.filetype="cpp_runtime"
        vim.keymap.set("n","q",M.toggle_output,{buffer=runtime.buf,desc="Hide program output"})
    end
    runtime.counter=runtime.counter+1
    runtime.job,runtime.session=nil,session
    runtime.run={id=runtime.counter,debug=true,tab=api.nvim_get_current_tabpage(),
        root=session.config.cwd,identity=session.config.cwd and execution.identity(session.config.cwd)}
    vim.bo[runtime.buf].modifiable=true
    api.nvim_buf_set_lines(runtime.buf,0,-1,false,{""})
    vim.bo[runtime.buf].modifiable=false
    local source=require("core.workspace").source()
    if not runtime_window() then M.toggle_output() end
    if source and api.nvim_win_is_valid(source) then api.nvim_set_current_win(source) end
    refresh_runtime_header()
end

function M.debug_output(session,event)
    if runtime.session~=session or not runtime_valid() then return end
    local api,buf=vim.api,runtime.buf
    local text=event.output:gsub("\r\n","\n"):gsub("\r","\n")
    local lines=vim.split(text,"\n",{plain=true})
    local tail=api.nvim_buf_get_lines(buf,-2,-1,false)[1] or ""
    lines[1]=tail..lines[1]
    vim.bo[buf].modifiable=true
    api.nvim_buf_set_lines(buf,-2,-1,false,lines)
    local count=api.nvim_buf_line_count(buf)
    if count>10000 then api.nvim_buf_set_lines(buf,0,count-10000,false,{}) end
    vim.bo[buf].modifiable=false
    local win=runtime_window()
    if win then api.nvim_win_set_cursor(win,{api.nvim_buf_line_count(buf),0}) end
end

function M.debug_end(session,exit_code)
    if runtime.session~=session then return end
    runtime.run.exit_code=exit_code
    runtime.run.ended=true
    runtime.session=nil
    refresh_runtime_header()
end

-- Show or hide the last program output
function M.toggle_output()
    if not runtime_valid() or runtime.run.tab~=vim.api.nvim_get_current_tabpage() then
        return notify("No program output available in this tab")
    end

    local win = runtime_window()

    if win then
        runtime.height=vim.api.nvim_win_get_height(win)
        vim.api.nvim_win_hide(win)
        return
    end

    require("core.workspace").bottom(math.min(runtime.height or 12,math.floor(vim.o.lines*0.42)))

    win = vim.api.nvim_get_current_win()

    vim.api.nvim_win_set_buf(win, runtime.buf)

    configure_runtime_window(win)
end

-- Stop the currently running program
function M.stop_program()
    if runtime_running() then
        vim.fn.jobstop(runtime.job)
        notify("Program stop requested")
    else
        notify("No running program")
    end
end


-- Shared executable resolution for Run and Debug.
-- Keep the original project through asynchronous continuations.
local function approve_artifact(p, path)
    local op = p.operation
    if not current(op) then return false end
    if not saves.current(op) then notify(saves.changed,vim.log.levels.WARN) return false end
    op.artifact=M.artifact_stamp(path)
    if not op.artifact then
        notify("Unsafe or missing executable: "..path,vim.log.levels.ERROR)
        return false
    end
    return current(op) and op.artifact==M.artifact_stamp(path)
end

local function build_and_resolve_project(p, callback)
    build(p, function()
        if p.cross then return setup.cross(p) end
        resolve_executable(p, function(path)
            if vim.fn.executable(path) ~= 1 then
                return notify(
                    "Executable not found: " .. path,
                    vim.log.levels.ERROR
                )
            end

            if approve_artifact(p, path) then callback(path, p) end
        end)
    end, p.available[p.target] and (not p.available[p.target].executable or special(p.target,roles(p))) and "all" or p.target)
end

function M.build_and_resolve(callback, action, restart, preset)
    local kind=action=="Debug" and "debug" or "run"
    with_ready(function(p)
        p.operation.launch_action=action=="Debug" and "Debug" or "Run"
        if action~="Debug" and action~="Run" or preset and not next(p.available) then
            return build_and_resolve_project(p,callback)
        end
        if p.cross then return setup.cross(p) end
        -- Resolve first. A build preset may name a different subset or the
        -- executable may be excluded from ALL. Build its actual target.
        local op=p.operation
        resolve_executable(p,function(path,target)
            build(p,function()
                assert(p.available[target] and p.available[target].executable==path,"Launch target changed")
                if approve_artifact(p,path) and M.can_switch_project() then callback(path,p) end
            end,target)
        end)
    end, action or "Configure, build and run/debug/profile an executable",nil,kind,restart,preset)
end

function M.run(preset)
    M.build_and_resolve(function(path,p) launch(p,path) end,"Run",nil,preset)
end

-- CTest
function M.test()
    with_ready(function(p)
        build(p, function()
            local test=p.settings.testPreset
            local a=test and {"ctest","--preset",test} or {"ctest","--test-dir",build_dir(p),"--output-on-failure"}
            if p.multi then vim.list_extend(a,{"-C",p.configuration}) end
            execute(p,a,function(output)
                if output:find("No tests were found",1,true) then return notify("No tests found") end
                notify(output:match("(%d+%% tests passed[^\n]*)") or "Tests completed. Space b q for results.")
            end, true)
        end, "all")
    end, "Configure, build all and run CTest",nil,"test")
end

-- Clean
function M.clean()
    with_ready(function(p)
        execute(p,build_args(p,"clean"),function()
            notify("Clean successful")
        end, true)
    end, "Configure and clean build")
end

-- Explicit launch selection for multi-executable projects
function M.reset_launch()
    local p = project()

    if p and p.preset then
        p.launch = nil
        save(p)
        notify("Executable preference cleared")
    end
end

-- Status line
local function activity(p)
    if p.busy then return p.activity or "Verifying" end
    if p.verification or p.persistence=="unavailable" then return "Verification needed" end
    if p.activity then return p.activity end
    local dap=package.loaded.dap
    local session=dap and dap.session and dap.session()
    if session and session.config and session.config.cwd==p.root then
        return session.stopped_thread_id and "Paused" or "Debugging"
    end
    if runtime.run and runtime.run.root==p.root and runtime.run.identity==p.identity and runtime.job then return "Running" end
    return p.ready and "Ready" or "Not configured"
end

-- Only called by an operation's result handler, with its originating epoch.
function M.review_result(root,epoch,state,reason)
    local p=projects[root]
    if p and p.review_epoch==epoch and not p.busy then
        p.activity,p.last_issue=state,reason
        redraw()
    end
end

function M.presentation()
    local p=cached()
    if not p then return end
    local cache=p.cache or {}
    local drivers=driver_identity.visible(p)
    local driver=drivers and (drivers.C and drivers.CXX and drivers[drivers.files[vim.api.nvim_buf_get_name(0)]] or drivers.main)
    return {root=p.root,identity=p.identity,name=p.name,epoch=p.review_epoch,
        preset=p.preset,tree=p.tree,dir=p.dir,target=p.target,launch=p.launch,
        effectiveTarget=p.busy and p.operation and p.operation.effective_target or recipes.scope(p.settings,p.configuration,p.target),
        buildRecipe=p.settings and p.settings.buildPreset,
        configuration=p.configuration,ready=p.ready,busy=p.busy,activity=activity(p),
        compiler=driver and driver.label or p.ready and p.compiler or nil,
        driver=driver or nil,details=drivers and drivers.details or nil,
        path=driver and driver.path or p.ready and (cache.CMAKE_CXX_COMPILER or cache.CMAKE_C_COMPILER) or nil,
        generator=drivers and drivers.generator or p.ready and (cache.CMAKE_GENERATOR or p.settings and p.settings.generator) or nil,
        issue=p.last_issue or p.verification and p.verification.message or p.preference_error,
        action=p.last_action,generation=p.last_discovery and p.last_discovery.index and p.last_discovery.index.name}
end

-- Explicit inspection only. Retained buffers and diagnostic ids are scoped
-- to their originating tab and project, not merely the last visible split.
function M.status_outputs()
    local p=project(true)
    if not p then return {} end
    local tab=vim.api.nvim_get_current_tabpage()
    local qf=vim.fn.getqflist({id=0,size=0})
    local job=p.output
    return {
        diagnostics=p.qf and p.qf.tab==tab and p.qf.id==qf.id and qf.size>0 and qf.id or nil,
        build=output_dock.retained(job) and job or nil,
        runtime=runtime_valid() and runtime.run and runtime.run.tab==tab and runtime.run.root==p.root
            and runtime.run.identity==p.identity and runtime.run or nil,
    }
end

function M.show_runtime()
    if not M.status_outputs().runtime then return end
    local w=runtime_window()
    if w then vim.api.nvim_set_current_win(w) else M.toggle_output() end
end

local function status_text(p)
    if not p then return "" end
    local state=activity(p)
    local visible=driver_identity.visible(p)
    local compiler=visible and (" | "..visible.main.label) or p.ready and p.compiler and (" | "..p.compiler) or ""
    local cfg=(p.multi or compiler~="") and p.configuration and p.configuration~="" and (" | "..p.configuration) or ""
    local label=p.name..(vim.g.cpp_ascii and " | " or "  •  ")..(p.preset or "F4 Configure")..compiler..cfg.."  |  Target: "..p.target
    return bar_escape(label.."  "..(state or (p.ready and "Ready" or "")))
end


-- ==========================================
-- Static analysis and code quality
-- ==========================================

function M.status() return status_text(project(true)) end
function M.cached_status() return status_text(cached()) end

function M.tidy(whole_project)
    if not whole_project and not focus_source() then return end
    local filename = vim.api.nvim_buf_get_name(0)

    if not whole_project and filename == "" then
        return notify("No source file selected")
    end

    with_ready(function(p)

        local dir = build_dir(p)
        local bytes=assert(require("core.project.observation_io").read(dir,dir.."/compile_commands.json",8*1024^2))
        assert(not bytes:find("%z"),"Invalid compiler database")
        assert(M.analysis_database(p.root,dir.."/compile_commands.json",vim.fn.sha256(bytes)),
            "Compilation database changed. Configure again")
        local args = {"/usr/bin/python3","-I",vim.fn.stdpath("config").."/tools/compiler_probe.py",
            whole_project and "tidy-all" or "tidy", filename, dir.."/compile_commands.json",p.root,vim.fn.sha256(bytes)}

        execute(p, args, function()
            local editor_win = source_window()
            vim.cmd("copen")
            if editor_win and vim.api.nvim_win_is_valid(editor_win) then
                vim.api.nvim_set_current_win(editor_win)
            end
            notify("Clang-tidy analysis completed")
        end, true)
    end, "Configure and run clang-tidy with project compiler settings",
        not whole_project and filename or nil)
end

-- Verify formatting without modifying source
function M.format_check()
    if not focus_source() then return end
    local filename = vim.api.nvim_buf_get_name(0)
    local p = begin("Check source formatting for " .. filename, false, filename)
    if not p then return end

    if filename == "" then
        return notify("No source file selected")
    end

    execute(p, {
        "clang-format",
        "--style=file",
        "--dry-run",
        "--Werror",
        filename,
    }, function()
        notify("Formatting check passed")
    end, true)
end

-- Select a preset and optionally build and run
function M.use_preset(preset, run_after, on_ready, done, expected_root, creation, choice)
    local p = project(true)
    if not p or (expected_root and p.root ~= expected_root) then
        return outcome(done, "rejected", "No matching active project")
    end
    local action = "Configure " .. tostring(preset)
        .. (run_after and ", build and run" or "")
    local op, err = execution.begin(p, action, expected_root ~= nil)
    if not op then return outcome(done, p.busy and "rejected" or "cancelled", err) end
    op.creation=creation
    op.requires_target = run_after
    local function ready()
        if on_ready then on_ready(p) end
        if run_after and execution.valid(op) then
            if on_ready then revalidate(p) end
            build_and_resolve_project(p, function(path, origin)
                if current(op) then launch(origin, path) end
            end)
        end
    end
    if not expected_root and p.preset == preset and p.ready then
        local ok,reason=pcall(revalidate,p)
        if not ok and p.refresh and p.refresh.kind=="index" then return configure(p,preset,ready,done) end
        if ok then ok,reason=pcall(ready) end
        if not ok then return outcome(done, "failed", tostring(reason)) end
        if not execution.valid(op) then
            return outcome(done, "cancelled", "Cancelled: operation changed")
        end
        return outcome(done, "completed")
    end
    return configure(p, preset, ready, done,nil,choice)
end

function M.asan()
    M.run("clang-asan-ubsan")
end

function M.ubsan()
    M.run("clang-ubsan")
end

function M.tsan()
    M.run("clang-tsan")
end

function M.debug_preset()
    M.use_preset("clang-debug", false)
end


-- Build benchmarks without changing the active target
function M.build_benchmarks(callback)
    with_ready(function(p)

        local benchmark = p.available.benchmarks
        assert(benchmark and benchmark.executable, "No unambiguous benchmarks executable")
        build(p, function()
            local executable = benchmark.executable

            if vim.fn.executable(executable) ~= 1 then
                return notify(
                    "Benchmark executable not found",
                    vim.log.levels.ERROR
                )
            end

            if approve_artifact(p, executable) then callback(executable, p) end
        end, "benchmarks")
    end, "Configure, build and run benchmarks",nil,"run")
end

-- ==========================================
-- Workspace switching guard
-- ==========================================

function M.detach_workspace(root)
    local p=projects[root]
    if p then
        if p.qf and p.qf.id==vim.fn.getqflist({id=0}).id then vim.fn.setqflist({}," ",{title="",items={}}) end
        p.qf,p.output=nil,nil
        for tab,value in pairs(status_tabs) do if value==p then status_tabs[tab]=nil end end
    end
    if runtime.run and runtime.run.root==root and not runtime_running() then
        if runtime_valid() then vim.api.nvim_buf_delete(runtime.buf,{}) end
        runtime={counter=runtime.counter}
    end
end

function M.navigation_ready()
    for _,p in pairs(projects) do
        local op=p.operation
        if op and op.selecting and not op.cancelled then return false,"Finish the CMake selection first." end
    end
    return M.can_switch_project()
end

function M.can_switch_project(restart)
    if active_job then return false,"CMake is busy." end
    for _,p in pairs(projects) do if p.busy then return false,"CMake is busy." end end
    local perf=package.loaded["core.performance"]
    if perf and perf.is_busy and perf.is_busy() then return false,"Analysis is active." end
    if runtime_running() then
        return false, "A program is still running."
    end

    local dap = package.loaded["dap"]

    if type(dap) == "table"
        and dap.session
        and dap.session() and (dap.session()~=restart or restart.config.cwd~=execution.root()
            or restart.config.type~="lldb-dap" or not require("core.debug.context").here())
    then
        return false, "A debug session is active."
    end

    return true
end

-- ==========================================
-- Project Manager integration
-- ==========================================

function M.project_context()
    local p=project(true)
    if not p then
        return nil
    end

    return {
        root = p.root,
        preset = p.preset,dir=p.dir,configuration=p.configuration,tree=p.tree,multi=p.multi,
        generator=p.settings and p.settings.generator,attached=p.attached,
        target = p.target,
        launch = p.launch,
        ready = p.ready,
        variant=p.variant~=nil,compiler=p.ready and p.compiler or nil,
        discovery = p.ready and "verified" or (p.last_discovery and "stale" or "unavailable"),
        invalid_selection = p.invalid or false,
        observation_storage = p.persistence,
        verification = vim.deepcopy(p.verification),
        previous = vim.deepcopy(p.previous),
        preference_error = p.preference_error,
        epoch = p.review_epoch,
        last_generation = p.last_discovery and p.last_discovery.index.name,
        busy = p.busy,
        large = p.available and vim.tbl_count(p.available)>=100 or false,
    }
end

-- Navigation may revoke readiness, never create it. Reuse the engine's
-- canonical project table, preference decoder and dispatch-time checks.
function M.navigation_context(root,verify)
    local p=project(true)
    if not p or p.root~=root then return end
    if verify and p.ready and not p.busy then
        local ok=pcall(revalidate,p)
        if not ok then p.ready=false end
    end
    return M.project_context()
end

-- Adoption gets a one-use probe and a corresponding real refresh. This
-- operation does not confer a managed mutation permit or ownership.
local function transition(root,preset,action)
    local p=project(true)
    assert(p and not p.tree and p.root==root and p.preset==preset and p.ready and safe_preset(preset),
        "Configure the selected preset before the transition")
    local op,why=execution.begin(p,action..": temporary configure and refresh "..preset,true)
    if not op then return nil,why end
    local phase="authorized"
    local function valid()
        return execution.valid(op) and not p.busy
    end
    local function probe(check)
        assert(phase=="authorized" and valid(),"Expired adoption operation")
        phase="probing"
        local dir=assert(uv.fs_mkdtemp("/tmp/nvim-adopt-XXXXXX"))
        local id=execution.identity(dir)
        p.busy,p.activity=true,"Verifying"
        redraw()
        local ok,err=pcall(function()
            local ctx={root=root,preset=preset,build_dir=dir}
            request_query(dir,"codemodel-v2")
            request_query(dir,"cmakeFiles-v1")
            assert(execution.valid(op),"Workspace changed before probe")
            local log=require("core.configure_output")
            local args={"cmake","--preset",preset,"-B",dir,"-DCMAKE_EXPORT_COMPILE_COMMANDS=ON"}
            local attempt=log.start(op,{dir=dir,name=preset},args,false,true)
            local r=vim.system(args,{cwd=root,text=true,stdout=log.reader(attempt,"out"),
                stderr=log.reader(attempt,"err")}):wait(120000)
            local text=log.exit(attempt,r)
            assert(r.code==0,"Temporary configure failed: "..text)
            assert(execution.valid(op) and id==execution.identity(dir),"Expired probe")
            local result,issue=discovery.read(ctx,{
                context=ctx,operation=op,current=p.operation,before=false,success=true})
            if not result then error(issue.code..": "..issue.message,0) end
            check(result)
            assert(discovery.verify(ctx,result),"Probe evidence changed")
        end)
        if op.attempt and op.attempt.temporary then
            require("core.configure_output").finish(op.attempt,ok and "completed" or "failed",err)
        end
        p.busy,p.activity=false,nil
        redraw()
        assert(id and uv.fs_realpath(dir)==dir and execution.identity(dir)==id
            and vim.fn.delete(dir,"rf")==0,"Inspect retained temporary build: "..dir)
        if not ok then error(err,0) end
        assert(valid(),"Context changed during adoption")
        phase="validated"
    end
    local function refresh(done)
        assert(phase=="validated" and valid(),"Expired adoption refresh")
        phase="used"
        return configure(p,preset,nil,function(status,detail)
            done(op.observation_failed and "observation_failed" or status,detail)
        end)
    end
    return {valid=valid,probe=probe,refresh=refresh,epoch=p.review_epoch}
end

function M.begin_adoption(root,preset,mode)
    return transition(root,preset,"Adoption "..mode)
end

function M.begin_integration(root,preset,mode,child,identity,path)
    return transition(root,preset,"Subproject "..mode.." "..child.." ("..identity..") at "..path
        .."\nParent configuration can execute child code")
end

-- A managed permit is valid only for one probe and its corresponding refresh.
function M.begin_mutation(root, preset, action)
    local p = project(true)
    assert(p and not p.tree and p.root == root and safe_preset(preset)
        and (not p.preset or p.preset==preset), "Project or preset changed")
    local op = assert(execution.begin(p, action .. ": probe and refresh " .. preset, true))
    local ctx=discovery_context(p,preset)
    op.settings=config.managed(root,preset)
    op.environment=config.environment()
    ownership.stale(root)
    assert(not p.invalid and p.persistence~="unavailable","Project verification required. Configure before editing.")
    local prior,err=snapshot.find(ctx)
    if not prior and err.code~="missing" then
        error("Project verification required. Configure before editing. ("..err.code..")",0)
    end
    local reviewed=ownership.begin(op,ctx,prior)
    assert(reviewed or not p.diverged,"External configuration divergence. Review required before managed edits")
    if prior then
        local report,problem=changes.check(ctx,prior.latest)
        if not report then error(problem.message,0) end
        if report.build then p.ready=false end
        assert((reviewed or not prior.diverged) and not report.managed,
            "External configuration divergence. Managed edit blocked pending review")
    elseif p.last_inputs and p.preset==preset then
        error("Historical observation unavailable. Review before editing",0)
    end
    -- The first operation can precede creation of a build directory.
    -- Compare only source-root defaults during that permit's probe.
    if not uv.fs_lstat(ctx.build_dir) then ctx.build_dir=root end
    op.pre_mutation=capture(ctx,prior and prior.latest.inputs)
    op.mutation_ctx=ctx
    op.revision=prior and prior.revision or false
    op.mutation, op.phase = preset, "probe"
    return op
end

function M.consume_probe(op, root, preset)
    assert(op and op.phase == "probe", "Cancelled: invalid probe authorization")
    op.phase = "probing"
    assert(op.root == root and op.mutation == preset and execution.valid(op),
        "Cancelled: project or preset changed before probe")
    if op.pre_mutation then
        assert(config.managed(root,preset).hash==op.settings.hash and config.environment()==op.environment,
            "Configuration changed before managed probe")
        local inputs=capture(op.mutation_ctx,op.pre_mutation)
        local change=changes.compare(op.pre_mutation,inputs)
        assert(change.status~="identity_mismatch","Managed directory changed")
        for _,item in ipairs(change.changes) do
            assert(item.role=="manifest" or item.role=="fragment" or item.kind=="metadata",
                "Unexpected configuration change before probe")
        end
        ownership.probe(op,inputs)
        op.probed=inputs
    end
end

function M.refresh_project(root, preset, on_ready, removed_targets, done, permit)
    local p = project(true)
    local authorized = permit and permit.phase == "refresh"
    if authorized then permit.phase = "used" end
    if not p or type(root) ~= "string" or uv.fs_realpath(root) ~= p.root or p.busy then
        return outcome(done, "rejected", "Active project changed or busy")
    end
    if permit then
        if not authorized or permit.project ~= p
            or permit.mutation ~= preset or not execution.valid(permit) then
            return outcome(done, "cancelled", "Cancelled: invalid refresh authorization")
        end
    else
        local op, err = execution.begin(p, "Refresh " .. tostring(preset), true)
        if not op then return outcome(done, p.busy and "rejected" or "cancelled", err) end
    end
    return configure(p, preset, on_ready, done, removed_targets)
end

function M.refresh_mutation(root, permit, removed, after)
    ownership.stale(root)
    permit.project.ready = false
    local ok, err = pcall(vim.cmd, "checktime")
    if not ok then notify("Buffer refresh failed: " .. tostring(err), vim.log.levels.WARN) end
    return M.refresh_project(root, permit.mutation, nil, removed, function(status, err)
        if status == "completed" then
            local journal=require("core.project.journal")
            local staged=pcall(journal.stage,permit.journal,"authority_pending")
            if not staged then
                journal.finish(permit.journal,"authority_failed")
                notify("Project changes committed. Authority journal failed. Use ProjectRecover.",vim.log.levels.ERROR)
                return
            end
            local advanced,issue=ownership.completed(permit)
            journal.finish(permit.journal,advanced and "completed" or "authority_failed")
            if not advanced then
                notify("Project changes committed. CMake refreshed. Approval not advanced: "..issue.code
                    ..". Use ProjectReviewDeclarations before editing.",vim.log.levels.WARN)
                return
            end
            local recorded,problem=pcall(require("core.project.baseline").after_edit,permit.project)
            if not recorded then return notify("Project changed. Baseline unavailable. "..tostring(problem),vim.log.levels.WARN) end
            notify("Project changes committed. CMake refreshed.")
            if after then
                local completed,reason=pcall(after)
                if not completed then notify("Changes committed. Check the refreshed project: "..tostring(reason),vim.log.levels.WARN) end
            end
        else
            require("core.project.journal").finish(permit.journal,"refresh_failed")
            notify("Project changes committed, refresh " .. status .. ": " .. tostring(err),
                vim.log.levels.WARN)
        end
    end, permit)
end

-- Key mappings
function M.cancel()
    local job=active_job
    if job then
        if job.op.cancelled then return end
        job.op.cancelled=true
        if job.handle and job.handle.kill then pcall(job.handle.kill,job.handle,15) end
        -- Keep the exclusion until the terminal callback, even when kill fails.
    else
        local p=project(true)
        if p and p.operation then p.operation.cancelled=true end
    end
    local perf=package.loaded["core.performance"]
    if perf and perf.cancel then perf.cancel() end
    if runtime_running() then M.stop_program() end
end

function M.integration_variant(root)
    local p=project(true)
    if p and p.root==root and p.ready and p.variant then
        local ok,s=pcall(compilers.restore,p)
        if ok then return s end
    end
end

function M.integration(root,s,ready,done,before,inline_diagnostics)
    local p=project(true)
    if not p or p.root~=root then return outcome(done,"cancelled","Project changed") end
    local op,err=execution.begin(p,"Verify project",true)
    if op then op.inline_diagnostics=inline_diagnostics end
    if not op then return outcome(done,"rejected",err) end
    local ok,why=pcall(before)
    if not ok then return outcome(done,"failed",tostring(why)) end
    return configure(p,s.name,ready,done,nil,s)
end

-- This view carries the same project and epoch used by execution.begin.
-- Opening a manager is read-only. It must not preempt a running operation.
function M.preset_context()
    local p=assert(project(true),"Open a CMake project first")
    local tab,epoch,sel,target,records=vim.api.nvim_get_current_tabpage(),p.review_epoch,p.preset,p.target,p.recipes
    local function valid()
        return tab==vim.api.nvim_get_current_tabpage() and execution.root()==p.root and projects[p.root]==p
            and p.identity==execution.identity(p.root) and p.review_epoch==epoch and p.preset==sel
            and p.target==target and records==p.recipes and not p.busy and M.can_switch_project()
    end
    local function revoke(message)
        ownership.stale(p.root)
        p.ready,p.refresh,p.activity,p.drivers=false,nil,nil,nil
        p.verification={code="preset",message=message}
        p.last_issue=message
        redraw()
    end
    local function saved(t,g)
        p.review_epoch=(p.review_epoch or 0)+1
        if not g or t.impact or not p.ready or p.variant then
            if p.preset then revoke("Preset changes require verification in F4.") end
            return
        end
        -- Preserve the running graph only for an unrelated, unreported input.
        -- Never advance the approved snapshot, ownership or comparison baseline.
        local ok=pcall(function()
            local ctx=discovery_context(p,p.preset)
            local inputs=assert(changes.capture(ctx,p.last_inputs))
            local diff=changes.compare(p.last_inputs,inputs)
            assert(diff.status~="identity_mismatch")
            for _,item in ipairs(diff.changes) do
                assert(item.path==t.file and not inputs.files[item.path].reported)
            end
            local s=p.settings
            if not p.tree then
                assert(s.hash==t.graph.hash and g.entries[p.preset].definition==s.definition)
                s.hash=g.hash
            end
            p.last_inputs=inputs
            revalidate(p)
        end)
        if not ok then revoke("Check the current configuration in F4.") end
    end
    local function choose(g,choice)
        assert(valid() and p.ready and not p.tree,"Configure the associated preset first.")
        revalidate(p)
        local s=assert(g.entries[p.preset])
        assert(s.hash==p.settings.hash and s.dir==p.dir,"Configure again before choosing recipes.")
        local old=p.recipes
        recipes.remember(p,s,p.configuration,choice)
        local ok,err=pcall(config.save,p)
        if not ok then p.recipes=old error(err,0) end
        recipes.apply(p,p.settings,p.configuration)
        p.review_epoch=(p.review_epoch or 0)+1
        if p.activity=="Check build preset" then p.activity,p.last_issue=nil,nil end
        redraw()
    end
    return {project=p,valid=valid,saved=saved,choose=choose}
end

function M.setup()
    vim.api.nvim_create_user_command("CMakeConfigure",M.configure,{force=true})
    vim.api.nvim_create_user_command("CMakeConfigureOutput",M.configure_output,{force=true})
    vim.api.nvim_create_user_command("CMakeReconfigureFresh",function() M.reconfigure_fresh() end,{force=true})
    vim.api.nvim_create_user_command("CMakeConfiguration",function() M.choose_configuration() end,{force=true})
    vim.api.nvim_create_user_command("CMakeBuildDirectory",function()
        local p=begin("Select build directory",true,nil,true)
        if not p then return end
        local op=p.operation
        setup.paths(p,function(s)
            if not current(op) then return end
            if s.attach then return M.attach(p,s) end
            local ok,why,saved=execution.prepare(p.root,function() return execution.valid(op) end)
            if not ok then return notify(why,vim.log.levels.WARN) end
            op.saved_files=saved
            configure(p,s.name,nil,nil,nil,s)
        end)
    end,{force=true})
    vim.api.nvim_create_autocmd("VimResized",{
        group=vim.api.nvim_create_augroup("CppRuntimeResize",{clear=true}),
        callback=function()
            if runtime.run then refresh_runtime_header() end
            output_dock.resize()
        end,
    })
    if vim.fn.exists(":ProjectCancelOperation")==0 then
        vim.api.nvim_create_user_command("ProjectCancelOperation",M.cancel,{})
    end
    vim.api.nvim_create_autocmd({"TabLeave","DirChanged"},{
        group=vim.api.nvim_create_augroup("CppExecutionOrigin",{clear=true}),
        callback=function(ev)
            if active_job and active_job.op.inputs and (ev.event=="TabLeave" or not execution.valid(active_job.op)) then
                active_job.op.cancelled=true
            end
        end,
    })
    vim.api.nvim_create_autocmd("VimLeavePre",{
        group=vim.api.nvim_create_augroup("CMakeJobCleanup",{clear=true}),
        callback=M.cancel,
    })
    project(true)
    local group=vim.api.nvim_create_augroup("CMakeStatusContext",{clear=true})
    vim.api.nvim_create_autocmd({"DirChanged","TabEnter","WinEnter"},{
        group=group,callback=function()
            if vim.api.nvim_win_get_config(0).relative=="" then project(true) end
        end,
    })
    vim.api.nvim_create_autocmd("TabClosed",{group=group,callback=function()
        for tab in pairs(status_tabs) do
            if not vim.api.nvim_tabpage_is_valid(tab) then status_tabs[tab]=nil end
        end
    end})
    require("core.status_menu").setup()
    local function manage() require("core.project.preset_manager").open() end
    vim.api.nvim_create_user_command("CMakePresetManager",manage,{force=true})
    if vim.fn.maparg("<leader>jP","n")=="" then
        vim.keymap.set("n","<leader>jP",manage,{silent=true,desc="CMake Preset Manager (F4 n New, m Manage)"})
    end
    local function map(key, fn, desc)
        vim.keymap.set("n", key, fn, {
            silent = true,
            desc = desc,
        })
    end

    vim.api.nvim_create_user_command("SaveBeforeExecution",saves.settings,{force=true})
    map("<leader>bs",saves.settings,"Save before execution")
    map("<leader>bo", M.toggle_output,
        "Toggle program output")

    map("<leader>bx", M.stop_program,
        "Stop running program")

    -- ======================================
    -- Analysis & Code Quality
    -- ======================================

    map("<leader>at", function()
        M.tidy(false)
    end, "Clang-tidy current file")

    map("<leader>aT", function()
        M.tidy(true)
    end, "Clang-tidy entire project")

    map("<leader>aa", M.asan,
        "Address + UB Sanitizers")

    map("<leader>au", M.ubsan,
        "Undefined Behavior Sanitizer")

    map("<leader>as", M.tsan,
        "Thread Sanitizer")

    map("<leader>ad", M.debug_preset,
        "Return to Clang Debug")

    map("<leader>af", function()
        if not focus_source() then return end
        vim.lsp.buf.format({ async = true })
    end, "Format source")

    map("<leader>ac", M.format_check,
        "Check source formatting")

    map("<leader>ae", function()
        vim.diagnostic.setqflist({
            open = true,
        })
    end, "LSP diagnostics")

    map("<leader>aq", function()
        vim.cmd("copen")
    end, "Analysis results")

    local function_key = require("core.context").function_key
    function_key(4, M.select_preset, "Build configuration")
    function_key(6, M.run, "Build & Run")
    function_key(7, M.build, "Build")
    function_key(8, M.test, "Run tests")

    map("<leader>bp", M.select_preset, "Build Configuration (o Output, r Fresh)")
    map("<leader>bc", M.configure, "Configure")
    map("<leader>bt", M.select_target, "Target")
    map("<leader>bb", M.build, "Build")
    map("<leader>br", M.run, "Build & Run")
    map("<leader>be", M.test, "Tests")
    map("<leader>bk", M.clean, "Clean")
    map("<leader>bl", M.reset_launch,
        "Forget launch preference")

    map("<leader>bq",output_dock.quickfix,"Build diagnostics")
end

-- Expose sanitizer configuration to other modules
function M.sanitizer_status(p)
    return active_sanitizers(p)
end

return M

