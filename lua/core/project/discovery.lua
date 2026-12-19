-- Read-only CMake File API v1. No implicit project, query writes or processes.
local M = {}
local uv = vim.uv
local model = require("core.project.discovery_model")
local MAX_FILE, MAX_TOTAL = 8 * 1024^2, 64 * 1024^2
local MAX_FILES, MAX_ENTRIES = 8192, 16384

local function fail(code, message, retry)
    error({code=code, message=message, retryable=retry == true}, 0)
end

local function context(c)
    if type(c) ~= "table" then fail("invalid_schema", "Expected discovery context") end
    local out = {}
    for _, key in ipairs({"root", "build_dir"}) do
        local path = c[key]
        if type(path) ~= "string" or not path:match("^/") or path:find("%z")
            or uv.fs_realpath(path) ~= path or (uv.fs_stat(path) or {}).type ~= "directory" then
            fail("identity_mismatch", "Expected canonical existing directory for " .. key)
        end
        out[key] = path
    end
    for _, key in ipairs({"preset", "configuration", "generator"}) do
        if c[key] ~= nil and type(c[key]) ~= "string" then
            fail("invalid_schema", "Expected string for " .. key)
        end
        out[key] = c[key]
    end
    return out
end

-- Compare the unspecified suffix alone, across both families (CMake 4.1+).
local function newest(pass)
    local dir = pass.dir
    pass.path = dir
    local stat, err, code = uv.fs_lstat(dir)
    if not stat and code == "ENOENT" then return end
    if not stat or stat.type ~= "directory" or uv.fs_realpath(dir) ~= dir then
        fail("invalid_reference", err or "Unsafe File API reply directory")
    end
    local identity=stat.dev..":"..stat.ino
    if pass.directory and pass.directory~=identity then
        fail("concurrent_change","File API directory replaced",true)
    end
    pass.directory=identity
    local stream, why = uv.fs_opendir(dir, nil, 128)
    if not stream then fail("invalid_index", why) end
    local ok, result = pcall(function()
        local best, seen, count = nil, {}, 0
        while true do
            local entries, problem = stream:readdir()
            if problem then fail("invalid_index", problem) end
            if not entries then return best end
            count = count + #entries
            if count > MAX_ENTRIES then fail("resource_limit", "Too many reply entries") end
            for _, entry in ipairs(entries) do
                local name = entry.name
                local kind = name:match("^(index)%-") or name:match("^(error)%-")
                if kind then
                    local suffix = name:match("^%a+%-([%w_.+%-]+)%.json$")
                    if not suffix or seen[suffix] then
                        fail("invalid_index", "Invalid or ambiguous index generation: " .. name)
                    end
                    seen[suffix] = true
                    if not best or suffix .. ".json" > best.suffix .. ".json" then
                        best = {name=name, suffix=suffix, kind=kind, context=pass.context}
                    end
                end
            end
        end
    end)
    stream:closedir()
    if not ok then error(result, 0) end
    return result
end

local function stamp(st)
    return st and table.concat({st.type, st.dev, st.ino, st.size,
        st.mtime.sec, st.mtime.nsec, st.ctime.sec, st.ctime.nsec}, ":")
end

local function changed()
    fail("concurrent_change", "CMake reply changed during discovery", true)
end

local function read_bytes(pass, name)
    if type(name) ~= "string" or not name:match("^[%w_@.+%-]+%.json$") then
        fail("invalid_reference", "Unsafe CMake reply reference")
    end
    local path = pass.dir .. "/" .. name
    pass.path = path
    local stat = uv.fs_lstat(path)
    if not stat or stat.type ~= "file" or stat.nlink~=1 or stat.uid~=uv.getuid() or uv.fs_realpath(path) ~= path then
        fail("invalid_reference", "Missing or unsafe reply file: " .. name)
    end
    pass.count, pass.bytes = pass.count + 1, pass.bytes + stat.size
    if stat.size > MAX_FILE or pass.bytes > MAX_TOTAL or pass.count > MAX_FILES then
        fail("resource_limit", "CMake reply read budget exceeded")
    end
    pass.stamps[path] = stamp(stat)
    local flags = (uv.constants.O_NONBLOCK or 0) + (uv.constants.O_NOFOLLOW or 0)
    local fd, err = uv.fs_open(path, flags, 0)
    if not fd then fail("invalid_reference", err) end
    local ok, data = pcall(function()
        if stamp(uv.fs_fstat(fd)) ~= pass.stamps[path] then changed() end
        local bytes = uv.fs_read(fd, stat.size, 0)
        if not bytes or #bytes ~= stat.size or stamp(uv.fs_fstat(fd)) ~= pass.stamps[path] then
            changed()
        end
        return bytes
    end)
    if not uv.fs_close(fd) then fail("invalid_reference","Reply close failed") end
    if not ok then error(data, 0) end
    pass.hashes[name] = vim.fn.sha256(data)
    return data
