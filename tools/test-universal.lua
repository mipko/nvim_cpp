-- Real projects in test-env temporary roots. Never read the user's build tree.
local T=dofile("tools/test-env.lua")
local uv=vim.uv
local function fixture(dir,mock)
    mock(vim,"system",T.system)
    T.write(dir.."/main.cpp","int main(){return 0;}\n")
    T.write(dir.."/CMakeLists.txt",[[cmake_minimum_required(VERSION 3.25)
project(Portable LANGUAGES CXX)
add_executable(sample main.cpp)
set_target_properties(sample PROPERTIES OUTPUT_NAME "real-name")
enable_testing()
add_test(NAME smoke COMMAND sample)
]])
    T.write(dir.."/presets/base.json",[[{"version":6,"configurePresets":[
      {"name":"common","hidden":true,"generator":"Ninja","binaryDir":"${sourceDir}/out path/${presetName}",
        "cacheVariables":{"CMAKE_BUILD_TYPE":"Debug"}},
      {"name":"second","hidden":true,"cacheVariables":{"CMAKE_BUILD_TYPE":"Release"}}]}]])
    T.write(dir.."/CMakePresets.json",[[{"version":6,"include":["presets/base.json"],
      "configurePresets":[{"name":"ordinary","inherits":["common","second"]},
        {"name":"skip","condition":false,"inherits":"common"}],
      "buildPresets":[{"name":"compile","configurePreset":"ordinary","targets":["sample"]}],
      "testPresets":[{"name":"verify","configurePreset":"ordinary"}]}]])
    local b=require("core.project.baseline")
    local engine=require("core.cmake")
    local function apply(v,s,mode)
        local status,reason,active
        engine.integration(dir,s,function(p)
            active=p
            b.publish(v,p,mode)
        end,function(code,err) status,reason=code,err end,function() b.recheck(v) end)
        assert(vim.wait(30000,function() return status end))
        assert(status=="completed",reason)
        return active
    end
    return b,engine,apply
end

T.group("external inspection and real inherited configure do not adopt",function(dir,mock)
    local b,e,apply=fixture(dir,mock)
    local v=b.inspect(dir)
    assert(v.state=="external" and vim.deep_equal(v.catalog.names,{"ordinary"}))
    local s=v.catalog.entries.ordinary
    assert(s.configuration=="Debug" and not uv.fs_stat(s.dir))
    assert(not uv.fs_stat(dir.."/.project.json"))
    local p=apply(v,s,"convert")
    assert(p.settings.buildPreset=="compile" and p.settings.testPreset=="verify")
    assert(p.dir==dir.."/out path/ordinary" and p.available.sample.executable==p.dir.."/real-name")
    assert(b.inspect(dir).state=="clean")
    local file=dir.."/CMakeLists.txt"
    local original=T.read(file)
    local change=original.."add_library(added INTERFACE)\n"
    T.write(file,change)
    local drift=b.inspect(dir)
    assert(drift.state~="clean")
    local manifest=T.read(dir.."/.project.json")
    T.write(file,change.."# concurrent\n")
    assert(not pcall(b.recheck,drift))
    assert(T.read(dir.."/.project.json")==manifest)
    T.write(file,change)
    apply(b.inspect(dir),s,"update")
    assert(T.read(file)==change and b.inspect(dir).state=="clean")
    local saved=T.read(dir.."/.project.json")
    T.write(file,original)
    local plan=b.inspect(dir)
    b.restore(plan,{name=s.name,dir=s.dir})
    assert(T.read(file)==change)
    -- An interruption here must leave exact evidence, never advance metadata.
    local j=require("core.project.journal")
    assert(j.pending(dir) and b.inspect(dir).state=="recover")
    assert(j.abort(plan.journal))
    assert(not j.pending(dir) and T.read(file)==original and T.read(dir.."/.project.json")==saved)
    local include=dir.."/presets/base.json"
    plan=b.inspect(dir)
    T.write(include,T.read(include).." ")
    assert(not pcall(b.recheck,plan))
end)

T.group("presetless multi-config switch preserves cache and verifies actual artifacts",function(dir,mock)
    local b,e,apply=fixture(dir,mock)
    assert(uv.fs_unlink(dir.."/CMakePresets.json"))
    local s={name="Local",tree=true,new=true,dir=dir.."/bin path",generator="Ninja Multi-Config",
        args={"-G","Ninja Multi-Config","-DCMAKE_CONFIGURATION_TYPES=Debug;Profile"},selected="Debug"}
    local p=apply(b.inspect(dir),s,"convert")
    local before=p.cache.digest
    assert(p.multi and p.configuration=="Debug")
    mock(vim.ui,"select",function(names,opts,cb)
        assert(vim.tbl_contains(names,"Profile"))
        cb("Profile")
    end)
    e.choose_configuration()
    assert(p.configuration=="Profile" and p.cache.digest==before)
    e.test()
    assert(vim.wait(30000,function() return not p.busy end))
    assert(vim.fn.executable(s.dir.."/Profile/real-name")==1)
    assert(not uv.fs_stat(dir.."/CMakePresets.json"))
    local other=dir.."/other"
    vim.fn.mkdir(other)
    assert(not pcall(require("core.project.configuration").tree,other,s.dir))
end)

T.group("malformed and unsafe metadata are preserved and nested roots isolated",function(dir,mock)
    local b=fixture(dir,mock)
    local file=dir.."/.project.json"
    T.write(file,"{")
    assert(b.inspect(dir).state=="recover" and T.read(file)=="{")
    local child=dir.."/child"
    T.write(child.."/CMakeLists.txt","project(Other)\n")
    T.write(child.."/.project.json","{")
    assert(require("core.project.metadata").root(child)==child)
    assert(uv.fs_unlink(file) and uv.fs_symlink(child.."/.project.json",file))
    assert(not pcall(b.inspect,dir) and T.read(file)=="{")
end)
T.finish(3)
