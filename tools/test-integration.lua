local T=dofile("tools/test-ownership-env.lua")
local uv=vim.uv

T.group("RC3 nested target location, launch eligibility and removal",function(dir,mock,trace)
    local h=T.work(dir,mock,trace,'add_subdirectory(programs)',true)
    T.write(h.root.."/programs/CMakeLists.txt","add_subdirectory(cli)\n")
    local path=h.root.."/programs/cli/CMakeLists.txt"
    T.write(path,"add_executable(second ../../main.cpp)\nadd_library(helper STATIC ../../main.cpp)\n")
    h.configure()
    mock(vim.ui,"select",function(items,opts,choose)
        assert(opts.detail("second"):find("Executable"))
        assert(opts.detail("helper"):find("Static library"))
        local a,b=opts.preview("second")
        assert(a:find("programs/cli") and b:find("Run/debug"))
        assert(select(2,opts.preview("helper")):find("Build only"))
        choose("second")
    end)
    h.c.select_target()
    assert(h.c.project_context().target=="second",h.logs())
    T.write(path,"add_executable(third ../../main.cpp)\n")
    h.configure()
    assert(h.c.project_context().target=="all")
end)

T.group("RC3 bounded overflow preserves flat records and reviewed ownership",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    local initial=h.exact
    local state=vim.fn.stdpath("state")
    local base=state.."/cpp-observations-v1"
    local owners=state.."/cpp-ownership-v1"
    vim.fn.mkdir(owners,"p",448)
    local function fill(path)
        local count=#vim.fn.readdir(path)
        for i=count+1,256 do assert(uv.fs_mkdir(path.."/"..vim.fn.sha256("existing"..i),448)) end
    end
    fill(base)
    fill(owners)
    h.configure("gcc-debug")
    local key=vim.fn.sha256(vim.json.encode({1,h.root,h.ctx.build_dir,h.preset}))
    local overflow=base.."-shards/"..key:sub(1,2).."/"..key
    assert(uv.fs_stat(overflow) and #vim.fn.readdir(base)==256)
    assert(h.s.load(initial) and h.s.load(h.exact))
    h.accept()
    assert(h.approval() and #vim.fn.readdir(owners)==256)
    assert(uv.fs_rmdir(base.."/"..vim.fn.sha256("existing256")))
    assert(h.s.load(h.exact))
    h.configure()
    assert(h.approval())
    assert(uv.fs_mkdir(base.."/"..key,448))
    T.failure("ambiguous_state",h.s.load(h.exact))
    assert(uv.fs_rmdir(base.."/"..key))
    assert(uv.fs_chmod(overflow,493))
    T.failure("permissions",h.s.load(h.exact))
    assert(uv.fs_chmod(overflow,448))
    assert(h.s.load(h.exact) and h.s.load(initial))
end)

T.group("RC3 single compiler PATH, custom input and Configure emphasis",function(dir)
    for _,name in ipairs({"gcc","g++","cmake"}) do
        assert(uv.fs_symlink("/usr/bin/"..name,dir.."/"..name))
    end
    local original=vim.env.PATH
    vim.env.PATH=dir
    local ok,err=pcall(function()
        T.write(dir.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Single)\n")
        local c=require("core.cmake")
        c.select_preset()
        local api=vim.api
        local function button()
            local lines=api.nvim_buf_get_lines(0,0,-1,false)
            for _,m in ipairs(api.nvim_buf_get_extmarks(0,-1,0,-1,{details=true})) do
                if m[4].end_col and lines[m[2]+1]:find("Cancel") and lines[m[2]+1]:sub(m[3]+1,m[4].end_col):match("^%s*Configure%s*$") then
                    return m[4].hl_group
                end
            end
        end
        local function key(k) vim.fn.maparg(k,"n",false,true).callback() end
        key("<CR>")
        local menu=table.concat(api.nvim_buf_get_lines(0,0,-1,false))
        assert(menu:find("GCC") and not menu:find("Clang"))
        key("<Esc>")
        -- rc.6 single-focus rule: Configure is blue until it owns focus.
        assert(button()=="IdeAccent")
        local function primary()
            local hits={}
            for _,mark in ipairs(api.nvim_buf_get_extmarks(0,-1,0,-1,{details=true})) do
                if mark[4].hl_group=="IdePrimary" then
                    table.insert(hits,api.nvim_buf_get_lines(0,mark[2],mark[2]+1,false)[1]:sub(mark[3]+1,mark[4].end_col))
                end
            end
            return hits
        end
        assert(#primary()==0)
        local steps=0
        repeat key("<Tab>") steps=steps+1 until #primary()>0 or steps>20
        assert(steps<=20 and #primary()==1)
        for _=1,steps do key("<S-Tab>") end
        assert(#primary()==0 and button()=="IdeAccent")
        key("<Down>") key("<Down>")
        assert(button()=="IdeMuted")
        key("<C-s>")
        assert(not c.project_context().preset and not uv.fs_stat(dir.."/build"))
        key("<Esc>")
    end)
    vim.env.PATH=original
    assert(ok,err)
end)

T.group("RC3 reviewed logical header removal advances exact scope and pending peer",function(dir,mock,trace)
    local h=T.work(dir,mock,trace)
    h.configure()
    h.accept()
    h.add("retain") h.synced()
    h.add("detach") h.synced()
    h.configure("clang-release")
    h.accept()
    local path=h.root.."/detach.hpp"
    local before=T.read(path)
    h.remove("detach.hpp")
    h.synced()
    assert(T.read(path)==before and not T.read(h.manifest):find("detach.hpp",1,true))
    assert(T.read(h.manifest):find("retain.hpp",1,true))
    h.configure("clang-debug")
    h.synced()
    h.add("next") h.synced()
    -- Matching manual edits to both generated inputs carry no transition.
    local model=require("core.project.model").load(h.root)
    model.targets[1].headers={}
    local files=require("core.project.generator").plan(model)
    T.write(h.fragment,files["cmake/targets.cmake"])
    T.write(h.manifest,files[".project.json"])
    h.configure()
    local v=h.request()
    assert(not v.eligible and not v.approved)
    assert(table.concat(v.reasons):find("headers inconsistent"))
end)

T.finish(4)
