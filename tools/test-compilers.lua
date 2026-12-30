-- Run with the isolated environment in tools/test-ide.sh.
local T=dofile("tools/test-env.lua")

T.group("CC01 GCC and Clang pairs are discoverable without configuring",function(root)
    local pairs=require("core.project.compilers").discover()
    local found={}
    for _,pair in ipairs(pairs) do
        assert(vim.fn.executable(pair.c)==1 and vim.fn.executable(pair.cxx)==1)
        found[pair.family]=true
    end
    assert(found.GCC and found.Clang and not vim.uv.fs_stat(root.."/build"))
end)

local uv=vim.uv
local repo=uv.cwd()
local function harness(root,mock,trace)
    local h={}
    mock(vim,"system",T.system)
    mock(require("core.project.dialog"),"open",function(spec) h.form=spec end)
    mock(require("core.project.dialog"),"review",function(spec,done)
        assert(spec.title=="Review compiler configuration" and spec.actions[3]=="Continue")
        done("Continue")
    end)
    function h.logs() return table.concat(trace," | ") end
    function h.restart()
        package.loaded["core.cmake"]=nil
        h.c=require("core.cmake")
    end
    h.restart()
    function h.wait(expected)
        assert(vim.wait(45000,function() return not h.c.project_context().busy end),h.logs())
        if expected~=false then
            assert(vim.wait(2500,function()
                local d=h.c.presentation()
                return d and d.driver and d.driver.version
            end),vim.inspect(h.c.presentation()))
        end
        local p=h.c.project_context()
        assert(p.ready==(expected~=false),vim.inspect(p).." "..h.logs())
        return p
    end
    function h.select(name,family,custom)
        h.form=nil
        h.c.select_preset()
        local f=assert(h.form,h.logs())
        assert(f.title=="Build Configuration")
        local v={preset=name,c="",cxx="",file=""}
        for _,item in ipairs(f.fields[2].options) do
            if item.label:find("^"..family) then v.compiler=item.value break end
        end
        assert(v.compiler,family)
        v=vim.tbl_extend("force",v,custom or {})
        v.mode=v.file~="" and "file" or "pair"
        f.on_change(v,"compiler")
        return v
    end
    function h.apply(v,expected)
        assert(not h.form.validate(v))
        h.form.on_submit(v)
        return h.wait(expected)
    end
    return h
end

local function fixture(root,mock,trace,extra)
    local files={
        ["CMakeLists.txt"]=[[cmake_minimum_required(VERSION 3.25)
project(Portable LANGUAGES C CXX)
if(NOT "$ENV{IDE_TEST}" STREQUAL "inherited" OR NOT TOKEN STREQUAL "linux-debug")
  message(FATAL_ERROR "Preset settings lost")
endif()
add_executable(app main.cpp lib.c)
enable_testing()
add_test(NAME check COMMAND app)
]]..(extra or ""),
        ["main.cpp"]=[[extern "C" int answer();
int main(){ return answer()==42 ? 0 : 1; }
]],
        ["lib.c"]="int answer(void){return 42;}\n",
        ["presets/common.json"]=[[{"version":6,"configurePresets":[
 {"name":"common","hidden":true,"generator":"Ninja","binaryDir":"${sourceDir}/base",
 "environment":{"IDE_TEST":"inherited"},
 "cacheVariables":{"CMAKE_BUILD_TYPE":"Debug","TOKEN":"${presetName}"}}]}]],
        ["CMakePresets.json"]=[[{"version":6,"include":["presets/common.json"],"configurePresets":[
 {"name":"linux-debug","displayName":"Linux Debug","inherits":"common"}],
 "buildPresets":[{"name":"wrong-tree","configurePreset":"linux-debug"}],
 "testPresets":[{"name":"wrong-tests","configurePreset":"linux-debug"}]}]],
        ["CMakeUserPresets.json"]=[[{"version":6}]],
    }
    for k,v in pairs(files) do T.write(root.."/"..k,v) end
    local h=harness(root,mock,trace)
    function h.preserved()
        for k,v in pairs(files) do assert(T.read(root.."/"..k)==v,k) end
        assert(not uv.fs_stat(root.."/.project.json"))
    end
    return h
