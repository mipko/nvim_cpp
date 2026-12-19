-- Minimal, internally consistent shared codemodel 2.2. A mock configure must
-- publish an actual new index, even when model bytes have not changed.
local T = dofile("tools/test-env.lua")
local R = {}

function R.fixture(root, build, count)
    local reply = build .. "/.cmake/api/v1/reply/"
    if not vim.uv.fs_stat(build.."/CMakeCache.txt") then
        T.write(build.."/CMakeCache.txt","PROJECT_SANITIZERS:STRING=\nCMAKE_GENERATOR:INTERNAL=Ninja\nCMAKE_HOME_DIRECTORY:INTERNAL="..root..
            "\nCMAKE_CACHEFILE_DIR:INTERNAL="..build.."\n")
    end
    local version = { major=2, minor=2 }
    local members, refs, objects = {}, {}, {}
    for i=1,count or 0 do
        local name, id = "app"..i, "id"..i
        members[i] = i-1
        refs[i] = {name=name,id=id,jsonFile=name..".json",projectIndex=0,directoryIndex=0}
        objects[i] = {
            name=name, id=id, type="EXECUTABLE", artifacts={{path=name}},
            sources={}, paths={source=".",build="."}, backtraceGraph={files={},commands={},nodes={}},
        }
    end
    local config = {
        name="", targets=refs,
        directories={{source=".",build=".",projectIndex=0,targetIndexes=members}},
        projects={{name="Sample",directoryIndexes={0},targetIndexes=members}},
    }
    local model = {kind="codemodel",version=version,paths={source=root,build=build},configurations={config}}
    local index = {
        cmake={generator={name="Ninja",multiConfig=false},version={major=3,minor=20,patch=0,string="3.20.0",suffix="",isDirty=false}},
        reply={["codemodel-v2"]={kind="codemodel",version=version,jsonFile="model.json"}},
    }
    index.cmake.paths={cmake="/bin/cmake",ctest="/bin/ctest",cpack="/bin/cpack",root="/cmake"}
    index.objects={index.reply["codemodel-v2"]}
    local f = {dir=reply,ctx={root=root,build_dir=build},index=index,model=model,
        config=config,objects=objects,version=version}
    function f.write()
        T.write(reply.."index-x.json",vim.json.encode(index))
        T.write(reply.."model.json",vim.json.encode(model))
        for i,obj in ipairs(objects) do T.write(reply.."app"..i..".json",vim.json.encode(obj)) end
    end
    f.write()
    return f
end

function R.publish(reply, n)
    T.write(reply..("index-x%05d.json"):format(n),T.read(reply.."index-x.json"))
end

return R
