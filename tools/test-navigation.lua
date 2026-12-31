local T=dofile("tools/test-ownership-env.lua")
local api,uv=vim.api,vim.uv
local tab,win,buf=api.nvim_get_current_tabpage,api.nvim_get_current_win,api.nvim_get_current_buf
vim.g.mapleader=" "
vim.o.hidden=true
vim.o.columns=128 -- full target labels, production desktop grid

local function group(name,fn)
    T.group("navigation "..name,function(dir,mock,trace)
        local initial=tab()
        local ok,err=xpcall(function() fn(dir,mock,trace) end,debug.traceback)
        -- Keep each disposable group independent of old command closures.
        if api.nvim_tabpage_is_valid(initial) then api.nvim_set_current_tabpage(initial) end
        vim.cmd("silent! tabonly")
        vim.t.cpp_open_root=nil
        for _,cmd in ipairs({"ProjectOpen","ProjectStructure","ProjectSwitchHeaderSource"}) do
            pcall(api.nvim_del_user_command,cmd)
        end
        for _,key in ipairs({"jo","jv","jh"}) do pcall(vim.keymap.del,"n","<leader>"..key) end
        for _,name in ipairs({"ProjectNavigation","ProjectCounterpart","CMakeStatusContext","CMakeJobCleanup"}) do
            pcall(api.nvim_del_augroup_by_name,name)
        end
        assert(ok,err)
    end)
end
local function plain(path,presets)
    T.write(path.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Plain LANGUAGES CXX)\n")
    if presets then T.write(path.."/CMakePresets.json",T.presets("debug")) end
    return path
end
local function setup()
    local n=require("core.project.navigation")
    n.setup()
    return n,require("core.project.navigation_model"),require("core.cmake")
end
local function key(k)
    local m=vim.fn.maparg(k,"n",false,true)
    assert(m.buffer==1 and m.callback,"missing key "..k)
    return m.callback
end
-- Explicitly exercise the real confirmation in the old round-trip probes.
local function accept()
    assert(vim.b.cpp_help_title=="Switch Project",vim.inspect(vim.b.cpp_help_title))
    local request=require("core.project.session").ticket
    key("<Tab>")()
    key("<CR>")()
    assert(request and vim.fn.getcwd()==request.target.root,vim.fn.getcwd())
    return request.target
end
local function visit(n,path)
    local v,err=n.open(path)
    if v==true and path then return accept() end
    return v,err
