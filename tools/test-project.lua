local R = dofile("tools/test-reply.lua")
local T = dofile("tools/test-env.lua")
local uv, api = vim.uv, vim.api
local preset = "clang-debug"

local function fixture(dir, mock)
    local h = { root=dir.."/A", other=dir.."/B", calls={}, approvals=0, answer=2 }
    local model = require("core.project.model")
    local generator = require("core.project.generator")
    local p = model.new({ name="App", tests=false })
    local files, dirs = generator.plan(p)
    files["CMakeLists.txt"] = files["CMakeLists.txt"] ..
        '\ninclude(extra.cmake)\nfile(APPEND "${CMAKE_SOURCE_DIR}/marker" "configured\\n")\n'
    files["extra.cmake"] = "# included\n"
    assert(p.schema_version==1 and #vim.json.decode(files["CMakePresets.json"]).configurePresets==9)
    local invalid = vim.deepcopy(p)
    invalid.targets[1].sources = {}
    assert(not pcall(model.validate, invalid))
    assert(require("core.project.transactions").create(h.root,files,dirs))
    T.write(h.other.."/CMakePresets.json","{}")
    T.write(h.other.."/other.cpp","int other;\n")
    vim.cmd.cd(h.root)
    h.c = require("core.cmake")
    mock(require("core.project.dialog"),"open",function(spec) h.spec=spec end)
    h.manager = require("core.project.init")
    mock(vim.fn,"confirm",function(message,buttons)
        h.approvals=h.approvals+1
        h.message,h.buttons=message,buttons
        if h.during then h.during() end
        return h.answer
    end)
    mock(vim,"system",function(args,opts,cb)
        table.insert(h.calls,{args=args,opts=opts,cb=cb})
        assert(opts.cwd==h.root and args[1]=="cmake","unexpected process")
        if h.spawn_error then error("spawn sentinel") end
        if h.real and (not cb or not h.fake_refresh) then
            return T.system(args,opts,cb)
        end
        return {wait=function() return {code=h.probe_error and 1 or 0,stderr="probe"} end}
    end)
    function h.finish(code)
        local call=assert(h.calls[#h.calls])
        call.cb({code=code or 0,stdout="",stderr=code and "failed fixture" or ""})
        local drained=false
        vim.schedule(function() drained=true end)
        assert(vim.wait(2000,function() return drained end))
    end
    function h.add(name)
        h.spec=nil
        h.manager.add()
        if not h.spec then return "blocked" end
        local values={kind="source",name=name,target="App",directory=""}
        local err=h.spec.validate(values)
        if err then return err end
        h.spec.on_submit(values)
    end
    return h
end

local function dirty(path)
    local before=uv.fs_stat(path) and T.read(path)
    local b=vim.fn.bufadd(path)
    vim.fn.bufload(b)
    api.nvim_buf_set_lines(b,0,-1,false,{"// unsaved"})
    return function(saved)
        assert(api.nvim_buf_get_lines(b,0,-1,false)[1]=="// unsaved")
        assert(vim.bo[b].modified==not saved)
        if saved then assert(T.read(path)=="// unsaved\n")
        elseif before then assert(T.read(path)==before)
        else assert(not uv.fs_lstat(path)) end
    end
end

T.group("saved inputs, scoped opt-in save and changed workspace",function(dir,mock)
    local h=fixture(dir,mock)
    require("core.execution").track_saves()
    local a=dirty(h.root.."/main.cpp")
    local b=dirty(h.other.."/other.cpp")
    h.c.use_preset(preset)
    h.finish(1)
    a() b()
    vim.g.cpp_save_before_build=true
    local E=require("core.execution")
    local ok=E.prepare(h.root,function() vim.cmd.cd(h.other) return false end)
    assert(not ok and #h.calls==1)
    a() b()
    vim.cmd.cd(h.root)
    h.c.use_preset(preset)
    vim.g.cpp_save_before_build=nil
    assert(#h.calls==2 and h.approvals==0)
    h.finish(1)
    a(true) b()
end)

T.group("protected unsaved files block mutation",function(dir,mock)
    local h=fixture(dir,mock)
    for _, rel in ipairs({"CMakeLists.txt","extra.cmake",".project.json","CMakePresets.json",
        "CMakeUserPresets.json","cmake/targets.cmake","created.cpp"}) do
        local path=h.root.."/"..rel
        local unchanged=dirty(path)
        assert(h.add("created"),rel)
        unchanged()
        assert(#h.calls==0 and h.approvals==0)
        api.nvim_buf_delete(vim.fn.bufnr(path),{force=true})
    end
end)

T.group("real direct probe, refresh, logical remove and source import",function(dir,mock,trace)
    local h=fixture(dir,mock)
    local a,b=dirty(h.root.."/main.cpp"),dirty(h.other.."/other.cpp")
    h.real=true
    local marker=h.root.."/marker"
    local manifest=h.root.."/.project.json"
    local fragment=h.root.."/cmake/targets.cmake"
    local before,generated=T.read(manifest),T.read(fragment)
    h.manager.add() -- leave form without submitting
    assert(#h.calls==0 and not uv.fs_stat(marker) and not uv.fs_stat(h.root.."/unit.cpp"))
    assert(T.read(manifest)==before and T.read(fragment)==generated)
    a() b()
    h.answer=2
    local function ready(n)
        assert(vim.wait(30000,function() return not h.c.project_context().busy end))
        assert(h.c.project_context().ready and #h.calls==n*2,table.concat(trace,"\n"))
        assert(T.read(marker)==string.rep("configured\n",n*2))
        assert(h.approvals==0)
        a() b()
    end
    assert(not h.add("unit"))
    ready(1)
    assert(T.read(manifest):find("unit.cpp",1,true))
    h.manager.remove()
    local values={physical=true}
    for _,field in ipairs(h.spec.fields) do
        assert(field.name~="physical")
        if field.name=="files" then
            for _,o in ipairs(field.options) do if o.value=="unit.cpp" then values.files={[o.value]=true} end end
        end
    end
    assert(not h.spec.validate(values))
    assert(table.concat(h.spec.preview(values)):find("Preserve on disk: unit.cpp",1,true))
    h.spec.on_submit(values)
    ready(2)
    assert(uv.fs_stat(h.root.."/unit.cpp") and not T.read(manifest):find("unit.cpp",1,true))
    T.write(dir.."/loose/imported.cpp","int from_elsewhere;")
    h.manager.import_files()
    local opts={mode="single",source=dir.."/loose",destination="existing",target="App",
        directory="src",sources=true,recursive=true}
    T.select_files(h.spec,opts,{"imported.cpp"})
    assert(not h.spec.validate(opts))
    h.spec.on_submit(opts)
    ready(3)
    assert(T.read(h.root.."/src/imported.cpp")=="int from_elsewhere;")
    assert(not uv.fs_stat(h.other.."/marker"))
end)

T.group("probe rollback versus committed refresh failure",function(dir,mock,trace)
    local h=fixture(dir,mock)
    local a,b=dirty(h.root.."/main.cpp"),dirty(h.other.."/other.cpp")
    h.probe_error=true
    local before=T.read(h.root.."/.project.json")
    assert(not h.add("fail"))
    assert(#h.calls==1 and not uv.fs_stat(h.root.."/fail.cpp"))
    assert(T.read(h.root.."/.project.json")==before)
    a() b()
    h.probe_error=false
    assert(not h.add("kept"))
    assert(#h.calls==3 and h.c.project_context().busy)
    h.finish(2)
    assert(T.read(h.root.."/.project.json"):find("kept.cpp",1,true))
    assert(uv.fs_stat(h.root.."/kept.cpp"))
    assert(table.concat(trace):find("committed, refresh failed",1,true))
    a() b()
end)

T.group("probe and refresh permits are single-use and project bound",function(dir,mock)
    local h=fixture(dir,mock)
    local op=h.c.begin_mutation(h.root,preset,"Test")
    vim.cmd.cd(h.other)
    assert(not pcall(h.c.consume_probe,op,h.root,preset))
    assert(not pcall(h.c.consume_probe,op,h.other,preset))
    vim.cmd.cd(h.root)
    assert(not h.c.refresh_project(h.root,preset,nil,nil,nil,op))
    assert(not pcall(h.c.consume_probe,op,h.root,preset))
    op=h.c.begin_mutation(h.root,preset,"New operation")
    assert(require("core.project.items").probe_configure(h.root,preset,op))
    assert(not pcall(h.c.consume_probe,op,h.root,preset))
    assert(h.c.refresh_project(h.root,preset,nil,nil,nil,op))
    h.finish(1)
    assert(not h.c.refresh_project(h.root,preset,nil,nil,nil,op))
    assert(#h.calls==2 and h.approvals==0)
end)

T.group("standard no-workspace and managed whole import",function(dir,mock)
    local h=fixture(dir,mock)
    vim.cmd.cd(dir)
    local tx=require("core.project.transactions")
    local src=dir.."/standard"
    local binary="abc\0\255"
    assert(tx.create(src,{["CMakeLists.txt"]="# synthetic",["assets/blob"]=binary,
        ["sub/CMakeLists.txt"]="# nested",["build/obj"]="old"}))
    assert(not h.c.project_context())
    h.manager.import()
    local defaults={}
    for _,f in ipairs(h.spec.fields) do defaults[f.name]=f.default end
    assert(defaults.auto_configure==false)
    local dst=dir.."/copy"
    defaults.source,defaults.destination,defaults.git=src,dst,false
    assert(not h.spec.validate(defaults))
    h.spec.on_submit(defaults)
    assert(uv.cwd()==dst and api.nvim_buf_get_name(0)==dst.."/CMakeLists.txt")
    assert(T.read(dst.."/assets/blob")==binary and not uv.fs_stat(dst.."/.project.json"))
    assert(not uv.fs_stat(dst.."/build/obj") and uv.fs_stat(dst.."/sub/CMakeLists.txt"))
    local presets=vim.json.decode(T.read(dst.."/CMakePresets.json"))
    assert(#presets.configurePresets==6 and #presets.buildPresets==6)
    assert(not tx.clone(src,dst) and not tx.clone(src,src.."/copy"))
    assert(uv.fs_symlink("assets/blob",src.."/bad"))
    assert(not tx.clone(src,dir.."/badcopy"))
    local copy=dir.."/managed"
    assert(tx.clone(h.root,copy))
    for _,rel in ipairs({"/.project.json","/CMakePresets.json","/cmake/targets.cmake"}) do
        assert(T.read(copy..rel)==T.read(h.root..rel))
    end
    assert(#h.calls==0 and h.approvals==0)
end)
T.group("refresh outcomes and previous selection",function(dir,mock)
    local h=fixture(dir,mock)
    local c=h.c
    local db=h.root.."/compile_commands.json"
    local build=h.root.."/build/"..preset
    local reply=build.."/.cmake/api/v1/reply/"
    local ready=0
    local function check(status,mode)
        local reports={}
        local before=#h.calls
        local ok,detail=c.refresh_project(h.root,preset,function()
            ready=ready+1
            if mode=="callback" then error("callback sentinel") end
        end,nil,function(state,err)
            table.insert(reports,{state,err})
        end)
        if status=="rejected" then
            assert(not ok and detail and not c.project_context().busy)
            assert(#h.calls==before+(h.spawn_error and 1 or 0))
        else
            assert(ok and detail=="scheduled" and #reports==0 and c.project_context().busy)
            if mode=="stale" then vim.cmd.cd(h.other) end
            if uv.fs_stat(reply.."index-x.json") then R.publish(reply,before+1) end
            h.finish(mode=="exit" and 9 or nil)
            h.finish(0)
            vim.cmd.cd(h.root)
        end
        assert(#reports==1 and reports[1][1]==status,vim.inspect(reports))
        assert((reports[1][2]==nil)==(status=="completed"))
        if mode=="callback" then assert(reports[1][2]:find("callback sentinel")) end
        assert(not c.project_context().busy)
    end
    h.answer=2
    T.write(db,"sentinel")
    check("failed","missing")
    assert(T.read(db)=="sentinel" and uv.fs_unlink(db))
    h.spawn_error=true
    check("rejected")
    h.spawn_error=false
    check("failed","exit")
    check("failed","missing")
    T.write(reply.."index-x.json","{")
    check("failed","malformed")
    local function model(root)
        local f=R.fixture(root,build)
        f.config.name="Debug"
        f.write()
    end
    model(h.root)
    -- An existing clang-debug cache must attest the compiler before
    -- dispatch, even for this otherwise minimal synthetic File API reply.
    local cache=build.."/CMakeCache.txt"
    local minimal=T.read(cache)
    check("rejected","missing compiler")
    assert(T.read(cache)==minimal and ready==0)
    T.write(cache,minimal.."CMAKE_CXX_COMPILER:FILEPATH=/usr/bin/clang++\n")
    check("completed","no database")
    assert(not uv.fs_lstat(db) and ready==1)
    ready=0
    T.write(build.."/compile_commands.json","[]")
    model(h.other)
    check("failed","wrong project")
    assert(not uv.fs_lstat(db))
    model(h.root)
    check("cancelled","stale")
    assert(ready==0)
    check("completed")
    assert(ready==1 and c.project_context().ready)
    check("failed","callback")
    assert(ready==2)
    check("failed","exit")
    assert(c.project_context().preset==preset and not c.project_context().ready)
    assert(uv.fs_readlink(db)==build.."/compile_commands.json")
    assert(ready==2)
end)

T.group("unverified compiler database and dirty source",function(dir,mock)
    local h=fixture(dir,mock)
    vim.cmd.edit(h.root.."/main.cpp")
    local unchanged=dirty(h.root.."/main.cpp")
    T.write(h.root.."/compile_commands.json","[]")
    h.answer=1
    require("core.performance").generate("asm")
    assert(h.approvals==0)
    assert(#h.calls==0)
    unchanged()
end)
T.finish(8)
