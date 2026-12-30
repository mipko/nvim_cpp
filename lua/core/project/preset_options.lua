-- Only translate complete, simple flag sets. Anything else belongs to
-- Advanced. Never normalize raw flags or inherited fields on load/save.
local M={}
local F=require("core.project.preset_fields")
local C=require("core.project.compilers")
local cache
function M.drivers(refresh)
    local path=(vim.env.PATH or "").."\n"..(vim.env.NVIM_CPP_ROOT or "")
    if refresh or not cache or cache.path~=path then cache={path=path,pairs=C.discover(refresh)} end
    return cache.pairs
end
function M.default(g)
    local name,i="local-debug",1
    while g.sets.configure[name] or g.sets.build[name] or g.sets.test[name] or vim.uv.fs_lstat(g.root.."/out/"..name) do
        i=i+1 name="local-debug-"..i
    end
    local vars={CMAKE_EXPORT_COMPILE_COMMANDS="ON",CMAKE_BUILD_TYPE="Debug"}
    if not (vim.env.CC or vim.env.CXX or vim.env.CMAKE_TOOLCHAIN_FILE) then
        for _,p in ipairs(M.drivers()) do
            if p.family=="GCC" and p.c=="/usr/bin/gcc" and p.cxx=="/usr/bin/g++" then
                -- A new name and binary tree have no verified language set.
                -- Leave both choices inherited until the user selects them.
                -- Requested dialect only. The project's targets and compiler
                -- decide the effective flags during generation.
                vars.CMAKE_CXX_STANDARD="26"
                break
            end
        end
    end
    local generator=vim.env.CMAKE_GENERATOR or (vim.fn.executable("ninja")==1 and "Ninja" or "Unix Makefiles")
    if M.multi(generator) then vars.CMAKE_BUILD_TYPE=nil end
    return {name=name,binaryDir="${sourceDir}/out/${presetName}",generator=generator,cacheVariables=vars}
end
-- Restrict suggestions only. An explicit pair never goes through this filter.
function M.suggest(pair,languages)
    if not languages then return end
    return languages.C and pair.c or nil,languages.CXX and pair.cxx or nil
end
function M.multi(name)
    return name and (name=="Ninja Multi-Config" or name=="Xcode" or name:find("^Visual Studio"))
end
function M.get(x,k)
    local v=F.get(x,"cacheVariables."..k)
    if type(v)=="table" then return v.value end
    return v
end
function M.pair(x)
    for _,p in ipairs(cache and cache.pairs or M.drivers()) do
        if p.c==M.get(x,"CMAKE_C_COMPILER") and p.cxx==M.get(x,"CMAKE_CXX_COMPILER") then return p end
    end
end
M.optimizations={"Default","-O0","-Og","-O1","-O2","-O3","-Os"}
M.sanitizers={"None","Address + Undefined","Undefined","Thread"}
local codes={"","address,undefined","undefined","thread"}
local flags={"CMAKE_C_FLAGS","CMAKE_CXX_FLAGS","CMAKE_EXE_LINKER_FLAGS","CMAKE_SHARED_LINKER_FLAGS"}
local function translate(opt,san)
    local link=san==1 and "" or "-fsanitize="..codes[san]
    local compile=vim.trim(opt.." "..link..(san==1 and "" or " -fno-omit-frame-pointer"))
    if compile=="" then compile=nil end
    if link=="" then link=nil end
    return {compile,compile,link,link}
end
function M.current(x)
    local vars=x.cacheVariables or {}
    for _,opt in ipairs(M.optimizations) do
        for i,san in ipairs(M.sanitizers) do
            local expected=translate(opt=="Default" and "" or opt,i)
            local match=true
            for j,k in ipairs(flags) do if vars[k]~=expected[j] then match=false break end end
            if match then return opt,san end
        end
    end
end
function M.check(x,opt,san)
    if opt=="Default" and san=="None" then return end
    assert(not x.inherits and not x.toolchainFile and not M.get(x,"CMAKE_TOOLCHAIN_FILE")
        and not vim.env.CMAKE_TOOLCHAIN_FILE and M.pair(x),"Use Advanced for inherited or custom toolchains.")
    assert(opt=="Default" or M.get(x,"CMAKE_BUILD_TYPE")=="Debug",
        "Optimization may conflict with configuration flags. Use Debug or Advanced.")
    for k in pairs(x.cacheVariables or {}) do
        assert(not k:match("_FLAGS_") and k~="PROJECT_SANITIZERS","Configuration flags already set. Use Advanced.")
    end
    for _,k in ipairs({"CFLAGS","CXXFLAGS","LDFLAGS"}) do
        assert(not vim.env[k] and not (x.environment or {})[k],"Environment flags already set. Use Advanced.")
    end
end
function M.change(x,opt,san)
    assert(M.current(x),"Custom flags are preserved. Edit them in Advanced.")
    M.check(x,opt,san)
    assert(vim.tbl_contains(M.optimizations,opt) and vim.tbl_contains(M.sanitizers,san),"Unknown compiler options.")
    local v=translate(opt=="Default" and "" or opt,vim.fn.index(M.sanitizers,san)+1)
    for i,k in ipairs(flags) do F.set(x,"cacheVariables."..k,v[i]) end
end
return M
