local T=dofile("tools/test-ownership-env.lua")
local uv,api=vim.uv,vim.api
local marker="/cmake/ide-review-required"
local extension={mode="extension",target="Mine"}
local recovery={mode="recovery",candidate="candidate.json"}

local function work(dir,mock,trace,extra,recover)
    local h=T.work(dir,mock,trace,extra,not recover)
    if recover then
        T.write(h.root.."/candidate.json",T.read(h.manifest))
        assert(uv.fs_unlink(h.manifest))
    end
    local a=require("core.project.adoption")
    h.a=a
    h.presetPath=h.root.."/CMakePresets.json"
    function h.inspect() return T.ok(a.inspect(h.root,h.preset)) end
    function h.plan(options)
        return T.ok(a.prepare(h.root,h.preset,options or (recover and recovery or extension)))
    end
    function h.apply(p,expected,confirm)
        local status,detail,metrics,count=nil,nil,nil,0
        a.decide(p,confirm~=false,function(s,d,m)
            status,detail,metrics,count=s,d,m,count+1
        end)
        assert(vim.wait(20000,function() return count>0 end))
        assert(status==expected and count==1,tostring(status).." "..tostring(detail).." "..h.logs())
        return metrics,detail
    end
    local configure=h.configure
    function h.configure(...)
        if not uv.fs_stat(h.manifest) then
            -- Exercise preservation of pre-existing schema 2 views without
            -- coupling the extension editor to implicit conversion.
            local view=require("core.project.metadata").project(h.root)
            view.revision=require("core.project.reconciliation_model").hash(view)
            T.write(h.manifest,vim.json.encode(view))
        end
        configure(...)
        h.auto=T.read(h.manifest)
        assert(require("core.project.metadata").external(h.auto) or require("core.project.model").load(h.root))
    end
    function h.original_intact()
        assert(T.read(h.cmake)==h.original and (h.auto and T.read(h.manifest)==h.auto or not h.auto and not uv.fs_lstat(h.manifest))
            and not uv.fs_lstat(h.root..marker) and not uv.fs_lstat(h.root.."/Mine.cpp"))
    end
    function h.blocked(expected)
        assert(not h.approval() and h.o.status()~="SYNC" and uv.fs_lstat(h.root..marker))
        local ok,err=pcall(h.c.begin_mutation,h.root,h.preset,"test")
        assert(not ok and tostring(err):find(expected or "ProjectReviewDeclarations"),tostring(err))
    end
    return h
end

local function timed(fn,...)
    local at=uv.hrtime()
    local v=fn(...)
    return (uv.hrtime()-at)/1e6,v
end

T.group("A extension preserves external build, selection and explicit ProjectReviewDeclarations before Add",function(dir,mock,trace)
    local h=work(dir,mock,trace,[[option(ENABLE_FEATURE "Extra" ON)
add_library(old STATIC old.cpp)
add_library(shared SHARED shared.cpp)
target_link_libraries(Sample PRIVATE old shared)
target_compile_definitions(old PRIVATE BEFORE=1)
]])
    T.write(h.root.."/old.cpp","int old(){return 2;}\n")
    T.write(h.root.."/shared.cpp","int shared(){return 1;}\n")
    local bytes=T.read(h.presetPath)
    h.configure()
    mock(vim.ui,"select",function(_,_,cb) cb("Sample") end)
    h.c.select_target()
    assert(h.c.project_context().target=="Sample")
    local inspection,v=timed(h.inspect)
    assert(v.extension and v.names.old and v.names.shared and v.names.Sample,v.reason)
    local planning,p=timed(h.plan)
    assert(p.selection=="Sample" and p.append:find("ide-extension",1,true))
    local m=h.apply(p,"committed_review_required")
    assert(h.c.project_context().target=="Sample" and T.read(h.presetPath)==bytes)
    assert(T.read(h.cmake)==h.original..p.append and T.read(h.fragment)==p.fragment)
    h.blocked()
    local review,x=timed(h.request)
    assert(x.eligible and x.targets.Sample.state=="External" and not x.approved)
    T.ok(h.o.decide(x,"approve"))
    local id=h.approval().id
    local proc=T.system({"cmake","--build","--preset",h.preset},{cwd=h.root,text=true}):wait()
    assert(proc.code==0,proc.stderr)
    for _,file in ipairs({"Sample","Mine","libold.a","libshared.so"}) do
        assert(uv.fs_stat(h.exact.build_dir.."/"..file),file)
    end
    h.manager.add()
    h.form.on_submit({name="header",kind="header",target="Mine",directory="."})
    h.wait()
    assert(h.approval().id~=id and T.read(h.cmake)==h.original..p.append,h.logs())
    h.synced()
    print("adoption small",inspection,planning,review,vim.inspect(m))
end)

