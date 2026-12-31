local T=dofile("tools/test-env.lua")
local api=vim.api
local start=vim.fn.jobstart
vim.o.columns,vim.o.lines=132,38
local function keys(...)
    for _,k in ipairs({...}) do
        local m=vim.fn.maparg(k,"n",false,true)
        assert(m.buffer==1 and m.callback,k.." in "..tostring(vim.b.cpp_help_title))()
    end
end
local nextkey,apply,cancel="<Tab>","<CR>","<Esc>"
local function yes() keys("<S-Tab>",apply) end
local function change(b,v) api.nvim_buf_set_lines(b,0,-1,false,{v}) end
local function edit(name)
    vim.cmd("hide edit "..vim.fn.fnameescape(name))
    return api.nvim_get_current_buf()
end
local function plain(root)
    T.write(root.."/CMakeLists.txt","project(sample)\n")
    T.write(root.."/main.cpp",root.."\n")
    return root
end
local function test(id,fn)
    T.group(id,function(dir,mock,trace)
        vim.cmd("silent tabonly")
        local n=require("core.project.navigation")
        n.setup()
        require("core.execution").track_saves()
        local s=require("core.project.session")
        local f=require("core.files")
        f.setup()
        local a,b=plain(dir.."/one/same"),plain(dir.."/two/same")
        local free=edit(dir.."/independent")
        change(free,"outside")
        assert(n.open(a) and not s.ticket)
        local x=edit(a.."/main.cpp")
        fn(n,a,b,s,x,mock,trace,dir)
        assert(vim.bo[free].modified and api.nvim_buf_get_lines(free,0,1,false)[1]=="outside")
        assert(not s.staging and not s.ticket)
        f.flush()
        assert(not f.by[free])
    end)
end

