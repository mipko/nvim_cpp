-- Presentation evidence only. Never selects a driver or grants build authority.
local M={}
local uv=vim.uv
local function clean(s)
    return vim.fn.strtrans(((s or ""):gsub("\27%].-\7",""):gsub("\27%].-\27\\","")
        :gsub("\27%[[%d;:?]*[%a]",""):gsub("[%c]"," "):gsub("%s+"," "):gsub("^ ",""):gsub(" $","")))
end
local function stem(s)
    return s:lower():gsub("%-%d[%d.]*$",""):gsub("[%s_.%-]","")
end
local function name(s)
    if s:match("^%l+$") then
        return #s<=4 and s:upper() or s:sub(1,1):upper()..s:sub(2)
    end
    return s
end

function M.parse(path,out,err,code)
    if code~=0 or #out+#err>16384 then return end
    local base=stem(vim.fs.basename(path))
    local found,other
    for _,stream in ipairs({out,err}) do
        for line in stream:gmatch("[^\r\n]+") do
            local s=clean(line)
            local prefix,v=s:match("^([%a][%w +._:%-]-)%s+[vV]?(%d+%.[%w.+%-]+)")
            local product=prefix and prefix:gsub(" [Vv][Ee][Rr][Ss][Ii][Oo][Nn]:?$","")
            local family,package,release=s:match("^([%w+._%-]+) %(([%w+._%-]+)%) (%d+%.[%w.+%-]+)")
            if family then product,v=family,release end
            if product and not s:find("[<>%%]") and #product<=60 and #v<=64 and v:match("^%d+%.%d") and not v:match("^%d%d%d%d%.")
                and not v:find("%.%.") and not s:lower():find("compatib") then
                local match=stem(product)
                local agrees=match==base or match.."++"==base or (#match>=3 and base:sub(-#match)==match and
                    vim.fs.basename(path):lower():find("-"..product:lower(),1,true))
                if agrees then
                    local label=package or name(product)
                    if found and (found.name~=label or found.version~=v) then return end
                    found={name=label,version=v}
                elseif not product:find(" ") then other=product.." "..v end
            end
        end
    end
    return found or other and {reported=other}
end

local cache,order,pending,queue={},{},{},{}
local running,stopping=0,false
local function stamp(path)
    if type(path)~="string" or path:sub(1,1)~="/" then return end
    local real=uv.fs_realpath(path)
    local st=real and uv.fs_stat(real)
    if not st or st.type~="file" or vim.fn.executable(path)~=1 then return end
    local link=uv.fs_lstat(path)
    if not link then return end
    return table.concat({path,real,st.dev,st.ino,st.size,st.mtime.sec,st.mtime.nsec,
        st.ctime.sec,st.ctime.nsec,link.ino,link.ctime.sec,link.ctime.nsec},"\0"),real,st.uid,st
end
M.stamp=stamp

-- Only root-owned system tools from the existing discovery service, or
-- an exact executable explicitly picked for this activation, may run.
local function allowed(path,grants)
    local id,real,uid,stat=stamp(path)
    if not id then return end
    if grants and grants[path]==id then return id end
    if uid==0 and path:match("^/usr/bin/[^/]+$") and real:match("^/usr/bin/[^/]+$") then
        for _,pair in ipairs(require("core.project.compilers").discover()) do
            for _,candidate in ipairs({pair.c,pair.cxx}) do
                local st=uv.fs_stat(candidate)
                if st and st.dev==stat.dev and st.ino==stat.ino then return id end
            end
        end
    end
end
function M.selection(...)
    local grants={}
    for _,path in ipairs({...}) do
        if type(path)=="string" and path~="" then grants[path]=stamp(path) end
    end
    return grants
end

