-- No CMake execution, graph mutation, or query writes while reviewing.
local M={}
local uv=vim.uv
local E=require("core.execution")
local C=require("core.project.configuration")
local IO=require("core.project.observation_io")
local P=require("core.project.presets")
local Sheet=require("core.project.sheet")
local S=require("core.project.surface")

function M.tool()
    local stamp=require("core.project.compiler_identity").stamp
    local path=vim.fn.exepath("cmake")
    local id,real=stamp(path)
    if id and vim.env.NVIM_CPP_ROOT and path==vim.env.NVIM_CPP_ROOT.."/bin/cmake" then
        local bytes=IO.read(vim.env.NVIM_CPP_ROOT,path,4096)
        local target=bytes and bytes:match('^#!/bin/sh\nexec (/[^%s]+) "%$@"\n?$')
        if target then
            local engine,canonical=stamp(target)
            if engine then return id..engine,canonical end
        end
    end
    return id,real
end

local function checked(path,kind)
    local st=uv.fs_lstat(path)
    assert(st and st.type==kind and (kind~="file" or st.nlink==1) and uv.fs_realpath(path)==path,
        "Unsafe or missing "..vim.fs.basename(path)..". Use normal Configure.")
    return st
end
local function overlap(a,b) return IO.inside(a,b) or IO.inside(b,a) end
-- Dock creation can run WinEnter/BufEnter hooks. Check the frozen tree once
-- more after those hooks and immediately before handing argv to vim.system.
function M.dispatch(plan)
    local root,dir=plan.root,plan.dir
    C.check_path(dir.."/.cmake/api/v1/query/client-nvim-cpp")
    assert(E.identity(dir)==plan.identity and M.tool()==plan.tool
        and IO.stamp(checked(dir.."/CMakeCache.txt","file"))==plan.cache
        and IO.identity(checked(dir.."/CMakeFiles","directory"))==plan.files
        and #E.dirty(root)==0 and not require("core.project.journal").pending(root)
        and C.environment()==plan.environment and select(2,P.scope(root,C.decode))==plan.hash,
        "Reset scope changed. Review again.")
end

function M.plan(p,projects)
    assert(p and p.ready and p.cache and not p.attached and p.last_discovery and p.last_inputs,
        "Configure and verify this tree first.")
    local root,dir=p.root,p.dir
    assert(require("core.cmake").can_switch_project())
    assert(E.root()==root and E.identity(root)==p.identity and not require("core.project.journal").pending(root),
        "Project changed or reserved. Check ProjectRecover.")
    assert(#E.dirty(root)==0,"Save project changes before resetting the cache.")
    local version=p.last_discovery.cmakeVersion
    local tool,real=M.tool()
    assert(tool and tool==p.cmakeTool and real==uv.fs_realpath(p.last_discovery.cmakeExecutable)
        and version and (version.major>3 or version.major==3 and version.minor>=24),
        "Requires verified CMake 3.24 or newer. Use normal Configure.")
    assert(p.persistence=="recorded" and C.environment()==p.environment and not p.invalid and not p.verification,"Configuration changed. Configure again.")
    C.check_path(dir)
    assert(dir~="/" and not IO.inside(dir,root) and not IO.inside(dir,uv.os_homedir())
        and not dir:find("/CMakeFiles/") and not dir:find("/%.cmake/") and not dir:find("/%.git/")
        and not uv.fs_lstat(dir.."/CMakeLists.txt") and not uv.fs_lstat(dir.."/.git"),"Unsafe or in-source build tree.")
    local id=E.identity(dir)
    assert(id and id==p.last_inputs.buildIdentity,"Build directory replaced. Use normal Configure.")
    local cache=IO.stamp(checked(dir.."/CMakeCache.txt","file"))
    local files=IO.identity(checked(dir.."/CMakeFiles","directory"))
    C.check_path(dir.."/.cmake/api/v1/query/client-nvim-cpp")
    C.check_path(dir.."/.cmake/api/v1/reply")
    local existing=assert(C.cache(root,dir))
    assert(existing.digest==p.cache.digest,"Cache changed. Use normal Configure.")
    for name,q in pairs(projects) do
        if name~=root then
            assert(not IO.inside(dir,name) and not (q.dir and overlap(dir,q.dir)),"Conflicting build ownership.")
        end
    end
    local parent=vim.fs.dirname(dir)
    while parent~="/" and parent~=root do
        assert(not uv.fs_lstat(parent.."/CMakeCache.txt") and not uv.fs_lstat(parent.."/CMakeLists.txt"),
            "Nested build or project. Choose a separate directory.")
        parent=vim.fs.dirname(parent)
    end
    local dirs,hash=P.scope(root,C.decode)
    local s=p.settings
    if not p.tree or p.variant then
        assert(hash==s.hash and (p.variant or dirs[p.preset]==dir),"Preset changed. Use normal Configure.")
    else assert(p.direct,"Original direct options unknown. Use ordinary Configure.") end
    for name,path in pairs(dirs) do
        if name~=p.preset or p.tree then
            assert(not overlap(dir,uv.fs_realpath(path) or path),"Shared build tree with "..name..". Choose a separate directory.")
        end
    end
    local proof,why=require("core.project.discovery").verify({root=root,build_dir=dir,preset=p.preset},p.last_discovery)
    assert(proof,why and why.message or "Graph changed. Configure again.")
    local changes=require("core.project.change_detection")
    local inputs=assert(changes.capture({root=root,build_dir=dir,preset=p.preset},p.last_inputs))
    assert(not changes.compare(p.last_inputs,inputs).build,"Tracked inputs changed. Configure again.")
    return {root=root,dir=dir,identity=id,environment=p.environment,cache=cache,files=files,hash=hash,tool=tool,preset=p.preset,
        generation=p.last_discovery.index.name,configuration=p.configuration,target=p.target,tab=vim.api.nvim_get_current_tabpage(),
        cwd=vim.fn.getcwd(),scope=p.multi and existing.CMAKE_CONFIGURATION_TYPES or nil}
end

local help={"CMake --fresh resets the cache. It may remove object files under CMakeFiles/.",
    "FetchContent may repeat download, update and patch steps, especially with CMP0168 NEW.",
    "Project code may write files and access the network. Continue only for trusted projects.",
    "This is not a clean build or full tree wipe. Cache removal cannot be undone. No build follows."}
function M.ask(p,plan,confirm)
    return Sheet.open({title="Reconfigure from scratch?",width=76,preset=true,amber=true,focus="cancel",z=88,
        controls=function(d,bind)
            for _,key in ipairs({"?","<F1>"}) do
                bind(key,"Reset impact",function() require("core.project.preset_pages").lines("Cache Reset",help) end)
            end
        end,
        draw=function(d)
            d.project=p.name
            d:line((p.tree and not p.variant and "Direct        " or "Preset        ")..plan.preset,"IdeAccent")
            d:line("Build tree    "..plan.dir)
            if plan.scope then d:line("All configs   "..plan.scope,"IdeWarn") end
            d.rows[#d.rows+1]=S.rule(d.w)
            d:line(d.w<56 and "CMake recreates CMakeCache.txt and CMakeFiles/." or
                "CMake will recreate CMakeCache.txt and CMakeFiles/.")
            d:line("Cache-only settings will be lost.","IdeWarn")
            d:line("Dependencies may be downloaded again.","IdeLabel")
            d:button("cancel","Cancel",function() d:close() end)
            d:button("fresh","Reconfigure Fresh",function() d:close(confirm) end)
            d.hint="Tab Move   Enter Select   Esc Cancel   ? Impact"
        end})
end
return M
