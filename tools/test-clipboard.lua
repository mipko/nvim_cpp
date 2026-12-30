-- No host clipboard, user configuration or desktop sockets in this runner.
local T=dofile("tools/test-env.lua")
local uv=vim.uv
local function action(key) assert(vim.fn.maparg(key,"n",false,true).callback)() end
local function provider(cmd)
    local x={["+"]=cmd,["*"]=cmd}
    return {name="fixture",copy=x,paste={["+"]={"false"},["*"]={"false"}},cache_enabled=0}
end
local function helper(file,body)
    T.write(file,"#!/bin/sh\n"..body.."\n")
    assert(uv.fs_chmod(file,448))
    return file
end
local function wait(trace,n)
    assert(vim.wait(4000,function() return #trace>=n end,10))
    assert(#trace==n,table.concat(trace))
end
local function check(text)
    assert(vim.fn.getreg("0")==text and vim.fn.getreg('"')==text)
end
T.group("CLP02 CLP12 headless explicit copy and disabled provider",function(r,m,trace)
    assert(not vim.env.DISPLAY and not vim.env.WAYLAND_DISPLAY and not vim.env.SSH_TTY)
    local c=require("core.clipboard")
    c.copy("private")
    check("private")
    assert(#trace==1 and trace[1]:find("unavailable") and not trace[1]:find("No provider"))
    m(vim.g,"loaded_clipboard_provider",1)
    c.copy("local") check("local")
    assert(#trace==2 and trace[2]:find("unavailable"))
end)
T.group("CLP01 CLP05 CLP08 manual provider, native plus, yy and paste",function(r,m,trace)
    local calls,data=0,nil
    local p=provider(function(lines)
        calls=calls+1
        data=table.concat(lines,"\n")
        return true
    end)
    p.paste["+"]=function() return {{"from native"},"V"} end
    m(vim.g,"clipboard",p)
    vim.cmd("unlet! g:loaded_clipboard_provider | runtime autoload/provider/clipboard.vim")
    local c=require("core.clipboard")
    m(vim.o,"clipboard","unnamedplus")
    c.copy("entry Ž\nsecond\n") check("entry Ž\nsecond\n")
    assert(data==vim.fn.getreg("0") and calls==1 and #trace==1 and trace[1]:find("unverified"))
    vim.o.clipboard=""
    vim.api.nvim_buf_set_lines(0,0,-1,false,{"native"})
    vim.cmd('normal! "+yy') assert(calls==2 and data=="native\n")
    vim.cmd('normal! "+p') assert(vim.api.nvim_get_current_line()=="from native")
    vim.cmd("normal! yyp") assert(calls==2 and vim.fn.getreg("0")=="from native\n")
    vim.g.clipboard=provider(function() error("controlled") end)
    c.copy("failure") check("failure") assert(trace[2]:find("unavailable"))
    vim.g.clipboard=provider(function() return false end)
    c.copy("declined") check("declined") assert(trace[3]:find("unavailable"))
    vim.g.clipboard=p
    c.copy("recovered") assert(calls==3 and data=="recovered" and vim.g.clipboard.name=="fixture")
end)
T.group("CLP03 CLP04 CLP05 failing socket, nonresponsive helper, next request",function(r,m,trace)
    local c=require("core.clipboard")
    m(vim,"system",T.system)
    local file=helper(r.."/slow","echo $$ > "..r.."/pid\nexec /usr/bin/sleep 10")
    m(vim.g,"clipboard",provider({file}))
    local t=uv.hrtime()
    c.copy("hold") check("hold")
    assert((uv.hrtime()-t)/1e6<300)
    wait(trace,1)
    assert(trace[1]:find("unavailable") and not uv.kill(tonumber(T.read(r.."/pid")),0))
    helper(file,"exit 7")
    c.copy("refused") wait(trace,2) check("refused") assert(trace[2]:find("unavailable"))
    helper(file,"exec /usr/bin/cat > "..r.."/outside")
    c.copy("restored") wait(trace,3)
    assert(T.read(r.."/outside")=="restored" and trace[3]:find("unverified"))
end)
T.group("CLP06 Wayland X11 and SSH shims, OSC52 writes only",function(r,m,trace)
    local c=require("core.clipboard")
    m(vim,"system",T.system)
    m(vim.env,"PATH",r..":/usr/bin:/bin")
    m(vim.env,"WAYLAND_DISPLAY","test-socket")
    m(vim.env,"DISPLAY",":fixture")
    for _,name in ipairs({"wl-copy","xclip","xsel"}) do
        helper(r.."/"..name,'echo "'..name..' $*" >> '..r..'/calls\nexec /usr/bin/cat > '..r.."/out")
    end
    helper(r.."/wl-paste","touch "..r.."/read")
    c.copy("way") wait(trace,1) assert(T.read(r.."/out")=="way")
    vim.env.WAYLAND_DISPLAY=nil
    c.copy("xsel") wait(trace,2)
    assert(uv.fs_unlink(r.."/xsel"))
    c.copy("X11") wait(trace,3) assert(T.read(r.."/out")=="X11")
    assert(T.read(r.."/calls")=="wl-copy --type text/plain\nxsel -i -b\nxclip -i -selection clipboard\n")
    assert(not uv.fs_stat(r.."/read"))
    vim.env.DISPLAY=nil
    m(vim.env,"SSH_TTY","fixture")
    m(vim.g,"clipboard","osc52")
    local seq={}
    m(vim.api,"nvim_list_uis",function() return {{}} end)
    m(vim.api,"nvim_ui_send",function(data) seq[#seq+1]=data end)
    m(require("core.project.dialog"),"notify",function(text) assert(text:find("unverified")) end)
    c.copy("test")
    assert(#seq==1 and seq[1]=="\27]52;c;dGVzdA==\27\\")
end)
T.group("CLP07 CLP10 CLP11 IDP13 history, UTF8, redaction, retention and idle",function(r,m,trace)
    local log=require("core.configure_output")
    local calls=0
    m(vim,"system",T.system)
    local path=helper(r.."/writer",'echo yes >> '..r..'/count\nexec /usr/bin/cat > '..r..'/out')
    m(vim.g,"clipboard",provider({path}))
    local orig=uv.spawn
    m(uv,"spawn",function(...) calls=calls+1 return orig(...) end)
    local attempts={}
    for i=1,3 do
        local a=log.start({root=r},{name="one",dir=r.."/out"},{"cmake","-DTOKEN=hidden"})
        local send=log.reader(a,"out")
        send(nil,"žćč\r\nTOKEN=hidden\r\n"..string.rep("ž",14000).."\n")
        if i==1 then
            for j=1,30000 do send(nil,"payload retained for copy regression, line "..j.."\n") end
            assert(a.truncated and a.size>900000)
        end
        local code=i==3 and 1 or 0
        log.exit(a,{code=code,stdout=({"ok","CMake Warning:\n  example","CMake Error:\n  bad"})[i]})
        log.finish(a,code==0 and "completed" or "failed")
        attempts[i]=a
    end
    local a=attempts[3]
    for _=1,20 do log.open(a,false,nil,a) action("q") end
    log.open(a,false,nil,a)
    vim.wait(200)
    assert(not uv.fs_stat(r.."/count") and calls==0)
    for i=3,1,-1 do
        if i<3 then action("[") end
        local current=attempts[i]
        local text=current.command.."\n"..log.text(current)
        vim.cmd("normal! gg")
        action("y") wait(trace,4-i)
        check(text)
        assert(T.read(r.."/out")==text and not text:find("hidden") and text:find("žćč\n",1,true))
        assert(not text:find("\r") and not text:find("History"))
    end
    assert(T.read(r.."/count")==("yes\n"):rep(3) and calls==3)
    action("q")
end)
T.finish(5)
