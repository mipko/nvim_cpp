-- Actual Neovim typeahead. The installed TUI exercises terminal decoding
-- and winbar mouse events separately.
local T=dofile("tools/test-env.lua")
local a=vim.api
local F=require("core.files")
local ctx=require("core.context")
local dir=assert(vim.uv.fs_mkdtemp(vim.env.TMPDIR.."/modes-XXXXXX"))
vim.cmd.cd(dir)
vim.o.showmode=false
vim.o.columns,vim.o.lines,vim.o.hidden=132,38,true
local function keys(s)
    a.nvim_feedkeys(vim.keycode(s),"xt",false)
    F.flush()
end
local function add(name)
    T.write(dir.."/"..name,"abc\n")
    local b=vim.fn.bufadd(dir.."/"..name)
    vim.bo[b].buflisted=true
    F.flush()
    return b
end
local function here(b) assert(a.nvim_get_current_buf()==b) end
local function text(b) return a.nvim_buf_get_lines(b,0,1,false)[1] end
local left,right="<M-Left>","<M-Right>"
local enters,leaves=0,0
a.nvim_create_autocmd("InsertEnter",{callback=function() enters=enters+1 end})
a.nvim_create_autocmd("InsertLeave",{callback=function() leaves=leaves+1 end})
vim.keymap.set("i",left,"<Nop>",{buffer=0})
vim.keymap.set("n","<C-Tab>","user")
F.setup()
ctx.setup()
ctx.setup()
F.flush()
assert(#F.list==0 and vim.fn.maparg(left,"i")=="<Nop>")
keys(right)
assert(#F.list==0)
local x=add("src/a.cpp")
vim.cmd.buffer(x)
for _,mode in ipairs({"n","i"}) do
    for _,key in ipairs({left,right}) do
        local m=vim.fn.maparg(key,mode,false,true)
        assert(m.buffer==1 and m.expr==1 and m.desc:find("Open File"))
    end
end
assert(vim.fn.maparg("<C-Tab>","n")=="user" and vim.fn.maparg("<C-S-Tab>","i")=="")
assert(vim.fn.maparg("<F2>","i")=="" and vim.fn.maparg(right,"t")=="")
keys("A1"..right..left.."2<Esc>")
assert(text(x)=="abc12" and enters==1 and leaves==1)
print("PASS NAVM maps preserve user bindings, zero and one document, no extra mode change")

local y=add("include/a.cpp")
assert(not a.nvim_buf_is_loaded(y))
vim.o.autowriteall=true
keys("0liX"..right)
here(y)
assert(F.by[x].insert and not F.by[y].insert and F.by[x].suffix~=F.by[y].suffix)
keys("AY"..left.."Z"..left.."!<Esc>")
here(y)
assert(text(x)=="aXZbc12" and text(y)=="abcY!",text(x).."/"..text(y))
assert(F.by[x].insert and not F.by[y].insert)
keys(right.."K<Esc>"..right)
here(y)
assert(text(x)=="aXZKbc12" and not F.by[x].insert)
assert(T.read(F.by[x].name)=="abc\n" and T.read(F.by[y].name)=="abc\n")
print("PASS NAVM ordered wrap, unloaded duplicate basename, queued Insert to Insert and manual Esc")

keys("A"..right)
here(x)
local old=F.by[y]
a.nvim_buf_set_name(y,dir.."/renamed.cpp")
F.flush()
assert(not F.valid(old) and F.by[y].insert)
local count=enters
vim.cmd.buffer(y)
assert(enters==count)
vim.cmd.buffer(x)
keys(right.."R<Esc>")
assert(text(y)=="abcY!R")
keys("A"..right)
assert(F.by[y].insert)
a.nvim_exec_autocmds("SessionLoadPost",{})
assert(not F.by[y].insert)
print("PASS NAVM rename preserves preference, native buffer does not restore, session load resets")

local z=add("third.cpp")
a.nvim_create_autocmd("InsertLeave",{buffer=x,once=true,callback=function()
    a.nvim_buf_delete(z,{})
end})
keys("A!"..left.."Q<Esc>")
here(x)
assert(text(x)=="aXZKbc12!Q" and not F.by[z],text(x))
keys("A"..right)
here(y)
assert(F.by[x].insert)
a.nvim_buf_delete(x,{force=true}) -- exclusively this disposable fixture
F.flush()
assert(not F.by[x])
local other=add("src/a.cpp")
keys(right)
here(other)
assert(not F.by[other].insert and text(other)=="abc")
print("\nPASS NAVM InsertLeave removes target, safe recovery and retry, wiped document reopens Normal")

keys("A"..left)
here(y)
local q=add("redirect.cpp")
vim.cmd.buffer(q)
vim.cmd.buffer(y)
a.nvim_create_autocmd("BufEnter",{buffer=other,once=true,callback=function() vim.cmd.buffer(q) end})
count=enters
keys(right)
here(q)
assert(count==enters and not F.by[q].insert)
keys(right)
here(y)
print("\nPASS NAVM redirected BufEnter cannot start Insert in a different file")
