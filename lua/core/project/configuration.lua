-- Private selections and source/build identity checks.
local M={}
local IO=require("core.project.observation_io")
local uv=vim.uv
local function check(ok,why) assert(ok,why) end
local function name(value)
    return type(value)=="string" and #value<=200 and value:match("^[%w_][%w+_.%-]*$")
end
local function fields(t,keys)
    for k in pairs(t) do assert(keys[k],"Unsupported field: "..tostring(k)) end
end

-- Refuse duplicate JSON members, including escaped aliases. IO bounds depth.
local function decode(bytes)
    local t=IO.decode(bytes)
    local function count(v)
        if type(v)~="table" then return 0 end
        local n=0
        for k,x in pairs(v) do n=n+count(x)+(type(k)=="string" and 1 or 0) end
        return n
    end
    local _,n=bytes:gsub("\\.",""):gsub('"[^"]*"',""):gsub(":","")
    assert(n==count(t),"Ambiguous JSON members")
    return t
end

M.decode=decode

-- Only generated-fragment operations require the original closed format.
local function document(root)
    local _,_,code=uv.fs_lstat(root.."/CMakeUserPresets.json")
    assert(code=="ENOENT","User preset overlays are unsupported for execution")
    local bytes=assert(IO.read(root,root.."/CMakePresets.json",1048576))
    local p=decode(bytes)
    assert(type(p.version)=="number" and p.version%1==0 and p.version>=3 and p.version<=10
        and p.include==nil,"Unsupported preset version or includes")
    return p,bytes
end

