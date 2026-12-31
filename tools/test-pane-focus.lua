-- Disposable splits and native mapping/typeahead. The installed PTY tests
-- additionally exercise the SGR mouse decoder and winbar hit regions.
local T=dofile("tools/test-env.lua")
local a=vim.api
local F=require("core.files")
local W=require("core.workspace")
local dir=assert(vim.uv.fs_mkdtemp(vim.env.TMPDIR.."/panes-XXXXXX"))
vim.cmd.cd(dir)
vim.o.showmode=false
vim.o.mousetime=0
vim.o.columns,vim.o.lines,vim.o.hidden,vim.o.mouse=132,38,true,"a"
local function add(name)
    T.write(dir.."/"..name,"abc\n")
    local b=vim.fn.bufadd(dir.."/"..name)
    vim.bo[b].buflisted=true
    return b
end
local function keys(s)
    a.nvim_feedkeys(vim.keycode(s),"xt",false)
    F.flush()
end
local function here(w,b)
    assert(a.nvim_get_current_win()==w and a.nvim_get_current_buf()==b)
end
local src=a.nvim_get_current_win()
local x,y=add("first.cpp"),add("second.cpp")
a.nvim_set_current_buf(y)
local tree=a.nvim_create_buf(false,true)
vim.bo[tree].filetype="cpp_project"
vim.bo[tree].modifiable=false
local dock=a.nvim_open_win(tree,false,{split="left",win=src,width=26})
vim.t.cpp_dock,vim.t.cpp_center=dock,src
W.setup()
W.setup()
F.flush()
local function click(row,col,before,after)
    vim.cmd.redraw()
    a.nvim_input_mouse("left","press","",0,row,col)
    local press=vim.fn.getcharstr()
    a.nvim_input_mouse("left","release","",0,row,col)
    local release=vim.fn.getcharstr()
    a.nvim_feedkeys(vim.keycode(before or "")..press..release..vim.keycode(after or ""),"xt",false)
    F.flush()
end
local function tab(name,after)
    local bar=a.nvim_eval_statusline(vim.wo[src].winbar,{winid=src,use_winbar=true}).str
    local col=assert(bar:find(name,1,true))
    click(0,a.nvim_win_get_position(src)[2]+col,nil,after)
