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
local function fixture(label,managed,test)
    T.group(label,function(dir,mock,trace)
        local function run(args,opt,cb)
            assert(args[1]=="cmake" or args[1]=="git",vim.inspect(args))
            return T.system(args,opt,cb)
        end
        mock(vim,"system",run)
        vim.cmd("silent! only!")
        vim.t.cpp_open_root=nil
        vim.t.cpp_dock=nil
        local root=dir.."/demo"
        local C=require("core.cmake")
        local V=require("core.project.navigation_model")
        local manager=require("core.project")
        local E=require("core.execution")
        E.track_saves()
        local workspace=require("core.workspace")
        workspace.setup()
        local function wait()
            assert(vim.wait(30000,function() return not C.project_context().busy end))
            vim.wait(80)
            local p=C.project_context()
            assert(p.ready and p.observation_storage=="recorded",vim.inspect(p))
            return p
        end
        if managed then
            local model=require("core.project.model").new({name="demo",compiler="gcc"})
            local files,dirs=require("core.project.generator").plan(model)
            assert(require("core.project.transactions").create(root,files,dirs))
        else
            T.write(root.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Example LANGUAGES CXX)\n")
        end
        vim.fn.mkdir(root.."/src","p")
        vim.cmd.cd(root)
        vim.cmd.edit(root.."/CMakeLists.txt")
        if managed then
            C.refresh_project(root,"gcc-debug",nil,nil,function(status,why) assert(status=="completed",tostring(why)) end)
            wait()
        end
        workspace.pin(root)
        local editor=win()
        assert(vim.t.cpp_dock)
        local initial=T.read(root.."/CMakeLists.txt")
        local function check()
            test(root,wait,trace,editor,mock)
            assert(T.read(root.."/CMakeLists.txt")==initial)
        end
        local ok,reason=xpcall(check,debug.traceback)
        vim.cmd.stopinsert()
        for _,w in ipairs(api.nvim_tabpage_list_wins(0)) do
            if api.nvim_win_get_config(w).relative~="" then pcall(api.nvim_win_close,w,true) end
        end
        if api.nvim_win_is_valid(editor) then api.nvim_set_current_win(editor) end
        vim.cmd("silent! only!")
        vim.t.cpp_dock=nil
        vim.t.cpp_open_root=nil
        assert(ok,reason)
    end)
end

fixture("DIR01 DIR02 DIR05 DIR06 contextual directory, nested and file parent, focus",false,function(root)
    select_row("demo")
    key("d") type_name("my ü dir") expect("New directory: my ü dir/")
    assert(not uv.fs_stat(root.."/my ü dir"))
    submit()
    assert(uv.fs_stat(root.."/my ü dir").type=="directory")
    assert(api.nvim_get_current_line():find("my ü dir",1,true))
    key("d") type_name("inside") submit()
    assert(uv.fs_stat(root.."/my ü dir/inside"))
    T.write(root.."/src/other.cpp","// existing")
    key("r") select_row("other.cpp") key("d") type_name("nested") submit()
    assert(uv.fs_stat(root.."/src/nested"))
    key("r") expect("nested")
    key("d") type_name("cancel") key("<Esc>")
    assert(not uv.fs_stat(root.."/src/nested/cancel"))
end)
fixture("DIR03 DIR04 reject duplicates, traversal, parent swap, permission failure",false,function(root,_,trace,_,mock)
    for _,s in ipairs({"",".","..","../out","/abs","C:\\aaa","src","a/b"}) do
        select_row("demo") key("d") type_name(s) expect("!")
        submit() assert(win()==vim.t.cpp_dock)
    end
    select_row("src") key("d") type_name("unsafe")
    local outside=vim.fs.dirname(root).."/outside"
    vim.fn.mkdir(outside)
    assert(uv.fs_rename(root.."/src",root.."/old"))
    assert(uv.fs_symlink(outside,root.."/src"))
    submit()
    assert(not uv.fs_stat(outside.."/unsafe"))
    key("r") select_row("old")
    assert(uv.fs_chmod(root.."/old",320))
    key("d") assert(win()==vim.t.cpp_dock and not uv.fs_stat(root.."/old/unsafe"))
    assert(uv.fs_chmod(root.."/old",448))
end)

