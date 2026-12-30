-- Isolated, real dialog providers. Process policy and cleanup in test-env.
local T=dofile("tools/test-env.lua")
local api=vim.api
local function screen()
    return table.concat(api.nvim_buf_get_lines(0,0,-1,false),"\n")
end
local function key(k)
    assert(vim.fn.maparg(k,"n",false,true).callback,k.." "..screen())()
end
local function open(root)
    T.write(root.."/CMakeLists.txt","cmake_minimum_required(VERSION 3.25)\nproject(Portable LANGUAGES C CXX)\n")
    T.write(root.."/CMakePresets.json",[[{"version":6,"configurePresets":[
        {"name":"linux-debug","displayName":"Linux Debug","generator":"Ninja","binaryDir":"${sourceDir}/default"}]}]])
    local c=require("core.cmake")
    c.select_preset()
    return c
end
T.group("UXF4-01 singleton opens on compiler and Enter stays in form",function(root)
    local origin=api.nvim_get_current_win()
    local c=open(root)
    local form=api.nvim_get_current_win()
    local before=screen()
    key("<CR>")
    assert(vim.b.cpp_help_title=="Compiler" and screen():find("GCC") and screen():find("Clang"))
    key("<Down>") key("<Esc>")
    assert(screen()==before)
    assert(api.nvim_get_current_win()==form,"Unexpected singleton picker\n"..before.."\n"..screen())
    assert(before:find("Only available preset") and before:find("Linux Debug %(linux%-debug%)"))
    assert(before:find("> Preset default") and not before:find("Enter Confirm"))
    key("<Down>")
    assert(screen():find("ide%-linux%-debug%-gcc") and screen():find("> GCC"))
    key("<Esc>")
    assert(api.nvim_get_current_win()==origin and not c.project_context().preset and not vim.uv.fs_stat(root.."/build"))
end)