end

T.group("CC02-06 CC11-12 CC14 inherited external preset builds both pairs, restores and routes CTest",function(root,mock,trace)
    local h=fixture(root,mock,trace)
    local cache=require("core.project.configuration").cache
    local dirs={}
    for _,family in ipairs({"GCC","Clang"}) do
        local p=h.apply(h.select("linux-debug",family))
        assert(p.variant and p.compiler:match("^"..family.." %d+") and h.c.cached_status():find(p.compiler,1,true))
        dirs[family]=p.dir
        local data=cache(root,p.dir)
        assert(data.CMAKE_GENERATOR=="Ninja" and data.TOKEN=="linux-debug" and p.configuration=="Debug")
        assert(uv.fs_readlink(root.."/compile_commands.json")==p.dir.."/compile_commands.json")
        assert(h.c.clangd_directory(root)==p.dir)
        local db=vim.json.decode(T.read(p.dir.."/compile_commands.json"))
        assert(#db==2 and db[1].directory==p.dir)
        local rpc
        mock(vim.lsp.rpc,"start",function(cmd) rpc=cmd end)
        dofile(repo.."/lsp/clangd.lua").cmd({},{root_dir=root})
        assert(vim.tbl_contains(rpc,"--compile-commands-dir="..p.dir))
        h.c.build()
        h.wait()
        local exe
        h.c.build_and_resolve(function(path) exe=path end,"Debug")
        h.wait()
        assert(exe==p.dir.."/app" and T.system({exe},{cwd=root}):wait().code==0,h.logs())
        h.c.test()
        h.wait()
        assert(trace[#trace]:find("100%% tests passed"),h.logs())
        assert(not uv.fs_stat(root.."/base"))
        h.preserved()
    end
    assert(dirs.GCC~=dirs.Clang)
    h.restart()
    local p=h.c.project_context()
    assert(not p.ready and p.dir==dirs.Clang and p.preset=="linux-debug" and p.variant,vim.inspect(p))
    h.c.build()
    assert(h.wait().compiler:find("Clang"))
    assert(h.apply(h.select("linux-debug","GCC")).dir==dirs.GCC)
    h.preserved()
end)

T.group("CC07 CC08 toolchain pins, custom drivers and cache collisions",function(root,mock,trace)
    local h=fixture(root,mock,trace)
    local file=root.."/cross.cmake"
    T.write(file,"set(CMAKE_C_COMPILER /usr/bin/gcc)\nset(CMAKE_CXX_COMPILER /usr/bin/g++)\n")
    local v=h.select("linux-debug","Custom",{file=file})
    local p=h.apply(v)
    assert(p.compiler:find("GCC"),h.logs())
    local tools=require("core.project.compilers")
    assert(not pcall(tools.check,root,{compilerPath="/usr/bin/clang++"},
        {CMAKE_CXX_COMPILER="/usr/bin/clang"}),"clang and clang++ have distinct driver modes")
    local before=T.read(p.dir.."/CMakeCache.txt")
    v=h.select("linux-debug","Clang")
    v.dir=p.dir
    local accepted,why=pcall(h.form.validate,v)
    assert(not accepted and tostring(why):find("another choice") and T.read(p.dir.."/CMakeCache.txt")==before,h.logs())
    for _,path in ipairs({root.."/missing",root.."/main.cpp",root}) do
        v=h.select("linux-debug","Custom",{cxx=path})
        assert(not pcall(h.form.validate,v))
    end
    p=h.apply(h.select("linux-debug","Custom",{c="/usr/bin/clang",cxx="/usr/bin/clang++"}))
    assert(p.compiler:match("Clang"))
    h.preserved()
    local path=root.."/CMakePresets.json"
    local doc=vim.json.decode(T.read(path))
    doc.configurePresets[1].toolchainFile=file
    T.write(path,vim.json.encode(doc))
    v=h.select("linux-debug","Clang")
    local ok,msg=pcall(h.form.validate,v)
    assert(not ok and tostring(msg):find("Project default"))
    p=h.apply(h.select("linux-debug","Project default"))
    assert(p.compiler:match("GCC") and not p.variant and p.dir==root.."/base")
    doc.configurePresets[1].toolchainFile=nil
    doc.configurePresets[1].cacheVariables={CMAKE_CXX_COMPILER="/usr/bin/clang++"}
    T.write(path,vim.json.encode(doc))
    before=T.read(p.dir.."/CMakeCache.txt")
    v=h.select("linux-debug","Project default")
    accepted,why=pcall(h.form.validate,v)
    assert(not accepted and tostring(why):find("differs in this cache") and T.read(p.dir.."/CMakeCache.txt")==before,h.logs())
end)

T.group("CC09 CC15 responsive shared F4 and cancel leave the project untouched",function(root,mock)
    T.write(root.."/CMakeLists.txt","project(Example)\n")
    local doc=T.presets("debug")
    T.write(root.."/CMakePresets.json",doc)
    mock(vim,"system",T.system)
    local editor=vim.api.nvim_get_current_win()
    for _,small in ipairs({true,false}) do
        mock(vim.g,"cpp_ascii",small)
        mock(vim.o,"columns",small and 58 or 125)
        mock(vim.o,"lines",small and 18 or 40)
        require("core.cmake").select_preset()
        local function press(k) vim.fn.maparg(k,"n",false,true).callback() end
        press("<Down>") press("<CR>")
        local text=table.concat(vim.api.nvim_buf_get_lines(0,0,-1,false),"\n")
        assert(text:find("GCC") and text:find("Clang"),text)
        if small then assert(not text:find("[\128-\255]"),text) end
        press("<Esc>") press("<Esc>")
        assert(editor==vim.api.nvim_get_current_win() and not uv.fs_stat(root.."/build"))
        assert(T.read(root.."/CMakePresets.json")==doc)
    end
end)

T.group("CC10 CC13 exact native siblings, build replacement and custom authority exclusion",function(dir,mock,trace)
    local root=dir.."/native"
    local model=require("core.project.model").new({name="Native",standard=20})
    local files,dirs=require("core.project.generator").plan(model)
    assert(require("core.project.transactions").create(root,files,dirs))
    vim.cmd.cd(root)
    local h=harness(root,mock,trace)
    local p=h.apply(h.select("clang-debug","GCC"))
    assert(not p.variant and p.preset=="gcc-debug" and p.dir==root.."/build/gcc-debug",h.logs())
    assert(uv.fs_rename(p.dir,dir.."/previous"))
    h.c.configure()
    assert(h.wait().observation_storage=="recorded")
    p=h.apply(h.select("gcc-debug","Clang"))
    assert(not p.variant and p.preset=="clang-debug")
    local v=h.select("clang-debug","Project default")
    v.dir="out/other"
    assert(not pcall(h.form.validate,v),"Preset directory is read-only in F4")
    -- Retain the engine-level regression for a separate default-driver tree.
    mock(require("core.project.build_setup"),"choose",function(_,done)
        local tools=require("core.project.compilers")
        local cat=require("core.project.configuration").catalog(root)
        local s=tools.variant(root,cat,cat.entries[v.preset],{family="Default",base=v.preset},root.."/"..v.dir)
        s.draft=tools.inspect(root,s)
        tools.accept(root,s)
        done(s)
    end)
    h.c.select_preset()
    p=h.wait()
    assert(p.variant and not pcall(h.c.begin_mutation,root,p.preset,"test"))
    assert(not require("core.project.ownership").request())
    assert(T.read(root.."/CMakePresets.json")==files["CMakePresets.json"])
end)

T.group("CC16 compiler flag diagnostics identify the failing choice",function(root,mock,trace)
    local h=fixture(root,mock,trace,"target_compile_options(app PRIVATE -fno-this-flag-does-not-exist)\n")
    h.apply(h.select("linux-debug","Clang"))
    h.c.build()
    h.wait()
    assert(h.logs():find("Compiler rejected a flag"),h.logs())
    h.preserved()
end)

T.group("CC01 versioned PATH pairs and invalid executable permissions",function(root,mock)
    local bin=root.."/bin"
    vim.fn.mkdir(bin)
    for _,name in ipairs({"gcc-91","g++-91","clang-92","clang++-92"}) do
        T.write(bin.."/"..name,"#!/bin/sh\nexit 1\n")
        assert(uv.fs_chmod(bin.."/"..name,448))
    end
    mock(vim.env,"PATH",bin)
    local tools=require("core.project.compilers")
    local found=tools.discover()
    assert(#found==2 and found[1].label:find("92") and found[2].label:find("91"))
    assert(uv.fs_chmod(bin.."/clang-92",384))
    assert(#tools.discover()==1)
end)

T.group("CC08 wrong compiler family rejected before activation or preference publication",function(root,mock,trace)
    local h=fixture(root,mock,trace)
    local v=h.select("linux-debug","GCC")
    local tools=require("core.project.compilers")
    local args=tools.args
    mock(tools,"args",function(...)
        local a=args(...)
        a[#a+1]="-DCMAKE_CXX_COMPILER:FILEPATH=/usr/bin/clang++"
        return a
    end)
    local p=h.apply(v,false)
    assert(not p.preset and not p.variant and h.logs():find("compiler differs"),h.logs())
    h.restart()
    assert(not h.c.project_context().preset)
end)

T.group("CC06 presetless variant, foreign database, stale build and no automatic execution",function(root,mock,trace)
    T.write(root.."/CMakeLists.txt",[[cmake_minimum_required(VERSION 3.25)
project(Local LANGUAGES CXX)
add_executable(app main.cpp)
]])
    T.write(root.."/main.cpp","int main(){return 0;}\n")
    T.write(root.."/compile_commands.json","foreign")
    local h=harness(root,mock,trace)
    local p=h.apply(h.select("Local","GCC"))
    assert(p.variant and p.compiler:match("GCC") and h.c.clangd_directory(root)==p.dir)
    assert(T.read(root.."/compile_commands.json")=="foreign")
    h.restart()
    assert(h.c.project_context().dir==p.dir and not h.c.project_context().ready)
    h.c.build()
    assert(h.wait().ready and vim.fn.executable(p.dir.."/app")==1,h.logs())
    assert(uv.fs_rename(p.dir,root.."/old"))
    vim.fn.mkdir(p.dir)
    h.restart()
    local now=h.c.project_context()
    assert(not now.ready and not now.preset and now.invalid_selection)
    assert(not uv.fs_stat(p.dir.."/CMakeCache.txt"))
end)

T.group("CC04 environment propagated to direct builds and tests, stale picker rejected",function(root,mock,trace)
    local h=fixture(root,mock,trace,[=[
file(WRITE "${CMAKE_BINARY_DIR}/env.cmake" [==[
if(NOT "$ENV{IDE_TEST}" STREQUAL "inherited")
  message(FATAL_ERROR "lost environment")
endif()
]==])
add_custom_target(environment ALL COMMAND "${CMAKE_COMMAND}" -P "${CMAKE_BINARY_DIR}/env.cmake")
add_test(NAME environment COMMAND "${CMAKE_COMMAND}" -P "${CMAKE_BINARY_DIR}/env.cmake")
]=])
    local p=h.apply(h.select("linux-debug","GCC"))
    h.c.test()
    h.wait()
    assert(trace[#trace]:find("100%% tests passed"),h.logs())
    local v=h.select("linux-debug","Clang")
    local path=root.."/presets/common.json"
    T.write(path,T.read(path).." ")
    assert(h.apply(v).dir==p.dir and h.logs():find("Preset changed"),h.logs())
    assert(not uv.fs_stat(root.."/"..v.dir))
    local saved=T.read(vim.fn.stdpath("state").."/cpp-preferences-v1/"..vim.fn.sha256(root)..".json")
    assert(not saved:find("inherited") and not saved:find("IDE_TEST"))
end)
T.finish(10)
