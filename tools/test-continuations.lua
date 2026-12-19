local R = dofile("tools/test-reply.lua")
local T = dofile("tools/test-env.lua")
local preset = "clang-debug"

-- No real program can launch. Replay process completions and selector callbacks.
local function setup(dir, mock, count, requested, external)
    local preset = requested or preset
    local root = dir .. "/A"
    local build = root .. "/build/" .. preset
    local reply = build .. "/.cmake/api/v1/reply/"
    T.write(root .. "/CMakePresets.json", T.presets(preset))
    T.write(dir .. "/B/CMakePresets.json", "{}")
    T.write(build .. "/compile_commands.json", "[]")
    local f = R.fixture(root,build,count)
    if preset=="clang-release" then
        local t=f.objects[1]
        t.sources={{path="sample.cpp",compileGroupIndex=0}}
        t.compileGroups={{language="CXX",sourceIndexes={0},compileCommandFragments={{fragment="-O3"}}}}
        t.link={language="CXX",commandFragments={{fragment="-O3",role="flags"}}}
        f.write()
    end
    if external then
        f.objects[1].artifacts[1].path = external
        f.write()
    end
    for i = 1, count do
        local name = "app" .. i
        T.write(build .. "/" .. name, "inert")
        assert(vim.uv.fs_chmod(build .. "/" .. name, 448))
    end
    vim.cmd.cd(root)
    local h = { commands = {}, runs = {}, prompts = {}, c = require("core.cmake") }
    mock(vim, "system", function(args, opts, cb)
        table.insert(h.commands, { root = opts.cwd, args = args, complete = cb })
        return {}
    end)
    mock(vim.fn, "jobstart", function(args, opts)
        table.insert(h.runs, { path = args[1], root = opts.cwd, term = opts.term })
        opts.on_exit(1, 0)
        return 1
    end)
    mock(vim.ui, "select", function(_, _, cb) table.insert(h.prompts, cb) end)
    function h.finish(index)
        if h.commands[index].args[2] == "--preset" then R.publish(reply,index) end
        h.commands[index].complete({ code = 0, stdout = "", stderr = "" })
        local drained = false
        vim.schedule(function() drained = true end)
        assert(vim.wait(1000, function() return drained end))
    end
    h.c.use_preset(preset)
    h.finish(1)
    assert(h.c.project_context().ready)
    return h, root, build
end