end
local function pick(text)
    for i,line in ipairs(api.nvim_buf_get_lines(0,0,-1,false)) do
        if line:find(text,1,true) then api.nvim_win_set_cursor(0,{i,0}) return line end
    end
    error("Missing "..text.."\n"..table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n"))
end
local function edit(file) vim.cmd("hide edit "..vim.fn.fnameescape(file)) end
local function current() return api.nvim_buf_get_name(0) end
local function mkmodel(path)
    local m=require("core.project.model").new({name="Host",standard=20})
    local files,dirs=require("core.project.generator").plan(m)
    assert(require("core.project.transactions").create(path,files,dirs))
    return path
end

group("single project preserves independent dirty work and global cwd",function(dir)
    local n,v,c=setup()
    local a,b=mkmodel(dir.."/Први пројекат"),plain(dir.."/plain")
    local original,window,buffer=tab(),win(),buf()
    api.nvim_buf_set_lines(buffer,0,-1,false,{"dirty"})
    vim.cmd("ProjectOpen "..vim.fn.fnameescape(a))
    local first=tab()
    assert(first~=original and vim.fn.haslocaldir(-1,0)==1 and vim.fn.getcwd(-1,-1)==dir)
    assert(current()==a.."/CMakeLists.txt" and c.project_context().root==a)
    local m=v.prepare(true)
    assert(m.kind=="Managed" and not m.record and m.targets[1].scope=="Manifest")
    local other=assert(visit(n,b))
    assert(other.kind=="Standard" and other.state=="no presets" and c.project_context().root==b)
    assert(not uv.fs_stat(b.."/CMakePresets.json") and not uv.fs_stat(b.."/.project.json"))
    assert(not api.nvim_tabpage_is_valid(first))
    assert(visit(n,a) and first~=tab() and #api.nvim_list_tabpages()==2 and vim.fn.getcwd(-1,-1)==dir)
    assert(vim.bo[buffer].modified and api.nvim_win_get_buf(window)==buffer)
    assert(api.nvim_buf_get_lines(buffer,0,-1,false)[1]=="dirty")
end)

group("invalid exact root and malformed metadata preserve focus",function(dir)
    local n=setup()
    local a=plain(dir.."/root",true)
    vim.fn.mkdir(a.."/folder")
    local w=win()
    local no,e=n.open(a.."/folder")
    assert(not no and e:find("root itself") and win()==w)
    T.write(a.."/.project.json","{broken")
    no,e=n.open(a)
    assert(not no and e:find("Invalid or unsafe") and win()==w and #api.nvim_list_tabpages()==1)
    assert(T.read(a.."/.project.json")=="{broken" and vim.fn.getcwd()==dir)
end)

group("browser cancel, hidden toggle and read-only directory selection",function(dir,mock)
    local n=setup()
    local path=plain(dir.."/.hidden")
    local w=win()
    n.open()
    assert(win()~=w and vim.fn.maparg("n","n",false,true).buffer~=1)
    key(".")()
    pick(".hidden")
    key("j")()
    key("<CR>")()
    pick(path)
    key("h")()
    key("<Esc>")()
    assert(win()==w and vim.fn.getcwd()==dir)
    vim.cmd.cd(path)
    local count=0
    mock(vim.fn,"confirm",function(_,_,def) count=count+1 assert(def==1) return 1 end)
    n.open()
    key("s")()
    assert(count==0 and win()==w and #api.nvim_list_tabpages()==1 and vim.fn.getcwd()==path)
end)

group("superseded duplicate and wrong-tab picker answers",function(dir,mock)
    local n=setup()
    local a=plain(dir.."/a")
    local choices={}
    mock(require("core.project.browser"),"open",function(opts) choices[#choices+1]=opts end)
    n.open()
    n.open()
    choices[1].on_select(a)
    assert(vim.fn.getcwd()==dir)
    choices[2].on_cancel()
    choices[2].on_select(a)
    assert(vim.fn.getcwd()==dir)
    n.open()
    vim.cmd.tabnew()
    choices[3].on_select(a)
    assert(vim.fn.getcwd()==dir)
    n.open()
    choices[4].on_select(a)
    assert(vim.fn.getcwd()==a)
    vim.cmd.tabprevious()
    choices[4].on_select(a)
    assert(vim.fn.getcwd()==dir)
end)

group("inherited window cwd, nested boundary and replaced directory",function(dir)
    local n,v,c=setup()
    local a=plain(dir.."/a",true)
    local child=plain(a.."/nested")
    local b=plain(dir.."/b",true)
    vim.cmd.lcd(a)
    local old=tab()
    assert(n.open(child))
    key("<Esc>")()
    assert(tab()==old and c.project_context().root==a and vim.fn.haslocaldir(0)==1)
    local x=visit(n,child)
    assert(x.nested=="nested" and v.root()==child and c.project_context().root==child)
    assert(vim.fn.haslocaldir(0)==0 and vim.fn.haslocaldir(-1,0)==1)
    assert(not api.nvim_tabpage_is_valid(old) and vim.fn.getcwd(-1,-1)==dir)
    assert(visit(n,b))
    local active=tab()
    assert(uv.fs_rename(b,dir.."/old"))
    plain(b,true)
    local ok,err=n.open(b)
    assert(not ok and err:find("replaced") and tab()==active and uv.cwd()==dir.."/old" and not c.project_context())
end)

group("debug analysis and active project review exclude switching",function(dir,mock)
    local n=setup()
    local a=plain(dir.."/a")
    local w=win()
    mock(package.loaded,"dap",{session=function() return {} end})
    local ok,reason=n.open(a)
    assert(not ok and reason:find("debug session") and win()==w)
    mock(package.loaded,"dap",nil)
    mock(package.loaded,"core.performance",{is_busy=function() return true end})
    ok,reason=n.open(a)
    assert(not ok and reason:find("Analysis") and win()==w)
    mock(package.loaded,"core.performance",nil)
    vim.w.project_review=true
    ok,reason=n.open(a)
    vim.w.project_review=nil
    assert(not ok and reason:find("review or recovery") and win()==w and vim.fn.getcwd()==dir)
end)

group("unconfigured multi-config presets still allow editing, adopted scope is distinct",function(dir)
    local n=setup()
    local root=plain(dir.."/standard",true)
    T.write(root.."/CMakePresets.json",T.presets("debug"):gsub("Ninja","Ninja Multi-Config"))
    local v=assert(visit(n,root))
    assert(v.state=="unknown" and v.kind=="Standard")
    local a=mkmodel(dir.."/adopted")
    T.write(a.."/cmake/ide-review-required","Review")
    T.write(a.."/cmake/ide-extension.cmake","# marker")
    assert(visit(n,a).kind=="Adopted extension")
end)

group("managed verified structure approvals rebuild and stale inputs",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local n,v=setup()
    local x=v.prepare(true)
    assert(x.record and x.state=="ready" and x.authority=="review required")
    h.accept()
    x=v.prepare(true)
    assert(x.authority=="SYNC" and x.files[h.root.."/main.cpp"].observed.Sample)
    local calls=h.calls
    local w=win()
    vim.cmd.ProjectStructure()
    assert(api.nvim_win_get_config(0).relative=="" and api.nvim_win_get_width(0)<=42)
    pick("Executables")
    key("l")()
    pick("main.cpp")
    key("<CR>")()
    assert(win()==w and current()==h.root.."/main.cpp")
    T.write(h.cmake,h.original.."# changed")
    vim.cmd.ProjectStructure()
    assert(v.prepare(true).state=="stale")
    key("r")()
    pick("F4  Configure")
    key("q")()
    assert(win()==w and h.calls==calls and not h.c.project_context().ready)
    assert(visit(n,plain(dir.."/second",true)).state=="unknown")
    assert(not h.c.project_context().preset)
    assert(visit(n,h.root).state=="stale")
end)
group("standard graph shared memberships, generated and explicit external sources",function(dir,mock,trace)
    local h=T.work(dir,mock,trace,[[
add_library(Another STATIC main.cpp ../outside.cpp)
target_sources(Sample PRIVATE also.hpp)
add_library(Objects OBJECT main.cpp)
set_source_files_properties(future.cpp PROPERTIES GENERATED TRUE)
target_sources(Another PRIVATE future.cpp)
add_custom_target(Extra)
]],true)
    T.write(dir.."/outside.cpp","int example;\n")
    T.write(h.root.."/also.hpp","")
    h.configure()
    local _,v=setup()
    local x=v.prepare(true)
    local f=x.files[h.root.."/main.cpp"]
    assert(f.observed.Sample and f.observed.Another and f.observed.Objects)
    assert(x.files[dir.."/outside.cpp"].external and x.files[h.root.."/also.hpp"].kind=="header")
    local calls,w=h.calls,win()
    vim.cmd.ProjectStructure()
    pick("Objects [object]")
    pick("Extra")
    pick("Another [static]")
    key("l")()
    pick("Generat")
    key("<CR>")()
    assert(win()~=w and trace[#trace]:find("Missing or unsafe"))
    local count=0
    mock(vim.fn,"confirm",function(msg,_,def)
        assert(def==1 and msg:find("outside.cpp"))
        count=count+1
        return count
    end)
    pick("side.cpp")
    key("<CR>")()
    assert(count==0 and win()==w and current()==dir.."/outside.cpp")
    assert(h.c.project_context().root==h.root and h.calls==calls)
end)

group("manifest-only missing files, FIFO and symlink never become buffers",function(dir,mock,trace)
    local n=setup()
    local a=mkmodel(dir.."/a")
    visit(n,a)
    local w,original=win(),current()
    local path=a.."/main.cpp"
    assert(uv.fs_rename(path,path..".orig"))
    vim.cmd.ProjectStructure()
    pick("▾ Host")
    key("l")()
    pick("Missing main.cpp")
    key("<CR>")()
    assert(not uv.fs_stat(path) and win()~=w and trace[#trace]:find("Missing or unsafe"))
    assert(T.system({"mkfifo",path}):wait(3000).code==0)
    key("<CR>")()
    assert(win()~=w and trace[#trace]:find("Missing or unsafe"))
    assert(uv.fs_unlink(path) and uv.fs_symlink(path..".orig",path))
    key("<CR>")()
    assert(win()~=w and trace[#trace]:find("Missing or unsafe"))
    key("<Esc>")()
    assert(win()==w and current()==original and vim.fn.bufnr(path)==-1)
end)

group("expired structure actions and root replacement preserve focus",function(dir,mock,trace)
    local n=setup()
    local a=mkmodel(dir.."/a")
    visit(n,a)
    local w=win()
    vim.cmd.ProjectStructure()
    pick("▾ Host")
    key("l")()
    pick("main.cpp")
    local old=key("<CR>")
    key("r")()
    local current_view=win()
    old()
    assert(win()==current_view and win()~=w)
    pick("▾ Host")
    key("l")()
    pick("main.cpp")
    assert(uv.fs_rename(a,a.."-old"))
    mkmodel(a)
    key("<CR>")()
    assert(win()==current_view and trace[#trace]:find("replaced"))
    key("q")()
    assert(win()==w)
end)

group("registered links and standalone child build identities",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    local path=h.root.."/nested"
    T.write(path.."/CMakePresets.json",T.read(h.root.."/CMakePresets.json"))
    T.write(path.."/CMakeLists.txt",[[cmake_minimum_required(VERSION 3.25)
project(Independent LANGUAGES CXX)
add_library(part STATIC lib.cpp)
]])
    T.write(path.."/lib.cpp","int child;\n")
    local g=require("core.project.subproject_registry")
    local entry=g.entry("nested","nested",{{parent="Sample",library="part"}})
    local raw,fragment=g.render({schema=1,children={entry}})
    T.write(h.root.."/"..g.file,raw)
    T.write(h.root.."/"..g.fragment,fragment)
    T.write(h.cmake,h.original..g.hook)
    h.configure()
    h.accept()
    local n,v,c=setup()
    local first=tab()
    local ctx=c.project_context()
    vim.cmd.ProjectStructure()
    pick("Subprojects")
    pick("part [static]")
    pick("Sample → part")
    pick("✓ nested")
    key("<CR>")()
    accept()
    assert(tab()~=first and c.project_context().root==path)
    assert(not c.project_context().preset and not c.project_context().launch and not c.project_context().ready)
    mock(vim,"system",function(args,opts,cb)
        assert(opts.cwd==path and args[1]=="cmake" and (args[2]=="--preset" or args[2]=="--build"))
        return T.system(args,opts,cb)
    end)
    local result
    c.refresh_project(path,"clang-release",nil,nil,function(status) result=status end)
    assert(vim.wait(20000,function() return result end) and result=="completed",h.logs())
    c.build()
    h.wait()
    assert(uv.fs_stat(path.."/build/clang-release/libpart.a"))
    assert(v.prepare(true).configuration=="Release")
    assert(visit(n,h.root) and tab()~=first and not api.nvim_tabpage_is_valid(first))
    assert(vim.deep_equal(c.project_context(),ctx))
    local x=v.prepare(true)
    assert(x.children[1].label:find("Release") and x.configuration=="Debug")
    assert(x.proven and x.files[path.."/lib.cpp"].observed.part)
end)

group("direct build and busy jobs exclude switching",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local n=setup()
    local a=plain(dir.."/a")
    local calls=h.calls
    assert(visit(n,a) and visit(n,h.root))
    h.c.build()
    local ok,e=visit(n,a)
    assert(not ok and e:find("busy") and uv.cwd()==h.root)
    h.wait()
    assert(h.calls==calls+1 and uv.fs_stat(h.ctx.build_dir.."/Sample"),h.logs())
end)

group("restart restores validated preference without trusting disk readiness",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure("clang-release")
    local n,v=setup()
    local a=plain(dir.."/a",true)
    local calls=h.calls
    assert(visit(n,a))
    package.loaded["core.cmake"]=nil
    local state=assert(visit(n,h.root))
    local x=v.prepare(true)
    assert(x.record and x.configuration=="Release" and state.selection.preset=="clang-release")
    assert(not state.selection.ready and state.state:find("not ready"))
    assert(visit(n,a).selection.preset==nil and h.calls==calls)
end)

local function pair(dir)
    local root=plain(dir.."/cpp")
    local n=setup()
    assert(visit(n,root))
    local cp=require("core.project.counterpart")
    local source,header=root.."/src/name.cpp",root.."/include/name.hpp"
    T.write(source,"int name;\n")
    T.write(header,"#pragma once\n")
    edit(source)
    return cp,root,source,header
end

local function adapter(root,mock)
    local answers={}
    local client={id=71,root_dir=root,cancelled=0}
    function client:request(method,args,handler,b)
        assert(b==buf() and method=="textDocument/switchSourceHeader" and vim.uri_to_fname(args.uri)==current())
        answers[#answers+1]=function(uri) handler(nil,uri,{client_id=self.id,bufnr=b}) end
        return true,#answers
    end
    function client:cancel_request(id)
        assert(answers[id])
        self.cancelled=self.cancelled+1
    end
    mock(vim.lsp,"get_clients",function(opts)
        assert(opts.name=="clangd" and opts.bufnr==buf())
        return {{root_dir=vim.fs.dirname(root),request=function() error("wrong workspace") end},client}
    end)
    return answers,client
end

local function wait_for(path)
    assert(vim.wait(3500,function() return current()==path end,10),current())
end

group("attached clangd bidirectional adapter beats ambiguous fallback",function(dir,mock)
    local cp,root,s,h=pair(dir)
    T.write(root.."/include/name.h","")
    local replies=adapter(root,mock)
    mock(vim.ui,"select",function() error("unexpected fallback") end)
    local b,w=buf(),win()
    vim.bo.modified=true
    vim.cmd.ProjectSwitchHeaderSource()
    replies[1](vim.uri_from_fname(h))
    wait_for(h)
    assert(win()==w and vim.bo[b].modified)
    cp.switch()
    replies[2](vim.uri_from_fname(s))
    wait_for(s)
    assert(win()==w and buf()==b and vim.bo.modified)
end)

group("superseded, duplicate and wrong workspace clangd callbacks ignored",function(dir,mock)
    local cp,root,s,h=pair(dir)
    local replies,c=adapter(root,mock)
    cp.switch()
    cp.switch()
    assert(c.cancelled==1)
    replies[1](vim.uri_from_fname(h))
    vim.wait(30)
    assert(current()==s)
    replies[2](vim.uri_from_fname(h))
    wait_for(h)
    edit(s)
    replies[2](vim.uri_from_fname(h))
    vim.wait(30)
    assert(current()==s)
    cp.switch()
    local other=plain(dir.."/other")
    assert(visit(require("core.project.navigation"),other))
    replies[3](vim.uri_from_fname(h))
    vim.wait(30)
    assert(current()==other.."/CMakeLists.txt" and c.cancelled==2)
    assert(visit(require("core.project.navigation"),root))
    edit(s)
    cp.switch()
    edit(root.."/CMakeLists.txt")
    replies[4](vim.uri_from_fname(h))
    vim.wait(30)
    assert(current()==root.."/CMakeLists.txt" and c.cancelled==3)
end)

group("empty and timed out clangd answers use bounded fallback",function(dir,mock)
    local cp,root,s,h=pair(dir)
    local replies,c=adapter(root,mock)
    cp.switch()
    replies[1]("")
    wait_for(h)
    cp.switch()
    wait_for(s)
    assert(c.cancelled==1)
    replies[2](vim.uri_from_fname(s))
    vim.wait(30)
    assert(current()==s)
end)

group("invalid URI schemes, traversal, FIFO, missing and cross-root rejected",function(dir,mock,trace)
    local cp,root,s,h=pair(dir)
    assert(uv.fs_unlink(h))
    local nested=plain(root.."/child")
    T.write(nested.."/name.hpp","")
    T.write(dir.."/name.hpp","")
    assert(uv.fs_symlink(dir.."/name.hpp",root.."/name.hpp"))
    assert(T.system({"mkfifo",root.."/name.h"}):wait().code==0)
    local replies=adapter(root,mock)
    for i,u in ipairs({"https://host/name.h","file://server/name.h","file:///tmp/%00name.h",
        "file://"..root.."/name%ZZ.hpp","file://"..root.."/../name.hpp",vim.uri_from_fname(h),
        vim.uri_from_fname(dir.."/name.hpp"),vim.uri_from_fname(nested.."/name.hpp"),
        vim.uri_from_fname(root.."/name.hpp"),vim.uri_from_fname(root.."/name.h")}) do
        local before=#trace
        cp.switch()
        replies[i](u)
        assert(vim.wait(1000,function() return #trace>before end))
        assert(current()==s and trace[#trace]:find("No existing counterpart"),trace[#trace])
    end
    assert(not uv.fs_stat(h) and not vim.bo.modified)
end)

group("case-sensitive UTF-8 mirror paths and repeated dirty switches",function(dir)
    local cp,root=pair(dir)
    local w=win()
    for i,h in ipairs({"h","hh","hpp","hxx","H","inl"}) do
        local source=({"c","cc","cpp","cxx","C","cu"})[i]
        local name="/sub dir/Број "..i
        local s=root.."/src"..name.."."..source
        local header=root.."/include"..name.."."..h
        T.write(s,"")
        T.write(header,"")
        T.write(root.."/include/sub dir/број "..i.."."..h,"")
        edit(s)
        vim.bo.modified=true
        cp.switch()
        assert(current()==header and win()==w)
        cp.switch()
        assert(current()==s and vim.bo.modified and win()==w)
    end
    assert(uv.cwd()==root)
end)

group("shared evaluated membership ranks first without resolving ambiguity",function(dir,mock,trace)
    local h=T.work(dir,mock,trace,[[
add_library(First STATIC src/unit.cpp lib/unit.h)
add_library(Second STATIC main.cpp src/unit.hpp)
]],true)
    local paths={"src/unit.cpp","lib/unit.h","src/unit.hpp"}
    for _,p in ipairs(paths) do T.write(h.root.."/"..p,"") end
    h.configure()
    local _,_,c=setup()
    local selection=c.project_context()
    local calls=h.calls
    local cp=require("core.project.counterpart")
    local choices,accept
    mock(vim.ui,"select",function(opts,fmt,cb)
        assert(#opts==2 and fmt.format_item(opts[1])=="lib/unit.h" and fmt.detail(opts[1])=="First" and opts[1].label:find("shared target"))
        assert(opts[1].label:find("First") and opts[2].label:find("Second"))
        choices,accept=opts,cb
    end)
    local s=h.root.."/"..paths[1]
    edit(s)
    cp.switch()
    assert(current()==s and choices[1].path==h.root.."/lib/unit.h")
    accept(nil)
    accept(choices[1])
    assert(current()==s)
    cp.switch()
    accept(choices[2])
    assert(current()==h.root.."/src/unit.hpp")
    assert(vim.deep_equal(c.project_context(),selection) and h.calls==calls)
end)

group("equal candidates require choice, replaced files and stale answers refused",function(dir,mock,trace)
    local cp,root,s,h=pair(dir)
    T.write(root.."/include/name.h","")
    local list,reply
    mock(vim.ui,"select",function(choices,_,answer) list,reply=choices,answer end)
    cp.switch()
    assert(current()==s and #list==2 and list[1].rank==list[2].rank)
    assert(uv.fs_rename(h,h..".old"))
    T.write(h,"new")
    reply(list[2])
    assert(current()==s and trace[#trace]:find("replaced"))
    cp.switch()
    edit(root.."/CMakeLists.txt")
    reply(list[1])
    assert(current()==root.."/CMakeLists.txt")
end)

group("real clangd transport on disposable configured C++ pair",function(dir,mock,trace)
    local h=T.work(dir,mock,trace,nil,true)
    local source,header=h.root.."/main.cpp",h.root.."/main.hpp"
    T.write(header,"#pragma once\nint sample();\n")
    T.write(source,'#include "main.hpp"\nint sample(){ return 1; }\nint main(){return sample()-1;}\n')
    h.configure()
    setup()
    edit(source)
    mock(vim,"system",T.system)
    local id=assert(vim.lsp.start({name="clangd",root_dir=h.root,
        cmd={"/usr/bin/clangd","--background-index=false","--clang-tidy=false","--log=error"}}))
    local client=assert(vim.lsp.get_client_by_id(id))
    local ok,err=xpcall(function()
        assert(vim.wait(12000,function() return client.initialized end),h.logs())
        local request=client.request
        local received={}
        mock(client,"request",function(self,method,params,cb,b)
            if method~="textDocument/switchSourceHeader" then return request(self,method,params,cb,b) end
            return request(self,method,params,function(reason,result,ctx,...)
                received[#received+1]=reason or result or false
                cb(reason,result,ctx,...)
            end,b)
        end)
        for i,p in ipairs({header,source}) do
            -- --noplugin has no FileType auto-attach for the newly opened header.
            if i==2 then assert(vim.lsp.buf_attach_client(buf(),id)) end
            vim.cmd.ProjectSwitchHeaderSource()
            wait_for(p)
            assert(received[i]==vim.uri_from_fname(p),vim.inspect(received).." "..h.logs())
        end
    end,debug.traceback)
    client:stop(true)
    assert(vim.wait(12000,function() return not vim.lsp.get_client_by_id(id) end))
    assert(ok,err)
end)

group("clean native command startup, original mappings and collision guard",function()
    local existing="my local binding"
    vim.keymap.set("n","<leader>jh","<Nop>",{desc=existing})
    setup()
    assert(vim.fn.maparg("<leader>jh","n",false,true).desc==existing)
    vim.keymap.del("n","<leader>jh")
    api.nvim_del_user_command("ProjectSwitchHeaderSource")
    require("core.cmake").setup()
    require("core.performance").setup()
    require("core.project.init").setup()
    for k,p in pairs({jo={"ProjectOpen","Open Project"},jv={"ProjectStructure","Project Structure"},
        jh={"ProjectSwitchHeaderSource","Switch Header / Source"},js={"ProjectSync","Synchronize Project"},
        jA={"ProjectAdopt","Convert Existing CMake Project"},jS={"ProjectSubprojects","Manage CMake Subprojects"},
        ja={"ProjectAdd","Add item to project"}}) do
        local m=vim.fn.maparg(" "..k,"n",false,true)
        assert(vim.fn.exists(":"..p[1])==2 and m.desc==p[2],k.." "..vim.inspect(m))
    end
end)

local function measure(dir,mock,trace,count)
    local h=T.work(dir,mock,trace)
    local file="main.cpp"
    if count>1 then
        local model=require("core.project.model")
        local m=model.new({name="Sample",standard=20})
        local sources={}
        for i=1,20 do
            sources[i]="part"..i..".cpp"
            T.write(h.root.."/"..sources[i],"int part"..i..";")
        end
        m.targets[1].sources=sources
        m.targets[1].headers={}
        for i=2,count do m.targets[i]=model.target("Lib"..i,"static",sources) end
        T.write(h.manifest,model.encode(m))
        T.write(h.fragment,require("core.project.generator").targets(m))
        file=sources[1]
    end
    local header=h.root.."/"..file:gsub("%.cpp$",".hpp")
    T.write(header,"")
    h.configure()
    local nav,v,c=setup()
    local structure=require("core.project.structure")
    local cp=require("core.project.counterpart")
    local runs={}
    local function time(name,fn,...)
        local a=uv.hrtime()
        local result=fn(...)
        runs[name]=runs[name] or {}
        table.insert(runs[name],(uv.hrtime()-a)/1e6)
        return result
    end
    mock(vim.ui,"input",function(_,cb) cb(file) end)
    local calls=h.calls
    local observed
    edit(h.root.."/"..file)
    for i=1,5 do
        local p=plain(dir.."/fresh"..i)
        assert(time("fresh",visit,nav,p).state=="no presets")
        assert(time("activate",visit,nav,h.root).state=="ready")
        edit(h.root.."/"..file) -- old views must not survive the switch
        local x=time("prepare",v.prepare,true)
        observed=0
        for _,t in ipairs(x.record.latest.graph.targets) do observed=observed+#t.sources end
        assert(observed==(count==1 and 2 or 6000))
        time("render",structure.present,x)
        local label=count==1 and "Executables" or "Lib10 [static]"
        pick(label)
        time("expand",key("l"))
        pick(file)
        time("filter",key("/"))
        pick("Filter  "..file)
        if count>1 then
            assert(api.nvim_buf_line_count(0)>=count)
            pick("Lib299 [static]")
            pick(file)
        end
        assert(api.nvim_win_get_config(0).relative=="" and api.nvim_win_get_width(0)<=42)
        key("q")()
        local original=current()
        assert(time("rank",cp.candidates,x,original)[1].path==header)
        time("fallback",cp.switch)
        assert(current()==header,h.logs())
        edit(original)
    end
    assert(h.calls==calls)
    local hit=0
    local saved={}
    for _,k in ipairs({"cwd","fs_stat","fs_lstat","fs_open","fs_realpath","fs_read","fs_scandir"}) do
        saved[k]=uv[k]
        mock(uv,k,function(...) hit=hit+1 return saved[k](...) end)
    end
    local function redraw()
        for _=1,10000 do assert(c.cached_status() and h.o.status()) end
    end
    -- Keep the caller loop from disappearing under LuaJIT loop hoisting.
    if jit then jit.off(redraw) end
    for i=1,5 do time("cached10k",redraw) end
    for k,value in pairs(saved) do uv[k]=value end
    assert(hit==0)
    print("NAVTIMES",count,observed,vim.json.encode(runs))
end

group("small graph navigation costs and cached redraw",function(d,m,t) measure(d,m,t,1) end)
group("large graph paging, filtering, fallback and cached redraw",function(d,m,t) measure(d,m,t,300) end)

group("real extension opening distinguishes reviewed and external declarations",function(dir,mock,trace)
    local h=T.work(dir,mock,trace,nil,true)
    h.configure()
    local a=require("core.project.adoption")
    local plan=T.ok(a.prepare(h.root,h.preset,{mode="extension",target="Mine"}))
    local result
    a.decide(plan,true,function(status) result=status end)
    assert(vim.wait(20000,function() return result end) and result=="committed_review_required",h.logs())
    local n=setup()
    local before=h.calls
    assert(visit(n,plain(dir.."/next")))
    assert(visit(n,h.root).kind=="Adopted extension")
    vim.cmd.ProjectStructure()
    pick("Mine")
    pick("Sample")
    assert(not pick("Mine"):find("Unreviewed"))
    key("q")()
    assert(not h.approval())
    h.accept()
    vim.cmd.ProjectStructure()
    pick("Mine")
    pick("Sample")
    assert(not pick("Mine"):find("Unreviewed"))
    key("q")()
    assert(h.calls==before)
end)

group("active target chooser blocks switching and old answers are single use",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local n=setup()
    local b=plain(dir.."/next")
    local answer
    mock(vim.ui,"select",function(_,_,cb) answer=cb end)
    h.c.select_target()
    assert(answer)
    local ok,err=visit(n,b)
    assert(not ok and err:find("CMake selection") and uv.cwd()==h.root)
    answer(nil)
    assert(visit(n,b))
    answer("Sample")
    assert(visit(n,h.root).selection.target=="all")
end)

group("modified named buffer remains unsaved with autowriteall enabled",function(dir,mock)
    local n=setup()
    local a=plain(dir.."/one")
    local b=plain(dir.."/two")
    assert(visit(n,a))
    local original=T.read(current())
    local id=buf()
    mock(vim.o,"autowriteall",true)
    api.nvim_buf_set_lines(id,0,-1,false,{"unsaved text"})
    assert(n.open(b) and vim.b.cpp_help_title=="Unsaved changes")
    key("<Esc>")()
    assert(n.open(a) and buf()==id and vim.bo.modified and T.read(current())==original)
    assert(api.nvim_get_current_line()=="unsaved text")
end)

group("unconfigured manifest membership beyond conventional paths",function(dir)
    local n=setup()
    local a=mkmodel(dir.."/unconfigured")
    local model=require("core.project.model")
    local m=model.load(a)
    m.targets[1].headers={"special/main.hh"}
    T.write(a.."/.project.json",model.encode(m))
    T.write(a.."/cmake/targets.cmake",require("core.project.generator").targets(m))
    T.write(a.."/special/main.hh","")
    assert(visit(n,a))
    edit(a.."/main.cpp")
    vim.cmd.ProjectSwitchHeaderSource()
    assert(current()==a.."/special/main.hh")
    assert(not uv.fs_stat(a.."/build/clang-debug/CMakeCache.txt"))
end)

group("running terminal excludes open until controlled completion",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local n=setup()
    local user=win()
    local finish
    mock(vim.fn,"jobstart",function(_,opts) finish=opts.on_exit return 77 end)
    mock(vim.fn,"jobwait",function(ids) assert(ids[1]==77) return {-1} end)
    h.c.run()
    assert(vim.wait(20000,function() return finish~=nil end),h.logs())
    api.nvim_set_current_win(user)
    local b=plain(dir.."/next")
    local ok,err=visit(n,b)
    assert(not ok and err:find("still running") and win()==user and uv.cwd()==h.root)
    finish(77,0)
    assert(vim.wait(1000,h.c.can_switch_project))
    assert(visit(n,b))
end)

group("restart rejects a replaced build identity and isolates target choices",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    mock(vim.ui,"select",function(_,_,callback) callback("Sample") end)
    h.c.select_target()
    assert(not h.c.project_context().launch and h.c.project_context().target=="Sample")
    local n=setup()
    local b=assert(visit(n,plain(dir.."/next",true)))
    assert(not b.selection.launch and b.selection.target=="all" and not b.selection.preset)
    assert(uv.fs_rename(h.ctx.build_dir,h.ctx.build_dir.."-old"))
    vim.fn.mkdir(h.ctx.build_dir)
    package.loaded["core.cmake"]=nil
    local a=assert(visit(n,h.root))
    assert(a.state=="invalid selection" and not a.selection.ready and not a.selection.launch)
    assert(a.selection.target=="all" and not a.selection.preset)
end)

group("file navigation survives build epochs and preserves a dirty editor",function(dir)
    local n,v,c=setup()
    local root=plain(dir.."/nested")
    local first=root.."/src/main.cpp"
    local second=root.."/include/sub dir/број.hpp"
    T.write(first,"int main(){}")
    T.write(second,"// header")
    visit(n,root)
    vim.cmd.edit(vim.fn.fnameescape(first))
    local editor,original=win(),buf()
    api.nvim_buf_set_lines(0,0,0,false,{"// keep"})
    vim.cmd.ProjectStructure()
    local tree=win()
    local real=v.context
    v.context=function(...)
        local ctx=real(...)
        ctx.epoch=(ctx.epoch or 0)+1
        return ctx
    end
    pick("број.hpp")
    key("<CR>")()
    v.context=real
    assert(win()==editor and current()==second and vim.bo[original].modified)
    api.nvim_set_current_win(tree)
    pick("main.cpp")
    key("<CR>")()
    assert(win()==editor and buf()==original and api.nvim_buf_get_lines(original,0,1,false)[1]=="// keep")
    assert(vim.bo[api.nvim_win_get_buf(tree)].filetype=="cpp_project")
end)
T.finish(32)
