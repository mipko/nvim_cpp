-- Disposable CMake projects only. Keep the existing engine, journal, status and
-- production CLI, including errors from the actual installed CMake.
local T=dofile("tools/test-env.lua")
local uv=vim.uv
local api=vim.api
local function start(root,mock)
    mock(vim,"system",T.system)
    T.write(root.."/CMakeLists.txt",[[cmake_minimum_required(VERSION 3.25)
project(Check LANGUAGES CXX)
add_executable(app main.cpp)
add_executable(other EXCLUDE_FROM_ALL main.cpp)
enable_testing()
add_test(NAME expected COMMAND app)
add_test(NAME unwanted COMMAND "${CMAKE_COMMAND}" -E false)
]])
    T.write(root.."/main.cpp","int main(){return 0;}\n")
    local c=require("core.cmake")
    local P=require("core.project.preset_plan")
    local S=require("core.project.preset_store")
    local function review(d)
        local ctx=c.preset_context()
        return P.prepare(P.scan(root),ctx,d)
    end
    local function save(d)
        local t=review(d)
        local g,why=S.apply(t)
        assert(g,why)
        t.context.saved(t,g)
        return g,t
    end
    return P,S,c,review,save
end
local function cfg(name)
    return {name=name,binaryDir="${sourceDir}/out x/${presetName}",generator="Ninja",
        cacheVariables={CMAKE_BUILD_TYPE="Debug"}}
end
local function configure(c,name)
    local status,why,project
    c.use_preset(name,false,function(p) project=p end,function(s,e) status,why=s,e end)
    assert(vim.wait(30000,function() return status end) and status=="completed",why)
    return assert(project)
end
local function wait(p) assert(vim.wait(30000,function() return not p.busy end)) end

