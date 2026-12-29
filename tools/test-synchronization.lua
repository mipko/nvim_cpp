local T=dofile("tools/test-ownership-env.lua")
local api,uv=vim.api,vim.uv
local function mapping(key)
    local m=vim.fn.maparg(key,"n",false,true)
    return m.buffer==1 and m.callback or nil
end
local function press(key) local callback=assert(mapping(key),key) callback() end
local function lines() return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n") end

T.group("ProjectSync, Space j s, target inspection, focus, cancel and explicit approval",function(dir,mock,trace)
    vim.g.mapleader=" "
    local h=T.work(dir,mock,trace)
    h.manager.setup()
    local m=vim.fn.maparg(" js","n",false,true)
    assert(m.desc=="Synchronize Project" and m.callback and vim.fn.exists(":ProjectSync")==2)
    assert(vim.fn.maparg(" ja","n",false,true).desc=="Add item to project")
    local win=api.nvim_get_current_win()
    vim.cmd.ProjectReviewDeclarations()
    assert(not mapping("a") and lines():find("configure explicitly") and h.calls==0)
    press("<Esc>")
    assert(api.nvim_get_current_win()==win)
    h.configure()
    local calls=h.calls
    local original=T.read(h.manifest)
    vim.cmd.edit(h.root.."/main.cpp")
    api.nvim_buf_set_lines(0,0,-1,false,{"dirty fixture"})
    vim.cmd.ProjectReviewDeclarations()
    assert(lines():find("REVIEW") and lines():find("BASE  missing") and not vim.bo.modifiable)
    press("t")
    assert(lines():find("Unreviewed  Sample"))
    press("<CR>")
    assert(lines():find("app.hpp",1,true) and lines():find("targets.cmake",1,true))
    press("g")
    assert(lines():find("environment"))
    press("h")
    assert(mapping("a") and not h.approval())
    press("q")
    assert(vim.bo.modified and api.nvim_get_current_line()=="dirty fixture")
    vim.cmd.ProjectReviewDeclarations()
    local deliver=mapping("a")
    h.approve=2
    deliver()
    local id=h.approval().id
    deliver()
    assert(h.approval().id==id and h.o.status()=="SYNC" and h.calls==calls)
    assert(api.nvim_get_current_win()==win and vim.bo.modified and T.read(h.manifest)==original)
    vim.cmd.ProjectReviewDeclarations()
    assert(not mapping("a") and lines():find("SYNC"))
    press("u")
    assert(h.o.status()=="CMAKE")
    vim.cmd.ProjectReviewDeclarations()
    press("u")
    assert(lines():find("SYNC") and not h.o.unmanaged(h.root))
    press("<Esc>")
end)

T.group("standard review, direct refresh, stale dialog and existing mapping preservation",function(dir,mock,trace)
    local h=T.work(dir,mock,trace,nil,true)
    vim.keymap.set("n","<leader>js",function() end,{desc="Existing mapping"})
    local sync=require("core.project.synchronization")
    sync.setup()
    assert(vim.fn.maparg(" js","n",false,true).desc=="Existing mapping")
    h.configure()
    local calls=h.calls
    h.choice=1
    sync.open()
    assert(not mapping("a") and lines():find("CMAKE"))
    press("r")
    h.wait()
    assert(h.calls==calls+1 and not uv.fs_stat(h.manifest))
    sync.open()
    local callback=mapping("u")
    sync.open()
    callback()
    assert(not h.o.unmanaged(h.root))
    press("q")
end)

T.group("duplicate, delayed, wrong-workspace and superseded review decisions",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local first=h.request()
    local second=h.request()
    T.failure("superseded_review",h.o.decide(first,"approve"))
    vim.cmd.cd(dir)
    T.failure("superseded_review",h.o.decide(second,"approve"))
    vim.cmd.cd(h.root)
    assert(not h.approval())
    local third=h.request()
    h.choice=1
    h.c.build()
    T.failure("superseded_review",h.o.decide(third,"approve"))
    h.wait()
    local last=h.request()
    T.ok(h.o.decide(last,"approve"))
    local bytes=T.read(h.path())
    T.failure("superseded_review",h.o.decide(last,"approve"))
    assert(bytes==T.read(h.path()))
end)

T.group("disk evidence supersedes review before any decision write",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local function invalidate(path)
        local v=h.request()
        assert(v.eligible,vim.inspect(v.reasons))
        local data=T.read(path)
        T.write(path,data.." ")
        local ok,why=h.o.decide(v,"approve")
        assert(not ok and why.code=="stale_review",vim.inspect(why))
        T.write(path,data)
        assert(not h.approval())
    end
    invalidate(h.manifest)
    invalidate(h.cmake)
    local reply=h.ctx.build_dir.."/.cmake/api/v1/reply/"
    local obj=assert(vim.fn.glob(reply.."target-Sample*.json",false,true)[1])
    invalidate(obj)
    local v=h.request()
    T.write(reply.."error-z.json","{}")
    T.failure("stale_review",h.o.decide(v,"approve"))
    assert(uv.fs_unlink(reply.."error-z.json"))
    v=h.request()
    local path=T.file(h.exact)
    local stored=T.read(path)
    T.write(path,stored)
    T.failure("stale_review",h.o.decide(v,"approve"))
    assert(not h.approval())
end)

