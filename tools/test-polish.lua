local T=dofile("tools/test-env.lua")
local function wait(f) assert(vim.wait(20000,f,15),"configure timed out") end
local function key(k) assert(vim.fn.maparg(k,"n",false,true).callback,k)() end
local function fixture(r,m,languages,vars,child)
    local plan=require("core.project.preset_plan")
    local c=require("core.cmake")
    local doc=vim.json.decode(T.presets("one"))
    doc.configurePresets[1].cacheVariables=vars
    local path=r.."/CMakePresets.json"
    T.write(path,vim.json.encode(doc))
    T.write(r.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Proof "..languages..")\n"
        ..(child and "add_subdirectory(nested)\n" or ""))
    if child then T.write(r.."/nested/CMakeLists.txt",child) end
    m(vim,"system",T.system)
    local p
    c.use_preset("one",false,function(x) p=x end)
    wait(function() return not c.project_context().busy end)
    assert(p and p.ready)
    local ctx,g=c.preset_context(),plan.scan(r)
    local n=g.sets.configure.one
    local function enabled() return plan.languages(g,ctx,n) end
    local function remove(lang)
        local copy=vim.deepcopy(n.values)
        copy.cacheVariables["CMAKE_"..lang.."_COMPILER"]=nil
        return plan.prepare(g,ctx,{kind="configure",original=n,shared=true,value=copy})
    end
    return enabled,remove,path,p
end

