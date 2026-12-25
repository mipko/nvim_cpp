-- Real Neovim typeahead in the isolated runner. The installed PTY test
-- additionally exercises Blink, terminal escape sequences and LLDB.
package.path=vim.uv.cwd().."/lua/?/init.lua;"..package.path
local T=dofile("tools/test-env.lua")
local api=vim.api
vim.o.columns=132
vim.o.lines=42
vim.o.showmode=false
vim.o.hidden=true
local function keys(s)
    api.nvim_feedkeys(vim.keycode(s),"xt",false)
end
local function body()
    return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
end
local function editor(dir)
    local file=dir.."/main.cpp"
    T.write(file,"// source\n")
    vim.cmd.edit(file)
    local c=require("core.context")
    c.setup()
    return c,api.nvim_get_current_buf(),file
end

T.group("Insert dispatch follows InsertLeave once with the typed source and cursor",function(dir)
    local native=vim.fn.maparg("<C-w>","i")
    local c,b,file=editor(dir)
    local events={}
    api.nvim_create_autocmd("InsertLeave",{buffer=b,callback=function()
        table.insert(events,"leave")
    end})
    for _,n in ipairs({4,5,6,7,8,9,10,11,12}) do
        local function action()
            table.insert(events,{n,vim.fn.mode(),api.nvim_get_current_buf(),api.nvim_win_get_cursor(0),api.nvim_get_current_line()})
        end
        c.function_key(n,action,"test")
        local k="<F"..n..">"
        assert(vim.fn.maparg(k,"n",false,true).callback==action)
        local line=vim.fn.line(".")+1
        local text="// typed "..n
        keys("o"..text..k)
        assert(vim.deep_equal(events,{"leave",{n,"n",b,{line,#text-1},text}}),vim.inspect(events))
        events={}
        keys(k)
        assert(#events==1 and events[1][1]==n)
        events={}
    end
    keys("A?<F1>")
    assert(body():find("Normal / Insert",1,true) and body():find("Search backward",1,true),body())
    keys("<Esc>")
    assert(api.nvim_get_current_buf()==b and vim.fn.mode()=="n" and vim.bo.modified)
    assert(api.nvim_get_current_line()=="// typed 12?" and T.read(file)=="// source\n")
    for _,k in ipairs({"<F2>","<F3>","?"}) do assert(vim.fn.maparg(k,"i")=="",k..vim.fn.maparg(k,"i")) end
    assert(vim.fn.maparg("<C-w>","i")==native)
end)

T.group("Insert completion cancels provisional text and preserves accepted text",function(dir)
    local c=editor(dir)
    local popup,calls=0,{}
    vim.o.completeopt="menuone"
    vim.opt.shortmess:append("c")
    vim.keymap.set("i","<C-g>",function()
        vim.fn.complete(1,{"counter","countdown"})
        if vim.fn.pumvisible()==1 and api.nvim_get_current_line()=="counter" then popup=popup+1 end
    end,{buffer=0})
    c.function_key(9,function()
        table.insert(calls,{vim.fn.mode(),vim.fn.pumvisible(),api.nvim_get_current_line(),vim.fn.line(".")})
    end,"Breakpoint")
    keys("ocou<C-g><F9>")
    keys("ocou<C-g><C-y><F9>")
    assert(popup==2 and vim.deep_equal(calls,{{"n",0,"cou",2},{"n",0,"counter",3}}),vim.inspect(calls))
end)

T.group("Insert bindings respect user mappings, panels, floats and changed origins",function(dir)
    local c,b=editor(dir)
    local calls=0
    local function action() calls=calls+1 end
    c.function_key(7,action,"Build")
    c.function_key(9,action,"Breakpoint")
    vim.keymap.set("i","<F9>","mine",{buffer=b})
    keys("A<F9><Esc>")
    assert(api.nvim_get_current_line()=="// sourcemine")
    local panel=api.nvim_create_buf(false,true)
    local w=api.nvim_open_win(panel,true,{relative="editor",width=32,height=2,row=1,col=1})
    vim.w.cpp_editor_parent=1
    vim.keymap.set("i","<F7>","field",{buffer=panel})
    keys("i?<F7><Esc>")
    assert(body()=="?field" and vim.fn.maparg("<F1>","i")=="")
    api.nvim_win_close(w,true)
    local other=api.nvim_create_buf(true,false)
    api.nvim_create_autocmd("InsertLeave",{buffer=b,once=true,callback=function()
        api.nvim_set_current_buf(other)
    end})
    keys("A!<F7>")
    assert(api.nvim_get_current_buf()==other and calls==0)
    assert(api.nvim_buf_get_lines(b,0,1,false)[1]=="// sourcemine!")
    for n=1,12 do assert(vim.fn.maparg("<F"..n..">","t")=="") end
end)

T.group("Insert F7 and F6 use Save All, cancel and reject a failed rebuild",function(dir,mock)
    require("core.execution").track_saves()
    local _,b,file=editor(dir)
    T.write(dir.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(sample LANGUAGES CXX)\nadd_executable(sample main.cpp)\n")
    T.write(dir.."/CMakePresets.json",T.presets("debug"))
    local builds,launches=0,0
    mock(vim,"system",function(args,opt,cb)
        assert(args[1]=="cmake")
        if args[2]=="--build" then builds=builds+1 end
        return T.system(args,opt,cb)
    end)
    mock(vim.fn,"jobstart",function() launches=launches+1 return -1 end)
    local c=require("core.cmake")
    c.setup()
    local function wait()
        assert(vim.wait(30000,function() return not c.project_context().busy end))
        assert(c.project_context().ready)
    end
    c.use_preset("debug") wait()
    keys("oint main(){return 0;}<F7>")
    assert(body():find("Save All") and builds==0)
    keys("<Esc>") wait()
    assert(api.nvim_get_current_buf()==b and vim.fn.mode()=="n" and vim.bo.modified)
    assert(builds==0 and T.read(file)=="// source\n")
    keys("A // saved<F7>")
    assert(body():find("Save All"))
    keys("<CR>") wait()
    local exe=dir.."/build/debug/sample"
    assert(vim.uv.fs_stat(exe),body())
    local bytes=T.read(exe)
    assert(builds==1 and T.read(file):find("// saved") and not vim.bo[b].modified)
    api.nvim_set_current_buf(b)
    -- Headless runs normally omit the failure dialog. Exercise its UI path.
    mock(api,"nvim_list_uis",function() return {{width=132,height=42}} end)
    mock(require("core.project.dialog"),"notify",vim.notify)
    keys("o#error insert_failure<F6>")
    assert(body():find("Save All") and builds==1)
    keys("<CR>") wait()
    assert(body():find("Build Failed") and body():find("previous executable"),body())
    assert(builds==2 and launches==0 and T.read(exe)==bytes)
    assert(T.read(file):find("insert_failure") and vim.inspect(vim.fn.getqflist()):find("insert_failure"))
    keys("<Esc>")
    assert(vim.fn.mode()=="n")
end)
T.finish(4)
