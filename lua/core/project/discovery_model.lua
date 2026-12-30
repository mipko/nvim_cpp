-- Pure schema checks and normalization. json() is the reader's per-pass lookup.
-- Retain CMake field names and zero-based indexes, including ordered fragments.
local M = {}

local function check(ok, message, code)
    if not ok then
        error({code=code or "invalid_schema", message=message, retryable=false}, 0)
    end
end

local function object(x, field)
    check(type(x) == "table" and not vim.islist(x), "Expected object: " .. field)
    return x
end

local function list(x, field, optional)
    if optional and x == nil then return {} end
    check(type(x) == "table" and vim.islist(x), "Expected array: " .. field)
    check(#x <= 100000, "Array too large: " .. field, "resource_limit")
    return x
end

local function str(x, field, empty)
    check(type(x) == "string" and not x:find("%z") and (empty or x ~= ""),
        "Expected string: " .. field)
    return x
end

local function flag(v, field)
    check(v == nil or type(v) == "boolean", "Expected boolean: " .. field)
end

local function uint(n)
    return type(n) == "number" and n >= 0 and n < 2^31 and n == math.floor(n)
end

local function at(seq, index, field)
    check(uint(index) and index < #seq, "Invalid zero-based index: " .. field, "invalid_reference")
    return seq[index + 1]
end

local function indexes(values, seq, field, required)
    for _, i in ipairs(list(values, field, not required)) do at(seq, i, field) end
end

local function version(v, minor)
    object(v, "codemodel version")
    check(uint(v.major) and uint(v.minor), "Invalid codemodel version")
    check(v.major == 2, "Unsupported codemodel major", "unsupported_version")
    check(not minor or minor == v.minor, "Inconsistent codemodel versions")
    return v.minor
end

local function parents(seq, key)
    local depths, visiting = {}, {}
    local function depth(i, budget)
        check(budget > 0, "Parent chain too deep", "resource_limit")
        if depths[i] then return depths[i] end
        check(not visiting[i], "Cyclic " .. key, "invalid_reference")
        visiting[i] = true
        local parent = object(seq[i], key)[key]
        local d = 1
        if parent ~= nil then
            at(seq, parent, key)
            d = depth(parent + 1, budget - 1) + 1
        end
        check(d <= 128, "Parent chain too deep", "resource_limit")
        visiting[i], depths[i] = nil, d
        return d
    end
    for i in ipairs(seq) do depth(i, 128) end
end

local function graph(owner)
    local g = object(owner.backtraceGraph, "backtraceGraph")
    for _, field in ipairs({"commands", "files"}) do
        for _, s in ipairs(list(g[field], field)) do str(s, field) end
    end
    local nodes = list(g.nodes, "nodes")
    parents(nodes, "parent")
    for _, n in ipairs(nodes) do
        at(g.files, n.file, "file")
        if n.command ~= nil then at(g.commands, n.command, "command") end
        check(n.line == nil or (uint(n.line) and n.line > 0), "Invalid source line")
    end
    local function trace(entry)
        if entry.backtrace ~= nil then at(nodes, entry.backtrace, "backtrace") end
        indexes(entry.backtraces, nodes, "backtraces")
    end
    trace(owner)
    return trace
end

local function inside(root, path)
    return root == "/" or path == root or vim.startswith(path, root .. "/")
end

local function location(ctx, path)
    if inside(ctx.build_dir, path) then return "build" end
    if inside(ctx.root, path) then return "workspace" end
    return "external"
end

local function path_info(ctx, entry, base)
    local raw = str(entry.path, "path")
    check(#raw <= 4096, "Oversized path", "resource_limit")
    local full = raw:sub(1,1) == "/" and raw or base .. "/" .. raw
    local path = full
    if full:find("//", 1, true) or (full.."/"):find("/%.%.?/") then
        path = vim.fs.normalize(full, { expand_env = false })
    end
    entry.canonicalPath = nil
    entry.rawPath, entry.absolutePath = raw, path
    entry.location = location(ctx, path)
    if entry.location ~= "external" then
        -- No reads of source contents. Missing generated output is normal.
        local stat, _, code = vim.uv.fs_stat(full)
        local real = stat and vim.uv.fs_realpath(full)
        if real then
            entry.canonicalPath = real
            entry.location = location(ctx, real)
        elseif code ~= "ENOENT" or full ~= path then
            entry.location = "unknown"
        end
    end
end

local function paths(value)
    object(value, "paths")
    str(value.source, "source")
    str(value.build, "build")
end

local function compile(t, trace)
    for _, group in ipairs(t.compileGroups) do
        object(group, "compile group")
        str(group.language, "language")
        indexes(group.sourceIndexes, t.sources, "compile sources", true)
        if group.languageStandard ~= nil then
            local standard = object(group.languageStandard, "languageStandard")
            str(standard.standard, "standard")
            trace(standard)
        end
        if group.sysroot ~= nil then str(object(group.sysroot,"sysroot").path, "sysroot") end
        for key, field in pairs({includes="path", frameworks="path", defines="define",
            compileCommandFragments="fragment", precompileHeaders="header"}) do
            for _, entry in ipairs(list(group[key], key, true)) do
                str(object(entry, key)[field], field, true)
                flag(entry.isSystem, "isSystem")
                trace(entry)
            end
        end
    end
    for _, field in ipairs({"link", "archive"}) do
        if t[field] ~= nil then
            local step = object(t[field], field)
            if field == "link" then str(step.language, "link language") end
            flag(step.lto, "lto")
            if step.sysroot ~= nil then str(object(step.sysroot,"sysroot").path, "sysroot") end
            for _, fragment in ipairs(list(step.commandFragments, "commandFragments", true)) do
                str(object(fragment,"command fragment").fragment, "fragment", true)
                str(fragment.role, "role")
                trace(fragment)
            end
        end
    end
end

local edges = {"dependencies", "linkLibraries", "interfaceLinkLibraries", "compileDependencies",
    "interfaceCompileDependencies", "orderDependencies", "objectDependencies"}

local function target(result, t, ref, abstract)
    local minor = result.codemodelVersion.minor
    if minor >= 9 or t.codemodelVersion ~= nil then version(t.codemodelVersion, minor) end
    check(t.id == ref.id and t.name == ref.name, "Target reference mismatch", "identity_mismatch")
    str(t.type, "target type")
    paths(t.paths)
    for _, field in ipairs({"abstract","imported","local","symbolic","isGeneratorProvided"}) do
        flag(t[field], field)
    end
    check((t.abstract == true) == abstract and (abstract or not (t.imported or t.symbolic)),
        "Contradictory abstract/imported target")
    local trace = graph(t)
    if t.install ~= nil then
        local install = object(t.install, "install")
        str(object(install.prefix, "prefix").path, "prefix path", true)
        for _, dest in ipairs(list(install.destinations, "destinations")) do
            str(object(dest, "destination").path, "path", true)
            trace(dest)
        end
    end
    -- CMake 4.5 reports group zero without a sourceGroups table for imported C++ modules.
    local omitted = abstract and t.imported and t.type=="INTERFACE_LIBRARY" and t.sourceGroups==nil
    for _, key in ipairs({"artifacts","sourceGroups","compileGroups","interfaceSources","fileSets"}) do
        t[key] = list(t[key],key,true)
    end
    for _, item in ipairs(t.artifacts) do
        path_info(result.context, object(item, "artifact"), result.context.build_dir)
    end
    for _, set in ipairs(t.fileSets) do
        object(set, "file set")
        for _, key in ipairs({"name","type","visibility"}) do str(set[key], key) end
        for _, path in ipairs(list(set.baseDirectories,"baseDirectories")) do str(path, "base directory") end
    end
    for _, key in ipairs({"sources","interfaceSources"}) do
        for _, src in ipairs(list(t[key],key)) do
            object(src, key)
            trace(src)
            flag(src.isGenerated, "isGenerated")
            src.generated = src.isGenerated == true
            path_info(result.context, src, result.context.root)
            if src.compileGroupIndex ~= nil then at(t.compileGroups, src.compileGroupIndex,"compileGroupIndex") end
            if omitted and src.sourceGroupIndex==0 and src.fileSetIndex~=nil
                and at(t.fileSets, src.fileSetIndex,"fileSetIndex").type=="CXX_MODULES" then
                src.sourceGroupIndex=nil
            end
            if src.sourceGroupIndex ~= nil then at(t.sourceGroups, src.sourceGroupIndex,"sourceGroupIndex") end
            if src.fileSetIndex ~= nil then at(t.fileSets, src.fileSetIndex,"fileSetIndex") end
            indexes(src.fileSetIndexes, t.fileSets, "fileSetIndexes")
        end
    end
    for _, group in ipairs(t.sourceGroups) do
        str(object(group,"sourceGroup").name, "group name", true)
        indexes(group.sourceIndexes, t.sources, "group sources", true)
        indexes(group.interfaceSourceIndexes, t.interfaceSources, "interfaceSourceIndexes")
    end
    for _, entry in ipairs(list(t.interfaceIncludes, "interfaceIncludes", true)) do
        str(object(entry,"interface include").path, "path")
        flag(entry.isSystem, "isSystem")
        for _, lang in ipairs(list(entry.languages,"languages",true)) do str(lang,"language") end
        trace(entry)
    end
    compile(t, trace)
    for _, key in ipairs(edges) do
        for _, edge in ipairs(list(t[key], key, true)) do
            object(edge, key)
            trace(edge)
            if (key == "linkLibraries" or key == "interfaceLinkLibraries") and edge.fragment ~= nil then
                str(edge.fragment, "link fragment", true)
                check(edge.id == nil, "Link edge cannot have both fragment and id")
            else
                str(edge.id, "dependency id")
            end
            if edge.fromDependency ~= nil then str(object(edge.fromDependency,key).id,"dependency id") end
        end
    end
end

local function hierarchy(seq)
    check(#seq > 0, "Missing top-level project or directory")
    parents(seq, "parentIndex")
    local children = {}
    for i, node in ipairs(seq) do
        check((i == 1) == (node.parentIndex == nil), "Invalid hierarchy root")
        for _, j in ipairs(list(node.childIndexes,"childIndexes",true)) do
            check(at(seq,j,"childIndexes").parentIndex == i-1 and not children[j],
                "Invalid child relationship","invalid_reference")
            children[j] = true
        end
    end
    for i=2,#seq do check(children[i-1], "Missing child relationship","invalid_reference") end
end

local function configuration(result, c, json, validated)
    object(c, "configuration")
    str(c.name, "configuration name", true)
    local dirs, projects = list(c.directories,"directories"), list(c.projects,"projects")
    hierarchy(dirs)
    hierarchy(projects)
    check(dirs[1].source == "." and dirs[1].build == "." and dirs[1].projectIndex == 0,
        "Inconsistent top-level directory","identity_mismatch")
    local minor = result.codemodelVersion.minor
    local members = {}
    for i, project in ipairs(projects) do
        str(project.name, "project name")
        check(#list(project.directoryIndexes,"directoryIndexes") > 0, "Missing project directory")
        for _, j in ipairs(project.directoryIndexes) do
            check(at(dirs,j,"directoryIndexes").projectIndex == i-1 and not members[j],
                "Invalid project directory membership","invalid_reference")
            members[j] = true
        end
    end
    for i, d in ipairs(dirs) do
        paths(d)
        at(projects,d.projectIndex,"projectIndex")
        check(members[i-1], "Missing project membership","invalid_reference")
        if minor >= 3 or d.jsonFile ~= nil then
            local detail = json(d.jsonFile, "directory")
            if minor >= 9 or detail.codemodelVersion ~= nil then version(detail.codemodelVersion,minor) end
            paths(detail.paths)
            check(detail.paths.source == d.source and detail.paths.build == d.build,
                "Directory paths disagree","identity_mismatch")
            local trace = graph(detail)
            local function installed(index, id)
                local ref = at(list(c.targets,"targets"),index,"installer target")
                check(ref.id == str(id,"installer target id"), "Installer target mismatch", "invalid_reference")
            end
            for _, rule in ipairs(list(detail.installers, "installers")) do
                trace(object(rule,"installer"))
                if rule.targetIndex ~= nil or rule.targetId ~= nil then installed(rule.targetIndex,rule.targetId) end
                for _, ref in ipairs(list(rule.exportTargets,"exportTargets",true)) do
                    installed(ref.index,ref.id)
                end
                for _, key in ipairs({"fileSetTarget","cxxModuleBmiTarget"}) do
                    if rule[key] ~= nil then installed(rule[key].index,rule[key].id) end
                end
            end
            d.backtraceGraph = detail.backtraceGraph
        end
    end

    c.byId, c.byName = {}, {}
    for _, key in ipairs({"targets", "abstractTargets"}) do
        local abstract = key == "abstractTargets"
        local refs = list(c[key],key,abstract and minor < 9)
        local field = abstract and "abstractTargetIndexes" or "targetIndexes"
        for _, seq in ipairs({dirs, projects}) do
            local found = {}
            local indexKey = seq == dirs and "directoryIndex" or "projectIndex"
            for i, node in ipairs(seq) do
                for _, j in ipairs(list(node[field],field,true)) do
                    check(object(at(refs,j,field),key)[indexKey] == i-1 and not found[j],
                        "Invalid target membership","invalid_reference")
                    found[j] = true
                end
            end
            for i in ipairs(refs) do check(found[i-1], "Missing target membership","invalid_reference") end
        end
        c[key] = {}
        for _, ref in ipairs(refs) do
            str(ref.name, "target name")
            str(ref.id, "target ID")
            local d = at(dirs,ref.directoryIndex,"directoryIndex")
            at(projects,ref.projectIndex,"projectIndex")
            check(d.projectIndex == ref.projectIndex and not c.byId[ref.id],
                "Inconsistent or duplicate target ID","invalid_reference")
            local t = json(ref.jsonFile, "target")
            if not validated[t] then
                target(result,t,ref,abstract)
                validated[t] = true
            end
            check(t.id == ref.id and t.name == ref.name and (t.abstract == true) == abstract
                and t.paths.source == d.source and t.paths.build == d.build,
                "Inconsistent target reference","identity_mismatch")
            local item = {}
            for k, v in pairs(t) do item[k] = v end
            item.directoryIndex, item.projectIndex = ref.directoryIndex, ref.projectIndex
            table.insert(c[key], item)
            c.byId[item.id] = item
            c.byName[item.name] = c.byName[item.name] or {}
            table.insert(c.byName[item.name], item)
        end
    end
    local function relationships(t)
        for _, key in ipairs(edges) do
            for _, edge in ipairs(t[key] or {}) do
                result.statsEdges = result.statsEdges + 1
                check(result.statsEdges <= 200000, "Too many dependency references", "resource_limit")
                local missing = edge.id and not c.byId[edge.id] and edge.id
                local from = edge.fromDependency and edge.fromDependency.id
                if not missing and from and not c.byId[from] then missing = from end
                if missing then
                    table.insert(result.diagnostics, {code="unresolved_dependency",
                        configuration=c.name, target=t.id, relation=key, id=missing})
                end
            end
        end
    end
    for _, t in ipairs(c.targets) do relationships(t) end
    for _, t in ipairs(c.abstractTargets) do relationships(t) end
    return c
end

-- An optional shared query in the very same index and object cache.
-- Path flags describe CMake's observation, never authority to open a file.
local function cmake_files(index, json, paths)
    local entry = index.reply["cmakeFiles-v1"]
    if entry == nil then return nil end
    local function validate(v)
        object(v, "cmakeFiles version")
        check(v.major == 1 and uint(v.minor), "Unsupported cmakeFiles version", "unsupported_version")
        check(v.minor == entry.version.minor, "Inconsistent cmakeFiles versions")
    end
    check(object(entry,"cmakeFiles").kind == "cmakeFiles", "Bad cmakeFiles reply")
    validate(entry.version)
    local matched = false
    for _, ref in ipairs(index.objects) do
        if ref.kind == "cmakeFiles" and ref.version.major == 1 then
            validate(ref.version)
            check(not matched and ref.jsonFile == entry.jsonFile, "Invalid cmakeFiles index","invalid_index")
            matched = true
        end
    end
    check(matched, "Unlisted cmakeFiles object","invalid_index")
    local data = json(entry.jsonFile,"cmakeFiles")
    check(data.kind == "cmakeFiles", "Wrong cmakeFiles kind")
    validate(data.version)
    check(data.paths.source == paths.source and data.paths.build == paths.build,
        "cmakeFiles paths disagree","identity_mismatch")
    for _, input in ipairs(list(data.inputs,"inputs")) do
        check(#str(object(input,"input").path,"input path") <= 4096, "Input path too long","resource_limit")
        for _, field in ipairs({"isCMake","isGenerated","isExternal"}) do flag(input[field],field) end
    end
    for _, glob in ipairs(list(data.globsDependent,"globsDependent",true)) do
        str(object(glob,"glob").expression,"expression")
        for _, key in ipairs({"recurse","listDirectories","followSymlinks"}) do flag(glob[key],key) end
        if glob.relative ~= nil then str(glob.relative,"relative",true) end
        for _, path in ipairs(list(glob.paths,"glob paths")) do str(path,"glob path") end
    end
    return data
end

-- Optional for old clients. Read through the same bounded, fingerprinted
-- generation as the codemodel. Never retain implicit includes or arguments.
local function compilers(index,json)
    local entry=index.reply["toolchains-v1"]
    if not entry or entry.error then return end
    check(entry.kind=="toolchains" and entry.version.major==1,"Invalid toolchains reply")
    local found=false
    for _,ref in ipairs(index.objects) do
        if ref.kind=="toolchains" and ref.version.major==1 then
            check(not found and ref.jsonFile==entry.jsonFile,"Inconsistent toolchains reference")
            found=true
        end
    end
    check(found,"Unlisted toolchains reply")
    local raw=json(entry.jsonFile,"toolchains")
    check(raw.kind=="toolchains" and vim.deep_equal(raw.version,entry.version),"Invalid toolchains data")
    -- File API toolchains enumerates enabled languages even when no target
    -- compiles that language. Absence of the reply is distinct from NONE.
    local out,languages={},{}
    for _,tc in ipairs(list(raw.toolchains,"toolchains")) do
        local lang=str(tc.language,"language")
        languages[lang]=true
        if lang=="C" or lang=="CXX" then
            local c=object(tc.compiler,"compiler")
            check(not out[lang],"Ambiguous compiler evidence")
            if c.path and c.id then
                out[lang]={path=str(c.path,"driver"),id=str(c.id,"compiler ID"),
                    version=str(c.version or "","version",true)}
                for _,key in ipairs({"target","frontendVariant","simulateId","simulateVersion"}) do
                    if type(c[key])=="string" then out[lang][key]=c[key] end
                end
            end
        end
    end
    return out,languages
end

function M.normalize(ctx, index, json, fail)
    local reply = object(index.reply, "reply")
    if reply["client-nvim-cpp"] then
        reply=object(reply["client-nvim-cpp"],"client-nvim-cpp")
        index.reply=reply
    end
    local entry = reply["codemodel-v2"]
    if not entry then fail("missing_codemodel", "Missing shared codemodel-v2 reply") end
    check(object(entry,"codemodel-v2").kind == "codemodel", "Invalid codemodel kind")
    local minor = version(entry.version)
    local matched = false
    for _, ref in ipairs(list(index.objects,"objects")) do
        if object(ref,"index object").kind == "codemodel" and ref.version and ref.version.major == 2 then
            check(not matched and ref.jsonFile == entry.jsonFile,
                "Inconsistent shared codemodel reference","invalid_index")
            version(ref.version,minor)
            matched = true
        end
    end
    check(matched, "Unlisted shared codemodel","invalid_index")
    local cmake = object(index.cmake, "cmake")
    local tools = object(cmake.paths, "CMake paths")
    for _, key in ipairs({"cmake","ctest","cpack","root"}) do
        check(str(tools[key],key):sub(1,1)=="/", "Expected absolute CMake path")
    end
    local gen = object(cmake.generator, "generator")
    str(gen.name,"generator name")
    check(type(gen.multiConfig) == "boolean", "Missing generator multiConfig")
    check(not ctx.generator or gen.name == ctx.generator, "Generator mismatch", "identity_mismatch")
    local v = object(cmake.version,"CMake version")
    check(uint(v.major) and uint(v.minor) and uint(v.patch), "Invalid CMake version")
    str(v.string, "CMake version string")
    str(v.suffix, "CMake suffix", true)
    check(type(v.isDirty)=="boolean", "Invalid CMake version metadata")
    local raw = json(entry.jsonFile, "codemodel")
    check(raw.kind == "codemodel", "Wrong codemodel kind")
    version(raw.version,minor)
    paths(raw.paths)
    for field, expected in pairs({source=ctx.root,build=ctx.build_dir}) do
        local path = raw.paths[field]
        check(path:sub(1,1) == "/" and vim.uv.fs_realpath(path) == expected,
            "CMake " .. field .. " mismatch", "identity_mismatch")
    end
    local result = {schema=1, statsEdges=0, context=ctx, generator=gen, cmakeVersion=v, cmakeExecutable=tools.cmake,
        codemodelVersion=raw.version, diagnostics={}, configurations={},
        presetKnown=ctx.preset ~= nil, capabilities={
            languageStandard=minor>=2, directoryObjects=minor>=3,
            fileSets=minor>=5, abstractTargets=minor>=9, imported=minor>=9, symbolic=minor>=9,
            linkLibraries=minor>=9, interfaceSources=minor>=10,
            fileSetIndexes=minor>=11, sourceBacktraces=minor>=11, interfaceIncludes=minor>=12,
        }}
    if minor > 12 then
        table.insert(result.diagnostics, {code="newer_minor", minor=minor, known=12})
    end
    result.compilers,result.languages = compilers(index,json)
    result.cmakeFiles = cmake_files(index, json, raw.paths)
    result.capabilities.cmakeFiles = result.cmakeFiles ~= nil
    local configs = list(raw.configurations, "configurations")
    check(#configs > 0, "No configurations")
    local validated = {}
    for i,c in ipairs(configs) do result.configurations[i] = configuration(result,c,json,validated) end
    return result
end

return M