end
local seen=false
a.nvim_create_autocmd("InsertLeave",{buffer=tree,callback=function() seen=true end})
click(3,2,"A!","<M-S-Right><M-S-Left>")
here(dock,tree)
assert(seen and F.by[y].insert and F.by[y].insert.view.col==4)
keys("<M-S-Right>")
here(src,y)
keys("<M-S-Left>")
here(dock,tree)
local memo=F.by[y].insert
tab("first.cpp")
here(src,x)
assert(F.by[y].insert==memo)
keys("<M-S-Left>")
tab("second.cpp","?<Esc>")
here(src,y)
assert(a.nvim_get_current_line()=="abc!?" and not F.by[y].insert)
assert(T.read(dir.."/second.cpp")=="abc\n" and vim.bo[y].modified)
print("PASS TAB-06 Insert to tree, Alt+Shift focus, panel selection retains insertion point, Esc clears")
keys("<M-S-Left>")
tab("second.cpp")
here(src,y)
local out=a.nvim_create_buf(false,true)
vim.bo[out].modifiable=false
local bottom=a.nvim_open_win(out,true,{split="below",win=src,height=6})
keys("<M-S-Up>")
here(src,y)
keys("<M-S-Down><M-S-Down>")
here(bottom,out)
tab("first.cpp")
here(src,x)
assert(#a.nvim_tabpage_list_wins(0)==3 and a.nvim_win_get_buf(dock)==tree and a.nvim_win_get_buf(bottom)==out)
local stale={win=src,buf=y,tab=a.nvim_get_current_tabpage()}
a.nvim_set_current_win(dock)
local err=require("core.file_actions").open(F.by[y],function() error("stale approval") end,nil,stale)
assert(err and err:find("Workspace changed",1,true))
here(dock,tree)
print("PASS TAB-01/02 panel selection returns to source, preserves other panes, rejects stale owner")
local left,right,up,down="<M-S-Left>","<S-A-Right>","<M-S-Up>","<M-S-Down>"
for _,dir in ipairs({"Left","Right","Up","Down"}) do
    for _,mode in ipairs({"n","t"}) do
        assert(require("core.pane_focus").bound(dir,mode))
    end
    for _,mode in ipairs({"n","i","t"}) do
        assert(not next(vim.fn.maparg("<C-"..dir..">",mode,false,true)))
    end
end
keys(right)
here(src,x)
local function roundtrip(line,start,result)
    a.nvim_buf_set_lines(x,0,-1,false,{line})
    keys("gg0"..start..up..right..left..right.."X"..down..up.."Y<Esc>")
    here(src,x)
    assert(a.nvim_get_current_line()==result,a.nvim_get_current_line())
end
roundtrip("abc","i","XYabc")
roundtrip("abc","li","aXYbc")
roundtrip("abc","A","abcXY")
roundtrip("","i","XY")
roundtrip("é漢字","2li","é漢XY字")
keys(left..right.."0")
here(src,x)
assert(a.nvim_get_current_line()=="é漢XY字" and a.nvim_win_get_cursor(0)[2]==0)
assert(vim.bo.modified and T.read(dir.."/first.cpp")=="abc\n")
print("PASS PANE-01/02 four directions, missing neighbors, exact unsaved Insert returns and Esc")

a.nvim_buf_set_lines(x,0,-1,false,{"one two three"})
keys("A<C-Left>!<C-Right>?<Esc>")
here(src,x)
assert(a.nvim_get_current_line()=="one two !three?")
keys("A"..left..right.."<M-Right>")
here(src,y)
keys("<M-Left>Z<Esc>")
here(src,x)
assert(a.nvim_get_current_line()=="one two !three?Z")
print("PASS PANE-03/04 native word motion, alias decoding, Alt cycle and pane return preserve mode")

local split=a.nvim_open_win(y,false,{split="right",win=src})
local other=a.nvim_win_get_cursor(split)
keys("0li"..right)
here(split,y)
assert(vim.deep_equal(other,a.nvim_win_get_cursor(split)))
keys(left.."!<Esc>")
here(src,x)
assert(a.nvim_get_current_line()=="o!ne two !three?Z")
a.nvim_win_hide(split)
keys("A"..left)
here(dock,tree)
a.nvim_buf_set_lines(x,0,-1,false,{"changed"})
keys(right.."0")
here(src,x)
assert(a.nvim_get_current_line()=="changed")
a.nvim_create_autocmd("InsertLeave",{once=true,callback=function() a.nvim_set_current_win(bottom) end})
keys("A"..left)
here(bottom,out)
keys(up.."0")
here(src,x)
assert(a.nvim_get_current_line()=="changed")
print("PASS PANE-07 split isolation, changedtick and interrupted InsertLeave reject stale returns")
keys(left)
local calls=0
vim.keymap.set("n","<A-S-Right>",function() calls=calls+1 end)
vim.keymap.set("t","<M-S-Left>","user")
W.setup()
keys("<M-S-Right>")
here(dock,tree)
assert(calls==1 and vim.fn.maparg("<M-S-Left>","t")=="user")
print("PASS FOCUS-02/05 four directional keys, repeated setup, user maps and absent neighbor")

-- Use the dock's actual buffer-local mappings. Only a source header press
-- can be handed off. A source body press keeps the original panel behavior.
package.loaded.dap={} -- plugin-free runner, no active debug session
local D=require("core.debug.dock")
require("core.debug.watches").setup({elements={scopes={},watches={}}},function() end)
for _,name in ipairs({"Scopes","Watches"}) do
    local b=D.buffer(name)
    a.nvim_win_set_buf(bottom,b)
    a.nvim_set_current_win(bottom)
    F.flush()
    click(2,a.nvim_win_get_position(src)[2]+3)
    here(bottom,b)
    tab("first.cpp")
    here(src,x)
    assert(a.nvim_win_get_buf(bottom)==b)
end
print("PASS TAB-04 Scopes and Watches forward source winbar presses only")


local function user() calls=calls+1 end
vim.keymap.set("i","<S-M-Left>",user)
vim.keymap.set("n","<M-S-Left>",user)
vim.keymap.set("t","<M-S-Down>",user)
for _,mode in ipairs({"i","n","t"}) do
    vim.keymap.set(mode,mode=="t" and "<S-A-Down>" or "<S-A-Left>","<Nop>",{buffer=0})
end
W.setup()
W.setup()
for _,mode in ipairs({"i","n","t"}) do
    local k=mode=="t" and down or left
    assert(vim.fn.maparg(k,mode,false,true).buffer==1)
    vim.keymap.del(mode,k,{buffer=0})
    assert(vim.fn.maparg(k,mode,false,true).callback==user)
end
local _,rows=require("core.context").describe()
local found=false
for _,row in ipairs(rows) do
    assert(row.key~="Alt+Shift+Arrows")
    if row.key=="Alt+Shift+Left" then found=row.text:match("Other mapping") end
end
assert(found)
print("PASS PANE-08 equivalent spellings, global and local precedence and conflict-aware help")