local function validate(root,preset,building,p,bytes)
    assert(name(preset),"Invalid preset")
    local function selected(items)
        assert(vim.islist(items) and #items<=512,"Invalid preset list")
        local seen={}
        for _,v in ipairs(items) do
            assert(type(v)=="table" and name(v.name) and not seen[v.name],"Invalid or duplicate preset")
            seen[v.name]=v
        end
        local v=seen[preset]
        if v then assert(v.hidden==nil or v.hidden==false,"Hidden preset") end
        return v
    end
    local c=assert(selected(p.configurePresets),"Missing configure preset")
    fields(c,{name=true,displayName=true,description=true,generator=true,hidden=true,binaryDir=true,
        cacheVariables=true,toolchainFile=true,environment=true})
    assert(c.generator=="Ninja","Execution requires direct single-config Ninja")
    local dir=root.."/build/"..preset
    assert(c.binaryDir==dir or c.binaryDir=="${sourceDir}/build/${presetName}"
        or c.binaryDir=="${sourceDir}/build/"..preset or c.binaryDir=="build/"..preset,
        "Unsupported build directory")
    local vars=c.cacheVariables or {}
    assert(type(vars)=="table" and not vars.CMAKE_CONFIGURATION_TYPES,"Invalid configuration")
    local cfg=vars.CMAKE_BUILD_TYPE
    assert(cfg==nil or type(cfg)=="string" and not cfg:find("[$;]"),"Unsupported build type")
    local b=p.buildPresets and selected(p.buildPresets)
    if b then
        fields(b,{name=true,displayName=true,description=true,hidden=true,configurePreset=true,
            configuration=true,jobs=true,verbose=true,cleanFirst=true})
        assert(b.configurePreset==preset and (b.configuration==nil or b.configuration==cfg),
            "Build/configure mismatch")
    end
    return {noBuildPreset=not b,configuration=cfg,hash=vim.fn.sha256(bytes),sanitizers=vars.PROJECT_SANITIZERS}
end

function M.managed(root,preset)
    return validate(root,preset,true,document(root))
end

local P=require("core.project.presets")
function M.catalog(root) return P.catalog(root,decode) end
function M.choices(root)
    return M.catalog(root).names,false
end
function M.preset(root,preset)
    local c=assert(M.catalog(root).entries[preset],"Preset unavailable: "..tostring(preset))
    assert(not c.problem,c.problem)
    assert(c.dir,"No preset build directory. Choose an existing tree or create a separate configuration.")
    return c
end

function M.cache(root,dir)
    assert(dir and dir~="/" and uv.fs_realpath(dir)==dir,"Invalid build directory")
    local bytes,err=IO.read(dir,dir.."/CMakeCache.txt",8388608)
    if err=="missing" then return end
    assert(bytes,"Cannot read build cache")
    local cache={}
    for k,v in ("\n"..bytes):gmatch("\n([%w_]+):[%w_]+=([^\r\n]*)") do cache[k]=v end
    assert(cache.CMAKE_HOME_DIRECTORY and uv.fs_realpath(cache.CMAKE_HOME_DIRECTORY)==root
        and cache.CMAKE_CACHEFILE_DIR and uv.fs_realpath(cache.CMAKE_CACHEFILE_DIR)==dir
        and cache.CMAKE_GENERATOR,"Build cache belongs to another project or directory")
    cache.digest=vim.fn.sha256(bytes)
    return cache
end

function M.check_path(dir)
    assert(dir and dir:sub(1,1)=="/" and dir~="/" and P.path("/",dir)==dir,"Invalid build directory")
    local path=""
    for part in dir:gmatch("[^/]+") do
        path=path.."/"..part
        local st,_,why=uv.fs_lstat(path)
        assert((st and st.type=="directory") or why=="ENOENT","Unsafe CMake query directory: "..path)
    end
end

function M.tree(root,dir,label)
    M.check_path(dir)
    local c=assert(M.cache(root,dir),"No CMake cache in "..dir)
    return {dir=dir,name=label or dir,label=label or vim.fs.basename(dir),generator=c.CMAKE_GENERATOR,
        configuration=c.CMAKE_BUILD_TYPE,compilerPath=c.CMAKE_CXX_COMPILER,tree=true,hash=c.digest}
end

function M.supported(root)
    return #M.choices(root)>0
end

-- Compare selected dynamic inputs within this session. Never serialize them.
function M.environment()
    local t={}
    for _,key in ipairs({"CC","CXX","CFLAGS","CXXFLAGS","LDFLAGS","CMAKE_TOOLCHAIN_FILE",
        "CMAKE_PREFIX_PATH","CMAKE_GENERATOR","CPATH","CPLUS_INCLUDE_PATH","PATH"}) do
        t[#t+1]=uv.os_getenv(key) or false
    end
    return vim.fn.sha256(vim.json.encode(t))
end

local function directory(create)
    local dir=vim.fn.stdpath("state").."/cpp-preferences-v1"
    local path="/"
    for part in dir:gmatch("[^/]+") do
        path=vim.fs.joinpath(path,part)
        local s,_,why=uv.fs_lstat(path)
        if not s and why=="ENOENT" then
            if not create then return end
            assert(uv.fs_mkdir(path,448))
            s=uv.fs_lstat(path)
        end
        assert(s and s.type=="directory" and uv.fs_realpath(path)==path,"Unsafe state directory")
        if path==dir then assert(s.uid==uv.getuid() and s.mode%512==448,"Private directory required") end
    end
    return dir
end

local function values(t)
    assert(type(t.preset)=="string" and #t.preset>0 and not t.preset:find("%c") and name(t.target) and (t.launch==nil or name(t.launch)),"Invalid selection")
end

function M.load(p)
    local dir=directory(false)
    local file=vim.fn.sha256(p.root)..".json"
    local bytes,why,s
    if dir then
        bytes,why,s=IO.read(dir,dir.."/"..file,16384,true)
        assert(bytes or why=="missing","Unsafe preferences")
    end
    p.revision=false
    if bytes then
        local v=decode(bytes)
        fields(v,{schema=true,root=true,identity=true,preset=true,target=true,launch=true,build=true,dir=true,tree=true,configuration=true,link=true,variant=true,recipes=true})
        assert(v.schema==1 and v.root==p.root and IO.valid_identity(v.identity) and IO.valid_identity(v.build),
            "Invalid preference context")
        values(v)
        local dir=v.dir or p.root.."/build/"..v.preset
        M.check_path(dir)
        -- Retain only a compare-and-swap revision and diagnostics on
        -- identity loss. Do not activate the old target, launch or tree.
        p.revision=IO.stamp(s)..":"..vim.fn.sha256(bytes)
        p.previous={rootIdentity=v.identity,buildIdentity=v.build,build_dir=dir,preset=v.preset}
        assert(v.identity==p.identity,"Stale project identity")
        local id=require("core.execution").identity(dir)
        assert(id and id==v.build,"Stale build identity")
        if v.variant then
            assert(v.tree==true and v.dir and type(v.variant)=="table","Invalid compiler selection")
            local compilers=require("core.project.compilers")
            compilers.saved(v.preset,v.variant,assert(M.cache(p.root,dir),"Missing compiler cache"))
            p.variant=v.variant
        end
        p.recipes=require("core.project.preset_recipes").validate(v.recipes)
        p.preset,p.target,p.launch=v.preset,v.target,v.launch
        p.dir,p.tree,p.configuration,p.link=dir,v.tree,v.configuration,v.link
        return
    end
    -- Previous records lacked directory identity. Treat them as hints only.
    local old=vim.fn.stdpath("state").."/cpp-projects"
    if uv.fs_lstat(old) then
        local raw,reason,st=IO.read(old,old.."/"..file,16384)
        assert(raw or reason=="missing","Unsafe legacy selection")
        if raw then
            assert(st.uid==uv.getuid() and bit.band(st.mode,18)==0,"Unsafe legacy permissions")
            local v=decode(raw)
            fields(v,{preset=true,target=true,launch=true})
            values(v)
            if pcall(M.preset,p.root,v.preset) then
                p.preset,p.target,p.launch=v.preset,v.target,v.launch
            end
        end
    end
end

function M.save(p)
    local execution=require("core.execution")
    values(p)
    local dir=directory(true)
    local file=vim.fn.sha256(p.root)..".json"
    local build=assert(execution.identity(p.dir or p.root.."/build/"..p.preset))
    local data=vim.json.encode({schema=1,identity=p.identity,root=p.root,preset=p.preset,
        target=p.target,launch=p.launch,build=build,dir=p.dir,tree=p.tree,configuration=p.configuration,link=p.link,variant=p.variant,recipes=p.recipes})
    IO.replace(dir,file,data,p.revision,16384,check,function()
        assert(directory(false)==dir and execution.identity(p.root)==p.identity
            and execution.identity(p.dir or p.root.."/build/"..p.preset)==build,"Context replaced")
    end)
    local raw,_,s=IO.read(dir,dir.."/"..file,16384,true)
    assert(raw==data,"Preferences changed")
    p.revision=IO.stamp(s)..":"..vim.fn.sha256(raw)
end
M.directory=directory
return M
