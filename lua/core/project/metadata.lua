-- Schema 2 is an IDE view of externally authored CMake. It carries no
-- generated declarations. Only schema 1 can enter the fragment editor.
local M={}
local uv,api=vim.uv,vim.api
local IO=require("core.project.observation_io")
local config=require("core.project.configuration")
local E=require("core.execution")
local limit=2097152
local function digest(t) return require("core.project.reconciliation_model").hash(t) end

function M.external(bytes)
    if not bytes then return end
    local ok,v=pcall(config.decode,bytes)
    if not ok or type(v)~="table" or v.schema_version~=2 or v.kind~="cmake" then return end
    local revision=v.revision
    v.revision=nil
    if type(v.name)=="string" and type(revision)=="string" and revision==digest(v) then
        v.revision=revision
        return v
    end
end

function M.project(root,result,configuration)
    local ok,choices,direct=pcall(config.choices,root)
    local view={schema_version=2,kind="cmake",name=vim.fs.basename(root),
        presets=ok and not direct and choices or {},configurations=ok and direct and choices or {},
        active=vim.NIL,targets=vim.NIL}
    if not result then return view end
    local c=assert(require("core.project.discovery").select(result,configuration))
    view.name=c.projects[1].name
    view.active={preset=result.context.preset,configuration=c.name,generator=result.generator.name}
    view.targets={}
    for _,set in ipairs({c.targets,c.abstractTargets}) do
        for _,t in ipairs(set) do
            local target={name=t.name,type=t.type,origin="external",directory=t.paths.source,
                imported=t.imported or false,abstract=t.abstract or false,
                sources={},headers={},generated={},external={},dependencies={}}
            table.insert(view.targets,target)
            local seen={}
            for _,files in ipairs({t.sources,t.interfaceSources}) do
                for _,f in ipairs(files) do
                    if not seen[f.path] then
                        seen[f.path]=true
                        local key=f.generated and "generated" or f.location~="workspace" and "external"
                            or require("core.project.navigation_model").kind(f.path)=="header" and "headers" or "sources"
                        table.insert(target[key],f.path)
                    end
                end
            end
            for _,kind in ipairs({"dependencies","linkLibraries","interfaceLinkLibraries","compileDependencies",
                "interfaceCompileDependencies","orderDependencies","objectDependencies"}) do
                for _,edge in ipairs(t[kind] or {}) do
                    local other=c.byId[edge.id]
                    if edge.id then
                        table.insert(target.dependencies,{kind=kind,name=other and other.name or vim.NIL,
                            directory=other and other.paths.source or vim.NIL})
                    end
                end
            end
        end
    end
    return view
end

-- Use the installed Tree-sitter CMake grammar only to distinguish a nested
-- top-level project() from an ordinary subdirectory. Never evaluate CMake.
local function independent(dir)
    if uv.fs_lstat(dir.."/.project.json") or uv.fs_lstat(dir.."/CMakePresets.json")
        or uv.fs_lstat(dir.."/.git") then return true end
    local ok,found=pcall(function()
        local bytes=assert(IO.read(dir,dir.."/CMakeLists.txt",limit))
        local parser=vim.treesitter.get_string_parser(bytes,"cmake")
        for node in parser:parse()[1]:root():iter_children() do
            if node:type()=="normal_command" then
                local first=node:named_child(0)
                if first and vim.treesitter.get_node_text(first,bytes):lower()=="project" then return true end
            end
        end
    end)
    return ok and found
end

function M.root(path)
    local root=vim.fs.root(path,"CMakeLists.txt")
    while root and root~="/" do
        if not require("core.project.navigation_model").regular(root.."/CMakeLists.txt") then return end
        local parent=vim.fs.root(vim.fs.dirname(root),"CMakeLists.txt")
        if not parent or independent(root) then return root end
        root=parent
    end
end

function M.activate()
    if vim.bo.buftype~="" then return end
    local name=api.nvim_buf_get_name(0)
    if not require("core.project.navigation_model").kind(name) and vim.fs.basename(name)~="CMakeLists.txt" then return end
    local path=uv.fs_realpath(name) or name
    if path:find("/CMakeFiles/",1,true) or path:find("/_deps/",1,true) then return end
    local root=M.root(path)
    local engine=require("core.cmake")
    vim.b.cpp_source_root=root
    vim.b.cpp_outside_project=not root
    -- Switching open documents is not a request to activate a project.
    local session=require("core.project.session")
    if M.browsing or session.staging then return end
    if session.active and not session.allows(root) then
        vim.b.cpp_outside_project=true
        return
    end
    if root then
        local tag=vim.t.cpp_open_root
        if tag and tag.path==root and E.identity(root)~=tag.identity then return end
        if root~=vim.fn.getcwd() then
            if not engine.navigation_ready() then return end
            vim.cmd.tcd(vim.fn.fnameescape(root))
            if tag and tag.path~=root then vim.t.cpp_open_root=nil end
        end
    end
    if root and M.enabled and not session.active then session.begin(root,E.identity(root)) end
    engine.navigation_context(root,false)
    if root and M.enabled then require("core.project.integration").enter(root) end
    vim.cmd.redrawstatus()
end

function M.setup()
    M.enabled=true
    E.track_saves()
    api.nvim_create_autocmd("BufEnter",{group=api.nvim_create_augroup("CppProjectSource",{clear=true}),
        callback=function()
            local ok,err=pcall(M.activate)
            if not ok then require("core.project.dialog").notify(tostring(err),vim.log.levels.WARN) end
        end})
end
return M
