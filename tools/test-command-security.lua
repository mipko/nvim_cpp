local T=dofile("tools/test-env.lua")
local uv=vim.uv
local R=dofile("tools/test-reply.lua")
local script=uv.cwd().."/tools/compiler_probe.py"
local function fixture(dir)
    local cwd=dir.."/build/debug"
    local db=cwd.."/compile_commands.json"
    local path=dir.."/unit file.cpp"
    T.write(path,"int square(int x){return x*x;}\n")
    local e={directory=cwd,file=path,arguments={"/usr/bin/clang++","-O2","-c",path,"-o","unit.o"}}
    local function run(mode,reason,raw,digest)
        T.write(db,raw or vim.json.encode({e}))
        local r=T.system({"/usr/bin/python3","-I",script,mode,path,db,dir,digest or vim.fn.sha256(T.read(db))},{text=true,cwd=dir}):wait(15000)
        if reason then assert(r.code~=0 and r.stderr:find(reason,1,true),r.stderr)
        else assert(r.code==0,r.stderr) end
        assert(not uv.fs_stat(cwd.."/unit.o") and not uv.fs_stat(dir.."/marker"))
        return r.stdout
    end
    return e,run
end

T.group("trusted compiler paths, spaces, GCC and direct Clang probes",function(dir)
    local e,run=fixture(dir)
    assert(run("asm"):find("square"))
    assert(run("ir"):find("define"))
    run("vector")
    run("optimization")
    e.arguments[1]="/usr/bin/g++"
    assert(run("asm"):find("square"))
    e.arguments=nil
    e.command='clang++ -std=c++20 -c "'..e.file..'"'
    assert(run("asm"):find("square"))
    run("tidy")
    run("tidy-all")
end)

T.group("compiler rejects wrappers, redirects, plugins, response and forwarding flags",function(dir)
    local e,run=fixture(dir)
    for _,opt in ipairs({"-Xclang","-fplugin=local","-fpass-plugin=local","--config=test",
        "-Belsewhere","-Wl,test","-Wa,test","-save-temps","-o/tmp/file","@example","-include"}) do
        e.arguments[2]=opt
        run("asm",opt=="@example" and "response" or "unsupported")
    end
    e.arguments[1]=dir.."/clang++"
    run("asm","unsupported compiler")
    e.arguments[1]="ccache"
    run("asm","unsupported compiler")
    e.arguments=nil
    e.command='clang++ -c "'..e.file..'" ; touch ../marker'
    run("asm","unsupported")
end)

T.group("compiler database shape, directory, source and output binding",function(dir)
    local e,run=fixture(dir)
    run("asm","database changed",nil,vim.fn.sha256("old"))
    run("asm","invalid database","{}")
    run("asm","Expecting","[")
    e.arguments[6]="../outside.o"
    run("asm","outside project")
    e.arguments[4]="other.cpp"
    run("asm","unsupported")
    e.directory=dir
    run("asm","working directory")
end)

T.group("regular executable identity rejects changed, linked and writable candidates",function(dir)
    local stamp=require("core.cmake").artifact_stamp
    local path=dir.."/app"
    T.write(path,"inert")
    assert(not stamp(path))
    assert(uv.fs_chmod(path,448))
    local a=assert(stamp(path))
    T.write(path,"other")
    assert(stamp(path)~=a)
    assert(uv.fs_symlink(path,path.."alias") and not stamp(path.."alias"))
    assert(uv.fs_chmod(path,511) and not stamp(path))
    assert(uv.fs_chmod(path,448) and uv.fs_link(path,path.."link") and not stamp(path))
end)

T.group("File API refuses hard-linked reply objects",function(dir)
    local f=R.fixture(dir,dir.."/build",1)
    assert(uv.fs_link(f.dir.."model.json",dir.."/alias"))
    local r,err=require("core.project.discovery").read(f.ctx)
    assert(not r and err.code=="invalid_reference")
end)
T.group("CMake module maps never expand response files",function(dir)
    local e,run=fixture(dir)
    local obj="lib/CMakeFiles/sample.dir/unit.cpp.o"
    e.arguments[6]=obj
    table.insert(e.arguments,3,"@"..obj..".modmap")
    assert(run("asm"):find("square"))
    local map=e.directory.."/"..obj..".modmap"
    T.write(map,"")
    assert(run("asm"):find("square"))
    T.write(map,"-fplugin=bad")
    run("asm","nonempty")
    assert(uv.fs_unlink(map) and uv.fs_symlink(e.file,map))
    run("asm","unsafe link")
end)
T.group("duplicate sources need identical validated analysis arguments",function(dir)
    local e,run=fixture(dir)
    local other=vim.deepcopy(e)
    other.arguments[6]="other.o"
    assert(run("asm",nil,vim.json.encode({e,other})):find("square"))
    other.arguments[2]="-O3"
    run("asm","ambiguous source",vim.json.encode({e,other}))
end)
T.finish(7)
