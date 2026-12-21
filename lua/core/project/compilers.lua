-- Discover drivers without running arbitrary PATH entries. The driver spelling
-- matters (clang and clang++ can point at the same binary).
local M={}
local uv=vim.uv
local C=require("core.project.configuration")
local P=require("core.project.presets")
local IO=require("core.project.observation_io")

local function executable(path)
    local st=path and uv.fs_stat(path)
    return st and st.type=="file" and vim.fn.executable(path)==1
end

local function driver(path)
    assert(type(path)=="string" and path~="" and not path:find("[;%c]"),
        "Supply one compiler executable without arguments")
    local full=path:find("/") and path or vim.fn.exepath(path)
    assert(full:sub(1,1)=="/" and executable(full),"Compiler unavailable: "..path)
    return full
end

local versions={}
local function version(path)
    if vim.fs.dirname(path)~="/usr/bin" then return end
    local binary=uv.fs_realpath(path)
    if not binary or not binary:match("^/usr/bin/[^/]+$") or uv.fs_stat(binary).uid~=0 then return end
    if not versions[binary] then
        local ok,v=pcall(function()
            local r=vim.system({path,"--version"},{text=true,cwd="/",timeout=1000,
                clear_env=true,env={PATH="/usr/bin:/bin",LC_ALL="C"}}):wait()
            return r.code==0 and r.stdout:match("^[^\n]-([0-9]+%.[0-9]+%.?[0-9]*)")
        end)
        versions[binary]=ok and v or false
    end
    return versions[binary]
end

function M.discover()
    local found,seen,dirs={},{},{}
    local function pair(family,c,cxx,suffix)
        if not executable(cxx) or not executable(c) or #found>=64 then return end
        local id=uv.fs_realpath(c).."\n"..uv.fs_realpath(cxx)
        if seen[id] then return end
        seen[id]=true
        local v=version(cxx) or suffix
        found[#found+1]={family=family,c=c,cxx=cxx,
            label=family..(v and " "..v or "").."   "..cxx}
    end
    -- The installed launcher prepends private forwarding scripts. They
    -- duplicate the host tools and move with every installer upgrade.
    local wrappers=vim.env.NVIM_CPP_ROOT and vim.env.NVIM_CPP_ROOT.."/bin"
    for dir in (vim.env.PATH or ""):gmatch("[^:]+") do
        local real=dir:sub(1,1)=="/" and uv.fs_realpath(dir)
        if real and real~=wrappers and not dirs[real] and not real:find("[;%c]") then
            dirs[real]=true
            local base=real.."/"
            pair("GCC",base.."gcc",base.."g++")
            pair("Clang",base.."clang",base.."clang++")
            local files=uv.fs_scandir(real)
            if files then
                for _=1,32768 do
                    local name=uv.fs_scandir_next(files)
                    if not name then break end
                    local gcc=name:match("^g%+%+%-(%d[%d.]*)$")
                    local clang=name:match("^clang%+%+%-(%d[%d.]*)$")
                    if gcc then pair("GCC",base.."gcc-"..gcc,base..name,gcc) end
                    if clang then pair("Clang",base.."clang-"..clang,base..name,clang) end
                end
            end
        end
    end
    return found
end

local function same(a,b)
    if not (a and b and executable(a) and executable(b)) then return false end
    -- clang and clang++ often share an inode but choose different link modes.
    if (vim.fs.basename(a):find("++",1,true)~=nil)~=(vim.fs.basename(b):find("++",1,true)~=nil) then
        return false
    end
    return uv.fs_realpath(a)==uv.fs_realpath(b)
end

-- Only the closed native template proves the sibling has equivalent settings.
function M.sibling(catalog,s,pair,native)
    if not native or not pair then return end
    for _,name in ipairs(catalog.names) do
        local other=catalog.entries[name]
        if other.configuration==s.configuration and other.sanitizers==s.sanitizers
            and same(other.compilerPath,pair.cxx) then return other end
    end
end

local function toolchain(file)
    assert(type(file)=="string" and file:sub(1,1)=="/" and not file:find("[;%c]"),
        "Choose an absolute toolchain file")
    local bytes=assert(IO.read("/",file,1048576),"Choose a readable regular toolchain file")
    return vim.fn.sha256(bytes)
end

