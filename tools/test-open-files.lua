-- Executed in an isolated Neovim and disposable directory by test-ide.sh.
local T=dofile("tools/test-env.lua")
local a=vim.api
local root=assert(vim.uv.fs_mkdtemp(vim.env.TMPDIR.."/docs-XXXXXX"))
vim.cmd.cd(root)
vim.o.columns=132
vim.o.lines=38
vim.o.hidden=true
require("core.execution").track_saves()
local F=require("core.files")
local bar=require("core.filebar")
local A=require("core.file_actions")
local function pass(s) print("PASS "..s) end
local function wait()
    vim.wait(15)
    F.flush()
end
local function press(k)
    local cb=assert(vim.fn.maparg(k,"n",false,true).callback,k)
    cb()
    wait()
    return cb
end
local function has(s)
    local text=table.concat(a.nvim_buf_get_lines(0,0,-1,false),"\n")
    assert(text:find(s,1,true),text)
end
local function title(s) assert(vim.b.cpp_help_title==s,tostring(vim.b.cpp_help_title)) end
local function head(w)
    w=w or a.nvim_get_current_win()
    return a.nvim_eval_statusline(vim.wo[w].winbar,{use_winbar=true,winid=w,maxwidth=a.nvim_win_get_width(w)}).str
end
local function create(s)
    T.write(root.."/"..s,"abc\n")
    local b=vim.fn.bufadd(root.."/"..s)
    vim.bo[b].buflisted=true
    return b
end
local function dirty(b,s)
    vim.fn.bufload(b)
    a.nvim_buf_set_lines(b,0,-1,false,{s or "dirty"})
    wait()
end
local function open()
    vim.cmd.NvimCppOpenFiles()
    wait()
    title("Open Files")
end
local esc,enter,tab,del="<Esc>","<CR>","<Tab>","<Del>"
local src=a.nvim_get_current_win()
local path=vim.fn.stdpath("config").."/manifest.json"
assert(not bar.metadata().commit and bar.metadata().version=="Development build")
for _,version in ipairs({"2.3.4","4.1.0-rc.2","3.1.0+bbbbbbbbbbbb","4.3.1+aaaaaaaaaaaa","malformed"}) do
    local commit=("b"):rep(40)
    T.write(path,version=="malformed" and "!" or vim.json.encode({schema=1,version=version,commit=commit}))
    local info=dofile(package.searchpath("core.filebar",package.path)).metadata()
    if version=="malformed" or version:find("aaa") then assert(not info.commit)
    else assert(info.commit==commit and info.version=="v"..version:gsub("%+.*","")) end
end
assert(not bar.metadata().commit)
pass("AB-01 version, private suffix, commit mismatch, cache, absent and malformed metadata")

