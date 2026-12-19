-- End-to-end managed workflows with real Neovim buffers, generated CMake
-- and a reviewed marker. Substitute only dialog responses and count unexpected confirmations.
local T = dofile("tools/test-env.lua")
local api, uv = vim.api, vim.uv
local function fixture(dir, mock)
    local root = dir .. "/A"
    local model = require("core.project.model")
    local project = model.new({ name = "App" })
    local files, folders = require("core.project.generator").plan(project)
    files["CMakeLists.txt"] = files["CMakeLists.txt"] .. [=[
file(APPEND "${CMAKE_SOURCE_DIR}/marker" "called\n")
include(extra.cmake)
]=]
    -- Trigger probe/refresh failures without editing a tracked CMake input.
    files["extra.cmake"] = [=[
if(EXISTS "${CMAKE_SOURCE_DIR}/Rollback.hpp")
    message(FATAL_ERROR "probe refused")
endif()
if(EXISTS "${CMAKE_SOURCE_DIR}/Committed.hpp" AND CMAKE_BINARY_DIR STREQUAL "${CMAKE_SOURCE_DIR}/build/clang-debug")
    message(FATAL_ERROR "refresh only")
endif()
]=]
    assert(require("core.project.transactions").create(root, files, folders))
    vim.cmd.cd(root)
    vim.cmd.edit(root .. "/main.cpp")
    local h = { root = root, decisions = 0, calls = 0, choice = 1 }
    h.manager = require("core.project.init")
    h.engine = require("core.cmake")
    mock(require("core.project.dialog"), "open", function(spec) h.form = spec end)
    mock(vim.fn, "confirm", function(text, buttons, default)
        h.decisions = h.decisions + 1
        h.prompt, h.buttons = text, buttons
        assert(default == 1 and text:find(root, 1, true))
        return h.choice
    end)
    mock(vim, "system", function(args, opts, cb)
        h.calls = h.calls + 1
        assert(args[1] == "cmake" and opts.cwd == root and args[2] == "--preset")
        if not cb then h.probe_busy = h.engine.project_context().busy end
        return T.system(args, opts, cb)
    end)
    function h.wait()
        assert(vim.wait(30000, function() return not h.engine.project_context().busy end))
    end
    function h.add(name)
        h.form = nil
        h.manager.add()
        assert(h.form)
        h.form.on_submit({ name = name, kind = "header", target = "App", directory = "." })
        h.wait()
    end
    return h
end

local function edit(path)
    local b = vim.fn.bufadd(path)
    vim.fn.bufload(b)
    api.nvim_buf_set_lines(b, 0, -1, false, { "// modified in memory" })
    local disk = uv.fs_stat(path) and T.read(path)
    return function()
        assert(vim.bo[b].modified and api.nvim_buf_get_lines(b, 0, -1, false)[1] == "// modified in memory")
        assert((uv.fs_stat(path) and T.read(path)) == disk)
    end, b
end

