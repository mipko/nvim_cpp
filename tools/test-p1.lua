local R = dofile("tools/test-reply.lua")
-- Public entry points, real temporary replies and links, controlled processes.
local T = dofile("tools/test-env.lua")
local function setup(dir, mock, trace)
    local a, b = dir .. "/A", dir .. "/B"
    for _, root in ipairs({ a, b }) do
        T.write(root .. "/CMakePresets.json", T.presets("clang-asan-ubsan"))
        local build = root .. "/build/clang-asan-ubsan"
        local reply = build .. "/.cmake/api/v1/reply/"
        T.write(build .. "/compile_commands.json", "[]")
        R.fixture(root,build)
    end
    vim.cmd.cd(a)
    local calls = {}
    mock(vim, "system", function(args, opts, cb)
        table.insert(trace, opts.cwd .. " " .. table.concat(args, " "))
        table.insert(calls, { args=args, root=opts.cwd, cb=cb })
        if calls.fail then error("simulated ENOENT") end
        return {}
    end)
    function calls:complete(index, code)
        local done = false
        local c = self[index]
        if c.args[2]=="--preset" then
            R.publish(c.root.."/build/"..c.args[3].."/.cmake/api/v1/reply/",index)
        end
        self[index].cb({code=code or 0,stdout="",stderr=""})
        vim.schedule(function() done=true end)
        assert(vim.wait(1000, function() return done end))
    end
    return require("core.cmake"), calls, a, b
end

local preset = "clang-asan-ubsan"
T.group("A01 spawn recovery", function(dir,mock,trace)
    local m,c = setup(dir,mock,trace)
    c.fail=true
    m.use_preset(preset)
    assert(#c==1 and not m.project_context().busy and table.concat(trace):find("ENOENT"))
    c.fail=false
    m.use_preset(preset)
    assert(m.project_context().busy)
    c:complete(2)
    assert(m.project_context().ready and not m.project_context().busy)
    m.build()
    c:complete(3,2)
    assert(not m.project_context().busy and table.concat(trace):find("exit code 2"))
end)

T.group("A02 delayed sanitizer routing", function(dir,mock,trace)
    local m,c,a,b = setup(dir,mock,trace)
    m.asan()
    assert(c[1].root==a and c[1].args[3]==preset)
    vim.cmd.cd(b)
    c:complete(1)
    assert(#c==1, "stale configure must not dispatch in B")
    assert(table.concat(trace):lower():find("cancel"))
    vim.cmd.cd(a)
    m.asan()
    c:complete(2)
    assert(c[3].root==a and c[3].args[2]=="--build")
    c:complete(3)
    m.asan()
    assert(c[4].root==a and c[4].args[2]=="--build")
    c:complete(4)
    m.use_preset(preset,true,function() vim.cmd.cd(b) end)
    assert(#c==4,"callback changed workspace")
end)

T.group("A03 database protection", function(dir,mock,trace)
    local m,c,a = setup(dir,mock,trace)
    local path = a.."/compile_commands.json"
    local src = a.."/build/"..preset.."/compile_commands.json"
    T.write(path,"sentinel")
    m.use_preset(preset)
    c:complete(1)
    assert(m.project_context().ready and T.read(path)=="sentinel")
    assert(vim.uv.fs_unlink(path))
    assert(vim.uv.fs_mkdir(path,448))
    m.refresh_project(a,preset)
    c:complete(2)
    assert(m.project_context().ready and vim.uv.fs_rmdir(path))
    local function refresh()
        m.refresh_project(a,preset)
        c:complete(#c)
    end
    refresh()
    assert(vim.uv.fs_readlink(path)==src)
    local inode = vim.uv.fs_lstat(path).ino
    refresh()
    assert(vim.uv.fs_lstat(path).ino==inode)
    local function old_link()
        assert(vim.uv.fs_unlink(path))
        assert(vim.uv.fs_symlink("old",path))
    end
    old_link()
    refresh()
    assert(vim.uv.fs_readlink(path)==src)
    old_link()
    local link = vim.uv.fs_symlink
    mock(vim.uv,"fs_symlink",function(from,to)
        local ok = link(from,to)
        if to~=path then
            assert(vim.uv.fs_unlink(path))
            T.write(path,"changed")
        end
        return ok
    end)
    refresh()
    assert(T.read(path)=="changed")
end)
T.finish(3)