local pump
local function deliver(t,result)
    pending[t.key]=nil
    running=running-1
    if stopping then return end
    if t.id==stamp(t.path) and not t.cancel then
        if cache[t.key]==nil then order[#order+1]=t.key end
        cache[t.key]=result or false
        if #order>64 then cache[table.remove(order,1)]=nil end
        for _,fn in ipairs(t.listeners) do pcall(fn,result) end
    end
    pump()
end
local function launch(t)
    local pipes={uv.new_pipe(false),uv.new_pipe(false)}
    local streams={{},{}}
    local bytes,closed,exited=0,0,false
    local timer=uv.new_timer()
    local handle,pid
    local function finish()
        if not exited or closed<2 or timer:is_closing() then return end
        timer:stop() timer:close()
        vim.schedule(function()
            local result
            if not t.failed then
                result=M.parse(t.path,table.concat(streams[1]),table.concat(streams[2]),t.code)
            end
            deliver(t,result)
        end)
    end
    local function close(i)
        if not pipes[i]:is_closing() then
            pipes[i]:read_stop()
            pipes[i]:close()
            closed=closed+1
        end
        finish()
    end
    function t.stop()
        t.failed=true
        if handle and (not exited or closed<2) then
            -- Detached on Unix creates a group owned by this one query.
            pcall(uv.kill,-pid,9)
        end
        close(1) close(2)
    end
    handle,pid=uv.spawn(t.path,{args={"--version"},stdio={nil,pipes[1],pipes[2]},
        cwd="/",env={"LC_ALL=C","PATH=/usr/bin:/bin"},detached=true},function(code,signal)
        t.code=signal==0 and code or -1
        exited=true
        handle:close()
        finish()
    end)
    if not handle then exited=true return t.stop() end
    timer:start(1500,0,t.stop)
    for i,pipe in ipairs(pipes) do
        pipe:read_start(function(err,data)
            if t.failed then return end
            if err then return t.stop() end
            if not data then return close(i) end
            bytes=bytes+#data
            if bytes>16384 then return t.stop() end
            table.insert(streams[i],data)
        end)
    end
end
pump=function()
    while not stopping and running<2 and #queue>0 do
        local t=table.remove(queue,1)
        if not t.cancel and t.id==stamp(t.path) and vim.iter(t.guards):any(function(fn) return fn() end) then
            running=running+1
            launch(t)
        else pending[t.key]=nil end
    end
end
function M.cancel()
    for _,t in pairs(pending) do t.cancel=true if t.stop then t.stop() end end
    pump()
end
vim.api.nvim_create_autocmd("VimLeavePre",{once=true,callback=function() stopping=true M.cancel() end})
local function request(path,grants,force,current,receive,scope)
    local id=allowed(path,grants)
    if not id then return end
    -- Identical argv, cwd and environment for every language and project.
    local key=(scope or "")..id.."\0--version\0/\0LC_ALL=C\0PATH=/usr/bin:/bin"
    if not force and cache[key]~=nil then return receive(cache[key]) end
    local t=pending[key]
    if not t then
        if #queue>=32 then return end
        t={id=id,path=path,key=key,listeners={},guards={}}
        pending[key]=t
        queue[#queue+1]=t
    end
    if #t.listeners>=64 then return end
    local function valid() return current() and allowed(path,grants)==id end
    table.insert(t.guards,valid)
    table.insert(t.listeners,function(r) if valid() then receive(r) end end)
    pump()
end

local function labels(d,r)
    d.name=r and r.name or clean(vim.fs.basename(d.path))
    d.version=r and r.version or nil
    d.reported=r and r.reported or nil
    d.label=d.name..(d.version and " "..d.version or "")
    d.short=d.name..(d.version and " "..(d.version:match("^%d+%.%d+") or d.version) or "")
end
local function summary(s)
    local c,cpp=s.C,s.CXX
    s.main=cpp or c
    if c and cpp and c.path~=cpp.path and (not c.version or c.label~=cpp.label) then s.main={label="Mixed",name="Mixed",short="Mixed"} end
    if not s.main then s.main={label="Unknown",name="Unknown",short="Unknown"} end
    s.details={}
    for _,lang in ipairs({"CXX","C"}) do
        local d=s[lang]
        if d then
            local function row(k,v)
                if type(v)=="string" and v~="" then
                    table.insert(s.details,("%-16s%s"):format(k,clean(v)))
                end
            end
            row(lang=="CXX" and "C++ driver" or "C driver",d.label)
            row("Executable",d.path)
            if d.real~=d.path then row("Resolved",d.real) end
            if d.requested~=d.path then row("Requested",d.requested) end
            row("Launcher",d.launcher)
            row("Arguments",d.args and "Required (not probed)")
            row("Evidence",d.cached and "Cached verified self-report" or d.version and "Driver self-report" or "Invocation only")
            row("Reported only",d.reported)
            row("CMake ID",d.id.." "..d.versionID)
            row("Target",d.target) row("Frontend",d.frontendVariant)
            row("Simulated",d.simulateId and (d.simulateId.." "..(d.simulateVersion or "")))
        end
    end
    return s
end

local function sources(graph)
    local files={}
    for _,t in ipairs(graph.targets or {}) do
        local only
        for _,g in ipairs(t.compileGroups or {}) do
            only=(only and only~=g.language) and "mixed" or g.language
        end
        for _,src in ipairs(t.sources or {}) do
            local g=src.compileGroupIndex and t.compileGroups[src.compileGroupIndex+1]
            local l=g and g.language or only
            local path=src.absolutePath
            if l and path then files[path]=(files[path] and files[path]~=l) and "mixed" or l end
        end
    end
    return files
end

local store=require("core.project.driver_store")

-- Bind the presentation to File API languages. Restoring reconstructs this
-- snapshot only. It does not install a graph, cache, grant or build settings.
local function prepare(p,graph,result,s,cache,inputs,hash,scope,rows)
    local snapshot={files=sources(graph),hash=hash,generator=cache.CMAKE_GENERATOR}
    local keys={}
    local ok,context=pcall(store.context,p,cache,inputs,hash)
    for lang,c in pairs(result.compilers or {}) do
        local k="CMAKE_"..lang.."_COMPILER"
        local d=vim.deepcopy(c)
        d.versionID=d.version or ""
        d.args=cache[k.."_ARG1"]
        d.launcher=cache[k.."_LAUNCHER"]
        d.requested=lang=="CXX" and (s.variant and s.variant.cxx or s.compilerPath) or nil
        if lang=="C" then d.requested=s.variant and s.variant.c or s.cCompiler end
        local stamp,real=M.stamp(c.path)
        d.real,d.stamp=real,stamp
        if ok and scope and stamp and not d.args then
            keys[lang]=store.key(scope,context,lang,c,stamp,real)
        end
        local row=store.match(rows and rows[lang],keys[lang])
        labels(d,row)
        d.cached=row~=nil
        snapshot[lang]=d
    end
    return summary(snapshot),keys
end

function M.restore(p)
    local scope=store.scope(p)
    local rows=store.load(scope)
    if not next(rows) then return end
    local config=require("core.project.configuration")
    local cache=assert(config.cache(p.root,p.dir))
    local s={variant=p.variant}
    local hash=false
    if not p.tree or p.variant then
        local presets=require("core.project.presets")
        local sets,keys=presets.documents(p.root,config.decode)
        hash=vim.fn.sha256(vim.json.encode(keys))
        if not p.variant then
            s=presets.resolve(p.root,sets.configure,p.preset)
            assert(s.dir==p.dir)
        end
    end
    local ctx={root=p.root,build_dir=p.dir,preset=p.preset,configuration=p.configuration}
    local discovery=require("core.project.discovery")
    local result=assert(discovery.read(ctx))
    local graph=assert(discovery.select(result,p.configuration))
    local inputs=assert(require("core.project.change_detection").capture(ctx,result))
    local snapshot=prepare(p,graph,result,s,cache,inputs,hash,scope,rows)
    if snapshot.C and snapshot.C.cached or snapshot.CXX and snapshot.CXX.cached then
        snapshot.restored=true
        p.drivers=snapshot
    end
end

-- Recheck executable identity on explicit F4 entry, never on paint. Do
-- not mutate an attempt's frozen Details or reuse a pending callback.
function M.reconcile(p)
    local s=p.drivers
    if not s then return end
    local updated
    for _,lang in ipairs({"C","CXX"}) do
        local d=s[lang]
        if d and d.version and d.stamp~=stamp(d.path) then
            updated=updated or vim.tbl_extend("force",{},s)
            local fallback=vim.deepcopy(d)
            fallback.real,fallback.cached=uv.fs_realpath(d.path),false
            labels(fallback)
            updated[lang]=fallback
        end
    end
    if updated then
        p.drivers=summary(updated)
        if p.ready then p.compiler=p.drivers.main.label end
    end
end

function M.visible(p)
    return p.drivers and (p.ready or p.drivers.restored) and p.drivers or nil
end

function M.bind(p,graph,guard,refresh,update,once)
    local result,s=p.last_discovery,p.settings
    local drivers=result.compilers or {}
    local tab=vim.api.nvim_get_current_tabpage()
    local context=p.environment
    local ok,scope=pcall(store.scope,p)
    local loaded,rows=false,nil
    if ok then loaded,rows=pcall(store.load,scope) end
    local snapshot,keys=prepare(p,graph,result,s,p.cache,p.last_inputs,
        (not p.tree or p.variant) and s.hash or false,ok and scope,loaded and rows)
    local function current()
        return p.ready and p.last_discovery==result and p.drivers==snapshot
            and vim.api.nvim_tabpage_is_valid(tab) and guard()
            and (not context or require("core.project.configuration").environment()==context)
    end
    p.drivers=snapshot
    p.compiler=snapshot.main.label
    for lang,c in pairs(drivers) do
        local key=keys[lang]
        if not snapshot[lang].args and (refresh or not snapshot[lang].cached) then
            request(c.path,once or p.grants,refresh,current,function(r)
                if not r or snapshot[lang].cached and not r.version then return end
                local next=vim.tbl_extend("force",{},snapshot)
                local driver=vim.deepcopy(snapshot[lang])
                labels(driver,r)
                driver.cached=false
                next[lang]=driver
                snapshot=summary(next)
                p.drivers,p.compiler=snapshot,snapshot.main.label
                if key and r.version and not pcall(store.save,key,r) then
                    p.driverIssue="Driver identity available for this session only"
                end
                if update then update(snapshot) end
                vim.cmd.redrawstatus()
            end,key and key.scope..key.context)
        end
    end
    return snapshot
end
function M.get(s,path)
    return s and (s[s.files[path]] or s.main)
end
return M