T.group("RC6-D01 nested includes, hidden base, condition, inheritance and workflow references",function(r,m)
    local P=start(r,m)
    T.write(r.."/CMakePresets.json",[[{"version":6,"include":["sub/list.json"],"configurePresets":[
        {"name":"work","inherits":["primary","second"]},{"name":"windows","inherits":"primary","condition":false}],
        "buildPresets":[{"name":"work","configurePreset":"work"}],
        "workflowPresets":[{"name":"flow","steps":[{"type":"configure","name":"work"},{"type":"build","name":"work"}]}]}]])
    T.write(r.."/sub/list.json",[[{"version":6,"include":["nested.json"]}]])
    T.write(r.."/sub/nested.json",[[{"version":6,"configurePresets":[
        {"name":"primary","generator":"Ninja","hidden":true,"binaryDir":"out","cacheVariables":{"CMAKE_BUILD_TYPE":"Debug"}},
        {"name":"second","hidden":true,"cacheVariables":{"CMAKE_BUILD_TYPE":"Release"}}]}]])
    local g=P.scan(r)
    assert(g.sets.configure.primary.origin=="Included" and not g.sets.configure.primary.available)
    assert(g.entries.work.configuration=="Debug" and not g.entries.windows and g.entries.work.build[1].name=="work")
    assert(#g.sets.build.work.users==1 and g.sets.build.work.users[1].kind=="workflow")
    assert(P.blocked(g.sets.configure.primary,P.roles({})))
    assert(not uv.fs_stat(r.."/out"))
end)
T.group("RC6-D01b malformed, duplicate, cyclic, missing, future and linked files fail closed",function(r,m)
    local P=start(r,m)
    local file=r.."/CMakePresets.json"
    for _,bytes in ipairs({"{",[[{"version":6,"versi\u006fn":6}]],[[{"version":99}]],
        [[{"version":6,"include":["missing.json"]}]],[[{"version":6,"include":["CMakePresets.json"]}]],
        [[{"version":3,"configurePresets":[{"name":"same"},{"name":"same"}]}]]}) do
        T.write(file,bytes)
        assert(not pcall(P.scan,r) and T.read(file)==bytes)
    end
    uv.fs_rename(file,r.."/real")
    assert(uv.fs_symlink("real",file))
    assert(not pcall(P.scan,r))
end)
T.group("RC6-D02 schema 1 explicit upgrade, configure build test create edit and delete",function(r,m)
    local P,S,c,review,save=start(r,m)
    local g=save({kind="configure",value=cfg("work")})
    local build={kind="build",value={name="fast",configurePreset="work",jobs=2,verbose=false,cleanFirst=false}}
    assert(not pcall(review,build))
    build.upgrade=true
    g=save(build)
    assert(g.sets.build.fast.version==2)
    local x={name="filter",configurePreset="work",execution={jobs=1,timeout=20,stopOnFailure=true}}
    g=save({kind="test",value=x})
    local function edit(k,name,remove)
        local ctx=c.preset_context()
        local n=g.sets[k][name]
        local value=vim.deepcopy(n.values) value.description="updated"
        g=assert(S.apply(P.prepare(g,ctx,{kind=k,value=value,original=n,remove=remove})))
    end
    for _,item in ipairs({{"test","filter"},{"build","fast"},{"configure","work"}}) do
        edit(item[1],item[2],false)
        assert(g.sets[item[1]][item[2]].values.description=="updated")
        edit(item[1],item[2],true)
    end
    assert(uv.fs_stat(P.path(r,false)) and not next(g.sets.configure))
end)
T.group("RC6-S01 S02 shared-only clone, personal-only derive, illegal references and sensitive values",function(r,m)
    local P,S,c,review,save=start(r,m)
    local original=T.read(r.."/CMakeLists.txt")
    local g=save({kind="configure",shared=true,value=cfg("team")})
    local team=T.read(P.path(r,true))
    assert(not uv.fs_stat(P.path(r,false)))
    local dir=r.."/other"
    T.write(dir.."/CMakeLists.txt",original)
    T.write(dir.."/CMakePresets.json",team)
    assert(P.scan(dir).entries.team)
    local draft={kind="configure",value={name="mine",inherits="team",binaryDir="local",environment={API_TOKEN="fixture"}}}
    g=save(draft)
    local mine=T.read(P.path(r,false))
    assert(T.read(P.path(r,true))==team and not uv.fs_stat(r.."/.gitignore") and not uv.fs_stat(r.."/.project.json"))
    draft.shared=true draft.value.name="third"
    assert(not pcall(review,draft))
    draft.value.environment=nil draft.value.inherits="mine"
    assert(not pcall(review,draft))
    save({kind="configure",shared=true,value=cfg("another")})
    assert(T.read(P.path(r,false))==mine and T.read(r.."/CMakeLists.txt")==original)
end)
T.group("RC6-S03 surgical JSON edit preserves CRLF, no final newline, mode, vendor, null and typed values",function(r,m)
    local P,S,c=start(r,m)
    local file=P.path(r,false)
    local vendor=[["vendor": {"x.org/tool":{"raw":1e+3, "array":[], "obj":{}}}]]
    T.write(file,'{\r\n  "version": 6,\r\n  '..vendor..',\r\n  "configurePresets": [{"name":"x","binaryDir":"out"}]\r\n}')
    assert(uv.fs_chmod(file,416))
    local g=P.scan(r)
    local value=vim.deepcopy(g.sets.configure.x.values)
    value.displayName='東京 % "quoted" \\'
    value.cacheVariables={A={type="BOOL",value=false},B={type="STRING",value="a;b"},D={type="PATH",value="dir one"}}
    value.environment={KEEP="",DROP=vim.NIL,RAW="$penv{HOME}/dir one"}
    local t=P.prepare(g,c.preset_context(),{kind="configure",original=g.sets.configure.x,value=value})
    local out=assert(S.apply(t))
    local bytes=T.read(file)
    assert(bytes:find(vendor,1,true) and not bytes:gsub("\r\n",""):find("\n") and bytes:sub(-1)=="}")
    assert(uv.fs_stat(file).mode%512==416 and vim.deep_equal(out.sets.configure.x.values,value))
end)
T.group("RC6-T01 stale include, unsaved buffer, new destination race and double delivery",function(r,m)
    local P,S,c,review=start(r,m)
    T.write(P.path(r,true),'{"version":6,"include":["base.json"]}')
    T.write(r.."/base.json",'{"version":6}')
    local d={kind="configure",value=cfg("x")}
    local t=review(d)
    T.write(r.."/base.json",'{"version":6} ')
    assert(not S.apply(t) and not uv.fs_stat(t.file))
    t=review(d)
    vim.cmd.edit(vim.fn.fnameescape(r.."/base.json"))
    api.nvim_buf_set_lines(0,0,0,false,{" "})
    assert(not pcall(review,d) and not S.apply(t))
    vim.cmd("bwipeout!")
    t=review(d)
    T.write(t.file,"{}")
    assert(not S.apply(t) and T.read(t.file)=="{}")
    assert(uv.fs_unlink(t.file))
    t=review(d)
    assert(S.apply(t) and not S.apply(t))
end)
T.group("RC6-T01b actual CMake rejection rolls back and concurrent replacement retains evidence",function(r,m)
    local P,S,c,review=start(r,m)
    local d={kind="configure",value=cfg("x")}
    d.value.notARealField=true
    local t=review(d)
    local _,why,state=S.apply(t)
    assert(state=="rolled_back" and not uv.fs_stat(t.file),why)
    d.value.notARealField=nil
    t=review(d)
    local scan=P.scan
    m(P,"scan",function(root) T.write(t.file,"concurrent") return scan(root) end)
    _,why,state=S.apply(t)
    assert(state=="recovery" and T.read(t.file)=="concurrent" and require("core.project.journal").pending(r),why)
end)
T.group("RC6-T02 protect active and referenced definitions, no cache removal",function(r,m)
    local P,S,c,review,save=start(r,m)
    T.write(P.path(r,true),T.presets("active"))
    local g=P.scan(r)
    local n=g.sets.configure.active
    assert(not pcall(P.prepare,g,c.preset_context(),{kind="configure",original=n,value=n.values,remove=true,shared=true}))
    local p=configure(c,"active")
    local file=p.dir.."/CMakeCache.txt"
    local before=T.read(file)
    local b=g.sets.build.active
    assert(not pcall(P.prepare,g,c.preset_context(),{kind="build",original=b,value=b.values,remove=true,shared=true}))
    assert(T.read(file)==before)
end)
T.group("RC6-C01 configure custom toolchain and compiler directories, cache mismatch protected",function(r,m)
    local P,S,c,review,save=start(r,m)
    T.write(r.."/tools.cmake",'set(CMAKE_CXX_COMPILER "/usr/bin/clang++")\n')
    for _,id in ipairs({"gcc","llvm"}) do
        local x=cfg(id)
        if id=="llvm" then x.toolchainFile="tools.cmake" x.generator="Unix Makefiles"
        else x.cacheVariables.CMAKE_CXX_COMPILER="/usr/bin/g++" end
        local g=save({kind="configure",value=x,upgrade=true})
        local p=configure(c,id)
        assert(vim.wait(2500,function() return p.compiler:find(id=="llvm" and "Clang %d+%." or "GCC %d+%.") end),p.compiler)
        c.build() wait(p)
        assert(vim.fn.executable(p.dir.."/app")==1)
        x.generator="Ninja Multi-Config"
        assert(not pcall(P.prepare,g,c.preset_context(),{kind="configure",value=x,original=g.sets.configure[id]}))
    end
end)
T.group("RC6-C02 C03 actual selected recipe, filters, persistence, launch guard and active edits",function(r,m,trace)
    local P,S,c,review,save=start(r,m)
    local x=cfg("cfg")
    T.write(r.."/record.cmake",[[file(WRITE chosen.txt "RECIPE=$ENV{RECIPE}")]])
    local spec={version=6,configurePresets={x},
        buildPresets={{name="subset",targets={"other"},configurePreset="cfg",jobs=2,environment={RECIPE="chosen"}}},
        testPresets={{name="only",configurePreset="cfg",filter={include={name="expected"}},output={outputOnFailure=true}}}}
    T.write(P.path(r,true),vim.json.encode(spec))
    T.write(r.."/CMakeLists.txt",T.read(r.."/CMakeLists.txt")..[[
add_custom_command(TARGET other POST_BUILD COMMAND "${CMAKE_COMMAND}" -P "${CMAKE_SOURCE_DIR}/record.cmake" VERBATIM)
]])
    local p=configure(c,"cfg")
    local ctx=c.preset_context()
    local g=P.scan(r)
    local recipe={build="subset",test="only"}
    ctx.choose(g,recipe)
    c.build() wait(p)
    assert(T.read(p.dir.."/chosen.txt"):find("RECIPE=chosen",1,true) and not uv.fs_stat(p.dir.."/app"))
    local saved={root=r,identity=p.identity}
    require("core.project.configuration").load(saved)
    assert(require("core.project.preset_recipes").get(saved,p.settings,p.configuration).build=="subset")
    p.target="app"
    local launched=false
    c.build_and_resolve(function() launched=true end,"Debug")
    wait(p)
    assert(not launched and not uv.fs_stat(p.dir.."/app"))
    recipe.override=true
    c.preset_context().choose(g,recipe)
    c.test() wait(p)
    assert(trace[#trace]:find("100%% tests passed"),table.concat(trace," / "))
    c.build_and_resolve(function() launched=true end,"Debug")
    wait(p) assert(launched)
    local nextGraph=save({kind="configure",value=cfg("unrelated")})
    assert(p.ready and c.presentation().activity=="Ready",vim.inspect(c.presentation()))
    local n=nextGraph.sets.configure.cfg
    local value=vim.deepcopy(n.values)
    value.cacheVariables.EXTRA="true"
    local ct=c.preset_context()
    local t=P.prepare(nextGraph,ct,{kind="configure",shared=true,value=value,original=n})
    ct.saved(t,assert(S.apply(t)))
    assert(not p.ready and c.presentation().activity=="Verification needed")
end)
T.group("RC6-U01 U02 real manager and F4 controls cancel, widths, help and focus",function(r,m)
    local P,S,c=start(r,m)
    m(vim.ui,"select",require("core.project.dialog").select)
    local origin=api.nvim_get_current_win()
    local function key(k) assert(vim.fn.maparg(k,"n",false,true).callback,k)() end
    for _,w in ipairs({132,100,80,58}) do
        m(vim.o,"columns",w) m(vim.o,"lines",w==58 and 18 or 30)
        require("core.project.preset_manager").open()
        key("<Right>") key("<Left>") key("n")
        assert(vim.b.cpp_help_title=="New Preset")
        for _,line in ipairs(api.nvim_buf_get_lines(0,0,-1,false)) do assert(vim.fn.strdisplaywidth(line)<=w-4,line) end
        key("<F1>") key("<Esc>") key("<Esc>") key("q")
        assert(api.nvim_get_current_win()==origin and not uv.fs_stat(P.path(r,false)))
    end
    c.select_preset()
    key("m") assert(vim.b.cpp_help_title=="CMake Preset Manager")
    key("n") assert(vim.b.cpp_help_title=="New Preset")
    key("<Esc>") key("q")
    assert(api.nvim_get_current_win()==origin)
end)
T.group("RC6-S02b companions, tracked personal warning, independent local Git checkout",function(r,m)
    local P,S,c,review,save=start(r,m)
    local function git(...)
        local x=T.system({"git",...},{cwd=r}):wait()
        assert(x.code==0,x.stderr)
    end
    git("init","-q","-b","main")
    local g,t=save({kind="configure",shared=true,value=cfg("team"),withBuild=true,withTest=true})
    assert(#t.companions==2 and g.sets.build.team and g.sets.test.team)
    git("add","CMakeLists.txt","CMakePresets.json","main.cpp")
    git("-c","user.name=Fixture","-c","user.email=fixture@example.invalid","commit","-qm","shared")
    git("clone","-q","--no-local",r,r.."/clone")
    local remote=P.scan(r.."/clone")
    assert(remote.entries.team and #remote.entries.team.build==1 and #remote.entries.team.test==1)
    assert(not uv.fs_stat(P.path(r.."/clone",false)))
    save({kind="configure",value=cfg("local"),withBuild=true,withTest=true})
    git("add","CMakeUserPresets.json")
    assert(require("core.project.preset_manager").notice(r):find("Already tracked"))
    local personal=T.read(P.path(r,false))
    local broken=cfg("wrong")
    broken.inherits="local"
    assert(not pcall(review,{kind="configure",shared=true,value=broken}))
    assert(T.read(P.path(r,false))==personal)
end)
T.group("RC6-D01c include macros and expired operation epoch",function(r,m)
    local P,S,c,review=start(r,m)
    local function write(v)
        T.write(P.path(r,true),vim.json.encode({version=v,include={"${sourceDir}/base.json"}}))
    end
    T.write(r.."/base.json",T.presets("base"))
    write(6)
    assert(not pcall(P.scan,r))
    write(9)
    assert(P.scan(r).entries.base)
    local t=review({kind="configure",value=cfg("mine")})
    local p=t.context.project
    p.review_epoch=(p.review_epoch or 0)+1
    assert(not S.apply(t) and not uv.fs_stat(t.file))
end)
T.group("RC6-C01b compiler wrapper, explicit environment and flag through a derived preset",function(r,m)
    local P,S,c,review,save=start(r,m)
    local file=r.."/cxx"
    T.write(file,'#!/bin/sh\nprintf "%s\\n" "$@" >> "'..r..'/args"\nexec /usr/bin/g++ "$@"\n')
    assert(uv.fs_chmod(file,448))
    T.write(r.."/CMakeLists.txt",T.read(r.."/CMakeLists.txt")..[[
if(NOT "$ENV{CHECK_DRAFT}" STREQUAL "yes" OR NOT FLAG STREQUAL "a;b")
  message(FATAL_ERROR "missing fixture options")
endif()
]])
    local x=cfg("wrapper")
    x.hidden=true
    x.environment={CHECK_DRAFT="yes"}
    x.cacheVariables={CMAKE_CXX_COMPILER=file,CMAKE_CXX_FLAGS="-DPROOF=42",FLAG="a;b"}
    save({kind="configure",value=x})
    save({kind="configure",value={name="real",inherits="wrapper",binaryDir="another"},upgrade=true})
    assert(not uv.fs_stat(r.."/args") and not vim.env.CHECK_DRAFT)
    local p=configure(c,"real")
    c.build() wait(p)
    assert(T.read(r.."/args"):find("-DPROOF=42",1,true) and vim.fn.executable(p.dir.."/app")==1)
    assert(not vim.env.CHECK_DRAFT)
end)
T.group("RC6-C02b real multi-config Debug selection, recipe binding rejects changes",function(r,m)
    local P,S,c=start(r,m)
    local spec={version=6,configurePresets={{name="multi",generator="Ninja Multi-Config",binaryDir="m"}},
        buildPresets={{name="subset",configurePreset="multi",configuration="Debug",targets={"other"}}}}
    T.write(P.path(r,true),vim.json.encode(spec))
    m(vim.ui,"select",function(items,opts,done)
        assert(vim.tbl_contains(items,"Debug"))
        done("Debug")
    end)
    local p=configure(c,"multi")
    assert(p.multi and p.configuration=="Debug")
    c.preset_context().choose(P.scan(r),{build="subset"})
    c.build() wait(p)
    assert(vim.fn.executable(p.dir.."/Debug/other")==1 and not uv.fs_stat(p.dir.."/Debug/app"))
    local R=require("core.project.preset_recipes")
    assert(not R.get(p,p.settings,"Release") and not R.find(p.settings,"build","subset","Release"))
    spec.buildPresets[1].jobs=3
    T.write(P.path(r,true),vim.json.encode(spec))
    local changed=P.scan(r).entries.multi
    R.apply(p,changed,"Debug")
    assert(changed.recipeError and not changed.buildPreset)
end)
T.group("RC6-UX01 default draft, matching names, save-only, companion collision",function(r,m)
    local P,S,c,review,save=start(r,m)
    local O=require("core.project.preset_options")
    local x=O.default(P.scan(r))
    assert(x.name=="local-debug" and x.binaryDir=="${sourceDir}/out/${presetName}")
    local g,t=save({value=x,kind="configure",withBuild=true,withTest=true})
    assert(t.intent=="save" and not uv.fs_stat(r.."/out"))
    assert(g.sets.test[x.name] and g.sets.build[x.name] and O.default(g).name=="local-debug-2")
    save({kind="test",value={name="other",configurePreset=x.name}})
    local before=T.read(t.file)
    x.name="other"
    assert(not pcall(review,{value=x,kind="configure",withBuild=true,withTest=true}))
    assert(T.read(t.file)==before)
end)
T.group("RC6-UX02 prepared action and exact reviewed bytes cannot be substituted",function(r,m)
    local P,S,c,review=start(r,m)
    local d={kind="configure",value=cfg("one"),activate=true}
    for _,key in ipairs({"intent","bytes","name"}) do
        local t=review(d)
        assert(t.intent=="activate")
        t[key]="substitution"
        assert(not S.apply(t) and not uv.fs_stat(t.file))
    end
    d.value.hidden=true
    assert(not pcall(review,d))
end)
T.group("RC6-UX03 staged activation with matching multi-config selection and independent target scope",function(r,m)
    local P,S,c,review,save=start(r,m)
    local g,t=save({kind="configure",value={name="many",generator="Ninja Multi-Config",binaryDir="out"},
        withBuild=true,withTest=true,configuration="Release",activate=true})
    local ct=c.preset_context()
    ct.tab=api.nvim_get_current_tabpage()
    require("core.project.preset_manager").launch(ct,g,t.name,t)
    local p=ct.project
    wait(p)
    assert(p.ready and p.configuration=="Release" and p.multi)
    assert(p.settings.recipe.build=="many" and p.settings.recipe.test=="many")
    c.build() wait(p)
    assert(vim.fn.executable(r.."/out/Release/app")==1 and not uv.fs_stat(r.."/out/Release/other"))
end)
T.group("RC6-UX05 custom paths and browser select or cancel without execution or cwd change",function(r,m)
    start(r,m)
    local cwd=uv.cwd()
    local dir=r.."/.ftlc/bin"
    vim.fn.mkdir(dir,"p")
    local file=dir.."/ftlc"
    T.write(file,"#!/bin/sh\ntouch "..r.."/bad\n")
    assert(uv.fs_chmod(file,448))
    assert(uv.fs_symlink(file,dir.."/link"))
    assert(uv.fs_symlink(file.."gone",dir.."/broken"))
    T.write(dir.."/not executable","")
    local seen={}
    local function key(k) vim.fn.maparg(k,"n",false,true).callback() end
    local function open()
        require("core.project.browser").choose(r,file,"compiler",function(v) table.insert(seen,v) end)
    end
    open() key("<Esc>") assert(#seen==0)
    open() key("<Down>") key("<CR>") assert(#seen==0)
    key("<Down>") key("<CR>")
    assert(#seen==1 and seen[1]==file and uv.cwd()==cwd and not uv.fs_stat(r.."/bad"))
end)
T.group("RC6-UX08 actual optimization and sanitizer compile and link flags without duplication",function(r,m)
    local P,S,c,review,save=start(r,m)
    local O=require("core.project.preset_options")
    local n=0
    local function run(opt,san,expected)
        local x=O.default(P.scan(r))
        -- An unconfigured draft now inherits. Exercise the original explicit
        -- GCC pair policy without assuming a prefilled compiler.
        assert(not x.cacheVariables.CMAKE_C_COMPILER and not x.cacheVariables.CMAKE_CXX_COMPILER)
        x.cacheVariables.CMAKE_C_COMPILER="/usr/bin/gcc"
        x.cacheVariables.CMAKE_CXX_COMPILER="/usr/bin/g++"
        n=n+1 x.name="opt"..n
        O.change(x,opt,san)
        O.change(x,opt,san)
        local a,b=O.current(x)
        assert(a==opt and b==san)
        save({kind="configure",value=x,simpleFlags=true})
        local p=configure(c,x.name)
        c.build() wait(p)
        assert(vim.fn.executable(p.dir.."/app")==1)
        local args=T.read(p.dir.."/compile_commands.json")
        local lines=T.system({"ninja","-C",p.dir,"-t","commands","app"}):wait()
        assert(lines.code==0 and args:find(expected,1,true))
        local link=vim.split(vim.trim(lines.stdout),"\n")
        if san~="None" then assert(link[#link]:find(expected,1,true)) end
    end
    for _,flag in ipairs({"-O0","-Og","-O1","-O2","-O3","-Os"}) do run(flag,"None",flag) end
    for i,id in ipairs({"address,undefined","undefined","thread"}) do
        run("Default",O.sanitizers[i+1],"-fsanitize="..id)
    end
    local x=O.default(P.scan(r))
    x.cacheVariables.CMAKE_C_COMPILER="/usr/bin/gcc"
    x.cacheVariables.CMAKE_CXX_COMPILER="/usr/bin/g++"
    x.cacheVariables.CMAKE_CXX_FLAGS_DEBUG="-Og"
    assert(not pcall(O.change,x,"-O2","None"))
    x.cacheVariables.CMAKE_CXX_FLAGS="-DUSER=1"
    assert(not pcall(O.change,x,"Default","Thread") and x.cacheVariables.CMAKE_CXX_FLAGS=="-DUSER=1")
end)
T.group("RC6-UX09 preset scope, explicit IDE override, multiple and default targets",function(r,m)
    local P,S,c,review,save=start(r,m)
    local R=require("core.project.preset_recipes")
    local g=save({kind="configure",value=cfg("one")})
    for _,pair in ipairs({{"subset","app"},{"both",{"app","other"}},{"defaults"}}) do
        g=save({kind="build",upgrade=true,value={name=pair[1],configurePreset="one",targets=pair[2]}})
    end
    local p=configure(c,"one")
    for _,pair in ipairs({{"subset","app"},{"defaults","Default"},{"both","2 targets"},{"subset","all",true},{"","all"}}) do
        c.preset_context().choose(g,{build=pair[1],override=pair[3]})
        assert(c.presentation().effectiveTarget==pair[2] and p.target=="all")
        c.build() wait(p)
        assert(vim.fn.executable(p.dir.."/app")==1)
        if pair[1]=="both" then assert(vim.fn.executable(p.dir.."/other")==1) end
    end
end)
T.group("RC6-UX06 origin and exact kind-aware navigation for matching companions",function(r,m)
    local P,S,c,review,save=start(r,m)
    local g,t=save({kind="configure",value=cfg("same"),withBuild=true,withTest=true})
    local text=T.read(t.file)
    local J=require("core.project.preset_json")
    local positions={}
    for _,kind in ipairs({"configure","build","test"}) do
        local pos=J.position(text,kind,"same")
        local line=vim.split(text,"\n")[pos[1]]
        assert(line:find(kind.."Presets",1,true) and line:sub(pos[2]+1):find('^"name"'))
        assert(not positions[pos[1]])
        positions[pos[1]]=true
    end
    assert(not J.position(text,"configure","obsolete"))
end)
T.group("RC6-UX07 full paths wrap between components and keep the filename intact",function(r,m)
    local origin=api.nvim_get_current_win()
    for _,w in ipairs({80,58}) do
        m(vim.o,"columns",w) m(vim.o,"lines",w==58 and 18 or 24)
        local path="/workspace/"..string.rep("src/",w==58 and 9 or 14).."WideFinal/CMakePresets.json"
        require("core.project.preset_pages").lines("Full Paths",{path})
        local parts={}
        for _,line in ipairs(api.nvim_buf_get_lines(0,0,-1,false)) do
            if line:sub(1,2)~="  " or #table.concat(parts)>=#path then break end
            assert(vim.fn.strdisplaywidth(line)<=api.nvim_win_get_width(0))
            parts[#parts+1]=line:sub(3)
        end
        assert(table.concat(parts)==path and #parts>1)
        assert(parts[#parts]:find("WideFinal/CMakePresets.json",1,true))
        vim.fn.maparg("<Esc>","n",false,true).callback()
        assert(api.nvim_get_current_win()==origin)
    end
end)
T.finish(23)
