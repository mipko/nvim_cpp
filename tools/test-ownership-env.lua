local T=dofile("tools/test-observation-env.lua")
local uv=vim.uv

function T.ok(value,err)
    assert(value,vim.inspect(err))
    return value
end

function T.work(dir,mock,trace,extra,standard)
    local root=dir.."/case"
    local m=require("core.project.model").new({name="Sample",standard=20})
    local files,folders=require("core.project.generator").plan(m)
    if standard then
        files[".project.json"]=nil
        files["cmake/targets.cmake"]=nil
        files["CMakeLists.txt"]=[[cmake_minimum_required(VERSION 3.25)
project(Sample LANGUAGES CXX)
add_executable(Sample main.cpp)
]]
    end
    files["main.cpp"]="int main(){return 0;}\n"
    files["CMakeLists.txt"]=files["CMakeLists.txt"].."\n"..(extra or "")
    assert(require("core.project.transactions").create(root,files,folders))
    vim.cmd.cd(root)
    local h={root=root,preset="clang-debug",calls=0,choice=2,confirms=0,approve=1,
        original=files["CMakeLists.txt"],cmake=root.."/CMakeLists.txt",manifest=root.."/.project.json",
        fragment=root.."/cmake/targets.cmake",o=require("core.project.ownership"),
        c=require("core.cmake"),s=require("core.project.snapshot"),manager=require("core.project.init"),
        store=require("core.project.ownership_store")}
    mock(require("core.project.dialog"),"open",function(spec) h.form=spec end)
    mock(vim.fn,"confirm",function(msg,buttons,default)
        assert(default==1 and msg:find(root,1,true))
        if buttons:find("Approve") then return h.approve end
        h.confirms=h.confirms+1
        return h.choice
    end)
    mock(vim,"system",function(args,opts,cb)
        assert(opts.cwd==root and args[1]=="cmake" and (args[2]=="--preset" or args[2]=="--build"))
        h.calls=h.calls+1
        if h.before then h.before(args,cb) end
        return T.system(args,opts,cb)
    end)
    function h.wait()
        assert(vim.wait(20000,function() return not h.c.project_context().busy end))
    end
    function h.logs() return table.concat(trace," | ") end
    function h.configure(preset)
        local count,out=0
        h.preset=preset or h.preset
        h.c.refresh_project(root,h.preset,nil,nil,function(status,err)
            count=count+1
            out=status
            h.reason=err
        end)
        h.wait()
        assert(count==1 and out=="completed",tostring(h.reason).." "..h.logs())
        h.ctx={root=root,preset=h.preset,build_dir=root.."/build/"..h.preset}
        h.exact=T.ok(h.s.find(h.ctx)).context
    end
    function h.request() return T.ok(h.o.request()) end
    function h.approval()
        return h.store.load(h.exact).current
    end
    function h.accept()
        local v=h.request()
        assert(v.eligible,vim.inspect(v.reasons))
        local calls=h.calls
        T.ok(h.o.decide(v,"approve"))
        assert(h.o.status()=="SYNC" and calls==h.calls)
        return h.approval()
    end
    function h.add(name,kind)
        h.form=nil
        h.manager.add()
        assert(h.form,h.logs())
        h.form.on_submit({name=name,kind=kind or "header",target="Sample",directory="."})
        h.wait()
    end
    function h.remove(name)
        h.manager.remove()
        local selected={}
        for _,field in ipairs(h.form.fields) do
            assert(field.name~="physical")
            if field.type=="list" then
                for _,o in ipairs(field.options) do
                    if o.value==name or vim.fs.basename(o.value)==name then selected[field.name]={[o.value]=true} end
                end
            end
        end
        assert(next(selected))
        assert(table.concat(h.form.preview(selected)):find(name,1,true))
        h.form.on_submit(selected)
        h.wait()
    end
    function h.path()
        return assert(h.s.ownership_dir(h.exact,false)).."/decision.json"
    end
    function h.synced()
        local v=h.request()
        assert(v.state=="SYNC" and v.plan.baseline=="paired" and v.approved
            and not v.plan.applicable,h.logs().." "..vim.inspect(v.reasons))
        return v
    end
    return h
end
return T
