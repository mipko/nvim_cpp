-- Real wizard and transaction callbacks, reviewed generated projects only.
local T=dofile("tools/test-observation-env.lua")
local uv,api=vim.uv,vim.api
local function fixture(dir,mock,trace)
    local h={root=dir.."/nettest",calls=0}
    mock(vim,"system",function(args,opt,cb)
        assert(args[1]=="cmake" and opt.cwd==h.root)
        h.calls=h.calls+1
        return T.system(args,opt,cb)
    end)
    function h.boot(device)
        vim.t.cpp_open_root=nil -- a fresh process has no previous tab identity
        for k in pairs(package.loaded) do if k:match("^core%.") then package.loaded[k]=nil end end
        if device then
            local io=require("core.project.observation_io")
            local id=io.identity
            io.identity=function(st) return (id(st):gsub("^%d+:",device..":")) end
        end
        h.ui=require("core.project.dialog")
        h.ui.open=function(s) h.form=s end
        h.draw=h.ui.review
        h.ui.review=function(spec,cb) h.modal,h.answer=spec,cb end
        h.c=require("core.cmake")
        h.manager=require("core.project.init")
        h.s=require("core.project.snapshot")
    end
    function h.logs() return table.concat(trace," | ") end
    function h.wait()
        assert(vim.wait(30000,function() return not h.c.project_context().busy end))
    end
    function h.ready()
        local p=h.c.project_context()
        assert(p.ready and p.observation_storage=="recorded" and not p.invalid_selection,
            vim.inspect(p).." "..h.logs())
        return p
    end
    function h.new(options)
        h.manager.new()
        local v=vim.tbl_extend("force",{location=dir,create=true,folder="",name="nettest",
            standard=23,compiler="gcc"},options or {})
        assert(not h.form.validate(v))
        h.form.on_submit(v)
        if vim.b.cpp_help_title=="Switch Project" then
            for _,k in ipairs({"<Tab>","<CR>"}) do vim.fn.maparg(k,"n",false,true).callback() end
            assert(vim.fn.getcwd()==h.root,h.logs())
        end
        h.wait()
    end
    function h.configure(preset,expect)
        local status,why
        h.c.refresh_project(h.root,preset or "gcc-debug",nil,nil,function(s,e) status,why=s,e end)
        h.wait()
        assert(status==(expect or "completed"),tostring(why).." "..h.logs())
    end
    function h.add(name)
        h.form,h.modal=nil,nil
        h.manager.add()
        assert(h.form,h.logs())
        local values={kind="pair",directory="src",name=name,target="nettest"}
        assert(not h.form.validate(values))
        h.form.on_submit(values)
        values.name="mutated"
        h.wait()
    end
    function h.pair(name)
        for _,ext in ipairs({".cpp",".hpp"}) do
            local rel="src/"..name..ext
            assert(uv.fs_stat(h.root.."/"..rel) and T.read(h.root.."/.project.json"):find(rel,1,true),
                h.logs()..vim.inspect(h.modal))
        end
        h.ready()
    end
    function h.record()
        local r,err=h.s.find({root=h.root,preset="gcc-debug",build_dir=h.root.."/build/gcc-debug"})
        assert(r,vim.inspect(err))
        return r
    end
    function h.move_build()
        assert(uv.fs_rename(h.root.."/build/gcc-debug",dir.."/previous"))
    end
    function h.run()
        local function run(args)
            local r=T.system(args,{cwd=h.root,text=true}):wait(60000)
            assert(r.code==0,r.stderr)
            return r.stdout
        end
        local p=h.ready()
        run({"cmake","--build","--preset",p.preset,"--target","nettest"})
        assert(run({p.dir.."/nettest"}):find("Result: 36",1,true))
    end
    h.boot()
    return h
end

T.group("ID01 ID02 ID12 immediate pair, restart, add, real builds and runs",function(...)
    local h=fixture(...)
    h.new()
    assert(h.logs():find("configured successfully"),h.logs())
    h.add("first")
    h.pair("first")
    h.run()
    h.boot()
    assert(not h.c.project_context().ready)
    h.add("next")
    h.pair("next")
    h.run()
end)

