-- Drive real normal-mode bindings against isolated source trees.
local base=vim.uv.cwd()
package.path=base.."/lua/?/init.lua;"..package.path
local T=dofile("tools/test-env.lua")
local api,uv=vim.api,vim.uv
vim.o.hidden=true
vim.o.columns=132 vim.o.lines=42
local win=api.nvim_get_current_win
local function body() return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n") end
local function key(k)
    local m=vim.fn.maparg(k,"n",false,true)
    assert(m.callback,k.." missing in "..body())()
end
local function expect(text) assert(body():find(text,1,true),text.." missing in "..body()) end
local function select_row(pattern)
    api.nvim_set_current_win(vim.t.cpp_dock)
    for i,l in ipairs(api.nvim_buf_get_lines(0,0,-1,false)) do
        if l:find(pattern,1,true) then api.nvim_win_set_cursor(0,{i,0}) return end
    end
    error(pattern.." missing in "..body())
end
local function type_name(name)
    assert(vim.w.cpp_editor_parent,body())
    api.nvim_buf_set_lines(0,0,-1,false,{name})
    api.nvim_exec_autocmds("TextChangedI",{buffer=0})
    key("<CR>")
end
local function submit() key("<S-Tab>") key("<CR>") end
local function choose(n) for _=2,n do key("<Down>") end key("<CR>") end
local function next_button() key("<Tab>") key("<CR>") end
local function exists(p) return uv.fs_lstat(p)~=nil end
local function fixture(label,mode,test)
    T.group(label,function(dir,mock,trace)
        local root=dir.."/keys"
        local C=require("core.cmake")
        local ws=require("core.workspace")
        local calls=0
        mock(vim,"system",function(args,opt,cb)
            assert(args[1]=="cmake" or args[1]=="git",vim.inspect(args))
            if args[1]=="cmake" then calls=calls+1 end
            return T.system(args,opt,cb)
        end)
        mock(vim.ui,"select",require("core.project.dialog").select)
        vim.cmd("silent! only!")
        vim.t.cpp_dock=nil vim.t.cpp_open_root=nil
        require("core.execution").track_saves()
        ws.setup()
        if mode=="native" or mode=="mixed" then
            local m=require("core.project.model").new({name="keys",compiler="gcc"})
            local files,dirs=require("core.project.generator").plan(m)
            if mode=="mixed" then
                files[".project.json"]=nil
                files["cmake/targets.cmake"]=nil
                files["CMakeLists.txt"]="cmake_minimum_required(VERSION 3.25)\nproject(keys LANGUAGES CXX)\nadd_executable(keys main.cpp)\n"
            end
            assert(require("core.project.transactions").create(root,files,dirs))
        else
            T.write(root.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(keys LANGUAGES CXX)\n"..
                (mode=="failure" and 'message(FATAL_ERROR "fixture_failure")\n' or "")..
                (mode=="glob" and 'file(GLOB sources "src/*.cpp")\nadd_executable(keys ${sources})\n'
                or "add_executable(keys src/main.cpp)\n"))
            T.write(root.."/src/main.cpp","int main(){return 0;}\n")
            if mode~="plain" then
                local p=vim.json.decode(T.presets("linux-debug"))
                p.configurePresets[2]={name="common",hidden=true,generator=mode=="make" and "Unix Makefiles" or "Ninja"}
                p.configurePresets[1].generator=nil
                p.configurePresets[1].inherits="common"
                T.write(root.."/CMakePresets.json",vim.json.encode(p))
                T.write(root.."/CMakeUserPresets.json",vim.json.encode({version=6,configurePresets=(mode=="glob" or mode=="make") and {{name="mine",inherits="common"}} or {}}))
            end
        end
        vim.fn.mkdir(root.."/src","p")
        vim.cmd.cd(root)
        vim.cmd.edit(root.."/CMakeLists.txt")
        local h={root=root,editor=win(),C=C,meta=root.."/.project.json",src=root.."/src/",mock=mock,
            calls=function() return calls end}
        function h.wait()
            assert(vim.wait(30000,function() return not C.project_context().busy end))
            vim.wait(140)
        end
        function h.configure(preset)
            local result
            C.refresh_project(root,preset or "linux-debug",nil,nil,function(s) result=s end)
            h.wait()
            assert(result=="completed" and C.project_context().ready,tostring(result))
        end
        function h.tree()
            ws.pin(root)
            select_row("src")
        end
        function h.verify(files)
            local saved={}
            for _,path in ipairs(files) do saved[path]=T.read(root.."/"..path) end
            return function() for rel,data in pairs(saved) do assert(data==T.read(root.."/"..rel),rel) end end
        end
        local ok,err=xpcall(function() test(h) end,debug.traceback)
        vim.cmd.stopinsert()
        for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_config(w).relative~="" then pcall(api.nvim_win_close,w,true) end
        end
        if api.nvim_win_is_valid(h.editor) then api.nvim_set_current_win(h.editor) end
        vim.cmd("silent! only!")
        vim.t.cpp_dock=nil vim.t.cpp_open_root=nil
        assert(ok,tostring(err).." "..table.concat(trace," | "))
    end)
