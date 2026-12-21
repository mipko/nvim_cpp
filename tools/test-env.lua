-- Run through bash tools/test-ide.sh. No user config or plugin setup.
local base = vim.uv.cwd()
package.path = base .. "/lua/?.lua;" .. package.path
local T = { failures = 0, count = 0, system = vim.system }
function T.presets(name)
    return vim.json.encode({version=6,configurePresets={{name=name,generator="Ninja",
        binaryDir="${sourceDir}/build/${presetName}",cacheVariables={PROJECT_SANITIZERS=""}}},
        buildPresets={{name=name,configurePreset=name}}})
end
function T.write(path, data)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local f = assert(io.open(path, "wb"))
    assert(f:write(data))
    assert(f:close())
end
function T.read(path)
    local f = assert(io.open(path, "rb"))
    local s = f:read("*a")
    f:close()
    return s
end
-- Exercise the single form's production scan, including asynchronous batches.
function T.select_files(form,v,files)
    v.files={}
    local ready=false
    form.on_change(v,nil,function() ready=true end,{indices={}})
    assert(vim.wait(2000,function() return ready end))
    local choices
    for _,field in ipairs(form.fields) do
        if field.name=="files" then choices=field.options(v) end
    end
    for _,file in ipairs(files or {}) do
        local path=v.source.."/"..file
        assert(vim.iter(choices):any(function(o) return o.value==path end),path)
        v.files[path]=true
    end
    return #choices
end

function T.group(name, test)
    local overrides = {}
    local function mock(obj, key, value)
        local old = obj[key]
        table.insert(overrides, 1, function() obj[key] = old end)
        -- Allow bounded system compiler version reads and two CMake list commands
        -- outside process mocks that model asynchronous configure/build jobs.
        if obj==vim and key=="system" then
            obj[key]=function(args,opts,cb)
                if not cb and #args==2 and args[2]=="--version" and opts.cwd=="/" and opts.clear_env
                    and (args[1]:match("^/usr/bin/g%+%+%-?[%d.]*$") or args[1]:match("^/usr/bin/clang%+%+%-?[%d.]*$")) then
                    return T.system(args,opts)
                end
                if not cb and args[1]=="cmake" and (#args==2 and args[2]=="--list-presets=all"
                    or #args==3 and args[2]=="-E" and args[3]=="capabilities") then
                    return T.system(args,opts)
                end
                return value(args,opts,cb)
            end
        else obj[key]=value end
    end
    local dir = assert(vim.uv.fs_mkdtemp("/tmp/ide-fixture-XXXXXX"))
    local trace = {}
    local ok, err = xpcall(function()
        for k in pairs(package.loaded) do
            if k:match("^core%.") then package.loaded[k] = nil end
        end
        mock(vim, "notify", function(s) table.insert(trace, s) end)
        mock(vim.fn, "confirm", function() error("Unexpected confirmation") end)
        mock(vim.ui, "select", function() error("Unexpected picker") end)
        mock(vim.fn, "jobstart", function() error("Unexpected runtime") end)
        mock(vim, "system", function() error("Unexpected process") end)
        vim.cmd.cd(dir)
        test(dir, mock, trace)
    end, debug.traceback)
    for _, restore in ipairs(overrides) do restore() end
    vim.cmd.cd(base)
    vim.cmd("silent! cclose")
    vim.cmd("silent! %bwipeout!")
    assert(vim.fn.delete(dir, "rf") == 0)
    T.count = T.count + 1
    if not ok then
        T.failures = T.failures + 1
        print("FAIL", name, err, table.concat(trace, " | "))
    else
        print("PASS", name)
    end
end
function T.finish(expected)
    assert(T.count == expected and T.failures == 0,
        ("groups=%d failed=%d"):format(T.count, T.failures))
end
return T