T.group("ID03 every generated preset accepts a native pair",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    local G=require("core.project.generator")
    local m=require("core.project.model").new({name="nettest"})
    local presets=vim.json.decode(G.presets(m)).configurePresets
    assert(#presets==9)
    for _,p in ipairs(presets) do
        local name=p.name
        h.root=dir.."/"..name
        h.new({compiler=name:match("^[^-]+"),folder=name})
        if h.ready().preset~=name then h.configure(name) end
        h.add("check")
        h.pair("check")
        assert(h.ready().preset==name)
        print("verified",name)
    end
end)

T.group("ID04 ID10 ID11 missing build, details, cancel and single-use continuation",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    h.new()
    local old=h.record()
    local file=T.file(old.context)
    local bytes=T.read(file)
    local before=T.read(h.root.."/.project.json")
    h.move_build()
    h.boot()
    h.add("chosen")
    assert(h.modal.focus==2 and h.modal.actions[3]=="Configure & Retry")
    local lines=vim.inspect(h.modal.lines)
    assert(lines:find("src/chosen.cpp",1,true) and lines:find("src/chosen.hpp",1,true))
    h.answer("Details")
    assert(vim.inspect(h.modal.lines):find(old.context.buildIdentity,1,true))
    h.answer("Back")
    local cancel=h.answer
    cancel("Cancel")
    cancel("Configure & Retry")
    assert(h.calls==1 and not uv.fs_stat(old.context.build_dir) and T.read(h.root.."/.project.json")==before)
    h.add("chosen")
    local retry=h.answer
    retry("Configure & Retry")
    retry("Configure & Retry")
    h.wait()
    h.pair("chosen")
    assert(h.calls==4 and T.read(file)==bytes and not uv.fs_stat(h.root.."/src/mutated.cpp"))
    assert(h.record().context.buildIdentity~=old.context.buildIdentity and not h.s.load(old.context))
    h.boot()
    h.add("again")
    h.pair("again")
end)

T.group("ID05 wizard reuses absolute path without inheriting old observations",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    h.new()
    h.add("prior")
    local old=h.record()
    local path=T.file(old.context)
    local bytes=T.read(path)
    vim.cmd("bwipeout")
    vim.cmd.cd(dir)
    assert(uv.fs_rename(h.root,dir.."/saved"))
    h.boot()
    h.new()
    h.ready()
    h.add("current")
    h.pair("current")
    assert(T.read(path)==bytes and not uv.fs_stat(h.root.."/src/prior.cpp") and
        uv.fs_stat(dir.."/saved/src/prior.cpp") and not h.s.load(old.context))
end)

T.group("ID06 copy, move and restore with independent build trees",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    h.new()
    local root=h.root
    local old=h.record()
    local files,folders=require("core.project.generator").plan(require("core.project.model").load(root))
    for k in pairs(files) do files[k]=T.read(root.."/"..k) end
    h.root=dir.."/copy"
    assert(require("core.project.transactions").create(h.root,files,folders))
    vim.cmd.cd(h.root)
    h.boot()
    h.configure()
    h.add("copied")
    h.pair("copied")
    vim.cmd("bwipeout")
    vim.cmd.cd(dir)
    assert(uv.fs_rename(h.root.."/build",dir.."/copy-build"))
    assert(uv.fs_unlink(h.root.."/compile_commands.json"))
    assert(uv.fs_rename(h.root,dir.."/moved"))
    h.root=dir.."/moved"
    vim.cmd.cd(h.root)
    h.boot()
    h.configure()
    h.add("moved")
    h.pair("moved")
    assert(uv.fs_rename(root,dir.."/saved"))
    assert(require("core.project.transactions").create(root,files,folders))
    h.root=root
    vim.cmd.cd(root)
    h.boot()
    h.configure()
    h.add("restored")
    h.pair("restored")
    assert(not h.s.load(old.context) and not uv.fs_stat(root.."/src/moved.cpp"))
end)

for _,file in ipairs({"CMakeLists.txt","CMakePresets.json"}) do
    T.group("ID07 preserve drift after build replacement "..file,function(...)
        local h=fixture(...)
        h.new()
        local path=h.root.."/"..file
        local bytes=T.read(path).."\n"
        T.write(path,bytes)
        h.move_build()
        h.configure()
        assert(h.record().diverged)
        h.add("blocked")
        assert(not uv.fs_stat(h.root.."/src/blocked.cpp") and T.read(path)==bytes)
        local v=assert(require("core.project.ownership").request())
        assert(not v.approved and v.renew)
    end)
end

T.group("ID08 preserve corrupt and nonprivate observations, retry after repair",function(...)
    local h=fixture(...)
    h.new()
    local file=T.file(h.record().context)
    local bytes=T.read(file)
    T.write(file,"{")
    h.configure(nil,"failed")
    assert(not h.c.project_context().ready)
    h.add("safe")
    local calls=h.calls
    h.answer("Configure & Retry")
    assert(h.calls==calls and T.read(file)=="{" and not uv.fs_stat(h.root.."/src/safe.cpp"))
    T.write(file,bytes)
    assert(uv.fs_chmod(file,420))
    h.configure(nil,"failed")
    assert(T.read(file)==bytes)
    assert(uv.fs_chmod(file,384))
    h.add("safe")
    h.answer("Configure & Retry")
    h.wait()
    h.pair("safe")
end)

T.group("ID08 wizard storage failure never announces successful initialization",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    local record=h.s.record
    mock(h.s,"record",function() return nil,{code="rename_failed",message="injected rename failure"} end)
    h.new()
    assert(not h.c.project_context().ready and h.modal and not h.logs():find("configured successfully"))
    h.s.record=record
    h.answer("Configure & Retry")
    h.wait()
    h.ready()
    assert(require("core.project.baseline").inspect(h.root).base)
    h.add("safe")
    h.pair("safe")
end)

T.group("ID09 directory change before publication, no transaction or stale resume",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    h.new()
    h.move_build()
    h.add("race")
    local record=h.s.record
    mock(h.s,"record",function(c,...)
        assert(uv.fs_rename(c.build_dir,dir.."/during"))
        assert(uv.fs_mkdir(c.build_dir,448))
        return record(c,...)
    end)
    h.answer("Configure & Retry")
    h.wait()
    assert(h.calls==2 and not h.c.project_context().ready and not uv.fs_stat(h.root.."/src/race.cpp"))
end)

T.group("ID13 nettest GCC C++26 tests benchmarks device 56 to 57 and tool update",function(dir,mock,trace)
    local h=fixture(dir,mock,trace)
    h.boot(56)
    local D=require("core.project.discovery")
    local read=D.read
    D.read=function(...)
        local r,err=read(...)
        if r then r.cmakeVersion.string="4.5.1" end
        return r,err
    end
    h.new({standard=26,tests=true,benchmarks=true})
    h.ready()
    local old=h.record()
    local path=T.file(old.context)
    local bytes=T.read(path)
    h.boot(57)
    assert(h.c.project_context().invalid_selection)
    h.configure()
    h.configure()
    h.add("example")
    h.pair("example")
    h.run()
    local new=h.record()
    for _,k in ipairs({"rootIdentity","buildIdentity"}) do
        assert(new.context[k]==old.context[k]:gsub("^56:","57:"))
    end
    assert(T.read(path)==bytes and not h.s.load(old.context))
    h.boot(57)
    assert(not h.c.project_context().invalid_selection)
    h.add("second")
    h.pair("second")
end)

T.group("ID15 centered verification dialog in RGB and indexed 16 colors",function(...)
    local h=fixture(...)
    h.new()
    h.move_build()
    h.ui.review=h.draw
    local term=require("core.terminal")
    for _,mode in ipairs({"rgb","16"}) do
        vim.g.cpp_ascii=mode=="16"
        vim.o.termguicolors=mode=="rgb"
        term.cap=term.detect({TERM="xterm"},"colors#256",{rgb=true},mode)
        term.apply()
        local before=api.nvim_get_current_win()
        h.add("sample")
        local win=api.nvim_get_current_win()
        local cfg=api.nvim_win_get_config(win)
        assert(cfg.relative=="editor" and win~=before and math.abs(cfg.col*2+cfg.width+2-vim.o.columns)<=1)
        local lines=table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
        assert(lines:find("src/sample.hpp",1,true) and lines:find("Configure & Retry",1,true),lines)
        local hl=api.nvim_get_hl(0,{name="IdeWarn"})
        assert(mode=="16" and hl.ctermfg<16 or mode=="rgb" and hl.fg>255)
        vim.fn.maparg("<Esc>","n",false,true).callback()
        assert(api.nvim_get_current_win()==before and h.calls==1)
    end
end)
T.group("ID04 reviewed build replacement needs a separate exact decision",function(...)
    local h=fixture(...)
    h.new()
    local o=require("core.project.ownership")
    assert(o.decide(assert(o.request()),"approve"))
    local original=h.record().context
    local store=require("core.project.ownership_store")
    local old=store.load(original).current
    h.move_build()
    h.configure()
    local v=assert(o.request())
    assert(not v.approved and v.eligible,vim.inspect(v.reasons))
    assert(not pcall(h.c.begin_mutation,h.root,"gcc-debug","test"))
    assert(o.decide(assert(o.request()),"approve"))
    local saved=store.load(h.record().context)
    assert(saved.contexts[old.key].current.id==old.id and saved.current.key~=old.key)
    h.add("reviewed")
    h.pair("reviewed")
end)

T.group("ID09 late destination collision preserves both selections and files",function(...)
    local h=fixture(...)
    h.new()
    h.move_build()
    h.add("late")
    T.write(h.root.."/src/late.hpp","keep")
    h.answer("Configure & Retry")
    assert(vim.inspect(h.modal.lines):find("File already exists",1,true))
    assert(h.calls==1 and T.read(h.root.."/src/late.hpp")=="keep" and not uv.fs_stat(h.root.."/src/late.cpp"))
end)

T.group("ID13 version change in same directories selects a unique current index",function(...)
    local h=fixture(...)
    local D=require("core.project.discovery")
    local read=D.read
    D.read=function(...)
        local r,err=read(...)
        if r then r.cmakeVersion.string="4.4.0" end
        return r,err
    end
    h.new()
    local old=h.record()
    D.read=read
    h.configure()
    assert(h.record().context.cmake~=old.context.cmake)
    h.add("fresh")
    h.pair("fresh")
    assert(h.s.load(old.context).revision==old.revision)
end)
T.finish(15)