T.group("B recover exact candidate, explicit approval and controlled managed mutation",function(dir,mock,trace)
    local h=work(dir,mock,trace,nil,true)
    local frag=T.read(h.fragment)
    h.configure()
    local p=h.plan()
    assert(p.mode=="recovery" and #p.files==2)
    h.apply(p,"committed_review_required")
    assert(T.read(h.fragment)==frag and T.read(h.cmake)==h.original and not h.approval())
    local id=h.accept().id
    h.add("another")
    assert(h.approval().id~=id,h.logs())
    h.synced()
end)

T.group("C unsupported control flow refused, ordinary configure and build preserved",function(dir,mock,trace)
    local h=work(dir,mock,trace,"if(TRUE)\n  return()\nendif()\n")
    h.configure()
    local v=h.inspect()
    assert(not v.extension and v.reason:find("hook") and not h.a.prepare(h.root,h.preset,extension))
    assert(T.system({"cmake","--build","--preset",h.preset},{cwd=h.root}):wait().code==0)
    h.original_intact()
end)

T.group("D probe exit rolls back exclusive files, root bytes and mode",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local mode=uv.fs_stat(h.cmake).mode
    local p=h.plan()
    local calls=h.calls
    h.before=function(args) assert(args[4]=="-B") table.insert(args,"--invalid-probe-argument") end
    local _,detail=h.apply(p,"probe_failed")
    assert(h.calls==calls+1 and detail:find("Temporary configure failed") and detail:find("rollback completed"))
    h.original_intact()
    assert(not h.approval() and not uv.fs_stat(h.fragment) and uv.fs_stat(h.cmake).mode==mode)
end)

T.group("E committed refresh failure preserves last observation and requires explicit review",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local p=h.plan()
    h.before=function(args,cb) if cb then table.insert(args,"--invalid-refresh-argument") end end
    h.apply(p,"committed_refresh_failed")
    assert(T.read(h.cmake)==h.original..p.append and h.s.revision(h.exact)==p.revision)
    h.blocked()
    h.before=nil
    h.configure()
    h.blocked()
    h.accept()
end)

T.group("F presetless preview, explicit file setup, explicit configuration",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    assert(uv.fs_unlink(h.presetPath))
    local v=h.inspect()
    assert(v.setup and h.calls==0 and not uv.fs_stat(h.presetPath))
    h.apply(h.plan({mode="setup"}),"cancelled",false)
    assert(not uv.fs_stat(h.presetPath))
    h.apply(h.plan({mode="setup"}),"presets_created")
    assert(h.calls==0 and #vim.json.decode(T.read(h.presetPath)).configurePresets==6)
    assert(not uv.fs_stat(h.root.."/CMakeUserPresets.json"))
    h.original_intact()
    h.configure()
    assert(h.inspect().extension and h.calls==1)
end)

T.group("managed, incomplete, invalid schema, opaque and version metadata never treated as absent",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    local A=require("core.project.adoption")
    local function state() return T.ok(A.inspect(h.root,h.preset)).manifest end
    assert(state()=="managed")
    T.write(h.fragment,"# external")
    assert(state()=="incomplete")
    local m=vim.json.decode(T.read(h.manifest))
    for _,version in ipairs({"1","1.2.3-rc","",12,false}) do
        m.version=version
        assert(not pcall(require("core.project.model").validate,m))
    end
    m.version="1.0.0"
    for _,raw in ipairs({"{",vim.json.encode(vim.tbl_extend("force",m,{schema_version=5})),
        vim.json.encode(vim.tbl_extend("force",m,{unexpected="x"}))}) do
        T.write(h.manifest,raw)
        assert(state()=="invalid or unsupported" and T.read(h.manifest)==raw and h.calls==0)
    end
end)

T.group("preset incompatibility, missing and stale evidence, user preset preservation",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    local raw=T.read(h.presetPath)
    assert(not h.inspect().extension and h.calls==0)
    local presets=vim.json.decode(raw)
    for k,value in pairs({generator="Ninja Multi-Config",inherits="hidden",binaryDir="/other"}) do
        local p=vim.deepcopy(presets)
        p.configurePresets[1][k]=value
        T.write(h.presetPath,vim.json.encode(p))
        assert(not h.inspect().configure)
    end
    T.write(h.presetPath,raw)
    h.configure()
    T.write(h.cmake,h.original.."# drift\n")
    assert(h.inspect().reason:find("Stale"))
    local user=h.root.."/CMakeUserPresets.json"
    T.write(user,"{}")
    assert(not h.inspect().configure and T.read(user)=="{}")
end)

T.group("nested, generated, imported, interface and conditional observations retained",function(dir,mock,trace)
    local h=work(dir,mock,trace,[[add_subdirectory(lib)
if(CMAKE_BUILD_TYPE STREQUAL "Debug")
  add_library(conditional INTERFACE)
endif()
]])
    T.write(h.root.."/lib/CMakeLists.txt",[[project(Child LANGUAGES CXX)
add_library(imported INTERFACE IMPORTED GLOBAL)
add_custom_command(OUTPUT generated.cpp COMMAND ${CMAKE_COMMAND} -E touch generated.cpp)
add_library(nested STATIC generated.cpp)
target_link_libraries(nested PRIVATE imported)
]])
    h.configure()
    local v=h.inspect()
    assert(not v.extension and v.names.nested and v.names.conditional and v.names.imported)
    local found=false
    for _,x in ipairs(v.targets) do
        if x.identity.name=="nested" then
            found=x.identity.project=="Child" and x.details.membership[1].generated
        end
    end
    assert(found)
    h.original_intact()
end)

T.group("duplicate hook, target, support and generated fragment collisions",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    for _,name in ipairs({"Sample","project_options","a/b","all"}) do
        assert(not h.a.prepare(h.root,h.preset,{mode="extension",target=name}))
    end
    T.write(h.cmake,h.original..'include("cmake/ide-extension.cmake" OPTIONAL)\n')
    h.configure()
    assert(not h.inspect().extension)
    T.write(h.cmake,h.original.."add_library(project_options INTERFACE)\n")
    h.configure()
    assert(h.inspect().reason:find("collision"))
    T.write(h.fragment,"# other")
    h.configure()
    assert(not h.inspect().extension and not h.a.prepare(h.root,h.preset,recovery))
    assert(T.read(h.fragment)=="# other")
end)

T.group("recovery rejects missing or opaque model, wrong bytes, provenance and membership",function(dir,mock,trace)
    local h=work(dir,mock,trace,nil,true)
    h.configure()
    local raw=T.read(h.root.."/candidate.json")
    assert(not h.a.prepare(h.root,h.preset,{mode="recovery"}))
    local m=vim.json.decode(raw)
    m.opaque=true
    T.write(h.root.."/candidate.json",vim.json.encode(m))
    assert(not h.a.prepare(h.root,h.preset,recovery))
    T.write(h.root.."/candidate.json",raw)
    local bytes=T.read(h.fragment)
    T.write(h.fragment,bytes.."\n")
    h.configure()
    assert(not h.a.prepare(h.root,h.preset,recovery))
    T.write(h.fragment,bytes)
    T.write(h.root.."/extra.cpp","")
    T.write(h.cmake,h.original.."target_sources(Sample PRIVATE extra.cpp)\n")
    h.configure()
    local p,err=h.a.prepare(h.root,h.preset,recovery)
    assert(not p and err:find("sources"),err)
    T.write(h.root.."/cmake/alternate.cmake",bytes)
    T.write(h.cmake,(h.original:gsub("targets%.cmake","alternate.cmake")))
    h.configure()
    p,err=h.a.prepare(h.root,h.preset,recovery)
    assert(not p and err:find("declaration"),err)
    assert(T.read(h.manifest)==h.auto)
end)

T.group("recorded conflicting configuration blocks recovery",function(dir,mock,trace)
    local h=work(dir,mock,trace,nil,true)
    T.write(h.root.."/extra.cpp","")
    T.write(h.cmake,h.original..'if(CMAKE_BUILD_TYPE STREQUAL "Release")\ntarget_sources(Sample PRIVATE extra.cpp)\nendif()\n')
    h.configure("clang-release")
    h.configure("clang-debug")
    local p,err=h.a.prepare(h.root,h.preset,recovery)
    assert(not p and err:find("sources") and #h.inspect().other==1,err)
end)

T.group("cancel, expired permit, immutable plan binding and replay rejection",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local p=h.plan()
    local nextPlan=h.plan()
    assert(nextPlan.fingerprint==p.fingerprint)
    h.apply(p,"stale")
    h.apply(nextPlan,"cancelled",false)
    h.apply(nextPlan,"stale")
    p=h.plan()
    p.files[1].content="tampered"
    h.apply(p,"preconditions_changed")
    p=h.plan()
    h.a.invalidate()
    h.apply(p,"stale")
    assert(h.calls==1)
    h.original_intact()
end)

T.group("changed source, active workspace, evidence and dirty protected buffers",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local p=h.plan()
    vim.cmd.cd(dir)
    h.apply(p,"preconditions_changed")
    vim.cmd.cd(h.root)
    p=h.plan()
    vim.cmd.edit(h.cmake)
    api.nvim_buf_set_lines(0,0,-1,false,{"dirty"})
    h.apply(p,"preconditions_changed")
    assert(vim.bo.modified and api.nvim_get_current_line()=="dirty" and T.read(h.cmake)==h.original)
    vim.cmd("bwipeout!")
    p=h.plan()
    T.write(h.cmake,h.original.."# changed")
    h.apply(p,"preconditions_changed")
    assert(T.read(h.cmake)==h.original.."# changed" and h.calls==1)
    T.write(h.cmake,h.original)
    h.configure()
    p=h.plan()
    h.configure()
    h.apply(p,"preconditions_changed")
    assert(not h.approval())
end)

T.group("destination collisions, symlink and FIFO never overwritten",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local path=h.root.."/Mine.cpp"
    local p=h.plan()
    T.write(path,"external")
    h.apply(p,"preconditions_changed")
    assert(T.read(path)=="external")
    assert(uv.fs_unlink(path))
    assert(uv.fs_symlink(h.cmake,path))
    assert(not h.a.prepare(h.root,h.preset,extension))
    assert(uv.fs_unlink(path))
    assert(T.system({"mkfifo",path},{cwd=h.root}):wait().code==0)
    assert(not h.a.prepare(h.root,h.preset,extension))
    assert(uv.fs_lstat(path).type=="fifo" and h.calls==1 and T.read(h.cmake)==h.original)
end)

T.group("exclusive create, partial write and checked root replacement failures",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local open,write,rename=uv.fs_open,uv.fs_write,uv.fs_rename
    local fault,partial,sourceFd
    mock(uv,"fs_open",function(path,flags,...)
        if fault=="open" and path==h.fragment and flags=="wx" then return nil,"injected open" end
        local fd,err,code=open(path,flags,...)
        if path==h.root.."/Mine.cpp" and flags=="wx" then sourceFd=fd end
        return fd,err,code
    end)
    mock(uv,"fs_write",function(fd,text,off)
        if fault=="write" and fd==sourceFd then
            if partial then sourceFd=nil return nil,"injected partial" end
            partial=true
            return write(fd,text:sub(1,4),off)
        end
        return write(fd,text,off)
    end)
    mock(uv,"fs_rename",function(src,dst)
        if fault=="rename" and dst==h.cmake then return nil,"injected rename" end
        return rename(src,dst)
    end)
    for _,case in ipairs({"open","write","rename"}) do
        fault,sourceFd=case,nil
        local _,reason=h.apply(h.plan(),"source_failed")
        assert(reason:find("injected") and reason:find("rollback completed"),reason)
        assert(not uv.fs_stat(h.fragment) and h.calls==1)
        h.original_intact()
    end
end)

T.group("probe configure success with altered external flags causes semantic rollback",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    h.before=function(args) table.insert(args,"-DCMAKE_CXX_FLAGS=-DUNPLANNED") end
    local _,reason=h.apply(h.plan(),"probe_failed")
    assert(reason:find("External target changed") and h.calls==2,reason)
    h.original_intact()
end)

T.group("ambiguous or unresolved observations and successful probe with missing managed target",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local R=require("core.project.reconciliation")
    local read=R.inspect_evidence
    local fault="duplicate"
    mock(R,"inspect_evidence",function(...)
        local e=T.ok(read(...))
        if fault=="duplicate" then e.plan.observed[2]=e.plan.observed[1]
        elseif fault then e.plan.observed[1].issues.unresolved_relationship=true end
        return e
    end)
    assert(h.inspect().reason:find("Ambiguous"))
    fault="unknown"
    assert(h.inspect().reason:find("unresolved"))
    fault=nil
    local p=h.plan()
    local D=require("core.project.discovery")
    local old=D.read
    mock(D,"read",function(...)
        local r=T.ok(old(...))
        for _,t in ipairs(r.configurations[1].targets) do if t.name=="Mine" then t.name="Other" end end
        return r
    end)
    local _,reason=h.apply(p,"probe_failed")
    assert(reason:find("Mine") or reason:find("invalid"),reason)
    h.original_intact()
end)

T.group("concurrent CMake edit retained on incomplete rollback with no managed authority",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local p=h.plan()
    h.before=function(args)
        T.write(h.cmake,T.read(h.cmake).."# concurrent\n")
        table.insert(args,"--invalid-probe")
    end
    local _,detail=h.apply(p,"rollback_incomplete")
    assert(detail:find("manual recovery") and T.read(h.cmake)==h.original..p.append.."# concurrent\n")
    assert(T.read(h.manifest)==p.manifest)
    h.blocked("ProjectRecover")
end)

T.group("snapshot write failure and subsequent ProjectReviewDeclarations persistence refusal",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local p=h.plan()
    local save=h.s.record
    mock(h.s,"record",function() return nil,{message="injected snapshot failure"} end)
    h.apply(p,"committed_observation_failed")
    assert(h.s.revision(h.exact)==p.revision and T.read(h.cmake)==h.original..p.append)
    assert(not h.approval() and not pcall(h.c.begin_mutation,h.root,h.preset,"guard"))
    h.s.record=save
    h.configure()
    local v=h.request()
    assert(v.eligible)
    mock(h.store,"save",function() error("injected approval failure") end)
    assert(not h.o.decide(v,"approve"))
    h.blocked()
end)

local function key(k) return vim.fn.maparg(k,"n",false,true).callback end
local function press(k) assert(key(k),k)() end
local function lines() return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n") end

T.group("ProjectExtend root selection, preview, cancel, focus and superseded callback",function(dir,mock,trace)
    vim.g.mapleader=" "
    local h=work(dir,mock,trace)
    h.manager.setup()
    assert(vim.fn.exists(":ProjectAdopt")==2 and key(" jA") and key(" js"))
    assert(vim.fn.maparg(" jA","n",false,true).desc=="Convert Existing CMake Project")
    assert(vim.fn.maparg(" ja","n",false,true).desc=="Add item to project")
    h.configure()
    local win=api.nvim_get_current_win()
    vim.cmd.ProjectExtend()
    local form=h.form
    assert(form.fields[1].type=="directory" and form.fields[1].default==h.root)
    form.on_submit({root=h.root,preset=h.preset})
    assert(lines():find("Sample") and not key("r"))
    press("e")
    h.form.on_submit({target="Mine",standard=20})
    assert(lines():find("CMakeLists.txt",1,true) and lines():find("Mine.cpp",1,true))
    press("<CR>")
    assert(lines():find("CMakeLists.txt",1,true) and lines():find("+include(",1,true))
    press("<Esc>")
    local stale=key("a")
    press("q")
    stale()
    assert(api.nvim_get_current_win()==win and h.calls==1)
    key(" jA")()
    h.form.on_submit({root=h.root,preset=h.preset})
    press("<Esc>")
    assert(api.nvim_get_current_win()==win and not h.approval())
    h.original_intact()
end)

T.group("affirmative preview permits later ProjectReviewDeclarations without automatic ownership or buffer save",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    vim.cmd.edit(h.root.."/main.cpp")
    api.nvim_buf_set_lines(0,0,-1,false,{"unsaved"})
    local ui=require("core.project.adoption_ui")
    local review=timed(ui.review,h.root,h.preset)
    press("e")
    local preview=timed(h.form.on_submit,{target="Mine",standard=20})
    print("adoption small UI",review,preview)
    press("a")
    assert(lines():find("Apply Changes",1,true) and h.calls==1)
    press("<CR>")
    assert(lines():find("Changes to make",1,true) and h.calls==1)
    press("a")
    press("<Tab>")
    press("<CR>")
    h.wait()
    assert(vim.wait(3000,function() return lines():find("Reviewed changes committed",1,true) end),lines())
    press("<CR>")
    assert(vim.bo.modified and api.nvim_get_current_line()=="unsaved")
    require("core.project.synchronization").open()
    assert(lines():find("REVIEW") and key("a") and not h.approval() and h.calls==3,h.logs())
    press("q")
    assert(vim.bo.modified and api.nvim_get_current_line()=="unsaved" and T.read(h.root.."/main.cpp")~="unsaved")
end)

T.group("presetless UI and nonconflicting installation respect an existing binding",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    assert(uv.fs_unlink(h.presetPath))
    vim.keymap.set("n","<leader>jA",function() end,{desc="user binding"})
    local ui=require("core.project.adoption_ui")
    ui.setup()
    assert(vim.fn.maparg(" jA","n",false,true).desc=="user binding")
    ui.review(h.root,h.preset)
    assert(key("p") and lines():find("Presetless"))
    press("p")
    assert(lines():find("CREATE CMakePresets.json",1,true))
    press("q")
    assert(not uv.fs_stat(h.presetPath) and h.calls==0)
end)

T.group("large adoption paging and real transition performance",function(dir,mock,trace)
    local commands={}
    for i=1,100 do commands[i]="add_library(lib"..i.." STATIC lib.cpp)" end
    local h=work(dir,mock,trace,table.concat(commands,"\n").."\n")
    T.write(h.root.."/lib.cpp","int local_value(){return 1;}\n")
    h.configure()
    local inspection,v=timed(h.inspect)
    assert(#v.targets==101 and v.shared[h.root.."/lib.cpp"]==100)
    local ui=require("core.project.adoption_ui")
    local render=timed(ui.review,h.root,h.preset)
    assert(lines():find("Page 1/"))
    press("]")
    assert(lines():find("Page 2/"))
    press("[")
    press("e")
    local preview=timed(h.form.on_submit,{target="Mine",standard=20})
    press("<CR>")
    assert(lines():find("Unified diff",1,true))
    press("<Tab>")
    press("<CR>")
    local first=lines()
    assert(first:find("Original",1,true) and first:find("lib1 ",1,true))
    press("<PageDown>")
    assert(lines()~=first and lines():find("lib%d+ STATIC") and not lines():find("lib1 ",1,true))
    press("q")
    local planning,p=timed(h.plan)
    local m=h.apply(p,"committed_review_required")
    local review,x=timed(h.request)
    assert(x.eligible and not x.approved)
    print("adoption large",inspection,planning,render,preview,review,vim.inspect(m))
end)

T.group("library-only project requires a separate sole launch choice",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    T.write(h.cmake,h.original:gsub("add_executable%(Sample","add_library(Sample STATIC"))
    h.configure()
    local p,err=h.a.prepare(h.root,h.preset,extension)
    assert(not p and err:find("sole run"),err)
    p=h.plan({mode="extension",target="Mine",soleLaunch=true})
    assert(p.soleLaunch and p.external.Sample)
    h.apply(p,"cancelled",false)
    assert(h.calls==1 and T.read(h.manifest)==h.auto)
end)

T.group("stale after operation start, changed generation and changed post-refresh files",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local p=h.plan()
    local start=h.c.begin_adoption
    mock(h.c,"begin_adoption",function(...)
        local op=start(...)
        T.write(h.cmake,h.original.."# external\n")
        return op
    end)
    h.apply(p,"preconditions_changed")
    assert(h.calls==1 and T.read(h.manifest)==h.auto)
    mock(h.c,"begin_adoption",start)
    T.write(h.cmake,h.original)
    h.configure()
    p=h.plan()
    local index=h.exact.build_dir.."/.cmake/api/v1/reply/"..p.generation.name
    T.write(index,T.read(index).." ")
    h.apply(p,"preconditions_changed")
    assert(h.calls==2 and T.read(h.manifest)==h.auto)
    h.configure()
    h.before=function(_,cb) if cb then T.write(h.root.."/Mine.cpp","// concurrent\n") end end
    local _,why=h.apply(h.plan(),"committed_verification_failed")
    assert(why:find("Committed file changed") and T.read(h.root.."/Mine.cpp")=="// concurrent\n",why)
    h.blocked()
end)

T.group("recovery candidate changes invalidate prior decision",function(dir,mock,trace)
    local h=work(dir,mock,trace,nil,true)
    h.configure()
    local p=h.plan()
    T.write(h.root.."/candidate.json",p.manifest.." ")
    h.apply(p,"preconditions_changed")
    assert(h.calls==1 and T.read(h.manifest)==h.auto and T.read(h.fragment)==p.fragment)
end)

T.group("startup module identity, protected destination and superseded configure action",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local real=h.manager.mutation_ready
    local checks=0
    mock(package.loaded,"core.project",{mutation_ready=function(paths)
        checks=checks+1
        return real(paths)
    end})
    local p=h.plan()
    vim.cmd.edit(h.root.."/Mine.cpp")
    api.nvim_buf_set_lines(0,0,-1,false,{"my unsaved file"})
    h.apply(p,"preconditions_changed")
    assert(checks>=2 and vim.bo.modified and api.nvim_get_current_line()=="my unsaved file")
    local ui=require("core.project.adoption_ui")
    ui.setup()
    ui.review(h.root,h.preset)
    local stale=assert(key("c"))
    vim.cmd.cd(dir)
    vim.cmd.cd(h.root)
    stale()
    assert(h.calls==1 and h.logs():find("Stale review"))
    h.original_intact()
end)

T.group("adopted scope reviews independent divergence and refuses an injected registration",function(dir,mock,trace)
    local h=work(dir,mock,trace)
    h.configure()
    local plan=h.plan()
    h.apply(plan,"committed_review_required")
    local before=h.accept()
    local bytes=T.read(h.cmake).."\nadd_library(Independent STATIC more.cpp)\n"
    T.write(h.root.."/more.cpp","int extra(){return 0;}\n")
    T.write(h.cmake,bytes)
    assert(not h.request().approved)
    h.configure()
    local review=h.request()
    assert(review.eligible and review.targets.Independent.state=="External" and not review.approved)
    h.accept()
    assert(h.approval().id~=before.id and T.read(h.cmake)==bytes)
    local conflicting=bytes.."target_sources(Mine PRIVATE more.cpp)\n"
    T.write(h.cmake,conflicting)
    h.configure()
    assert(not h.request().eligible)
    local ok,err=pcall(h.c.begin_mutation,h.root,h.preset,"adopted change")
    assert(not ok and tostring(err):find("divergence") and T.read(h.cmake)==conflicting,tostring(err))
end)
T.finish(29)
