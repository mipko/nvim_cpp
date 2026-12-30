-- Exercise the production providers and engine together, with real disposable CMake roots.
local T=dofile("tools/test-env.lua")
local api=vim.api
local cm=[[cmake_minimum_required(VERSION 3.22)
project(Sample LANGUAGES CXX)
file(APPEND "${CMAKE_SOURCE_DIR}/marker" "configure\n")
add_library(lib STATIC a.cpp a.hpp)
add_executable(App main.cpp)
add_executable(Other main.cpp)
target_link_libraries(App PRIVATE lib)
]]
local function fixture(root,mock)
    for path,text in pairs({["CMakeLists.txt"]=cm,["main.cpp"]="int main(){return 0;}\n",
        ["a.cpp"]="int a;\n",["a.hpp"]="extern int a;\n"}) do T.write(root.."/"..path,text) end
    local dialog=require("core.project.dialog")
    local interactions={}
    mock(vim.ui,"select",function(items,options,done)
        interactions[#interactions+1]=options.prompt
        dialog.select(items,options,done)
    end)
    mock(vim.fn,"inputlist",function() error("Numbered list") end)
    mock(vim.fn,"input",function() error("Command-line question") end)
    vim.cmd.edit(root.."/main.cpp")
    local metadata=require("core.project.metadata")
    metadata.activate()
    return metadata,require("core.cmake"),interactions
end
local function key(name)
    local map=vim.fn.maparg(name,"n",false,true)
    assert(map.buffer==1 and map.callback,name)
    map.callback()
end
local function float(title)
    local w=api.nvim_win_get_config(0)
    assert(w.relative=="editor" and w.title[1][1]==(" "..title.." ") and w.border)
    return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
end
local function wait(c,trace)
    assert(vim.wait(30000,function() return not c.project_context().busy end),table.concat(trace))
    assert(c.project_context().ready,table.concat(trace))
end

T.group("automatic recognition, presetless view, ordinary subdirectory and independent child",function(dir,mock)
    local m,c,ui=fixture(dir,mock)
    local path=dir.."/.project.json"
    assert(not vim.uv.fs_stat(path))
    T.write(dir.."/lib/CMakeLists.txt","add_library(b INTERFACE)\n")
    T.write(dir.."/lib/a.h","")
    assert(m.root(dir.."/lib/a.h")==dir)
    vim.cmd.edit(dir.."/a.hpp")
    m.activate()
    assert(not vim.uv.fs_stat(path) and c.project_context().root==dir and #ui==0)
    T.write(dir.."/lib/CMakePresets.json",T.presets("debug"))
    assert(m.root(dir.."/lib/a.h")==dir.."/lib" and not vim.uv.fs_stat(dir.."/lib/.project.json"))
    assert(not vim.uv.fs_stat(dir.."/marker") and not vim.uv.fs_stat(dir.."/CMakePresets.json"))
    assert(T.read(dir.."/CMakeLists.txt")==cm)
end)

T.group("native preset target launch, restart and external graph refresh without conversion",function(dir,mock,trace)
    local doc=vim.json.decode(T.presets("debug"))
    doc.configurePresets[2]={name="release",generator="Ninja",binaryDir="${sourceDir}/build/release"}
    T.write(dir.."/CMakePresets.json",vim.json.encode(doc))
    local m,c,ui=fixture(dir,mock)
    local calls=0
    mock(vim,"system",function(...)
        calls=calls+1
        return T.system(...)
    end)
    local origin=api.nvim_get_current_win()
    c.select_target()
    assert(calls==0 and #ui==0 and trace[#trace]=="No configured preset. Press F4 to configure.")
    c.select_preset()
    assert(float("Build Configuration"):find("debug"))
    key("<CR>")
    assert(float("Choose CMake Preset"):find("debug"))
    key("<Esc>")
    key("<Esc>")
    assert(calls==0 and not c.project_context().preset and api.nvim_get_current_win()==origin)
    c.select_preset()
    key("<CR>") key("<CR>") key("<C-s>")
    wait(c,trace)
    assert(calls==1 and #ui==2 and api.nvim_get_current_win()==origin)
    local function view()
        assert(not vim.uv.fs_stat(dir.."/.project.json"))
        local ctx=c.project_context()
        return m.project(dir,assert(require("core.project.discovery").read({root=dir,build_dir=ctx.dir,preset=ctx.preset})))
    end
    assert(view().active.preset=="debug" and #view().targets==3)
    c.select_target()
    local options=float("Select Build Target")
    assert(options:find("all%s+All targets%s+✓ Active") and options:find("lib") and options:find("App"))
    key("j") key("<Esc>")
    assert(c.project_context().target=="all")
    local executable
    c.build_and_resolve(function(path) executable=path end)
    wait(c,trace)
    assert(float("Select Executable"):find("Other"))
    key("<Down>") key("<CR>")
    assert(executable:match("/Other$") and c.project_context().launch=="Other")
    c.select_target()
    key("j") key("<CR>")
    local state=c.project_context()
    assert(calls==2 and #ui==5 and state.target=="App" and state.preset=="debug" and state.launch=="Other")
    package.loaded["core.cmake"]=nil
    c=require("core.cmake")
    state=c.project_context()
    assert(state.target=="App" and state.launch=="Other" and state.preset=="debug" and not state.ready)
    c.select_target()
    assert(float("Select Build Target"):find("App%s+Executable%s+✓ Active"))
    key("<Esc>")
    assert(calls==2 and #ui==6)
    c.build()
    wait(c,trace)
    local changed=cm.."add_library(newlib INTERFACE)\n"
    T.write(dir.."/CMakeLists.txt",changed)
    c.build()
    wait(c,trace)
    assert(calls==6 and #ui==6 and T.read(dir.."/CMakeLists.txt")==changed)
    local targets={}
    for _,t in ipairs(view().targets) do targets[t.name]=t end
    assert(targets.newlib.origin=="external" and #targets.lib.headers==1 and #targets.App.dependencies>0)
    assert(api.nvim_get_current_win()==origin and not table.concat(trace):find("Press ENTER"))
end)

T.group("changed or malformed metadata and symlinks remain intact",function(dir,mock)
    local m=fixture(dir,mock)
    local path=dir.."/.project.json"
    local view=m.project(dir)
    view.revision=require("core.project.reconciliation_model").hash(view)
    view.name="edited"
    for _,bytes in ipairs({vim.json.encode(view),"{invalid"}) do
        T.write(path,bytes)
        assert(not m.external(bytes) and require("core.project.baseline").inspect(dir).state=="recover" and T.read(path)==bytes)
    end
    assert(vim.uv.fs_unlink(path) and vim.uv.fs_symlink(dir.."/main.cpp",path))
    assert(not pcall(require("core.project.baseline").inspect,dir) and vim.uv.fs_readlink(path)==dir.."/main.cpp")
    assert(vim.uv.fs_unlink(path))
    vim.cmd.edit(path)
    api.nvim_buf_set_lines(0,0,-1,false,{"unsaved"})
    assert(not pcall(require("core.project.baseline").recheck,require("core.project.baseline").inspect(dir)) and not vim.uv.fs_lstat(path) and vim.bo.modified)
end)

T.group("header-only projects configure without a fabricated database",function(dir,mock,trace)
    local _,c,ui=fixture(dir,mock)
    T.write(dir.."/CMakeLists.txt",[[cmake_minimum_required(VERSION 3.22)
project(Headers LANGUAGES CXX)
add_library(headers INTERFACE)
target_sources(headers INTERFACE a.hpp)
]])
    mock(vim,"system",T.system)
    c.select_preset()
    assert(float("Build Configuration"):find("No preset"))
    -- Reach the pinned action through the new Presets and Configure groups.
    key("<S-Tab>") key("<S-Tab>") key("<S-Tab>")
    assert(float("Build Configuration"):find("> Other config"))
    key("<CR>")
    assert(float("Configure Existing CMake Project"):find("Create a build configuration"))
    key("<CR>")
    float("Create Build Configuration")
    key("<C-s>")
    wait(c,trace)
    local view=require("core.project.metadata").project(dir,assert(require("core.project.discovery").read({root=dir,build_dir=c.project_context().dir})))
    assert(view.name=="Headers" and view.targets[1].name=="headers" and #ui==0)
    assert(not vim.uv.fs_lstat(dir.."/compile_commands.json"))
end)
T.group("opt-in saves refuse files changed on disk and never write metadata",function(dir,mock)
    local E=require("core.execution")
    E.track_saves()
    fixture(dir,mock)
    local source=api.nvim_get_current_buf()
    api.nvim_buf_set_lines(source,0,-1,false,{"unsaved"})
    local path=dir.."/.project.json"
    T.write(path,"metadata on disk")
    local before=T.read(path)
    vim.cmd("hide edit "..path)
    api.nvim_buf_set_lines(0,0,-1,false,{"metadata"})
    T.write(dir.."/main.cpp","external")
    vim.g.cpp_save_before_build=true
    local ok,err=E.prepare(dir,function() return true end)
    vim.g.cpp_save_before_build=nil
    assert(not ok and err:find("save manually") and vim.bo.modified and vim.bo[source].modified)
    assert(T.read(path)==before and T.read(dir.."/main.cpp")=="external")
end)

T.group("form, nested folder, dynamic values, primary action, cancellation and scratch cleanup",function(dir)
    local dialog=require("core.project.dialog")
    local origin=api.nvim_get_current_win()
    local count=#api.nvim_list_bufs()
    local received
    local function open()
        return dialog.open({title="Sample",fields={
            {name="kind",type="radio",label="Kind",options={"first","second"}},
            {name="source",type="directory",default=dir,label="Folder"},
            {name="link",type="checkbox",label="Link",visible=function(v) return v.kind=="second" end},
        },submit_label="Add Item",on_submit=function(v) received=v end})
    end
    for i=1,3 do
        local d=open()
        assert(not float("Sample"):find("Link"))
        key("<Right>")
        assert(float("Sample"):find("Link"))
        key("<Tab>") key("<CR>")
        assert(float("Select Folder"):find("New Folder"))
        key("<Esc>")
        assert(api.nvim_get_current_win()==d.win and d.focus=="source")
        key("<Tab>") key("<Space>")
        assert(float("Sample"):find("✓%] Link"))
        key("<Tab>") key("e") key("<Space>")
        assert(not received and dialog.active())
        if i==3 then key("<CR>") else key("<Esc>") end
        assert(api.nvim_get_current_win()==origin and #api.nvim_list_bufs()==count)
    end
    assert(received.kind=="second" and received.link and received.source==dir)
end)

T.group("real counterpart picker survives its own window changes and opens selected file",function(dir,mock)
    local _,_,ui=fixture(dir,mock)
    local path=dir.."/a.hh"
    T.write(path,"")
    local origin=api.nvim_get_current_win()
    vim.cmd.edit(dir.."/a.cpp")
    vim.bo.modified=true
    local dirty=api.nvim_get_current_buf()
    local cp=require("core.project.counterpart")
    cp.switch()
    assert(float("Switch Header / Source"):find("a.hh"))
    key("<Esc>")
    assert(api.nvim_get_current_buf()==dirty)
    cp.switch()
    key("<End>") key("<CR>")
    assert(#ui==2 and api.nvim_get_current_win()==origin and api.nvim_buf_get_name(0)==dir.."/a.hpp")
    assert(vim.bo[dirty].modified and not vim.uv.fs_stat(dir.."/marker"))
end)
T.finish(7)