T.group("cached health redraw does not read, hash, inspect or execute",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    h.accept()
    -- The isolated runner has no plugins. Supply the mode string normally
    -- provided by Lualine and execute the whole row in its render order.
    mock(package.loaded,"lualine.utils.mode",{get_mode=function() return "NORMAL" end})
    local sections=require("plugins.statusline").opts.sections
    local status=h.o.status
    local function preset()
        local parts={}
        for _,section in ipairs({"a","b","c","x","y","z"}) do
            for _,item in ipairs(sections["lualine_"..section]) do
                parts[#parts+1]=item[1]()
                if item.color then item.color() end
            end
        end
        return table.concat(parts)
    end
    local function unexpected() error("redraw performed work") end
    for _,key in ipairs({"fs_stat","fs_lstat","fs_realpath","fs_open","fs_read","cwd","spawn"}) do
        mock(uv,key,unexpected)
    end
    mock(vim.fn,"sha256",unexpected)
    mock(h.s,"load",unexpected)
    mock(require("core.project.reconciliation"),"inspect_evidence",unexpected)
    assert(preset():find(h.preset,1,true))
    local start=uv.hrtime()
    for _=1,100000 do assert(status()=="SYNC") end
    print(("health bench 100000 calls %.3f ms"):format((uv.hrtime()-start)/1e6))
end)

T.group("large paged native review displays changes and preserves focus",function(dir,mock,trace)
    local extra={}
    for i=1,80 do extra[i]="add_custom_target(aux"..i..")" end
    local h=T.work(dir,mock,trace,table.concat(extra,"\n"))
    h.configure()
    local origin=api.nvim_get_current_win()
    local sync=require("core.project.synchronization")
    sync.open()
    press("t")
    assert(api.nvim_buf_line_count(0)<=31 and lines():find("Page 1 / 3"))
    local initial=lines()
    press("]")
    assert(initial~=lines() and lines():find("Page 2 / 3"))
    press("c")
    assert(api.nvim_buf_line_count(0)<=31)
    press("q")
    assert(api.nvim_get_current_win()==origin)
end)
local function measure(dir,mock,trace,count)
    local h=T.work(dir,mock,trace)
    local model=require("core.project.model")
    local policy=require("core.project.ownership_policy")
    local generator=require("core.project.generator")
    local R=require("core.project.reconciliation")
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
    T.write(h.fragment,generator.targets(m))
    h.configure()
    local function timed(fn,...)
        local start=uv.hrtime()
        local val,err=fn(...)
        assert(val,vim.inspect(err))
        return (uv.hrtime()-start)/1e6,val
    end
    local record=h.s.load(h.exact)
    local args={ours={context=h.exact,bytes=T.read(h.manifest)},
        theirs={context=h.exact,state="verified",observation=record.latest}}
    local planning,plan=timed(R.prepare,args)
    local classification,scope=timed(policy.classify,plan,T.read(h.fragment))
    assert(scope.eligible,vim.inspect(scope.reasons))
    local disk,view=timed(R.inspect_evidence,h.exact)
    assert(view.plan.freshness=="verified")
    local inspection,review=timed(h.o.request)
    assert(review.eligible and vim.tbl_count(review.targets)>=count)
    local serialize,bytes,write=0,0,0
    local encode=h.store.encode
    mock(h.store,"encode",function(...)
        local data
        serialize,data=timed(encode,...)
        bytes=#data
        return data
    end)
    local io_module=require("core.project.observation_io")
    local replace=io_module.replace
    mock(io_module,"replace",function(...)
        local start=uv.hrtime()
        replace(...)
        write=(uv.hrtime()-start)/1e6
    end)
    local approval=timed(h.o.decide,review,"approve")
    local reload,saved=timed(h.store.load,h.exact)
    assert(saved.current and bytes>0 and write>0)
    local preflight=timed(function()
        local op=h.c.begin_mutation(h.root,h.preset,"preflight timing")
        h.o.intent(h.root,m,m,op,model.encode(m),generator.targets(m))
        return true
    end)
    local ui=require("core.project.synchronization")
    mock(h.o,"request",function() return review end)
    local present=timed(function() ui.open() press("t") return true end)
    assert(api.nvim_buf_line_count(0)<=31)
    press("q")
    print(("ownership bench targets=%d memberships=%d classify=%.2f plan=%.2f disk=%.2f review=%.2f encode=%.2f write=%.2f approve=%.2f reload=%.2f guard=%.2f ui=%.2f bytes=%d")
        :format(count,count*20,classification,planning,disk,inspection,serialize,write,approval,reload,preflight,present,bytes))
end

for _,count in ipairs({1,300}) do
    T.group("real ownership performance "..count,function(dir,mock,trace) measure(dir,mock,trace,count) end)
end

T.group("presetless CMake review supports configuration",function(dir)
    T.write(dir.."/CMakeLists.txt","project(ReadOnly)")
    local sync=require("core.project.synchronization")
    sync.open()
    assert(lines():find("Select a preset") and not mapping("a") and mapping("r"))
    press("q")
    assert(not uv.fs_stat(dir.."/.project.json"))
end)

T.finish(9)