end
local function file(h,kind,name)
    key("+") choose(kind)
    type_name(name) expect("Files only") expect(name)
    submit()
    local path=h.src..name..(kind==3 and ".hpp" or ".cpp")
    assert(win()==h.editor and api.nvim_buf_get_name(0)==path,body())
    select_row(vim.fs.basename(path))
end
local original={"CMakeLists.txt","src/main.cpp","CMakePresets.json","CMakeUserPresets.json"}
fixture("UX01 UX02 UX03 UX07 UX08 UX09 plain CMake, parent and root, cancel, reveal","plain",function(h)
    h.tree()
    key("a") expect("> Source + Header") expect("Convert Project...") expect("Directory")
    key("<CR>") type_name("cancel") key("<Esc>")
    key("+") choose(2) type_name("cancel") key("<Esc>")
    assert(win()==vim.t.cpp_dock and not exists(h.src.."cancel.cpp"))
    file(h,1,"můj socket")
    assert(T.read(h.src.."můj socket.cpp"):find('#include "můj socket.hpp"',1,true))
    select_row("můj socket.hpp")
    file(h,2,"source")
    file(h,3,"single")
    assert(not exists(h.src.."source.hpp") and not exists(h.src.."single.cpp"))
    select_row("keys") key("a") choose(3) type_name("top") submit()
    assert(exists(h.root.."/top.hpp") and not exists(h.meta) and h.calls()==0)
    assert(#api.nvim_tabpage_list_wins(0)==2)
    select_row("keys") key("r") select_row("můj socket.cpp")
end)

for _,mode in ipairs({"make","glob"}) do
    fixture("UX04 UX08 inherited and user presets, preserved cache and index "..mode,mode,function(h)
        h.configure()
        assert(T.system({"git","init","-q"},{cwd=h.root}):wait().code==0)
        assert(T.system({"git","add","CMakeLists.txt","src"},{cwd=h.root}):wait().code==0)
        local check=h.verify(vim.list_extend(vim.deepcopy(original),{"build/linux-debug/CMakeCache.txt",".git/index"}))
        local calls=h.calls()
        h.tree()
        file(h,1,"wire")
        check()
        assert(not exists(h.meta) and calls==h.calls())
        if mode=="glob" then
            api.nvim_set_current_win(h.editor)
            h.configure()
            assert(T.read(h.root.."/build/linux-debug/build.ninja"):find("wire.cpp",1,true))
        end
    end)
end

local function review(h)
    h.tree()
    key("a") choose(5) expect("Enable IDE project metadata")
    next_button() expect("Build configuration") expect("linux-debug")
end
fixture("AD01 AD02 AD03 UX05 OWN04 convert, return, preserve sources, open declaration","convert",function(h)
    local check=h.verify(original)
    review(h)
    key("<Esc>") key("<Esc>") expect("keys/src/") key("<Esc>")
    assert(win()==vim.t.cpp_dock and h.calls()==0 and not exists(h.meta))
    key("+") choose(5) next_button() next_button() h.wait()
    expect("IDE project metadata enabled") expect("externally managed")
    assert(require("core.project.baseline").inspect(h.root).base)
    key("<CR>") expect("Review CMake Targets") assert(not body():find("Convert Project"))
    key("<Esc>")
    local after=h.verify({".project.json","build/linux-debug/CMakeCache.txt"})
    file(h,1,"after")
    after() check()
    key("a") choose(5) expect("External CMake") expect("Open CMake declaration")
    key("<Tab>") key("<CR>")
    assert(win()==h.editor and api.nvim_buf_get_name(0)==h.root.."/CMakeLists.txt" and api.nvim_win_get_cursor(0)[1]==3)
end)
fixture("AD04 configure failure shows diagnostics and returns to creation","failure",function(h)
    review(h) next_button() h.wait()
    expect("No IDE metadata was committed") expect("Choose another configuration")
    choose(2) expect("fixture_failure") key("<Esc>")
    key("<CR>") expect("Source + Header") key("<Esc>")
    assert(not exists(h.meta))
    file(h,1,"safe")
end)
fixture("AD04 postcommit failure retains metadata and offers synchronization","post",function(h)
    local B=require("core.project.baseline")
    local publish=B.publish
    h.mock(B,"publish",function(...) publish(...) error("fixture postcommit") end)
    review(h) next_button() h.wait()
    expect("IDE metadata committed") expect("Review synchronization")
    assert(exists(h.meta))
end)
fixture("AD05 stale destination refuses publication","stale",function(h)
    review(h)
    api.nvim_win_set_cursor(vim.t.cpp_dock,{1,0})
    next_button() h.wait()
    expect("Selected project item changed")
    assert(h.calls()==0 and not exists(h.meta))
end)

for _,modified in ipairs({false,true}) do
    T.group("UX06 UX07 input, permissions, symlink, racing second member, edited first="..tostring(modified),function(dir,mock)
        local F=require("core.project.tree_files")
        local J=require("core.project.journal")
        local root=dir.."/keys"
        local parent=root.."/src"
        vim.fn.mkdir(parent,"p")
        local c={dir="src",parent=parent,root=root,ctx={},parentID=F.parent(root,parent)}
        function c.check() assert(F.parent(root,parent)==c.parentID) end
        for _,name in ipairs({"",".git","build","../escape","/tmp","c:\\x","a\0b","a\n","a.cpp","a.hpp.hpp","CMakeLists.txt"}) do
            assert(not pcall(F.plan,c,"pair",name),name)
        end
        assert(uv.fs_symlink(dir,root.."/out"))
        assert(not pcall(F.parent,root,root.."/out"))
        assert(uv.fs_chmod(parent,365))
        assert(not pcall(F.publish,c,"pair","locked"))
        assert(uv.fs_chmod(parent,493))
        assert(uv.fs_symlink(dir.."/missing",parent.."/link.hpp"))
        assert(not pcall(F.publish,c,"pair","link") and not exists(parent.."/link.cpp"))
        for _,ext in ipairs({"cpp","hpp"}) do
            T.write(parent.."/"..ext.."."..ext,"keep")
            assert(not pcall(F.publish,c,"pair",ext))
            assert(T.read(parent.."/"..ext.."."..ext)=="keep")
        end
        local written=J.written
        mock(J,"written",function(j,path)
            written(j,path)
            T.write(parent.."/race.hpp","theirs")
            if modified then T.write(path,"updated") end
        end)
        local ok,reason=pcall(F.publish,c,"pair","race")
        assert(not ok and T.read(parent.."/race.hpp")=="theirs")
        if modified then
            assert(reason:find("Incomplete rollback") and T.read(parent.."/race.cpp")=="updated" and J.pending(root),reason)
        else
            assert(not exists(parent.."/race.cpp") and not J.pending(root),reason)
        end
    end)
end

fixture("OWN03 OWN06 native files only and explicit verification retry","native",function(h)
    h.configure("gcc-debug")
    h.tree()
    local check=h.verify({".project.json","CMakeLists.txt","cmake/targets.cmake","build/gcc-debug/CMakeCache.txt"})
    key("a") choose(1) type_name("loose") expect("Create & Register")
    key("<Down>") expect("(*) Create files only") key("<Tab>") next_button()
    check()
    assert(exists(h.src.."loose.hpp") and win()==h.editor)
    assert(vim.fn.delete(h.root.."/build/gcc-debug","rf")==0)
    select_row("src") key("r") select_row("src")
    key("a") choose(1) type_name("recover") expect("Verify and register")
    key("<Down>") key("<Tab>") next_button()
    expect("Configure & Retry") expect("src/recover.hpp")
    assert(not exists(h.src.."recover.cpp"))
    key("<Right>") key("<CR>") h.wait()
    assert(exists(h.src.."recover.hpp") and T.read(h.meta):find("src/recover.cpp",1,true),body())
end)

fixture("OWN01 OWN02 OWN05 reviewed extension, separate approval, mixed selection and registration","mixed",function(h)
    local A=require("core.project.adoption")
    local O=require("core.project.ownership")
    h.configure("gcc-debug")
    h.tree()
    key("+") expect("Review CMake Targets") choose(6)
    expect("Review adding a managed target") key("<Esc>") key("<Esc>")
    api.nvim_set_current_win(h.editor)
    local cmake=h.root.."/CMakeLists.txt"
    local original=T.read(cmake)
    local p,why=A.prepare(h.root,"gcc-debug",{mode="extension",target="Mine"})
    assert(p,why)
    assert(p.append:find("ide-extension",1,true) and T.read(cmake)==original and not exists(h.meta))
    local status
    A.decide(p,true,function(s) status=s end)
    h.wait()
    assert(status=="committed_review_required",status)
    local x=assert(O.request())
    assert(x.eligible and not x.approved)
    assert(O.decide(x,"approve"))
    vim.cmd("checktime")
    select_row("src") key("r") select_row("src")
    key("a") choose(1) type_name("wire")
    expect("(*) Create files only")
    key("<Down>") key("<CR>") expect("IDE managed") expect("External CMake")
    key("<Down>") key("<CR>") expect("External CMake")
    key("<Up>") key("<CR>") expect("Registration: Mine")
    assert(not exists(h.src.."wire.cpp"))
    key("<Tab>") next_button() h.wait()
    assert(exists(h.src.."wire.cpp") and T.read(h.meta):find("src/wire.hpp",1,true))
    assert(T.read(cmake)==original..p.append)
    local v=require("core.project.navigation_model").prepare(true)
    local f=v.files[h.src.."wire.cpp"]
    assert(f and f.observed.Mine and f.declared.Mine and not f.observed.keys)
end)

fixture("UX08 virtual target and ProjectAdd command use verified local destination","convert",function(h)
    h.configure()
    h.tree()
    select_row("Executables")
    api.nvim_win_set_cursor(0,{api.nvim_win_get_cursor(0)[1]+1,0})
    assert(api.nvim_get_current_line():find("keys",1,true))
    key("+") choose(2) type_name("root_unit")
    expect("+ root_unit.cpp")
    submit()
    assert(exists(h.root.."/root_unit.cpp") and win()==h.editor)
    require("core.project").setup()
    vim.cmd.edit(h.src.."main.cpp")
    vim.cmd.ProjectAdd()
    expect("keys/src/") choose(3) type_name("extra") submit()
    assert(exists(h.src.."extra.hpp") and not exists(h.meta))
end)
fixture("AD04 invalid preset configuration leaves normal file creation available","plain",function(h)
    T.write(h.root.."/CMakePresets.json","{invalid")
    h.tree()
    key("a") choose(5) next_button()
    expect("View preset errors")
    key("<Esc>") expect("Enable IDE project metadata")
    key("<Esc>") key("<Esc>")
    file(h,3,"ordinary")
    assert(not exists(h.meta) and T.read(h.root.."/CMakePresets.json")=="{invalid")
end)
fixture("AD04 precommit refusal and no metadata overwrite","convert",function(h)
    local B=require("core.project.baseline")
    h.mock(B,"publish",function() error("fixture precommit") end)
    review(h) next_button() h.wait()
    expect("No IDE metadata was committed") expect("fixture precommit")
    assert(not exists(h.meta))
end)
T.finish(14)
