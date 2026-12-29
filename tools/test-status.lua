local T=dofile("tools/test-ownership-env.lua")
local api=vim.api
local function press(key)
    local cb=assert(vim.fn.maparg(key,"n",false,true).callback,key)
    cb()
    return cb
end
local function title(s)
    assert(vim.wait(1000,function() return vim.b.cpp_help_title==s end),tostring(vim.b.cpp_help_title).." expected "..s)
end
local function fixture(dir,mock,trace)
    local h=T.work(dir,mock,trace,nil,true)
    h.configure()
    return h
end

T.group("RC5-S01 S10 cached project agrees with legacy state without IO",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    local c=h.c
    local p=c.presentation()
    assert(p.name=="Sample" and p.ready and p.target=="all" and p.preset==h.preset and p.compiler
        and p.dir==h.ctx.build_dir and p.activity=="Ready",vim.inspect(p))
    assert(c.status()==c.cached_status() and c.status():find(p.compiler,1,true))
    local line=require("core.statusline")
    local x={mode="NORMAL",cursor="1:1",encoding="utf-8",label="C++"}
    local function unexpected() error("redraw performed IO") end
    for _,k in ipairs({"fs_stat","fs_lstat","fs_realpath","fs_open","fs_scandir","spawn","new_timer"}) do
        mock(vim.uv,k,unexpected)
    end
    mock(vim,"system",unexpected)
    for _=1,1000 do
        local row=line.layout(132,x,c.presentation(),false)
        assert(row.activity=="Ready" and row.detail:find(p.compiler,1,true) and row.encoding and row.cursor and c.cached_status()~="")
    end
end)

T.group("RC5-S09 labels respect actual buffer and panel roles",function()
    local label=require("core.statusline").label
    local b=api.nvim_create_buf(false,false)
    assert(label(b)=="New Buffer")
    for ft,name in pairs({cpp="C++",c="C",cxx="C++",h="Header",oil="File Explorer",lua="Lua",cmake="CMake",
        cpp_project="Project Structure",cpp_runtime="Runtime Output",cpp_build="Build Output",qf="Quickfix",
        dapui_watches="Watches",dapui_scopes="Variables",dapui_stacks="Call Stack",dapui_breakpoints="Breakpoints",
        dapui_memory="Memory Inspector",third_party="Third party"}) do
        vim.bo[b].filetype=ft
        assert(label(b)==name and vim.bo[b].filetype==ft)
    end
    vim.b[b].cpp_panel="Disassembly"
    assert(label(b)=="Disassembly")
    vim.b[b].cpp_panel="Memory Inspection"
    assert(label(b)=="Memory Inspector")
end)

T.group("RC5-W01 W02 W04 cell budgets, tiny hub, Unicode and tree identities",function()
    local l=require("core.statusline")
    local raw="例 / A%{1+1}\n"..string.rep("βx",80).."東"
    local x={mode="NORMAL",cursor="104:45",modified=true,label="Project Structure",encoding="utf-8",file="sample.cpp"}
    local p={name=raw,preset=raw,target=raw,ready=true,activity="Failed"}
    for _,ascii in ipairs({false,true}) do
        for _,n in ipairs({132,100,80,58,40,30}) do
            local line=l.layout(n,x,p,ascii)
            local cells=0
            for _,v in pairs(line) do
                assert(vim.str_utfindex(v,"utf-32") and not v:find("[\r\n]"))
                cells=cells+vim.fn.strdisplaywidth(v)
            end
            assert(cells<=n and line.activity=="Failed" and line.mode:find("+",1,true))
            if n<48 then assert(line.hub and not line.project)
            else assert(line.project and line.config and line.target and line.project:find(ascii and "..." or "…",1,true)) end
        end
    end
    p.name,p.preset,p.tree,p.dir,p.target="app","/deep/a/b/tree",true,"/deep/a/b/tree","all"
    assert(l.layout(132,x,p).config==" Tree: tree " and p.dir==p.preset)
end)

T.group("RC5-S02 S03 S04 S05 S07 W03 hub routes, copy and cancel are inspection only",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    local m=require("core.status_menu")
    local w=api.nvim_get_current_win()
    m.open() title("Project Status") press("<CR>") title("Project") press("q")
    m.open() press("k") press("<CR>") title("Configuration Details") press("<S-Tab>") press("<CR>")
    assert(vim.fn.getreg('"')==h.ctx.build_dir)
    m.open() press("j") press("j") press("j") press("<CR>") title("Build Status")
    press("j") press("<CR>") title("Build Status") press("<Esc>")
    for _,v in ipairs({{"select_preset",1},{"select_target",2}}) do
        local n=0
        mock(h.c,v[1],function() n=n+1 end)
        m.open()
        for _=1,v[2] do press("j") end
        press("<CR>")
        assert(n==1)
    end
    assert(w==api.nvim_get_current_win() and h.calls==1 and h.c.presentation().target=="all")
end)