local function fixture(root,mock,count,assoc)
    mock(vim.o,"columns",148)
    mock(vim.o,"lines",46)
    local ui=require("core.project.dialog")
    mock(vim.ui,"select",ui.select)
    local h={calls=0,ui=ui,c=require("core.cmake"),origin=api.nvim_get_current_win()}
    mock(vim,"system",function(args,...)
        if args[1]=="cmake" and args[2]=="--preset" then h.calls=h.calls+1 end
        return T.system(args,...)
    end)
    local base={name="linux-debug",displayName="Linux Debug",generator="Ninja",binaryDir="${sourceDir}/default",
        cacheVariables={CMAKE_BUILD_TYPE="Debug"},environment={F4_ENV="kept"}}
    local list={base,{name="hidden",hidden=true},{name="disabled",inherits=base.name,condition=false}}
    for i=2,count do
        list[#list+1]={name="extra-"..i,displayName="Other Debug",inherits=base.name,binaryDir="${sourceDir}/out-${presetName}"}
    end
    local doc={version=6,configurePresets=list}
    if assoc then
        doc.buildPresets={{name="only-app",configurePreset=base.name,targets={"app"},jobs=2,environment={SPECIAL="build"}}}
        doc.testPresets={{name="only-one",configurePreset=base.name,filter={include={name="^one$"}},environment={SPECIAL="test"}}}
    end
    h.file=root.."/CMakePresets.json"
    h.doc=doc
    h.original=vim.json.encode(doc)
    T.write(h.file,h.original)
    T.write(root.."/CMakeLists.txt",[[cmake_minimum_required(VERSION 3.25)
project(Portable LANGUAGES C CXX)
if(NOT "$ENV{F4_ENV}" STREQUAL "kept")
  message(FATAL_ERROR "lost configure environment")
endif()
add_executable(app main.cpp)
enable_testing()
add_test(NAME one COMMAND app)
add_test(NAME two COMMAND app)
]])
    T.write(root.."/main.cpp","int main(){return 0;}\n")
    local mouse={}
    mock(vim.fn,"getmousepos",function() return mouse end)
    function h.click(text,win)
        win=win or api.nvim_get_current_win()
        for i,line in ipairs(api.nvim_buf_get_lines(api.nvim_win_get_buf(win),0,-1,false)) do
            local col=line:find(text,1,true)
            if col and (text~="Configure" or line:find("Cancel",1,true)) then
                mouse={line=i,wincol=col,column=col,winid=win}
                return key("<LeftMouse>")
            end
        end
        error(text.." missing from "..screen())
    end
    function h.wait()
        assert(vim.wait(30000,function() return not h.c.project_context().busy end))
        local p=h.c.project_context()
        assert(p.ready,vim.inspect(p))
        return p
    end
    function h.clean()
        assert(h.calls==0 and not h.c.project_context().preset)
        for _,name in ipairs({"default","build",".project.json","compile_commands.json"}) do
            assert(not vim.uv.fs_lstat(root.."/"..name))
        end
        assert(T.read(h.file)==h.original)
        assert(not vim.uv.fs_stat(vim.fn.stdpath("state").."/cpp-preferences-v1/"..vim.fn.sha256(root)..".json"))
    end
    h.c.select_preset()
    h.form=api.nvim_get_current_win()
    return h
end
local function text(s)
    assert(screen():find(s,1,true),s.." missing\n"..screen())
end
local function typein(s,k)
    api.nvim_buf_set_lines(0,0,-1,false,{s})
    key(k or "<CR>")
end
local function keys(...)
    for _,k in ipairs({...}) do key(k) end
end

T.group("UXF4-02 picker filters labels and IDs, scrolls and returns the exact pending choice",function(root,mock)
    local h=fixture(root,mock,43)
    key("<CR>")
    text("Selected") text("Enter Select") text("Esc Back")
    assert(not screen():find("hidden") and not screen():find("disabled"))
    key("j") text("> Other Debug") text("Selected")
    key("G") text("43 / 43")
    key("/") typein("extra-38")
    assert(api.nvim_get_current_win()==h.form)
    text("Other Debug (extra-38)") text("out-extra-38/")
    keys("<CR>","k","<Esc>")
    text("> Other Debug (extra-38)")
    keys("<CR>","/")
    typein("missing")
    text("No matches") text("Clear")
    keys("<C-u>","/") typein("linux debug")
    text("Linux Debug (linux-debug)")
    key("<Esc>") h.clean()
end)

T.group("UXF4-03 keyboard edits accept, restore, navigate and request exactly one configure",function(root,mock)
    local h=fixture(root,mock,2)
    keys("<CR>","<Down>","<CR>","<Tab>","<CR>","<Down>","<CR>")
    text("ide-extra-2-gcc")
    keys("<Tab>","<CR>") typein("should revert","<Esc>")
    text("ide-extra-2-gcc")
    key("<CR>") typein("my tree","<C-s>")
    text("> my tree")
    key("<CR>") typein("chosen tree","<Tab>")
    text("> m  Manage")
    keys("<S-Tab>","<CR>") typein("chosen tree")
    h.clean()
    keys("<Tab>","<Tab>","<Tab>","<Tab>","<Tab>","<Tab>","<Tab>","<Tab>","<CR>")
    local p=h.wait()
    assert(h.calls==1 and p.preset=="extra-2" and p.dir==root.."/chosen tree")
    assert(not vim.uv.fs_stat(root.."/out-extra-2") and T.read(h.file)==h.original)
end)

T.group("UXF4-04 pointer picker, search, change, cancel and configure hit areas",function(root,mock)
    local h=fixture(root,mock,3)
    h.click("Linux Debug")
    local picker=api.nvim_get_current_win()
    h.click("Search presets")
    h.click("extra-3",picker)
    text("Other Debug (extra-3)")
    h.click("Preset default") h.click("Clang")
    h.click("ide-extra")
    h.click("Cancel",h.form)
    assert(api.nvim_get_current_win()==h.origin)
    h.clean()
    h.c.select_preset()
    h.click("Linux Debug") h.click("extra-2") h.click("Preset default") h.click("GCC")
    h.clean()
    h.click("Configure")
    assert(h.wait().preset=="extra-2" and h.calls==1)
end)

T.group("UXF4-05 nested cancellation, singleton click, advanced Back and stale callback",function(root,mock)
    local h=fixture(root,mock,1,true)
    h.click("Linux Debug")
    assert(api.nvim_get_current_win()==h.form)
    keys("<Down>","<C-s>")
    text("> Back")
    local stale=vim.fn.maparg("<CR>","n",false,true).callback
    keys("<C-s>","<Esc>")
    text("ide-linux-debug-gcc")
    h.click("Other configurations")
    key("<Esc>")
    text("> Other configurations")
    keys("<Esc>")
    stale()
    assert(api.nvim_get_current_win()==h.origin)
    h.clean()
end)

T.group("UXF4-06 default directory explained and reserved paths and nonempty trees protected",function(root,mock)
    local h=fixture(root,mock,1)
    text("default/") text("Preset directory")
    key("?") text("Original preset build directory") text(root.."/default") key("<Esc>")
    keys("<Tab>") text("> m  Manage")
    keys("<S-Tab>","<Down>","<Tab>","<CR>") typein("default")
    text("Reserved preset directory")
    T.write(root.."/taken/keep","safe")
    key("<CR>") typein("taken")
    text("empty build directory")
    assert(T.read(root.."/taken/keep")=="safe")
    key("<Esc>") h.clean()
end)

T.group("UXF4-07 warning, direct CTest semantics, single-use Continue and changed preset refusal",function(root,mock,trace)
    local h=fixture(root,mock,1,true)
    keys("<Down>","<C-s>")
    text("Build preset   only-app") text("Test preset   only-one")
    key("<CR>")
    text("ide-linux-debug-gcc")
    keys("<C-s>","<Tab>","<CR>")
    text("> Preset default") text("default/")
    h.clean()
    key("<C-s>")
    local p=h.wait()
    assert(p.dir==root.."/default" and not p.variant)
    h.c.test() h.wait()
    assert(table.concat(trace):find("out of 1"),table.concat(trace))
    local before=T.read(p.dir.."/CMakeCache.txt")
    h.c.select_preset()
    h.click("Preset default") h.click("Clang") h.click("Configure")
    key("<S-Tab>") text("> Continue")
    local confirm=vim.fn.maparg("<CR>","n",false,true).callback
    confirm() confirm()
    local v=h.wait()
    assert(h.calls==2 and v.variant and T.read(p.dir.."/CMakeCache.txt")==before)
    h.c.test() h.wait()
    assert(table.concat(trace):find("out of 2"),table.concat(trace))
    h.doc.testPresets[1].environment.SPECIAL="changed"
    T.write(h.file,vim.json.encode(h.doc))
    package.loaded["core.cmake"]=nil
    local c=require("core.cmake")
    c.build()
    assert(vim.wait(3000,function() return not c.project_context().busy end))
    assert(not c.project_context().ready and h.calls==2 and table.concat(trace):find("F4"),table.concat(trace))
end)

T.group("UXF4-08 custom fields validate absolute paths, hide alternatives and respect pins",function(root,mock)
    local h=fixture(root,mock,1)
    h.click("Preset default") h.click("Custom compiler")
    key("<C-s>") text("absolute C executable")
    key("<CR>") typein("/usr/bin/clang","<Tab>")
    key("<CR>") typein("/usr/bin/clang++ -O2")
    text("without flags")
    h.click("Toolchain file")
    assert(not screen():find("clang++ %-O2"))
    local path=root.."/my toolchain.cmake"
    T.write(path,"set(CMAKE_C_COMPILER /usr/bin/gcc)\nset(CMAKE_CXX_COMPILER /usr/bin/g++)\n")
    keys("<S-Tab>","<CR>") typein(path)
    key("<C-s>")
    local p=h.wait()
    assert(vim.wait(2500,function() return h.c.project_context().compiler:find("GCC %d+%.") end) and h.calls==1)
    h.doc.configurePresets[1].toolchainFile=path
    T.write(h.file,vim.json.encode(h.doc))
    h.c.select_preset()
    h.click("Preset default") h.click("Clang") key("<C-s>")
    text("Use Project default")
    key("<Esc>")
    assert(h.calls==1)
end)

T.group("UXF4-09 native sibling previews cover all nine presets and preserve sanitizer choices",function(root,mock)
    local dir=root.."/native"
    local model=require("core.project.model").new({name="Native",standard=20})
    local files,dirs=require("core.project.generator").plan(model)
    assert(require("core.project.transactions").create(dir,files,dirs))
    vim.cmd.cd(dir)
    local cat=require("core.project.configuration").catalog(dir)
    assert(#cat.names==9)
    mock(vim.ui,"select",require("core.project.dialog").select)
    mock(vim.o,"columns",148)
    mock(vim.o,"lines",46)
    require("core.cmake").select_preset()
    for _,id in ipairs(cat.names) do
        keys("<CR>","/") typein(id)
        text("build/"..id.."/")
        keys("<Tab>","<Down>")
        if id:match("^gcc") then key("<Down>") end
        local s=cat.entries[id]
        if s.sanitizers and s.sanitizers~="" then
            text("Use Project default")
            text(id)
        else
            local other=id:gsub("^%w+",id:match("^gcc") and "clang" or "gcc")
            text("build/"..other.."/")
        end
        key("<S-Tab>")
    end
    key("<Esc>")
    assert(T.read(dir.."/CMakePresets.json")==files["CMakePresets.json"])
end)

T.group("UXF4-10 resize, compact layout, indexed fields and full path details",function(root,mock)
    local h=fixture(root,mock,35,true)
    local function size(w,l)
        vim.o.columns=w vim.o.lines=l
        vim.g.cpp_ascii=w<148
        api.nvim_exec_autocmds("VimResized",{})
        local cfg=api.nvim_win_get_config(0)
        assert(cfg.width<=106 and cfg.height<=l-3)
        local lines=api.nvim_buf_get_lines(0,0,-1,false)
        assert(#lines<=cfg.height)
        for _,line in ipairs(lines) do
            assert(vim.fn.strdisplaywidth(line)<=cfg.width,line)
            if vim.g.cpp_ascii then assert(not line:find("[\128-\255]")) end
        end
    end
    for _,dim in ipairs({{148,46},{100,34},{80,24},{58,18}}) do
        size(unpack(dim))
        text("Ctrl+S") text("Cancel") text("Configure") text("Other")
        key("<CR>")
        size(58,18) key("G") text("Enter Select")
        size(unpack(dim)) text("Esc Back")
        assert(not screen():find("Cancel") and not screen():find("j/k"),screen())
        key("<Esc>")
    end
    keys("<Tab>","<Down>","<Tab>","<CR>")
    typein("build/"..string.rep("version",12))
    key("?") text(root)
    keys("<Esc>","<C-s>")
    size(58,18)
    text("Continue") text("Use project default") text("Esc Back") text("Enter Activate")
    keys("<Esc>","<Esc>") h.clean()
end)

T.group("UXF4-11 changed review context and copied compiler cache never authorize dispatch",function(root,mock)
    local h=fixture(root,mock,1,true)
    keys("<Down>","<C-s>")
    mock(vim.env,"CFLAGS","-g")
    keys("<S-Tab>","<CR>")
    text("Configuration changed")
    h.clean()
    h.click("Configure")
    h.click("Continue")
    local p=h.wait()
    local old=root.."/moved"
    assert(vim.uv.fs_rename(p.dir,old))
    T.write(p.dir.."/CMakeCache.txt",T.read(old.."/CMakeCache.txt"))
    h.c.select_preset()
    h.click("Preset default") h.click("GCC") key("<C-s>")
    text("identity changed")
    key("<Esc>")
    assert(h.calls==1 and T.read(p.dir.."/CMakeCache.txt")==T.read(old.."/CMakeCache.txt"))
end)
T.finish(11)
