-- Optional presentation data. Never a source for argv, settings or grants.
local M={}
local uv=vim.uv
local config=require("core.project.configuration")
local IO=require("core.project.observation_io")
local filename,limit,count="drivers-v1.json",131072,64
local function digest(t) return vim.fn.sha256(vim.json.encode(t)) end

function M.scope(p)
    assert(p.identity and p.identity==require("core.execution").identity(p.root))
    local build=assert(require("core.execution").identity(p.dir))
    return digest({p.root,p.identity,p.dir,build,p.preset,p.configuration or ""})
end

-- Keep only digests of dynamic values. Do not depend on a volatile reply
-- filename, timestamp or generated build files that Fresh recreates.
function M.context(p,cache,inputs,hash)
    local keys={}
    for path,v in pairs(inputs.files) do
        if v.scope=="workspace" and not v.isGenerated and not v.isCMake then
            assert(v.state=="present" or v.state=="missing")
            keys[#keys+1]=path..":"..(v.digest or v.state)
        end
    end
    table.sort(keys)
    -- CMake can rewrite the compiler's cache type and help text on the
    -- second configure. Compare evaluated key/value pairs, not that syntax.
    local values={}
    local names=vim.tbl_keys(cache)
    table.sort(names)
    for _,k in ipairs(names) do
        if k~="digest" then values[#values+1]={k,cache[k]} end
    end
    local parts={M.scope(p),hash,config.environment(),keys,values}
    local function file(path)
        if not path or path=="" then return end
        assert(path:sub(1,1)=="/")
        local real=assert(uv.fs_realpath(path))
        local st=assert(uv.fs_stat(real))
        assert(st.type=="file")
        parts[#parts+1]={path,real,IO.stamp(st),IO.stamp(assert(uv.fs_lstat(path)))}
    end
    file(cache.CMAKE_TOOLCHAIN_FILE)
    for _,lang in ipairs({"C","CXX"}) do
        local launcher=cache["CMAKE_"..lang.."_COMPILER_LAUNCHER"]
        if launcher then file(launcher:match("^[^;]+")) end
    end
    return digest(parts)
end

function M.key(scope,context,lang,c,stamp,real)
    assert(stamp and real and #real<=4096 and #c.path<=4096)
    -- stamp contains NUL separators. JSON escapes them before hashing.
    return {scope=scope,context=digest({context,c.id,c.version,c.target or "",c.frontendVariant or "",
        c.simulateId or "",c.simulateVersion or ""}),lang=lang,path=c.path,real=real,fingerprint=digest({stamp})}
end

local function seal(r)
    return digest({r.scope,r.context,r.lang,r.path,r.real,r.fingerprint,r.name,r.version,r.time,r.evidence})
end
local function validate(r)
    assert(vim.tbl_count(r)==11 and (r.lang=="C" or r.lang=="CXX") and r.evidence=="self-report")
    for _,key in ipairs({"scope","context","fingerprint"}) do
        local h=r[key]
        assert(type(h)=="string" and #h==64 and h:match("^%x+$"))
    end
    for _,key in ipairs({"path","real"}) do
        local path=r[key]
        assert(type(path)=="string" and #path<=4096 and path:match("^/") and not path:find("%c"))
    end
    assert(#r.name<=60 and r.name:match("^[%w+._%-][%w +._:%-]*$"))
    assert(#r.version<=64 and r.version:match("^%d+%.%d[%w.+%-]*$"))
    assert(type(r.time)=="number" and r.time>0 and r.time%1==0 and r.check==seal(r))
end
local function read(dir)
    local bytes,reason,st=IO.read(dir,dir.."/"..filename,limit,true)
    if reason=="concurrent_change" then bytes,reason,st=IO.read(dir,dir.."/"..filename,limit,true) end
    if not bytes then assert(reason=="missing") return {},false end
    assert(st.mode%512==384)
    local doc=config.decode(bytes)
    assert(doc.schema==1 and vim.tbl_count(doc)==2 and vim.islist(doc.rows) and #doc.rows<=count)
    local seen={}
    for _,r in ipairs(doc.rows) do
        validate(r)
        local key=r.scope..r.lang
        assert(not seen[key])
        seen[key]=true
    end
    return doc.rows,IO.stamp(st)..":"..vim.fn.sha256(bytes)
end
function M.load(scope)
    local dir=config.directory(false)
    local rows=dir and read(dir) or {}
    local selected={}
    for _,r in ipairs(rows) do if r.scope==scope then selected[r.lang]=r end end
    return selected
end

function M.match(row,key)
    if row and key then
        for k,v in pairs(key) do if row[k]~=v then return end end
        return row
    end
end

-- Cooperating writers lock the stable directory, never the replaced inode.
-- Nonblocking flock is released by the kernel even on process termination.
local function publish(r,attempt)
    local ffi=require("ffi")
    ffi.cdef("int flock(int fd, int operation);")
    local dir=config.directory(true)
    local fd=assert(uv.fs_open(dir,"r",0))
    local ok,err=pcall(function()
        assert(uv.fs_fstat(fd).type=="directory" and IO.identity(uv.fs_fstat(fd))==IO.identity(uv.fs_lstat(dir)))
        if ffi.C.flock(fd,2+4)~=0 then
            if attempt<9 then
                vim.defer_fn(function() pcall(publish,r,attempt+1) end,10*attempt+uv.os_getpid()%13)
            end
            return
        end
        local rows,revision=read(dir)
        for i,old in ipairs(rows) do
            if old.scope==r.scope and old.lang==r.lang then
                if old.time>r.time then return end
                table.remove(rows,i)
                break
            end
        end
        table.insert(rows,1,r)
        if #rows>count then table.remove(rows) end
        local function encode() return vim.json.encode({schema=1,rows=rows}) end
        local data=encode()
        while #data>limit do table.remove(rows) data=encode() end
        IO.replace(dir,filename,data,revision,limit,assert,function()
            assert(config.directory(false)==dir and IO.identity(uv.fs_fstat(fd))==IO.identity(uv.fs_lstat(dir)))
        end,true)
    end)
    uv.fs_close(fd)
    if not ok then error(err,0) end
end
function M.save(key,r)
    local row=vim.tbl_extend("force",{},key,{name=r.name,version=r.version,time=os.time(),evidence="self-report"})
    row.check=seal(row)
    validate(row)
    publish(row,1)
end
return M