T.group("RC5-S06 S08 expired status control cannot dispatch into another project",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    local m=require("core.status_menu")
    m.open() press("j")
    vim.cmd.cd(dir)
    press("<CR>")
    assert(h.logs():find("Reopen Project Status",1,true) and not h.c.presentation() and h.calls==1,h.logs())
    m.open() title("Project Status") press("q")
end)

T.group("RC5-E02 exact review byte boundaries and diff",function()
    local m=require("core.project.extension_review")
    local e={path="cmake/targets.cmake",original="first\nend",content="first\n\t\\x21\r\n\n"}
    local function text(full)
        return table.concat(vim.tbl_map(function(r) return r[1] end,m.contents(e,full)),"\n")
    end
    assert(text():find("-end",1,true) and text():find("+\\x09\\\\x21\\x0D",1,true))
    local raw=text(true)
    assert(raw:find("-first\n-end\nFinal newline: absent",1,true))
    assert(raw:find("+first\n+\\x09\\\\x21\\x0D\n+\nFinal newline: present",1,true))
end)

local function review(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    h.a=require("core.project.adoption")
    h.plan=T.ok(h.a.prepare(h.root,h.preset,{mode="extension",target="Mine"}))
    h.cache=T.read(h.ctx.build_dir.."/CMakeCache.txt")
    function h.clean()
        assert(T.read(h.cmake)==h.original and T.read(h.ctx.build_dir.."/CMakeCache.txt")==h.cache)
        assert(not require("core.project.journal").pending(h.root))
        for _,e in ipairs(h.plan.files) do
            if not e.original then assert(not vim.uv.fs_lstat(h.root.."/"..e.path)) end
        end
    end
    require("core.project.extension_review").open(h.plan,function() error("Unexpected retry") end)
    title("Review Managed Target")
    return h
end

T.group("RC5-E01 E02 E03 inspect every planned file without writes or approval",function(dir,mock,trace)
    local h=review(dir,mock,trace)
    local r=require("core.project.extension_review")
    for _,e in ipairs(h.plan.files) do
        local rows=r.contents(e,true)
        local bytes={}
        for _,row in ipairs(rows) do
            if row[1]:sub(1,1)=="+" then bytes[#bytes+1]=row[1]:sub(2) end
        end
        assert(table.concat(bytes,"\n")..(e.content:sub(-1)=="\n" and "\n" or "")==e.content,e.path)
    end
    press("<CR>")
    for _=1,#h.plan.files do title("Exact CMake Changes") press("]") end
    press("[") press("<Esc>") press("a") press("<CR>") title("Review Managed Target") press("q")
    assert(not h.a.current(h.plan) and h.calls==1)
    h.clean()
end)

T.group("RC5-E05 modified buffer invalidates confirmation without probe",function(dir,mock,trace)
    local h=review(dir,mock,trace)
    press("a")
    local b=vim.fn.bufadd(h.cmake)
    vim.fn.bufload(b)
    api.nvim_buf_set_lines(b,-1,-1,false,{"# edited"})
    press("<Tab>") press("<CR>") title("Review No Longer Current")
    assert(h.calls==1 and vim.bo[b].modified)
    h.clean()
    press("q")
end)

for i,case in ipairs({"Managed Target Added","Managed Target Not Added","Changes Committed - Review Required"}) do
    T.group("RC5-"..({"E04 E06","E07","E08"})[i].." "..case,function(dir,mock,trace)
        local h=review(dir,mock,trace)
        h.before=function(args,cb)
            if i==2 and not cb or i==3 and cb then table.insert(args,"--invalid-test-option") end
        end
        press("a") title("Apply Reviewed Changes?") h.clean()
        local click
        for i,line in ipairs(api.nvim_buf_get_lines(0,0,-1,false)) do
            local col=line:find("Apply Changes",1,true)
            if col then click={winid=api.nvim_get_current_win(),line=i,column=col,winrow=i+1,wincol=col+1} end
        end
        assert(click)
        mock(vim.fn,"getmousepos",function() return click end)
        press("<LeftMouse>") press("<2-LeftMouse>")
        assert(api.nvim_buf_get_lines(0,click.line-1,click.line,false)[1]:find("> Apply Changes",1,true))
        h.clean()
        assert(h.calls==1)
        press("<S-Tab>") press("<Tab>")
        local submit=press("<CR>")
        submit()
        h.wait()
        title(case)
        assert(h.calls==(i==2 and 2 or 3),h.logs())
        if i==2 then h.clean()
        else
            for _,e in ipairs(h.plan.files) do assert(T.read(h.root.."/"..e.path)==e.content) end
            assert(not h.approval())
        end
        assert(h.c.presentation().activity==({"Review needed","Failed","Verification needed"})[i],vim.inspect(h.c.presentation()))
        press("q")
    end)
end

T.group("RC5-N01 N03 N04 stale terminal callbacks, cancellation and exclusion",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    local pending={}
    mock(vim,"system",function(_,_,cb) table.insert(pending,cb) return {} end)
    local c=h.c
    local seen={}
    local function start()
        c.refresh_project(h.root,h.preset,nil,nil,function(s) seen[#seen+1]=s end)
    end
    start() start()
    assert(seen[1]=="rejected" and c.presentation().activity=="Configuring")
    c.cancel()
    pending[1]({code=0})
    assert(vim.wait(1000,function() return seen[2]=="cancelled" end))
    assert(c.presentation().activity=="Cancelled")
    start()
    vim.notify("Unrelated message")
    pending[1]({code=1})
    vim.wait(20)
    assert(c.presentation().activity=="Configuring" and #seen==2 and trace[#trace]=="Unrelated message")
    pending[2]({code=1,stderr="error: real reason"})
    assert(vim.wait(1000,function() return seen[3]=="failed" end))
    assert(c.presentation().activity=="Failed" and c.presentation().issue:find("real reason",1,true))
    assert(c.status_outputs().diagnostics and #seen==3)
end)

T.group("RC5-N02 N03 N05 thrown refresh callback has one failure and retained cause",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    local n=0
    h.c.refresh_project(h.root,h.preset,function() error("fixture callback failed") end,nil,function(s)
        n=n+1
        assert(s=="failed")
    end)
    h.wait()
    local p=h.c.presentation()
    assert(n==1 and p.activity=="Failed" and p.issue:find("fixture callback failed",1,true),vim.inspect(p))
end)

for i,width in ipairs({100,16}) do
    T.group("RC5-POLISH-01"..(i==1 and "A RGB" or "B indexed narrow").." explorer and editor headers",function()
        local rgb=vim.o.termguicolors
        vim.o.termguicolors=i==1
        vim.cmd("vnew")
        local dock=api.nvim_get_current_win()
        vim.t.cpp_dock=dock
        vim.bo.filetype="cpp_project"
        vim.wo.winbar="%#IdeTitle# PROJECT STRUCTURE"
        vim.cmd("wincmd p")
        local w=api.nvim_get_current_win()
        api.nvim_win_set_width(w,width)
        local function header()
            require("core.workspace").paint()
            return api.nvim_eval_statusline(vim.wo.winbar,{winid=w,use_winbar=true}).str
        end
        vim.bo.filetype="cpp"
        assert(header():find("CPP"))
        local b=api.nvim_create_buf(false,true)
        vim.bo[b].filetype="oil"
        local src=api.nvim_get_current_buf()
        api.nvim_win_set_buf(w,b)
        local label=require("core.statusline").label(b)
        local bar=header()
        assert(label=="File Explorer" and bar:find(i==1 and "FILE EXPLORER" or "EXPLORER",1,true)
            and not bar:find("OIL") and vim.bo[b].filetype=="oil",bar)
        assert(vim.wo[dock].winbar:find("PROJECT STRUCTURE"))
        api.nvim_win_set_buf(w,src)
        assert(header():find("CPP") and not header():find("EXPLORER"))
        vim.t.cpp_dock=nil
        api.nvim_win_close(dock,true)
        vim.o.termguicolors=rgb
    end)
end

local function text()
    return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
end
local function rejected(h,incompatible)
    press("<Tab>") press("<CR>")
    title("Project Verification Required")
    local ctx=h.c.project_context()
    assert(not ctx.ready and ctx.verification and ctx.discovery=="stale")
    local p=h.c.presentation()
    assert(p.activity=="Verification needed" and p.issue and not p.ready,vim.inspect(p))
    assert(text():find("> Cancel") and text():find(incompatible and "Check compatibility in F4" or "Configure & Review Again",1,true),text())
    for _,w in ipairs({132,80,58}) do
        local x={mode="NORMAL",label="Panel",cursor="1:1",encoding="utf-8"}
        local row=require("core.statusline").layout(w,x,p,w==58)
        assert(row.activity==p.activity and not row.detail and h.c.cached_status():find(row.activity,1,true))
    end
    assert(not h.a.current(h.plan) and not h.approval() and h.calls==1)
end

T.group("RC5-POLISH-02A expired ticket preserves verified selection and safe cancellation",function(dir,mock,trace)
    local h=review(dir,mock,trace)
    press("a") h.a.invalidate()
    press("<Tab>") press("<CR>") title("Review No Longer Current")
    assert(text():find("remains verified") and not text():find("Configure &"))
    press("<CR>")
    assert(h.c.project_context().ready and h.c.presentation().activity=="Ready" and h.calls==1)
    h.clean()
end)

for i,kind in ipairs({"subdirectory CMake source","preset","missing observation","corrupt observation","cache","declarations"}) do
    T.group("RC5-POLISH-02"..string.char(66+i-1).." reject changed "..kind,function(dir,mock,trace)
        local h=T.work(dir,mock,trace,"add_subdirectory(inputs)\n",true)
        local path=h.root.."/inputs/CMakeLists.txt"
        T.write(path,"# original\n")
        h.configure()
        h.a=require("core.project.adoption")
        h.plan=T.ok(h.a.prepare(h.root,h.preset,{mode="extension",target="Mine"}))
        require("core.project.extension_review").open(h.plan,function() error("Unexpected retry") end)
        press("a")
        if i==2 then path=h.root.."/CMakePresets.json"
        elseif i==3 or i==4 then path=T.file(h.exact)
        elseif i==5 then path=h.ctx.build_dir.."/CMakeCache.txt"
        elseif i==6 then path=h.manifest end
        local modified=i==4 and "corrupt" or i==6 and "{}" or T.read(path).."\n"
        if i==3 then assert(vim.uv.fs_unlink(path)) else T.write(path,modified) end
        rejected(h,i==6)
        press("<Tab>") press("<CR>") title("Verification Details")
        press("<Esc>") title("Project Verification Required") press("<CR>")
        assert(i==3 and not vim.uv.fs_stat(path) or T.read(path)==modified)
        assert(T.read(h.cmake)==h.original and not vim.uv.fs_stat(h.root.."/Mine.cpp"))
        assert(h.calls==1 and not h.c.project_context().ready and not h.approval())
    end)
end

for i,fail in ipairs({false,true}) do
    T.group("RC5-POLISH-02"..(fail and "I failed refresh" or "H fresh proposal after explicit refresh"),function(dir,mock,trace)
        local h=fixture(dir,mock,trace)
        h.a=require("core.project.adoption")
        local prepare=h.a.prepare
        local plans={}
        mock(h.a,"prepare",function(...)
            local plan=T.ok(prepare(...))
            table.insert(plans,plan)
            return plan
        end)
        require("core.project.adoption_ui").review(h.root,h.preset)
        press("e") h.form.on_submit({target="Mine",standard=17})
        h.plan=plans[1]
        press("a")
        local bytes=h.original..(fail and 'message(FATAL_ERROR "Broken fixture")\n' or "# edit after preview\n")
        T.write(h.cmake,bytes)
        rejected(h)
        press("<S-Tab>") press("<CR>") h.wait()
        assert(h.calls==2,h.logs())
        if fail then
            title("Project Verification Required")
            assert(#plans==1 and h.c.presentation().activity=="Verification needed")
        else
            title("Review Managed Target")
            assert(#plans==2 and plans[2]~=h.plan and plans[2].fingerprint~=h.plan.fingerprint
                and plans[2].model.main_target=="Mine" and plans[2].model.cpp_standard==17)
            assert(not h.a.current(h.plan) and h.a.current(plans[2]))
            assert(h.c.presentation().activity=="Ready")
        end
        press("q")
        assert(not h.approval() and T.read(h.cmake)==bytes and not vim.uv.fs_stat(h.root.."/Mine.cpp"))
    end)
end

T.group("RC5-POLISH-02J stale callbacks cannot change another tab or newer operation",function(dir,mock,trace)
    local h=review(dir,mock,trace)
    local old=h.c.presentation()
    press("a") T.write(h.cmake,h.original.."# changed\n")
    rejected(h)
    local activate=assert(vim.fn.maparg("<CR>","n",false,true).callback)
    press("q")
    vim.cmd.tabnew()
    T.write(dir.."/other/CMakeLists.txt",h.original)
    vim.cmd.tcd(dir.."/other")
    local other=h.c.project_context()
    activate()
    assert(h.c.verify_review(old.root,old.identity,old.preset)==nil)
    assert(h.c.presentation().root==other.root and h.c.presentation().activity=="Not configured")
    vim.cmd.tabclose()
    assert(h.c.presentation().activity=="Verification needed" and h.calls==1)
    h.configure()
    h.c.review_result(h.root,old.epoch,"Failed","late")
    assert(h.c.presentation().activity=="Ready" and h.calls==2)
end)
T.finish(25)