T.group("POL01 CXX only, explicit equal paths, guarded clear, typed sibling",function(r,m)
    local cpp={type="FILEPATH",value="/usr/bin/g++"}
    local enabled,remove,path,p=fixture(r,m,"LANGUAGES CXX",{CMAKE_C_COMPILER=cpp.value,CMAKE_CXX_COMPILER=cpp})
    local log=require("core.configure_output")
    assert(log.text(log.latest(p)):find("CMAKE_C_COMPILER"))
    assert(enabled() and enabled().CXX and not enabled().C)
    assert(not pcall(remove,"CXX"))
    local t=remove("C")
    assert(t.builds[1].clear=="C")
    assert(require("core.project.preset_store").apply(t))
    local vars=vim.json.decode(T.read(path)).configurePresets[1].cacheVariables
    assert(not vars.CMAKE_C_COMPILER and vim.deep_equal(cpp,vars.CMAKE_CXX_COMPILER))
end)
T.group("POL02 C only and conditional subdirectory, stale evidence stops publication",function(r,m)
    local enabled,remove,path=fixture(r,m,"LANGUAGES C",{CMAKE_CXX_COMPILER="/usr/bin/g++",ONCE="OFF"},
        "if(ONCE)\n enable_language(CXX)\nendif()\n")
    assert(enabled() and enabled().C and not enabled().CXX)
    local t=remove("CXX")
    local before=T.read(path)
    T.write(r.."/nested/CMakeLists.txt","enable_language(CXX)\n")
    assert(not enabled())
    assert(not require("core.project.preset_store").apply(t) and before==T.read(path))
end)
T.group("POL03 default languages, mixed drivers even without source groups",function(r,m)
    local enabled,remove=fixture(r,m,"",{CMAKE_C_COMPILER="/usr/bin/gcc",CMAKE_CXX_COMPILER="/usr/bin/clang++"})
    assert(enabled() and enabled().CXX and enabled().C)
    assert(not pcall(remove,"C") and not pcall(remove,"CXX"))
end)
T.group("POL04 no languages, unknown new draft and independent single override",function(r,m)
    local enabled=fixture(r,m,"LANGUAGES NONE")
    assert(enabled() and not enabled().C and not enabled().CXX)
    local g=require("core.project.preset_plan").scan(r)
    local v=require("core.project.preset_options").default(g).cacheVariables
    assert(not v.CMAKE_C_COMPILER and not v.CMAKE_CXX_COMPILER)
    local C=require("core.project.compilers")
    local choice=C.choice(nil,{compiler="custom",file="",c="",cxx="/usr/bin/g++"},r)
    local s=C.variant(r,g,g.entries.one,choice,r.."/out")
    assert(vim.uv.fs_mkdir(s.dir,448))
    local args=table.concat(C.args(r,s)," ")
    assert(not args:find("CMAKE_C_COMPILER") and args:find("CMAKE_CXX_COMPILER"))
end)
T.group("POL05 toolchain evidence is not portable to other drafts",function(r,m)
    T.write(r.."/tools.cmake","set(CMAKE_CXX_COMPILER /usr/bin/g++)\n")
    local enabled=fixture(r,m,"LANGUAGES CXX",{CMAKE_TOOLCHAIN_FILE=r.."/tools.cmake"})
    assert(not enabled())
end)
T.group("POL06 diagnostics by block, history reset, redacted yank and neutral output",function(r)
    local log=require("core.configure_output")
    local api=vim.api
    local a=log.start({root=r},{name="one",dir=r.."/tree"},{"cmake"})
    local out,err=log.reader(a,"out"),log.reader(a,"err")
    local function color(line)
        local ns=api.nvim_create_namespace("ConfigureDiagnostics")
        for _,m in ipairs(api.nvim_buf_get_extmarks(0,ns,0,-1,{details=true})) do
            if m[2]<line and m[4].end_row>=line then return m[4].hl_group end
        end
    end
    err(nil,"first stderr\r\nCMake Warn")
    err(nil,"ing (dev) at a:4 (x):\n  example\n\nCall Stack (most recent call first):\n  file:8\n")
    out(nil,"-- Check for working CXX compiler: /error - skipped\n")
    err(nil,"CMake Deprecation Warning:\n  text\nCMake Error in thing:\n  problem\n")
    out(nil,"-- Build files have been written to: /warning\nTOKEN=hidden")
    log.exit(a,{code=1}) log.finish(a,"failed")
    local frozen=log.result(a)
    log.open(a,false,nil,a)
    for _,i in ipairs({3,4,5,6,7,9,10}) do assert(color(i)=="IdeWarn",i) end
    for _,i in ipairs({11,12}) do assert(color(i)=="IdeError",i) end
    for _,i in ipairs({2,8,13,14}) do assert(not color(i),i) end
    assert(vim.fn.search("redacted","w")==14)
    key("y")
    local copied=vim.fn.getreg('"')
    assert(copied==a.command.."\n"..log.text(a) and copied:match("%[redacted%]\n$") and not copied:find("hidden"))
    local b=log.start({root=r},{name="two",dir=r.."/other"},{"cmake"})
    log.exit(b,{stdout="normal\n",code=0}) log.finish(b,"completed")
    log.open(b,false,nil,b)
    assert(not color(3) and not log.find(r.."/elsewhere",a.id))
    key("[") assert(color(12)=="IdeError" and log.result(a)==frozen and vim.wo.winbar:find(frozen,1,true))
    key("]") assert(not color(3) and vim.wo.winbar:find("Exit 0"))
    key("q")
end)
T.group("POL07 truncated history keeps head and tail classifications aligned",function(r)
    local log=require("core.configure_output")
    local a=log.start({root=r},{name="one",dir=r.."/tree"},{"cmake"})
    local feed=log.reader(a,"out")
    feed(nil,"CMake Warning (unused-cli):\n\n  CMAKE_C_COMPILER\n")
    for _=1,1500 do feed(nil,("x"):rep(800).."\n") end
    feed(nil,"CMake Error at a.cmake:20 (message):\n  example\n-- end\n")
    log.exit(a,{code=1}) log.finish(a,"failed")
    assert(a.truncated and #log.text(a)<=1024*1024)
    log.open(a,false,nil,a)
    local api=vim.api
    local marks=api.nvim_buf_get_extmarks(0,api.nvim_create_namespace("ConfigureDiagnostics"),0,-1,{details=true})
    assert(#marks==3 and marks[2][4].hl_group=="IdeWarn" and marks[3][4].hl_group=="IdeError")
    assert(marks[3][4].end_row==api.nvim_buf_line_count(0)-2)
    key("q")
end)
T.group("POL08 verification rejects post-exit input drift, no auto retry",function(r,m)
    local c=require("core.cmake")
    local log=require("core.configure_output")
    local preset=r.."/CMakePresets.json"
    T.write(preset,T.presets("one"))
    T.write(r.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Verify LANGUAGES CXX)\nadd_executable(app main.cpp)\n")
    T.write(r.."/main.cpp","int main(){return 0;}\n")
    local calls=0
    m(vim,"system",function(args,opts,done)
        if args[2]=="--fresh" or args[2]=="--preset" then calls=calls+1 end
        if args[2]=="--fresh" then
            return T.system(args,opts,function(v)
                local f=assert(io.open(preset,"a")) f:write("\n") f:close()
                done(v)
            end)
        end
        return T.system(args,opts,done)
    end)
    local p
    c.use_preset("one",false,function(x) p=x end)
    wait(function() return p and p.ready and not p.busy end)
    local prev=log.latest(p)
    c.reconfigure_fresh() key("<Tab>") key("<CR>")
    wait(function() return not p.busy end)
    local a=log.find(r,p.last_configure)
    assert(calls==2 and not p.ready and a.code==0 and a.state=="Verification failed" and log.find(r,prev.id)==prev)
    c.configure() wait(function() return not p.busy end)
    assert(p.ready and calls==3 and not log.latest(p).fresh)
end)
T.group("POL09 viewed 20000 chunks, guarded redraws, no idle watcher, stable buffer",function(r,m)
    local log=require("core.configure_output")
    local op={root=r,tab=vim.api.nvim_get_current_tabpage()}
    local a=log.start(op,{name="test",dir=r.."/build"},{"cmake","--preset","test"})
    local feed=log.reader(a,"out")
    local orig=vim.api.nvim_buf_set_lines
    local paints=0
    m(vim.api,"nvim_buf_set_lines",function(...)
        paints=paints+1
        return orig(...)
    end)
    log.open(a,false,nil,a)
    local b=vim.api.nvim_get_current_buf()
    feed(nil,"CMake War") feed(nil,"ning:\n  split\n")
    for i=1,20000 do feed(nil,"line "..i.."\n") end
    feed(nil,("a"):rep(70000))
    feed(nil,"\nend\n")
    vim.wait(400)
    assert(paints<10,paints)
    local txt=log.exit(a,{code=0})
    log.finish(a,"completed")
    assert(txt:find("long line omitted") and txt:find("line 20000") and txt:find("end"))
    local settled=paints
    vim.wait(400) assert(paints==settled)
    key("q")
    for _=1,20 do
        log.open(a,false,nil,a) assert(vim.api.nvim_get_current_buf()==b)
        key("q")
    end
    local n=0
    for _,buf in ipairs(vim.api.nvim_list_bufs()) do if vim.b[buf].cpp_panel=="Configure Output" then n=n+1 end end
    assert(n==1)
end)
T.group("POL10 language suggestions never manufacture a sibling or mutate explicit choices",function()
    local O=require("core.project.preset_options")
    local pair={c="/usr/bin/gcc",cxx="/usr/bin/clang++"}
    local function check(langs,c,cpp)
        local x,y=O.suggest(pair,langs)
        assert(x==c and y==cpp)
    end
    check(nil) check({})
    check({C=true},pair.c)
    check({CXX=true},nil,pair.cxx)
    check({C=true,CXX=true},pair.c,pair.cxx)
    assert(pair.c and pair.cxx)
end)
T.group("POL11 derive retains inherited typed macros and explicit null, no writes on preview",function(r,m)
    m(vim,"system",T.system)
    local path=r.."/CMakePresets.json"
    assert(vim.uv.fs_symlink("/usr/bin/gcc",r.."/cc"))
    local vars={CMAKE_C_COMPILER={type="FILEPATH",value="${sourceDir}/cc"},CMAKE_CXX_COMPILER="/usr/bin/g++"}
    local source=vim.json.encode({version=6,configurePresets={{name="base",hidden=true,generator="Ninja",cacheVariables=vars},
        {name="one",inherits="base",binaryDir="${sourceDir}/out/one"}}})
    T.write(path,source)
    T.write(r.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Test)\n")
    local P=require("core.project.preset_plan")
    local ctx=require("core.cmake").preset_context()
    local g=P.scan(r)
    local value={name="child",inherits="one",binaryDir="${sourceDir}/out/child",cacheVariables={CMAKE_CXX_COMPILER=vim.NIL}}
    local t=P.prepare(g,ctx,{kind="configure",value=value})
    assert(T.read(path)==source and not vim.uv.fs_stat(t.file))
    assert(require("core.project.preset_store").apply(t))
    local entry=P.scan(r).entries.child
    assert(entry.compilerOrigins.CMAKE_C_COMPILER=="base" and entry.compilerOrigins.CMAKE_CXX_COMPILER=="child")
    assert(not entry.compilerPath and entry.cCompiler==r.."/cc")
    assert(vim.deep_equal(vim.json.decode(T.read(t.file)).configurePresets[1],value) and T.read(path)==source)
end)
T.group("POL12 conditional language enabled without a C source cannot be dropped",function(r,m)
    local enabled,remove=fixture(r,m,"LANGUAGES CXX",{CMAKE_C_COMPILER="/usr/bin/gcc",WITH_C="ON"},
        "if(WITH_C)\n enable_language(C)\nendif()\n")
    assert(enabled() and enabled().C and enabled().CXX)
    assert(not pcall(remove,"C"))
end)
T.finish(12)
