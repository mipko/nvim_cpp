local T=dofile("tools/test-env.lua")
local R=dofile("tools/test-reply.lua")
local uv=vim.uv
function T.services()
    return require("core.project.snapshot"),require("core.project.change_detection"),
        require("core.project.discovery")
end

function T.synthetic(dir,count)
    local root=dir.."/work"
    local build=root.."/build/test"
    T.write(root.."/CMakePresets.json",'{"include":["detail.json"]}')
    T.write(root.."/detail.json","{}")
    T.write(root.."/CMakeLists.txt","# original")
    T.write(build.."/compile_commands.json","[]")
    local f=R.fixture(root,build,count or 1)
    f.ctx.preset="test"
    local v={major=1,minor=1}
    local files={kind="cmakeFiles",version=v,paths=f.model.paths,
        inputs={{path="CMakeLists.txt"},{path="included.cmake"}}}
    T.write(root.."/included.cmake","# module")
    local ref={kind="cmakeFiles",version=v,jsonFile="inputs.json"}
    f.index.objects[2]=ref
    f.index.reply["cmakeFiles-v1"]=ref
    f.inputs=files
    f.root=root
    local sequence=0
    function f.publish()
        sequence=sequence+1
        T.write(f.dir.."inputs.json",vim.json.encode(files))
        f.write()
        R.publish(f.dir,sequence)
    end
    function f.read()
        local S,C,D=T.services()
        local op={}
        local before=assert(D.inspect_index(f.ctx))
        f.publish()
        local result,why=D.read(f.ctx,{context=f.ctx,success=true,before=before,operation=op,current=op})
        assert(result,vim.inspect(why))
        return assert(S.context(result)),result,assert(C.capture(f.ctx,result))
    end
    return f
end

function T.failure(code,value,err)
    assert(value==nil and err and err.code==code,vim.inspect(err))
end

function T.file(c)
    local key=assert(require("core.project.snapshot").key(c))
    local matches=vim.fn.glob(vim.fn.stdpath("state").."/cpp-observations-v1/*/"..key..".json",false,true)
    assert(#matches==1)
    return matches[1]
end

function T.configure(ctx,extra)
    local _,_,D=T.services()
    local root,build=ctx.root,ctx.build_dir
    for _,kind in ipairs({"codemodel-v2","cmakeFiles-v1"}) do
        T.write(build.."/.cmake/api/v1/query/"..kind,"")
    end
    local before,err=D.inspect_index(ctx)
    assert(before or err.code=="missing_reply")
    local args={"cmake","-G",ctx.generator,"-S",root,"-B",build}
    vim.list_extend(args,extra or {})
    local process=T.system(args,{cwd=root,text=true}):wait()
    assert(process.code==0,process.stderr)
    local op={}
    local result,why=D.read(ctx,{context=ctx,before=before or false,success=true,operation=op,current=op})
    assert(result,vim.inspect(why))
    return result
end

return T