T.group("real cancelled, direct and failed Add, Import and logical Remove", function(dir, mock, trace)
    local h = fixture(dir, mock)
    local root = h.root
    local marker = root .. "/marker"
    local before = T.read(root .. "/.project.json")
    local fragment = T.read(root .. "/cmake/targets.cmake")
    local active = edit(root .. "/main.cpp")
    T.write(dir .. "/B/main.cpp", "int main(){}")
    local unrelated = edit(dir .. "/B/main.cpp")
    h.manager.add() -- cancel without submitting
    assert(h.calls == 0 and h.decisions == 0 and not uv.fs_stat(marker))
    assert(not uv.fs_stat(root .. "/Denied.hpp"))
    assert(T.read(root .. "/.project.json") == before)
    assert(T.read(root .. "/cmake/targets.cmake") == fragment)
    active()
    unrelated()
    h.choice = 2
    h.add("Added")
    assert(h.probe_busy and h.calls == 2 and h.decisions == 0 and T.read(marker) == "called\ncalled\n")
    assert(h.engine.project_context().ready and uv.fs_stat(root .. "/Added.hpp"))
    assert(not h.buttons)
    active()
    unrelated()

    local function submit_remove()
        h.manager.remove()
        local selected = {}
        for _, field in ipairs(h.form.fields) do
            assert(field.name ~= "physical")
            if field.name=="files" then
                for _,o in ipairs(field.options) do if o.value=="Added.hpp" then selected.files={[o.value]=true} end end
            end
        end
        assert(next(selected))
        assert(table.concat(h.form.preview(selected)):find("Added.hpp",1,true))
        selected.physical=true
        if h.choice==2 then h.form.on_submit(selected) end
        h.wait()
    end
    h.choice = 1
    submit_remove()
    assert(h.calls == 2 and T.read(root .. "/.project.json"):find("Added.hpp", 1, true))
    h.choice = 2
    submit_remove()
    assert(h.calls == 4 and uv.fs_stat(root .. "/Added.hpp"))
    assert(not T.read(root .. "/.project.json"):find("Added.hpp", 1, true))
    active()
    unrelated()

    T.write(dir .. "/loose/x.cpp", "int x;")
    local function submit_import()
        h.manager.import_files()
        local opts = { source = dir .. "/loose", sources = true, directory = "src",
            mode = "single", destination = "existing", target = "App" }
        T.select_files(h.form,opts,{"x.cpp"})
        assert(not h.form.validate(opts))
        if h.choice==2 then h.form.on_submit(opts) end
        h.wait()
    end
    h.choice = 0
    submit_import()
    assert(h.calls == 4 and not uv.fs_stat(root .. "/src/x.cpp"))
    h.choice = 2
    submit_import()
    assert(h.calls == 6 and T.read(root .. "/src/x.cpp") == "int x;")
    active()
    unrelated()

    before = T.read(root .. "/.project.json")
    local snapshots = require("core.project.snapshot")
    local ctx={root=root,build_dir=root.."/build/clang-debug",preset="clang-debug"}
    local prior=assert(snapshots.find(ctx))
    assert(prior.latest.origin=="managed" and prior.protected and not prior.diverged)
    h.add("Rollback")
    assert(h.calls == 7 and not uv.fs_stat(root .. "/Rollback.hpp"))
    assert(T.read(root .. "/.project.json") == before)
    assert(table.concat(trace):find("probe refused", 1, true))
    active()
    unrelated()

    assert(snapshots.find(ctx).revision==prior.revision)
    h.add("Committed")
    assert(snapshots.find(ctx).revision==prior.revision and not h.engine.project_context().ready)
    assert(h.calls == 9 and h.decisions == 0 and uv.fs_stat(root .. "/Committed.hpp"))
    assert(T.read(root .. "/.project.json"):find("Committed.hpp", 1, true))
    assert(table.concat(trace):find("committed, refresh failed", 1, true))
    assert(table.concat(trace):find("refresh only", 1, true))
    active()
    unrelated()
end)

T.group("protected inputs and dirty absent destination", function(dir, mock)
    local h = fixture(dir, mock)
    for _, name in ipairs({ "CMakeLists.txt", "extra.cmake", ".project.json",
        "cmake/targets.cmake", "CMakePresets.json", "CMakeUserPresets.json" }) do
        local check, b = edit(h.root .. "/" .. name)
        h.form = nil
        h.manager.add()
        assert(not h.form and h.calls == 0, name)
        check()
        api.nvim_buf_delete(b, { force = true })
    end
    local alias = dir .. "/external.json"
    T.write(alias, "{}")
    assert(uv.fs_symlink(alias, h.root .. "/CMakeUserPresets.json"))
    local linked, b = edit(alias)
    h.form = nil
    h.manager.add()
    assert(not h.form and h.calls == 0)
    linked()
    api.nvim_buf_delete(b, { force = true })
    local check = edit(h.root .. "/Unwritten.hpp")
    h.choice = 2
    h.add("Unwritten")
    assert(h.calls == 0)
    check()
end)
T.finish(2)