vim.keymap.set("n","<F2>","<Nop>")
F.setup()
assert(vim.fn.maparg("<F2>","n")=="<Nop>" and vim.fn.maparg("<F14>","n"):find("OpenFiles"))
vim.keymap.del("n","<F2>")
F.setup()
F.setup()
wait()
assert(vim.fn.maparg("<C-f>","n")=="" and vim.fn.maparg("<F2>","i")=="")
assert(#F.list==0 and head():find("No open files"))
open()
has("No open files")
press(enter) press(del) press(esc)
local calls=0
local original=vim.ui.open
vim.ui.open=function(url)
    assert(url=="https://github.com/mipko/nvim_cpp")
    calls=calls+1
end
vim.cmd.NvimCppAbout()
title("About")
has("Neovim C++ IDE") has("Development build") has("MIT")
press("<S-Tab>") assert(calls==0)
press(enter) assert(calls==1)
press(esc)
vim.ui.open=original
assert(a.nvim_get_current_win()==src)
pass("AB-02..05 OF-01 empty state, shortcut conflict, guarded opener, focus and no Ctrl-F override")

local first=create("src/main.cpp")
a.nvim_set_current_buf(first)
wait()
assert(head():find("main.cpp",1,true) and not head():find("+",1,true))
local second=create("tests/main.cpp")
local odd=create("新é%{g:x}\t .hpp")
wait()
assert(#F.list==3 and head():find("tests") and head():find("src") and head():find("%{g:x}",1,true))
assert(not a.nvim_buf_is_loaded(second))
local stale=tonumber(vim.wo.winbar:match("%%(%d+)@[^@]+@[^@]*main.cpp"))
a.nvim_buf_set_name(first,root.."/src/new.cpp")
wait()
assert(head():find("new.cpp",1,true))
a.nvim_set_current_buf(second)
wait()
CppFileClick(stale,1,"l")
assert(a.nvim_get_current_buf()==second)
for _,ft in ipairs({"oil","help","cpp_project","dapui_watches","cpp_build","TelescopePrompt","qf"}) do
    local b=a.nvim_create_buf(true,false)
    a.nvim_buf_set_name(b,root.."/"..ft)
    vim.bo[b].filetype=ft
end
wait()
assert(#F.list==3,#F.list)
pass("TAB-01..03 TAB-06 TAB-07 exact names, duplicates, unloaded files, roles, rename and inert stale click")

vim.cmd.vsplit()
local other=a.nvim_get_current_win()
a.nvim_win_set_buf(other,odd)
wait()
assert(vim.wo[other].winbar:find("CppFileClick") and not vim.wo[src].winbar:find("CppFileClick"))
open()
press("k") press(enter)
assert(a.nvim_get_current_win()==src and a.nvim_get_current_buf()==second)
assert(#a.nvim_tabpage_list_wins(0)==2)
local C=require("core.cmake")
local ready=C.navigation_ready
C.navigation_ready=function() return false,"A debug session is active." end
open() press("k") press(enter) title("Open Files") has("debug session")
press(esc)
assert(a.nvim_get_current_buf()==second)
C.navigation_ready=ready
a.nvim_win_set_buf(other,second)
wait()
open() press(del)
assert(not a.nvim_buf_is_valid(second) and a.nvim_win_get_buf(src)==odd and a.nvim_win_get_buf(other)==odd)
press(esc)
assert(#a.nvim_tabpage_list_wins(0)==2 and T.read(root.."/tests/main.cpp")=="abc\n")
a.nvim_win_close(other,false)
pass("TAB-08 TAB-10 OF-05..06 visible split focus, busy refusal, two-view rebind, stable fallback")

dirty(odd)
assert(F.by[odd].dirty)
open()
press(del) title("Unsaved changes") press(enter) title("Open Files")
assert(vim.bo[odd].modified)
press(del) press(tab)
dirty(odd,"new revision")
press(enter)
assert(vim.bo[odd].modified and a.nvim_buf_get_lines(odd,0,1,false)[1]=="new revision")
local disk=a.nvim_buf_get_name(odd)
press(del) press(tab) press(enter)
assert(not a.nvim_buf_is_valid(odd) and T.read(disk)=="abc\n")
press(esc)
assert(a.nvim_get_current_buf()==first)
pass("TAB-09 OF-07 OF-09 safe Cancel, changedtick race, explicit Discard without disk changes")

local save=create("save.h")
dirty(save)
local file=a.nvim_buf_get_name(save)
open() press("<End>")
vim.bo[save].readonly=true
press(del) press("<S-Tab>") press(enter)
assert(vim.bo[save].modified and T.read(file)=="abc\n")
vim.bo[save].readonly=false
a.nvim_create_autocmd("BufWritePost",{buffer=save,once=true,callback=function()
    a.nvim_buf_set_lines(save,0,-1,false,{"hook"})
end})
press(del) press("<S-Tab>") press(enter)
assert(vim.bo[save].modified and T.read(file)=="dirty\n")
press("<C-s>")
assert(not vim.bo[save].modified and T.read(file)=="hook\n")
dirty(save,"next")
T.write(file,"external update\n")
press(del) press("<S-Tab>") press(enter)
assert(vim.bo[save].modified and T.read(file)=="external update\n")
press(del) press(tab) press(enter)
press(esc)
local unnamed=a.nvim_create_buf(true,false)
dirty(unnamed)
local item=assert(F.by[unnamed])
assert(not pcall(A.save,item,A.ticket(item),file))
assert(a.nvim_buf_get_name(unnamed)=="")
local saved=A.save(item,A.ticket(item),root.."/new name.cpp")
assert(not saved.dirty and T.read(saved.name)=="dirty\n")
dirty(unnamed,"again")
open() press("<End>") press(del) press("<S-Tab>") press(enter)
assert(not a.nvim_buf_is_valid(unnamed) and T.read(saved.name)=="again\n")
press(del)
has("No open files")
press(esc)
assert(#F.list==0 and head():find("No open files"))
pass("OF-06..09 readonly, post-write edit, conflict, exact hidden save, unnamed collision, Save As, Save and Close, last file")

local times={}
for _,count in ipairs({1,10,100,500,1000}) do
    local begin=vim.uv.hrtime()
    for i=#F.list+1,count do
        local b=vim.fn.bufadd(root.."/view-"..i.."/sample.hpp")
        vim.bo[b].buflisted=true
    end
    wait()
    assert(#F.list==count)
    a.nvim_set_current_buf(F.list[count].buf)
    wait()
    for _,n in ipairs({132,80,58,210,12,5,1}) do
        local shown,hidden,active=0,0,false
        local raw=bar.render(F,F.list[count],n,function(v,s)
            if type(v)=="table" then shown=shown+1 active=active or v==F.list[count]
            elseif v=="OpenFiles" then hidden=tonumber(s:match("%+(%d+)")) end
            return s
        end)
        if n>=12 then
            assert(active and shown+hidden==count,raw)
            local rendered=a.nvim_eval_statusline(raw,{use_winbar=true,maxwidth=n}).str
            assert(vim.fn.strdisplaywidth(rendered)<=n and rendered:sub(1,1)~="<",rendered)
        end
    end
    open() press("<End>") has("view-"..count.."/")
    press("<Home>") has("view-1/")
    press("<PageDown>") press("<PageUp>") press(esc)
    times[count]=(vim.uv.hrtime()-begin)/1e6
end
local b=a.nvim_get_current_buf()
dirty(b)
local function forbidden() error("hot path scan or I/O") end
local restore={}
for obj,keys in pairs({[a]={"nvim_list_bufs"},[vim.uv]={"fs_stat","fs_lstat","fs_open","fs_realpath","spawn","new_timer"},
    [io]={"open"},[bar]={"render","refresh"}}) do
    for _,k in ipairs(keys) do
        local orig=obj[k]
        restore[#restore+1]=function() obj[k]=orig end
        obj[k]=forbidden
    end
end
local rev=F.revision
for _=1,1000 do
    vim.cmd.redrawstatus()
    a.nvim_eval_statusline(vim.wo.winbar,{use_winbar=true})
    assert(bar.metadata().version=="Development build")
end
for _,fn in ipairs(restore) do fn() end
assert(F.revision==rev)
for _,v in ipairs(F.list) do a.nvim_buf_delete(v.buf,{force=v.buf==b}) end
wait()
assert(#F.list==0 and next(F.by)==nil)
pass("TAB-04..05 TAB-12 OF-02 OF-10 PERF-02 sizes, exact viewport, navigation, redraw purity and cleanup")
local one=create("sessions/alpha.txt")
local two=create("sessions/beta.txt")
a.nvim_set_current_buf(one)
wait()
vim.o.sessionoptions="buffers,curdir"
vim.cmd("mksession docs.vim")
a.nvim_buf_delete(two,{})
wait()
assert(#F.list==1)
vim.cmd("source docs.vim")
wait()
assert(#F.list==2 and head():find("alpha.txt",1,true) and head():find("beta.txt",1,true))
local before=#a.nvim_get_autocmds({event="VimResized"})
for _=1,10 do
    open()
    local win=a.nvim_get_current_win()
    vim.cmd.NvimCppOpenFiles()
    assert(win==a.nvim_get_current_win())
    press(esc)
end
assert(#a.nvim_get_autocmds({event="VimResized"})==before)
pass("TAB-11 OF-01 OF-09 native session restore, single modal and resize cleanup")
vim.fn.delete(root,"rf")