fixture("HELP01 HELP02 HELP03 HELP05 HELP06 HELP07 tree, source, modal, nested toggle and compact scroll",false,function(root,_,_,editor)
    assert(vim.fn.maparg("?","n")=="" and vim.fn.maparg("d","n")=="")
    key("<F1>") expect("Search backward") key("<F1>") assert(win()==editor)
    select_row("src")
    local w=win()
    local pos=api.nvim_win_get_cursor(w)
    expect("a Add  d New dir") expect("Del Remove  ? Help")
    for _,k in ipairs({"d","a","+","<Del>","D","/","?","r","x","h","l","q"}) do
        local m=vim.fn.maparg(k,"n",false,true)
        assert(m.buffer==1 and m.desc,k)
    end
    for _,size in ipairs({148,100,80,58}) do
        vim.o.columns=size vim.o.lines=size==58 and 18 or 42
        local layout=vim.fn.winlayout()
        key("?") expect("Project management")
        if size==58 then expect("More") key("<PageDown>") expect("Context help") end
        key("<C-q>") assert(w==win() and vim.deep_equal(api.nvim_win_get_cursor(w),pos))
        assert(vim.deep_equal(layout,vim.fn.winlayout()))
    end
    vim.o.columns=132 vim.o.lines=42
    key("a") local parent=win()
    expect("> Source + Header") expect("Convert Project...") assert(not body():find("[Unavailable]",1,true))
    key("<F1>") expect("Dialog navigation") key("q")
    assert(win()==parent) key("<Esc>") assert(win()==w)
end)

local function add(i,name)
    select_row("src") key(i==1 and "a" or "+") expect("demo/src/")
    for _=2,i do key("j") end
    key("<CR>") type_name(name)
end

fixture("ADD01 ADD02 ADD03 ADD06 pair, source, header and registration preserve bytes",true,function(root,wait,trace,editor)
    for i,n in ipairs({"alpha","beta.cpp","gamma.hpp","delta.hh"}) do
        if i==4 then T.write(root.."/src/delta.hh","// untouched") end
        add(i,n) submit() wait()
        assert(win()==editor and api.nvim_buf_get_name(0)==root.."/src/"..(i==1 and "alpha.cpp" or n),body())
    end
    assert(T.read(root.."/src/delta.hh")=="// untouched")
    local saved=T.read(root.."/.project.json")
    for _,n in ipairs({"alpha.hpp","alpha.cpp","beta.cpp","gamma.hpp","delta.hh"}) do assert(saved:find(n,1,true),n) end
    add(1,"alpha") expect("!") submit()
    assert(T.read(root.."/.project.json")==saved)
end)
fixture("DEL03 DEL04 DEL06 DEL07 DEL08 DEL09 exact external impact, cancellation, link and changed inventory",false,function(root)
    local path=root.."/src/dir"
    T.write(path.."/abc.txt","original")
    T.write(path.."/sub/a.cpp","// file")
    select_row("src") key("r") select_row("dir") key("<Del>")
    expect("Unavailable") key("<Esc>") assert(uv.fs_stat(path))
    key("<Del>") key("<Tab>") key("<CR>") expect("recursive deletion") expect("> Cancel")
    key("<CR>") assert(uv.fs_stat(path))
    key("<Del>") key("<Tab>") key("<CR>") key("<S-Tab>") key("<CR>") expect("sub/a.cpp") key("q")
    T.write(path.."/late.txt","late")
    key("<Tab>") key("<Tab>") key("<CR>")
    assert(T.read(path.."/late.txt")=="late")
    key("<Del>") key("<Tab>") key("<CR>") key("<Tab>") key("<CR>")
    expect("Verified recovery") assert(not uv.fs_stat(path))
    key("q") select_row("CMakeLists") key("<Del>") expect("Protected") key("q")
    uv.fs_symlink(root.."/CMakeLists.txt",root.."/src/link")
    select_row("src") key("<Del>") expect("Cannot safely remove") key("q")
end)
fixture("DEL01 DEL03 DEL05 DEL10 native detach, recoverable deletion, refresh and build",true,function(root,wait,trace,editor)
    add(1,"alpha") submit() wait()
    local path=root.."/src/alpha.cpp"
    local bytes=T.read(path)
    local b=api.nvim_get_current_buf()
    api.nvim_buf_set_lines(b,0,0,false,{"// keep unsaved"})
    select_row("alpha.cpp") key("<Del>") expect("Remove from project") key("<CR>") key("<CR>") wait()
    assert(T.read(path)==bytes and vim.bo[b].modified)
    assert(not T.read(root.."/.project.json"):find("alpha.cpp",1,true))
    select_row("alpha.cpp") key("<Del>") key("<Tab>") key("<CR>") expect("Save & Review")
    key("<CR>") assert(vim.bo[b].modified and T.read(path)==bytes)
    key("<Del>") key("<Tab>") key("<CR>") key("<Tab>") key("<CR>")
    expect("Review impact") assert(uv.fs_stat(path) and T.read(path):find("keep unsaved",1,true))
    key("<Tab>") key("<CR>") expect("> Cancel") key("<Tab>") key("<CR>") expect("Verified recovery")
    key("q") assert(not uv.fs_stat(path) and not api.nvim_buf_is_loaded(b))
    select_row("alpha.hpp") key("<Del>") key("j") key("<CR>") key("<CR>")
    expect("Physical file deletion") key("<Tab>") key("<CR>")
    local p=wait()
    assert(not uv.fs_stat(root.."/src/alpha.hpp") and not T.read(root.."/.project.json"):find("alpha.hpp",1,true))
    local build=T.system({"cmake","--build",p.dir},{cwd=root,text=true}):wait(30000)
    assert(build.code==0,build.stderr)
end)