test("SW-01/02 canonical same name roots, clean cancel, commit and duplicate",function(n,a,b,s,x,_,_,dir)
    assert(vim.uv.fs_symlink(a,dir.."/alias"))
    assert(n.open(dir.."/alias") and not s.ticket and api.nvim_get_current_buf()==x)
    assert(n.open(b) and #s.ticket.docs==2)
    local first=s.ticket
    keys(cancel)
    assert(vim.fn.getcwd()==a and api.nvim_get_current_buf()==x)
    assert(n.open(b) and not n.open(a))
    local t=s.ticket
    first.apply()
    assert(s.ticket==t)
    yes()
    t.apply()
    assert(vim.fn.getcwd()==b and not api.nvim_buf_is_valid(x))
end)

test("SW-03/04 hidden unlisted, new named and external reference all saved",function(n,a,b,s,x)
    change(x,"one")
    local y=edit(a.."/new.cpp")
    change(y,"two")
    local z=edit(b.."/header.hpp")
    change(z,"three")
    vim.bo[y].buflisted=false
    assert(n.open(b) and #s.ticket.dirty==3)
    keys(cancel)
    assert(not vim.uv.fs_stat(a.."/new.cpp") and vim.bo[y].modified)
    assert(n.open(b))
    yes()
    assert(vim.fn.getcwd()==b and not api.nvim_buf_is_valid(y))
    assert(T.read(a.."/main.cpp")=="one\n" and T.read(a.."/new.cpp")=="two\n")
    assert(T.read(b.."/header.hpp")=="three\n" and T.read(b.."/main.cpp")==b.."\n")
end)

test("SW-05/06 staged discard survives late read-only failure, no second write",function(n,a,b,s,x)
    change(x,"saved")
    local y=edit(a.."/new.cpp")
    change(y,"keep")
    local z=edit(a.."/last.cpp")
    change(z,"review")
    vim.bo[y].readonly=true
    assert(n.open(b))
    keys(nextkey,apply,"<End>","d",cancel,cancel)
    assert(vim.bo[x].modified and vim.bo[z].modified)
    assert(n.open(b))
    keys(nextkey,apply,"<End>","d")
    yes()
    assert(s.ticket.saved==1 and #s.ticket.dirty==2 and vim.bo[z].modified and vim.bo[y].modified)
    assert(T.read(a.."/main.cpp")=="saved\n" and not vim.bo[x].modified)
    keys(cancel)
    vim.bo[y].readonly=false
    assert(n.open(b))
    keys(nextkey,apply,"j","d")
    yes()
    assert(vim.fn.getcwd()==b and not vim.uv.fs_stat(a.."/last.cpp") and T.read(a.."/new.cpp")=="keep\n")
end)

test("SW-07 unnamed, autowriteall, Save As cancel collision and normal write",function(n,a,b,s,x,mock)
    vim.cmd("hide enew")
    change(0,"untitled")
    mock(vim.o,"autowriteall",true)
    local name
    mock(require("core.open_files"),"save_as",function(_,cb) cb(name) end)
    assert(n.open(b) and #s.ticket.dirty==1)
    yes()
    assert(vim.bo.modified and vim.fn.getcwd()==a)
    name=a.."/main.cpp"
    assert(n.open(b))
    yes()
    assert(s.ticket and T.read(name)==a.."\n")
    keys(cancel)
    name=a.."/other.cpp"
    assert(n.open(b))
    yes()
    assert(vim.fn.getcwd()==b and T.read(name)=="untitled\n")
end)

test("SW-08 stale scope, rename, tick, disk replacement and target replacement",function(n,a,b,s,x)
    for _,f in ipairs({
        function() vim.fn.bufadd(a.."/extra") end,
        function() api.nvim_buf_set_name(x,a.."/edited") end,
        function() change(x,"unsaved") end,
        function() change(x,"still unsaved") end,
        function() T.write(a.."/edited","conflict") end,
        function() assert(vim.uv.fs_rename(b,b..".old")) plain(b) end
    }) do
        assert(n.open(b))
        f()
        yes()
        if s.ticket then keys(cancel) end
        assert(vim.fn.getcwd()==a and api.nvim_buf_is_valid(x))
    end
    assert(T.read(a.."/edited")=="conflict" and vim.bo[x].modified)
end)

test("SW-09 guard races and active terminal leave the session intact",function(n,a,b,s,x,mock)
    assert(n.open(b))
    mock(package.loaded,"dap",{session=function() return {} end})
    yes()
    assert(not s.ticket and vim.fn.getcwd()==a)
    mock(package.loaded,"dap",nil)
    vim.cmd("hide enew")
    local job=start({"/usr/bin/sleep","5"},{term=true})
    vim.cmd("hide buffer "..x)
    assert(not n.open(b) and vim.fn.jobwait({job},0)[1]==-1)
    vim.fn.jobstop(job)
    vim.fn.jobwait({job},1000)
end)

test("SW-10 new project cancellation and transactional failure",function(_,a,b,s,x,_,_,dir)
    local calls=0
    local function request()
        require("core.project.switch").request({root=dir.."/new",name="new"},function()
            calls=calls+1
            error("creation failed")
        end)
    end
    change(x,"keep")
    request()
    keys(cancel)
    assert(calls==0)
    request()
    keys(nextkey,apply,"d")
    yes()
    assert(calls==1 and s.ticket and vim.bo[x].modified and not vim.uv.fs_stat(dir.."/new"))
    keys(cancel)
end)

test("SW-11/12/13 split and tab views, reference, stale model and session isolation",function(n,a,b,s,x)
    local f=require("core.files")
    f.flush()
    local stale=f.by[x]
    vim.cmd.split()
    vim.cmd.tabnew()
    local z=edit(a.."/other.cpp")
    require("core.project.metadata").setup()
    local y=edit(b.."/main.cpp")
    assert(s.active.root==a and not require("core.execution").root())
    vim.cmd("hide buffer "..z)
    assert(n.open(b))
    yes()
    assert(s.active.root==b and not api.nvim_buf_is_valid(x) and not api.nvim_buf_is_valid(y))
    assert(not f.valid(stale))
    api.nvim_exec_autocmds("SessionLoadPost",{})
    local file=edit(b.."/main.cpp")
    f.flush()
    f.cycle(-1)
    assert(api.nvim_buf_get_name(0)==b.."/CMakeLists.txt")
    f.cycle(1)
    assert(api.nvim_get_current_buf()==file and #f.list==2)
end)

test("SW-14 repeated A B A and released workspace generations",function(n,a,b,s)
    for _=1,4 do
        for _,p in ipairs({b,a}) do
            local old=s.active
            assert(n.open(p))
            yes()
            assert(old~=s.active and s.active.root==p and vim.fn.getcwd()==p)
        end
    end
end)

test("SW-15 write hook edits pending discard and failed write stops retirement",function(n,a,b,s,x)
    local y=edit(a.."/other.cpp")
    for i=1,2 do
        change(x,"write"..i)
        change(y,"drop")
        api.nvim_create_autocmd("BufWritePre",{buffer=x,once=true,callback=function()
            if i==1 then error("write blocked") end
            change(y,"later")
        end})
        assert(n.open(b))
        keys(nextkey,apply,"j","d")
        yes()
        assert(s.ticket and vim.bo[y].modified)
        keys(cancel)
        assert(vim.fn.getcwd()==a)
    end
    assert(api.nvim_buf_get_lines(y,0,1,false)[1]=="later")
end)

test("SW-15 activation failure and partial close recover approved unsaved text",function(n,a,b,s,x,mock)
    local v=require("core.project.navigation_model")
    local original=v.summary
    change(x,"recover")
    mock(v,"summary",function() error("activation fault") end)
    assert(n.open(b))
    keys(nextkey,apply,"d")
    yes()
    assert(s.active.root==a and api.nvim_get_current_buf()==x and vim.bo[x].modified)
    mock(v,"summary",original)
    local y=edit(a.."/second.cpp")
    change(y,"second")
    local delete=api.nvim_buf_delete
    mock(api,"nvim_buf_delete",function(buf,opts)
        if buf==y then error("close fault") end
        return delete(buf,opts)
    end)
    assert(n.open(b))
    keys(nextkey,apply,"d","j","d")
    yes()
    local restored=vim.fn.bufnr(a.."/main.cpp")
    assert(restored>0 and vim.bo[restored].modified and vim.bo[y].modified and vim.fn.getcwd()==a)
    assert(api.nvim_buf_get_lines(restored,0,1,false)[1]=="recover" and T.read(a.."/main.cpp")==a.."\n")
end)

test("SW-10 import copy only after review, inspect explicit root, same root reuse",function(n,a,b,s,x,mock,trace,dir)
    local form
    mock(require("core.project.dialog"),"open",function(spec) form=spec end)
    local w=require("core.project.whole_project")
    w.open()
    local to=dir.."/Copy"
    local v={mode="copy",source=b,destination=to,git=false,generate_presets=false,auto_configure=false}
    assert(not form.validate(v))
    form.on_submit(v)
    assert(s.ticket and not vim.uv.fs_stat(to))
    keys(cancel)
    assert(not vim.uv.fs_stat(to))
    form.on_submit(v)
    yes()
    assert(s.active.root==to and T.read(to.."/main.cpp")==b.."\n" and vim.fn.getcwd(-1,-1)==dir,table.concat(trace))
    local ui=require("core.project.adoption_ui")
    local calls=0
    mock(ui,"review",function(root)
        assert(root==b and vim.fn.getcwd()==b)
        calls=calls+1
    end)
    ui.open()
    form.on_submit({root=b})
    keys(cancel)
    assert(calls==0 and vim.fn.getcwd()==to)
    ui.open()
    form.on_submit({root=b})
    yes()
    ui.open()
    form.on_submit({root=b})
    assert(calls==2 and not s.ticket and vim.fn.getcwd(-1,-1)==dir)
end)

test("SW-08 invalidated buffer, autowriteall and stale Save As decisions",function(n,a,b,s,x,mock)
    mock(vim.o,"autowriteall",true)
    local extra=edit(a.."/temporary.cpp")
    vim.cmd("hide buffer "..x)
    assert(n.open(b))
    api.nvim_buf_delete(extra,{})
    yes()
    assert(vim.fn.getcwd()==a and s.ticket)
    keys(cancel)
    change(x,"discard only by decision")
    assert(n.open(b))
    keys(nextkey,apply,"d",cancel,cancel)
    assert(vim.bo[x].modified and T.read(a.."/main.cpp")==a.."\n")
    assert(n.open(b))
    keys(nextkey,apply,"d")
    yes()
    assert(vim.fn.getcwd()==b and T.read(a.."/main.cpp")==a.."\n")
end)

test("SW-16/ABOUT-01 wide link and count, compact, long dirty list and unsafe size",function(n,a,b,s,x,mock)
    local f=require("core.files")
    local bar=require("core.filebar")
    for i=1,20 do
        local z=edit(a.."/"..i.." % 目录/main.cpp")
        change(z,"modified")
    end
    f.flush()
    for _,w in ipairs({170,96,45,23}) do
        local rendered=bar.render(f,f.by[x],w,function(_,str) return str end)
        assert(rendered:find("+",1,true))
        if w>90 then assert(rendered:find("About",1,true)) end
    end
    mock(vim.o,"columns",58)
    mock(vim.o,"lines",18)
    assert(n.open(b))
    keys(nextkey,apply,"<End>","d")
    assert(s.ticket.dirty[20].discard)
    local text=table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
    assert(text:find("20/20") and text:find("Apply & Switch",1,true))
    vim.o.columns=36
    api.nvim_exec_autocmds("VimResized",{})
    assert(not s.ticket and vim.fn.getcwd()==a and vim.bo.modified)
end)
test("SW-15 late unload hook cannot discard a new revision",function(n,a,b,s,x)
    change(x,"before")
    api.nvim_create_autocmd("BufUnload",{buffer=x,once=true,callback=function() change(x,"late") end})
    assert(n.open(b))
    keys(nextkey,apply,"d")
    yes()
    local restored=vim.fn.bufnr(a.."/main.cpp")
    assert(s.active.root==a and vim.fn.getcwd()==a and restored>0 and vim.bo[restored].modified)
    assert(api.nvim_buf_get_lines(restored,0,1,false)[1]=="late")
end)
T.finish(15)