-- Only this bounded recipe is kept in private preferences. Never replay raw
-- argv, environment values or CMake fragments from disk.
local function recipe(r)
    assert(type(r)=="table" and (r.family=="GCC" or r.family=="Clang" or r.family=="Custom"
        or r.family=="Toolchain" or r.family=="Default"),"Invalid compiler choice")
    for k,v in pairs(r) do
        assert(vim.tbl_contains({"family","c","cxx","file","digest","base","review"},k)
            and type(v)=="string" and #v<=4096 and not v:find("%c"),"Invalid compiler preference")
    end
    if r.review then
        assert(#r.review==64 and r.review:match("^%x+$"),"Invalid configuration review")
    end
    if r.family=="Toolchain" then
        assert(not r.c and not r.cxx and toolchain(r.file)==r.digest,
            "Toolchain changed. Choose a new build directory in F4.")
    elseif r.family~="Default" then
        assert(not r.file and (r.c or r.cxx) and (r.family=="Custom" or r.c and r.cxx),
            "Choose a compiler pair or a toolchain file")
        for _,k in ipairs({"c","cxx"}) do
            if r[k] then assert(driver(r[k])==r[k],"Use an absolute compiler path") end
        end
    else assert(not r.c and not r.cxx and not r.file,"Invalid compiler choice") end
end

function M.choice(pair,v,root)
    if pair then return {family=pair.family,c=pair.c,cxx=pair.cxx} end
    if v.compiler=="default" then return {family="Default"} end
    if v.file~="" then
        assert(v.c=="" and v.cxx=="","Choose compilers or a toolchain, not both")
        local path=P.path(root,v.file)
        return {family="Toolchain",file=path,digest=toolchain(path)}
    end
    return {family="Custom",c=v.c~="" and driver(v.c) or nil,cxx=v.cxx~="" and driver(v.cxx) or nil}
end

local function key(name,r)
    return vim.fn.sha256(vim.json.encode({name,r.family,r.c or "",r.cxx or "",r.file or "",r.digest or ""}))
end

-- Preference reads must not invoke CMake or restore session readiness.
function M.saved(name,r,cache)
    recipe(r)
    assert((r.base==name or not r.base and name=="Local") and cache.NVIM_CPP_VARIANT==key(name,r),
        "Saved compiler selection no longer matches this cache")
end

function M.directory(root,s,r)
    local slug=s.name:gsub("[^%w_%-]","-"):sub(1,40)
    return root.."/build/ide-"..slug.."-"..r.family:lower().."-"..key(s.name,r):sub(1,10)
end

-- The cache marker identifies a recipe, never consent. Bind each new
-- independent tree to the directories and driver files CMake will use.
local identity=require("core.execution").identity
local function digest(parts) return vim.fn.sha256(vim.json.encode(parts)) end
local function binding(root,s)
    local parts={root,assert(identity(root)),s.dir,s.tag or s.name}
    for _,path in ipairs({s.variant and s.variant.c or false,s.variant and s.variant.cxx or false}) do
        if path then parts[#parts+1]=IO.stamp(assert(uv.fs_stat(path),"Compiler unavailable")) end
    end
    return digest(parts)
end
local function tree(root,s)
    local id=assert(identity(s.dir),"Build directory changed")
    return digest({binding(root,s),id})
end

function M.associations(s)
    local names={}
    for _,kind in ipairs({"build","test"}) do
        for _,item in ipairs(s[kind] or {}) do
            names[#names+1]=(kind=="build" and "Build" or "Test").." preset   "..item.name
        end
    end
    if s.uncertain then names[#names+1]="Some build or test associations could not be resolved." end
    return names
end

-- Private preference digest only. Never write environment values to disk.
local function review(root,s)
    return digest({binding(root,s),s.hash,C.environment(),s.bypass})
end

function M.variant(root,catalog,s,r,dir)
    recipe(r)
    assert(not s.problem,s.problem)
    if r.family~="Default" then
        assert(not s.toolchain and not s.fixedEnvironment and not s.compilerPath and not s.cCompiler,
            "Preset pins a compiler or toolchain. Use Project default or another preset.")
    end
    for _,base in pairs(catalog.entries) do
        assert(dir~=base.dir,"Reserved preset directory. Choose a separate build directory.")
    end
    assert(dir~=root and not IO.inside(dir,root),"Choose a separate build directory")
    C.check_path(dir)
    local spec=vim.deepcopy(s)
    spec.variant=r
    spec.tree=true
    spec.dir=dir
    spec.bypass=M.associations(s)
    spec.build,spec.test=nil,nil
    spec.tag=key(s.name,r)
    return spec
end

function M.restore(p,catalog)
    catalog=catalog or C.catalog(p.root)
    local r=p.variant
    local base=r.base and catalog.entries[r.base] or nil
    if not r.base and p.preset=="Local" and #catalog.names==0 then
        base={name="Local",hash=catalog.hash,fixedEnvironment=vim.env.CC or vim.env.CXX,
            toolchain=vim.env.CMAKE_TOOLCHAIN_FILE}
    end
    assert(base and p.preset==base.name,"Preset unavailable. Choose a configuration with F4.")
    local live=M.variant(p.root,catalog,base,r,p.dir)
    assert(r.review==review(p.root,live),
        "Preset changed or compiler review expired. Review this configuration in F4.")
    return live
end

local function match(cache,k,want)
    if not want then return end
    local path=driver(want)
    if cache then
        assert(same(path,cache["CMAKE_"..k.."_COMPILER"]),
            k.." compiler differs in this cache. Choose a new directory.")
    end
end

function M.check(root,s,cache)
    local r=s.variant
    if r then
        recipe(r)
        assert(not cache or cache.NVIM_CPP_VARIANT==s.tag,
            "Directory already configured for another choice. Choose an empty directory.")
        assert(not cache or cache.NVIM_CPP_TREE==tree(root,s),
            "Build directory or compiler identity changed. Choose a fresh empty directory.")
    elseif cache and not s.tree then
        assert(not cache.NVIM_CPP_VARIANT,"This directory belongs to a separate compiler configuration.")
    end
    local file=r and r.file or s.toolchain
    if file then
        local path=P.path(s.dir,file)
        if not uv.fs_stat(path) then path=P.path(root,file) end
        assert(vim.fn.filereadable(path)==1,"Toolchain file unavailable: "..file)
        if cache then
            local old=cache.CMAKE_TOOLCHAIN_FILE
            assert(old and uv.fs_realpath(old)==uv.fs_realpath(path),"Toolchain differs. Choose a new directory.")
        end
    elseif r and cache then
        assert(not cache.CMAKE_TOOLCHAIN_FILE,"Unexpected toolchain. Choose a new directory.")
    end
    if cache and not s.tree and not file and cache.CMAKE_TOOLCHAIN_FILE and (s.compilerPath or s.cCompiler) then
        error("Toolchain differs in this cache. Choose a new directory.",0)
    end
    match(cache,"C",r and r.c or s.cCompiler)
    match(cache,"CXX",r and r.cxx or s.compilerPath)
end

-- Read-only validation before presenting a warning, repeated after the
-- decision and again after the coordinator has prepared project buffers.
function M.inspect(root,s)
    C.check_path(s.dir)
    local id=identity(s.dir)
    local cache=id and C.cache(root,s.dir)
    if s.variant and id and not cache then
        assert(not uv.fs_scandir_next(assert(uv.fs_scandir(s.dir))),"Choose an empty build directory")
    end
    M.check(root,s,cache)
    return digest({review(root,s),id or false,cache and cache.digest or false})
end

function M.accept(root,s)
    assert(s.draft==M.inspect(root,s),"Configuration changed. Check the directory and review again.")
    if s.variant then s.variant.review=review(root,s) end
end

function M.args(root,s,existing)
    local r=s.variant
    local a=r.base and {"cmake","--preset",s.name} or {"cmake","-S",root}
    vim.list_extend(a,{"-B",s.dir})
    if not existing then
        table.insert(a,"-DNVIM_CPP_VARIANT:INTERNAL="..s.tag)
        table.insert(a,"-DNVIM_CPP_TREE:INTERNAL="..tree(root,s))
        if not s.export then table.insert(a,"-DCMAKE_EXPORT_COMPILE_COMMANDS:BOOL=ON") end
        if r.c then table.insert(a,"-DCMAKE_C_COMPILER:FILEPATH="..r.c) end
        if r.cxx then table.insert(a,"-DCMAKE_CXX_COMPILER:FILEPATH="..r.cxx) end
        if r.file then table.insert(a,"-DCMAKE_TOOLCHAIN_FILE:FILEPATH="..r.file) end
    end
    return a
end

function M.verify(root,s,cache,result)
    if not cache then assert(not s.variant,"Missing compiler cache") return end
    M.check(root,s,cache)
    local r=s.variant
    local label,matched
    for _,lang in ipairs({"CXX","C"}) do
        local actual=result.compilers and result.compilers[lang]
        if actual then
            local want=r and (lang=="CXX" and r.cxx or lang=="C" and r.c)
            local cached=cache["CMAKE_"..lang.."_COMPILER"]
            assert(not cached or same(cached,actual.path),"CMake compiler evidence differs from the cache")
            if want then
                assert(same(want,actual.path),"CMake selected a different "..lang.." compiler")
                assert(r.family=="Custom" or actual.id==(r.family=="GCC" and "GNU" or "Clang"),
                    "CMake identified "..actual.id.." instead of "..r.family)
                matched=true
            end
            local name=actual.id=="GNU" and "GCC" or actual.id
            label=label or name.." "..(actual.version:match("^%d+") or actual.version)
        end
    end
    if r then
        assert(label and (matched or not r.c and not r.cxx),
            "CMake did not verify the selected language and compiler. Check the toolchain.")
    end
    return label
end
return M