fixture("ADD04 ADD05 DEL02 targets, chooser search, explicit shared membership and scoped removal",true,function(root,wait,trace)
    for i,name in ipairs({"network","sharedlib","tool"}) do
        add(i+5,name) submit() wait()
        assert(T.read(root.."/.project.json"):find(name,1,true))
    end
    local function choose(q)
        key("<Tab>") key("<CR>") expect("network")
        key("/") type_name(q)
        assert(not vim.w.cpp_editor_parent)
    end
    add(1,"sock")
    key("<Tab>") key("<CR>") expect("network") key("<Esc>")
    expect("Choose a target")
    key("<S-Tab>") choose("demo")
    assert(not uv.fs_lstat(root.."/src/sock.cpp"))
    expect("demo (executable)") key("<Tab>") key("<Tab>") key("<CR>") wait()
    local file=root.."/src/sock.cpp"
    local bytes=T.read(file)
    add(4,"sock.cpp") choose("network")
    expect("network (static)") key("<Tab>") key("<Tab>") key("<CR>") wait()
    local V=require("core.project.navigation_model")
    local f=V.prepare(true).files[file]
    assert(f.observed.demo and f.observed.network)
    select_row("sock.cpp") key("<Del>") expect("demo, network") key("<CR>") key("<CR>") wait()
    assert(not V.prepare(true).files[file] and T.read(file)==bytes)
    select_row("network [static]") key("<Del>") expect("Keep  src/network.cpp")
    key("<Tab>") key("<CR>") wait()
    assert(uv.fs_lstat(root.."/src/network.cpp") and not T.read(root.."/.project.json"):find('"network"'))
    local main=T.read(root.."/.project.json")
    add(9,"nested") submit()
    assert(uv.fs_lstat(root.."/src/nested/CMakeLists.txt") and main==T.read(root.."/.project.json"))
end)
fixture("DEL05 DEL07 DEL09 metadata, failed save, final move failure and journal rollback",true,function(root,wait,trace,editor,mock)
    add(1,"stable") submit() wait()
    local file=root.."/src/stable.cpp"
    local model=T.read(root.."/.project.json")
    local fragment=T.read(root.."/cmake/targets.cmake")
    local bytes=T.read(file)
    local b=api.nvim_get_current_buf()
    api.nvim_buf_set_lines(b,0,0,false,{"// pending"})
    vim.bo[b].readonly=true
    local function review()
        select_row("stable.cpp") key("<Del>") key("j") key("<CR>") key("<CR>")
    end
    review() expect("Save & Review") key("<Tab>") key("<CR>")
    assert(vim.bo[b].modified and T.read(file)==bytes)
    vim.bo[b].readonly=false
    api.nvim_set_current_win(editor)
    vim.cmd("silent write")
    local mb=vim.fn.bufadd(root.."/.project.json")
    vim.fn.bufload(mb)
    api.nvim_buf_set_lines(mb,0,0,false,{" "})
    review() key("<Tab>") key("<CR>")
    assert(vim.bo[mb].modified and T.read(root.."/.project.json")==model)
    api.nvim_buf_delete(mb,{force=true}) -- isolated test edit
    local F=require("core.project.tree_files")
    local moved=false
    mock(F,"move",function() moved=true error("injected rename failure") end)
    review() key("<Tab>") key("<CR>")
    assert(moved and uv.fs_lstat(file) and T.read(root.."/.project.json")==model
        and T.read(root.."/cmake/targets.cmake")==fragment and not require("core.project.journal").pending(root))
end)
fixture("DEL06 DEL09 registered nested subtree and no-replace recovery after late failure",true,function(root,wait,trace,_,mock)
    add(1,"keep") submit() wait()
    local J=require("core.project.journal")
    local real=J.commit
    local model=T.read(root.."/.project.json")
    local rejected
    mock(J,"commit",function(j,...)
        if j.displaced and not rejected then
            rejected=j.displaced.destination
            assert(uv.fs_lstat(rejected) and not uv.fs_lstat(root.."/src"))
            error("cannot publish receipt")
        end
        return real(j,...)
    end)
    local function remove()
        select_row("src") key("<Del>") key("<Tab>") key("<CR>")
        expect("Registered managed files    2")
        key("<Tab>") key("<CR>")
    end
    remove()
    assert(rejected and not uv.fs_lstat(rejected) and uv.fs_lstat(root.."/src/keep.cpp") and T.read(root.."/.project.json")==model)
    require("core.cmake").refresh_project(root,"gcc-debug",nil,nil,function(status,why) assert(status=="completed",tostring(why)) end)
    wait()
    key("r")
    remove() wait()
    assert(not uv.fs_lstat(root.."/src") and not T.read(root.."/.project.json"):find("keep.cpp",1,true))
end)
fixture("HELP04 runtime navigation, debug actions and no job or insert help overrides",false,function(root,_,_,editor)
    local context=require("core.context")
    for _,ft in ipairs({"cpp_build","cpp_runtime","dap-repl","dapui_watches","dapui_memory","dapui_scopes","dapui_stacks","dapui_breakpoints","qf"}) do
        local b=api.nvim_create_buf(false,true)
        vim.bo[b].filetype=ft
        local w=api.nvim_open_win(b,true,{split="below",win=editor})
        local name=context.describe()
        assert(name~=ft)
        assert(vim.fn.maparg("<F1>","t")=="" and vim.fn.maparg("?","t")=="" and vim.fn.maparg("?","i")=="")
        for _,k in ipairs({"?","<F1>"}) do
            key(k) assert(win()~=w) key("<F1>") assert(win()==w)
        end
        api.nvim_win_close(w,true)
    end
end)
fixture("DEL08 observed external glob and tracked file show impact without rewriting input or index",false,function(root,wait)
    local original=T.read(root.."/CMakeLists.txt")
    local cmake=original..'file(GLOB SOURCES "src/*.cpp")\nadd_library(widget STATIC ${SOURCES})\n'
    T.write(root.."/CMakeLists.txt",cmake)
    T.write(root.."/CMakePresets.json",vim.json.encode({version=6,configurePresets={{name="check",generator="Ninja",binaryDir="${sourceDir}/build/check"}}}))
    T.write(root.."/src/widget.cpp","int widget(){return 7;}\n")
    local function git(...)
        local p=T.system({"git",...},{cwd=root}):wait(3000)
        assert(p.code==0,p.stderr)
    end
    git("init","--quiet")
    git("add","src/widget.cpp")
    local index=T.read(root.."/.git/index")
    require("core.cmake").refresh_project(root,"check",nil,nil,function(status,why) assert(status=="completed",tostring(why)) end)
    wait()
    select_row("src") key("r") select_row("widget.cpp") key("<Del>")
    expect("Affected targets: widget") expect("External CMake") expect("Unavailable")
    key("<Tab>") key("<CR>") expect("Git tracked: 1") expect("Builds may break")
    key("<CR>")
    assert(T.read(root.."/CMakeLists.txt")==cmake and T.read(root.."/.git/index")==index and uv.fs_stat(root.."/src/widget.cpp"))
    T.write(root.."/CMakeLists.txt",original)
end)
fixture("HELP03 HELP04 filter dap-ui keys that have no renderer action in this panel",false,function()
    for _,ft in ipairs({"dapui_stacks","dapui_breakpoints"}) do
        local buf=api.nvim_create_buf(false,true)
        vim.bo[buf].filetype=ft
        api.nvim_set_current_buf(buf)
        for key,desc in pairs({o="open",t="toggle",d="remove",e="edit",r="repl",z="which-key-trigger"}) do
            vim.keymap.set("n",key,function() error("Help dispatched "..key) end,{buffer=buf,desc=desc})
        end
        key("<F1>")
        assert(not body():find("which%-key") and not body():find("repl") and not body():find("edit"))
        if ft=="dapui_stacks" then
            expect("Jump to selected frame") expect("Toggle subtle frames")
            assert(not body():find("Remove"))
        else
            expect("Go to breakpoint") expect("Enable or disable breakpoint") expect("Remove breakpoint")
        end
        key("<Esc>")
    end
end)
T.finish(12)