end

-- Bound decoder nesting and allocation even for unrecognized extension fields.
-- Count separators outside quoted strings before asking the JSON decoder to
-- allocate arrays or maps. The decoder still performs all syntax checking.
local function decode(data, pass)
    if data:find("%z") then fail("malformed_json", "NUL in reply JSON") end
    local quoted, escaped, depth = false, false, 0
    for i=1,#data do
        local b = data:byte(i)
        if escaped then
            escaped = false
        elseif quoted and b == 92 then -- backslash
            escaped = true
        elseif b == 34 then -- quote
            quoted = not quoted
        elseif not quoted then
            if b == 91 or b == 123 then -- [ {
                depth = depth + 1
                if depth > 64 then fail("resource_limit", "JSON nesting too deep") end
            elseif b == 93 or b == 125 then
                depth = depth - 1
            elseif b == 44 or b == 58 then
                pass.tokens = pass.tokens + 1
                if pass.tokens > 1500000 then fail("resource_limit", "JSON structure too large") end
            end
        end
    end
    local ok, obj = pcall(vim.json.decode, data)
    if not ok then fail("malformed_json", "Cannot decode reply JSON") end
    if type(obj) ~= "table" or vim.islist(obj) then
        fail("invalid_schema", "Expected a reply object")
    end
    return obj
end

local function observe(pass, mode, proof)
    pass.stage = "index"
    local index = newest(pass)
    if not index then fail("missing_reply", "CMake File API reply not found", true) end
    pass.index = index
    local raw = read_bytes(pass, index.name)
    index.hash = pass.hashes[index.name]
    if mode == "index" then return index end
    if index.kind == "error" then
        fail("current_generation_error", "Latest CMake generation failed: " .. index.name, true)
    end
    if mode == "verify" then
        -- The engine retains the verified graph. Rehash its exact inputs,
        -- without decoding them or resolving thousands of source paths again.
        pass.stage = "verification"
        if type(proof) ~= "table" or proof.freshness ~= "observed_after_configure"
            or type(proof.fingerprints) ~= "table" then
            fail("uncertain_freshness", "Expected a verified generation")
        end
        if not vim.deep_equal(proof.index, index) then
            fail("stale_generation", "CMake generation changed. Configure again", true)
        end
        for name in pairs(proof.fingerprints) do
            if name ~= index.name then read_bytes(pass, name) end
        end
        if not vim.deep_equal(proof.fingerprints, pass.hashes) then
            fail("stale_generation", "CMake reply changed. Configure again", true)
        end
        return true
    end
    local cache = {[index.name]=decode(raw, pass)}
    local sizes, expanded = {[index.name]=#raw}, #raw
    local function json(name, stage)
        pass.stage = stage
        pass.refs = pass.refs + 1
        if pass.refs > MAX_ENTRIES then fail("resource_limit", "Too many JSON references") end
        if not cache[name] then
            local bytes = read_bytes(pass, name)
            cache[name], sizes[name] = decode(bytes, pass), #bytes
        end
        expanded = expanded + sizes[name]
        if expanded > MAX_TOTAL * 2 then fail("resource_limit", "Excessive object reuse") end
        return cache[name]
    end
    local result = model.normalize(pass.context, cache[index.name], json, fail)
    result.index = index
    result.stats = {files=pass.count, bytes=pass.bytes}
    result.fingerprints = pass.hashes
    return result
end

local function stable(pass)
    local now = newest(pass)
    if not now or now.name ~= pass.index.name then changed() end
    for path, expected in pairs(pass.stamps) do
        if stamp(uv.fs_lstat(path)) ~= expected then changed() end
    end
end

local function evidence(result, e)
    local descriptor = result.index
    result.freshness = "unknown"
    result.inputFreshness = "unknown"
    if not e then return end
    if type(e) ~= "table" then fail("uncertain_freshness", "Invalid evidence") end
    if e.previous and (e.before ~= nil or e.operation ~= nil or e.success ~= nil) then
        fail("uncertain_freshness", "Conflicting discovery evidence")
    end
    if e.previous then
        local last = e.previous
        if type(last) ~= "table" or (last.freshness ~= "observed_after_configure"
            and last.freshness ~= "previously_observed") then
            fail("uncertain_freshness", "Previous generation was never verified")
        end
        if not vim.deep_equal(last.index, descriptor)
            or not vim.deep_equal(last.fingerprints, result.fingerprints) then
            fail("stale_generation", "CMake reply differs from verified generation", true)
        end
        result.freshness = "previously_observed"
        return
    end
    -- The caller links before/after descriptors to a successful operation.
    -- This is correlation only. The reply cannot attest a preset or writer.
    local before = e.before
    local function advanced()
        if before == false then return true end
        return type(before) == "table" and vim.deep_equal(before.context, result.context)
            and (before.kind == "index" or before.kind == "error")
            and type(before.hash) == "string" and #before.hash == 64
            and type(before.suffix) == "string" and before.suffix ~= ""
            and before.name == before.kind .. "-" .. before.suffix .. ".json"
            and descriptor.suffix .. ".json" > before.suffix .. ".json"
    end
    if not (e.success == true and e.operation and e.operation == e.current
        and vim.deep_equal(e.context, result.context)
        and advanced()) then
        fail("uncertain_freshness", "No new correlated CMake generation", true)
    end
    result.priorIndex = before
    result.freshness = "observed_after_configure"
end

local function run(c, mode, proof)
    for attempt = 1, 2 do
        local pass = {stage="context", count=0, bytes=0, tokens=0, refs=0, hashes={}, stamps={}}
        local ok, value = pcall(function()
            pass.context = context(c)
            pass.dir = pass.context.build_dir .. "/.cmake/api/v1/reply"
            local success, result = pcall(observe, pass, mode, proof)
            if pass.index then
                local path = pass.path
                stable(pass)
                pass.path = path
            end
            if not success then error(result, 0) end
            if mode == "read" then
                pass.stage = "freshness"
                result.attempts = attempt
                evidence(result, proof)
            end
            return result
        end)
        if ok then return value end
        if type(value) ~= "table" or not value.code then
            value = {code="invalid_schema", message=tostring(value), retryable=false}
        end
        value.stage, value.path, value.context = pass.stage, pass.path, pass.context or c
        if value.code ~= "concurrent_change" or attempt == 2 then return nil, value end
    end
end

function M.inspect_index(c)
    return run(c, "index")
end

function M.read(c, proof)
    return run(c, "read", proof)
end

-- Internal execution fast path. Takes an in-process result, never persisted data.
function M.verify(c, previous)
    return run(c, "verify", previous)
end

function M.select(result, name)
    local function reject(code, message)
        return nil, {code=code, message=message, stage="selection", retryable=false,
            context=type(result) == "table" and result.context or nil}
    end
    if type(result) ~= "table" or type(result.configurations) ~= "table"
        or not vim.islist(result.configurations) then
        return reject("invalid_schema", "Expected a discovery result")
    end
    if name == nil and type(result.context) == "table" then name = result.context.configuration end
    local chosen
    for _, config in ipairs(result.configurations) do
        if type(config) ~= "table" or type(config.name) ~= "string" then
            return reject("invalid_schema", "Invalid configuration")
        end
        if name == nil or name == config.name then
            if chosen then return reject("ambiguous_configuration", "Specify one exact configuration") end
            chosen = config
        end
    end
    if not chosen then return reject("unknown_configuration", "Configuration not available") end
    return chosen
end

return M
