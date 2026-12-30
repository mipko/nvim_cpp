-- CMake decides availability and applies all options. Resolve only the fields
-- needed before launch (in particular the File API query location).
local M={}
local IO=require("core.project.observation_io")
local uv=vim.uv
local function list(x) return type(x)=="string" and {x} or x or {} end
local function scalar(x)
    if type(x)=="table" then x=x.value end
    if x~=nil and x~=vim.NIL then return tostring(x) end
end
local function path(base,x)
    assert(x and x~="" and not x:find("%c"),"Missing or invalid build directory")
    return vim.fs.normalize(x:sub(1,1)=="/" and x or base.."/"..x,{expand_env=false})
end
M.path=path

local function documents(root,decode,review)
    local sets={configure={},build={},test={},package={},workflow={}}
    local seen,keys,files,stack={},{},{},{}
    local function read(file,optional)
        assert(not stack[file],"Preset include cycle")
        if seen[file] then return end
        assert(#keys<64,"Too many preset includes")
        local bytes,err,stat=IO.read("/",file,1048576)
        if review and review.file==file then bytes,err=review.bytes,nil end
        if optional and err=="missing" then return end
        assert(bytes,"Cannot read "..file.." ("..tostring(err)..")")
        local doc=decode((bytes:gsub("^\239\187\191","")))
        assert(type(doc.version)=="number" and doc.version%1==0 and doc.version>=1,"Invalid preset schema")
        if review then assert(doc.version<=13,"Future preset schema. Open the source file.") end
        files[file]={doc=doc,bytes=bytes,stamp=stat and IO.stamp(stat),links={}}
        stack[file]=true
        seen[file]=true
        keys[#keys+1]=file..":"..vim.fn.sha256(bytes)
        for key in bytes:gmatch("%$p?env{([%w_]+)}") do
            keys[#keys+1]=vim.fn.sha256(vim.env[key] or "")
        end
        local dir=vim.fs.dirname(file)
        for _,inc in ipairs(doc.include or {}) do
            if review then
                assert(type(inc)=="string" and (doc.version>=7 or not inc:find("%$penv{"))
                    and (doc.version>=9 or not inc:find("%${")),"Unsupported include macro for this schema")
            end
            local values={sourceDir=root,sourceParentDir=vim.fs.dirname(root),sourceDirName=vim.fs.basename(root),
                fileDir=dir,hostSystemName=uv.os_uname().sysname,pathListSep=":",dollar="$"}
            inc=inc:gsub("%${([%w_]+)}",values):gsub("%$penv{(.-)}",function(k) return vim.env[k] or "" end)
            local child=path(dir,inc)
            if review then
                assert(doc.version>=4 and not inc:find("%$[%w_]*{"),"Unsupported preset include")
                assert(child~=root.."/CMakeUserPresets.json" and child~=root.."/CMakePresets.json",
                    "Root preset included explicitly. Inspect the source file.")
            end
            files[file].links[child]=true
            read(child)
        end
        stack[file]=nil
        for kind,set in pairs(sets) do
            for index,p in ipairs(doc[kind.."Presets"] or {}) do
                assert(not set[p.name],"Duplicate preset "..p.name)
                set[p.name]={values=p,dir=dir,version=doc.version,file=file,kind=kind,index=index}
            end
        end
    end
    read(root.."/CMakePresets.json",true)
    read(root.."/CMakeUserPresets.json",true)
    return sets,keys,seen,files
end

-- Reuse the include resolver without launching CMake during a save review.
function M.inputs(root)
    local _,_,files=documents(root,IO.decode)
    return files
end

M.documents=documents
local function resolve(root,set,name)
    local leaf=assert(set[name],"Missing preset "..name)
    local dirs,vars,env,fields,seen,owners={},{},{},{},{},{}
    local definitions={}
    local function visit(id)
        if seen[id] then return end
        seen[id]=true
        local node=assert(set[id],"Missing inherited preset "..id)
        table.insert(definitions,node.file)
        table.insert(definitions,require("core.project.preset_json").encode(node.values))
        local function merge(dst,src,prefix)
            for k,v in pairs(src or {}) do
                if dst[k]==nil then
                    dst[k]=v
                    if prefix=="var." and (k=="CMAKE_C_COMPILER" or k=="CMAKE_CXX_COMPILER") then owners[k]=id end
                    dirs[prefix..k]=node.version>=12 and node.dir or leaf.dir
                end
            end
        end
        merge(fields,node.values,"")
        merge(vars,node.values.cacheVariables,"var.")
        merge(env,node.values.environment,"env.")
        for _,base in ipairs(list(node.values.inherits)) do visit(base) end
    end
    visit(name)
    local macros={sourceDir=root,sourceParentDir=vim.fs.dirname(root),sourceDirName=vim.fs.basename(root),
        presetName=name,hostSystemName=uv.os_uname().sysname,generator=scalar(fields.generator),
        dollar="$",pathListSep=":"}
    local function expand(s,key,depth)
        s=scalar(s)
        if not s then return end
        assert((depth or 0)<32,"Cyclic preset environment")
        return (s:gsub("%$([%w_]*){(.-)}",function(kind,k)
            if kind=="env" and env[k]~=nil then
                return expand(env[k],"env."..k,(depth or 0)+1) or ""
            elseif kind=="penv" or kind=="env" then return vim.env[k] or ""
            elseif kind=="" and k=="fileDir" then return dirs[key]
            elseif kind=="" and macros[k] then return macros[k] end
            error("Unresolved CMake macro "..k,0)
        end))
    end
    local function variable(k) return expand(vars[k],"var."..k) end
    local dir=expand(fields.binaryDir,"binaryDir")
    local function environment(k)
        if env[k]~=nil then return expand(env[k],"env."..k) end
        return vim.env[k]
    end
    local buildEnv={}
    for k in pairs(env) do
        -- Only used for explicit directory builds. Keep secrets in memory.
        buildEnv[k]=environment(k) or vim.NIL
    end
    return {name=name,label=leaf.values.displayName or name,generator=scalar(fields.generator),
        dir=dir and path(root,dir),compilerPath=variable("CMAKE_CXX_COMPILER"),
        cCompiler=variable("CMAKE_C_COMPILER"),compilerOrigins=owners,
        export=variable("CMAKE_EXPORT_COMPILE_COMMANDS") or environment("CMAKE_EXPORT_COMPILE_COMMANDS"),
        fixedEnvironment=environment("CC")~=nil or environment("CXX")~=nil,
        buildEnv=buildEnv,
        toolchain=expand(fields.toolchainFile,"toolchainFile") or variable("CMAKE_TOOLCHAIN_FILE")
            or environment("CMAKE_TOOLCHAIN_FILE"),
        configuration=variable("CMAKE_BUILD_TYPE") or expand(fields.configuration,"configuration"),
        sanitizers=variable("PROJECT_SANITIZERS"),configurePreset=scalar(fields.configurePreset),
        definition=vim.fn.sha256(vim.json.encode(definitions)),targets=fields.targets,origin=leaf.dir,source=leaf.file}
end

M.resolve=resolve
-- Read-only scope for cache reset. Include unavailable non-hidden aliases:
-- an inactive preset may still point at the same physical tree.
function M.scope(root,decode)
    local sets,keys=documents(root,decode)
    local dirs={}
    for name,row in pairs(sets.configure) do
        if not row.values.hidden then
            local s=resolve(root,sets.configure,name)
            dirs[name]=assert(s.dir,"Unresolved preset build tree. Use normal Configure.")
        end
    end
    return dirs,vim.fn.sha256(vim.json.encode(keys))
end
local function cmake(root,args)
    local p=vim.system(args,{cwd=root,text=true,env={LC_ALL="C"},timeout=5000}):wait()
    assert(p.code==0,vim.trim(p.stderr or "CMake discovery failed"))
    return p.stdout
end
function M.generators(root)
    return IO.decode(cmake(root,{"cmake","-E","capabilities"})).generators
end
function M.catalog(root,decode,review)
    local sets,keys,_,files=documents(root,decode,review)
    local out={names={},entries={},hash=vim.fn.sha256(vim.json.encode(keys))}
    if review then out.sets,out.files=sets,files end
    if #keys==0 then return out end
    local kind,uncertain
    local text=cmake(root,{"cmake","--list-presets=all"})
    for line in text:gmatch("[^\r\n]+") do
        kind=line:match("^Available (%w+) presets:") or kind
        local id=line:match('^%s+"(.-)"%s+%- ') or line:match('^%s+"(.*)"%s*$')
        if id and sets[kind] then
            assert(not id:find("%c"),"Invalid preset name")
            local node=sets[kind][id]
            if node and not node.values.hidden then node.available=true end
            local ok,x=pcall(resolve,root,sets[kind],id)
            if not node or not node.available then
                uncertain=true
            elseif kind=="workflow" or kind=="package" then
                -- Inspect only. Neither kind can supply a build or test recipe.
            elseif kind=="configure" then
                if not ok then x={name=id,label=id,problem=tostring(x)} end
                x.hash=out.hash
                x.build,x.test={},{}
                out.entries[id]=x
                table.insert(out.names,id)
            elseif ok and node and node.available and out.entries[x.configurePreset] then
                table.insert(out.entries[x.configurePreset][kind],x)
            elseif not ok then uncertain=true
            end
        end
    end
    if uncertain then for _,s in pairs(out.entries) do s.uncertain=true end end
    if #out.names==0 and next(sets.configure) then
        local known={}
        for _,g in ipairs(M.generators(root)) do known[g.name]=true end
        for id,node in pairs(sets.configure) do
            if not node.values.hidden then
                local ok,s=pcall(resolve,root,sets.configure,id)
                if ok and s.generator and not known[s.generator] then
                    out.reason=id.." needs an unavailable generator: "..s.generator
                    break
                end
            end
        end
        out.reason=out.reason or "CMake lists no available presets. Check conditions and generator availability."
    end
    return out
end

function M.associate(s,cfg)
    for _,kind in ipairs({"build","test"}) do
        local fallback
        s[kind.."Preset"]=nil
        for _,item in ipairs(s[kind] or {}) do
            if item.configuration==cfg then s[kind.."Preset"]=item.name break end
            if not item.configuration then fallback=fallback or item.name end
        end
        s[kind.."Preset"]=s[kind.."Preset"] or fallback
    end
end
return M