T.group("run captures program, focus, target and callback generation", function(dir, mock)
    local h, root, build = setup(dir, mock, 1)
    T.write(root .. "/x.cpp", "int x;")
    vim.cmd.edit(root .. "/x.cpp")
    local win = vim.api.nvim_get_current_win()
    h.c.use_preset(preset, true)
    h.finish(2)
    h.finish(2) -- duplicate delivery
    assert(#h.runs == 1 and h.runs[1].path == build .. "/app1")
    assert(h.runs[1].root == root and h.runs[1].term)
    assert(vim.api.nvim_get_current_win() == win)
    h.c.use_preset(preset, true, function() h.c.build() end)
    assert(#h.commands == 3)
    h.finish(3)
    assert(#h.runs == 1)
    h.c.use_preset(preset, true, function(p) p.target = "changed" end)
    assert(#h.commands == 3)
end)

T.group("manual cd while selecting executable cancels dispatch", function(dir, mock, trace)
    local h = setup(dir, mock, 2)
    local called = 0
    h.c.build_and_resolve(function() called = called + 1 end)
    h.finish(2)
    vim.cmd.cd(dir .. "/B")
    h.prompts[1]("app1")
    assert(called == 0 and table.concat(trace):lower():find("cancel"))
end)

T.group("superseded and repeated selectors cannot run a second continuation", function(dir, mock)
    local h = setup(dir, mock, 2)
    local called = 0
    local function done() called = called + 1 end
    h.c.build_and_resolve(done)
    h.finish(2)
    h.c.build_and_resolve(done)
    h.finish(3)
    h.prompts[1]("app1")
    assert(called == 0)
    h.prompts[2]("app2")
    h.prompts[2]("app2")
    assert(called == 1)
end)

T.group("CTest and debug/profile callback stay in caller workspace", function(dir, mock)
    local h, root = setup(dir, mock, 1)
    h.c.test()
    vim.cmd.cd(dir .. "/B")
    h.finish(2)
    assert(#h.commands == 2)
    vim.cmd.cd(root)
    local called = false
    h.c.build_and_resolve(function() called = true end)
    vim.cmd.cd(dir .. "/B")
    h.finish(3)
    assert(not called and #h.commands == 3)
    for _, call in ipairs(h.commands) do assert(call.root == root) end
end)

T.group("direct format check needs no extra question", function(dir, mock)
    local h, root = setup(dir, mock, 1)
    T.write(root .. "/x.cpp", "int x;")
    vim.cmd.edit(root .. "/x.cpp")
    local decisions = 0
    mock(vim.fn, "confirm", function()
        decisions = decisions + 1
        return 1
    end)
    h.c.format_check()
    assert(#h.commands == 2 and decisions == 0 and h.commands[2].args[1]=="clang-format")
end)
T.group("changing workspace after perf record cancels follow-up report", function(dir, mock, trace)
    local h, root, build = setup(dir, mock, 1, "clang-release")
    require("core.performance").perf_record()
    h.finish(2)
    assert(h.commands[3].args[2] == "record" and h.commands[3].root == root)
    assert(vim.tbl_contains(h.commands[3].args,"--no-buildid-cache"))
    vim.cmd.cd(dir .. "/B")
    h.finish(3)
    assert(#h.commands == 3 and table.concat(trace):find("Cancelled perf report", 1, true))
end)

T.group("callback context invalidation and wrong-workspace source", function(dir, mock)
    local h = setup(dir, mock, 1)
    T.write(dir .. "/B/x.cpp", "int x;")
    vim.cmd.edit(dir .. "/B/x.cpp")
    h.c.tidy(false)
    h.c.format_check()
    assert(#h.commands == 1)
    local outcome
    h.c.use_preset(preset, true, function()
        vim.cmd.cd(dir .. "/B")
    end, function(status) outcome = status end)
    assert(outcome == "cancelled" and #h.commands == 1)
end)
T.group("explicit external program and linked query protection", function(dir, mock)
    local external = dir .. "/B/program"
    local h, root, build = setup(dir, mock, 1, nil, external)
    T.write(external, "inert")
    assert(vim.uv.fs_chmod(external, 448))
    local prompts = 0
    mock(vim.fn, "confirm", function(message)
        prompts = prompts + 1
        if message:find(external, 1, true) then return 1 end
        return 2
    end)
    h.c.run()
    h.finish(2)
    assert(#h.runs == 1 and prompts == 0 and h.runs[1].path==external)
    local query = build .. "/.cmake/api/v1/query/client-nvim-cpp/codemodel-v2"
    assert(vim.uv.fs_unlink(query))
    assert(vim.uv.fs_symlink(external, query))
    assert(not h.c.refresh_project(root, preset))
    assert(not h.c.use_preset("../escape"))
    assert(#h.commands == 2 and T.read(external) == "inert")
end)

T.group("unsafe reply reference fails before database update", function(dir, mock)
    local h, root, build = setup(dir, mock, 1)
    local index = build .. "/.cmake/api/v1/reply/index-x.json"
    local obj = vim.json.decode(T.read(index))
    obj.reply["codemodel-v2"].jsonFile = "../outside.json"
    obj.objects[1].jsonFile = "../outside.json"
    T.write(index, vim.json.encode(obj))
    local outcome, reason
    assert(h.c.refresh_project(root, preset, nil, nil, function(status, err)
        outcome, reason = status, err
    end))
    h.finish(2)
    assert(outcome == "failed" and reason:find("invalid project model"))
    local log=vim.fn.getqflist()
    assert(log[#log].text:find("invalid_reference: Unsafe CMake reply reference",1,true))
    assert(not h.c.project_context().ready)
end)
T.finish(9)
