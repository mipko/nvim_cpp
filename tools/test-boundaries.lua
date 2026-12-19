-- Exercise the reviewed source records, not just the discovery dialog.
local T = dofile("tools/test-env.lua")
local uv = vim.uv
local function fixture(dir)
    local model = require("core.project.model")
    local project = model.new({ name = "Original", tests = false })
    local files, folders = require("core.project.generator").plan(project)
    local root = dir .. "/active"
    local tx = require("core.project.transactions")
    assert(tx.create(root, files, folders))
    local options = {
        directory = "imported", sources = true, headers = true, recursive = true,
        target = project.name, mode = "directory", destination = "existing",
    }
    return root, project, options, require("core.project.import"), tx
end

local function reject(fn, pattern, ...)
    local ok, err = pcall(fn, ...)
    assert(not ok and tostring(err):find(pattern, 1, true), tostring(err))
end

T.group("ancestor boundaries, links, errors and revalidation", function(dir, mock)
    local root, project, opts, import = fixture(dir)
    local loose = dir .. "/loose"
    for _, path in ipairs({ loose .. "/tool", loose .. "/demo", root .. "/vendor" }) do
        T.write(path .. "/CMakeLists.txt", "# another project")
        T.write(path .. "/src/sub/main.cpp", "int main(){}")
    end
    T.write(root .. "/src/x.cxx", "int x;")
    T.write(loose .. "/src/ok.cc", "int y;")
    assert(uv.fs_symlink(loose .. "/tool/src", loose .. "/alias"))
    for _, source in ipairs({
        loose .. "/tool", loose .. "/tool/src", loose .. "/tool/src/sub",
        loose .. "/alias", loose .. "/alias/../src", root .. "/vendor/src",
    }) do
        opts.source = source
        reject(import.discover, "another CMake project", root, opts)
    end
    opts.source = root .. "/src"
    local internal = import.discover(root, opts)
    assert(internal.internal and #internal.records == 1)
    local registration = import.plan(project, opts, internal.records)
    assert(not next(registration.copies) and registration.added[1] == "src/x.cxx")
    opts.source = loose .. "/src/.."
    local review = import.discover(root, opts)
    assert(review.source == loose and #review.records == 1)
    assert(review.records[1].destination == "imported/src/ok.cc")
    T.write(loose .. "/src/CMakeLists.txt", "# added after review")
    reject(import.plan, "another CMake project", project, opts, review.records)
    local stat = uv.fs_lstat
    mock(uv, "fs_lstat", function(path)
        if path == loose .. "/CMakeLists.txt" then return nil, "denied", "EACCES" end
        return stat(path)
    end)
    reject(import.discover, "denied", root, opts)
end)

T.group("loose import and real Ninja link excluding independent mains", function(dir)
    local root, project, opts, import, tx = fixture(dir)
    opts.source = dir .. "/loose"
    for _, name in ipairs({ "tool", "example" }) do
        T.write(opts.source .. "/" .. name .. "/CMakeLists.txt", "# inert")
        T.write(opts.source .. "/" .. name .. "/main.cpp", "int main(){}")
    end
    T.write(opts.source .. "/lib/unit.cpp", '#include "unit.hpp"\nint answer(){return 42;}')
    T.write(opts.source .. "/lib/unit.hpp", "int answer();")
    local records = import.discover(root, opts).records
    assert(#records == 2)
    opts.mode = "single"
    assert(#import.plan(project, opts, { records[1] }).added == 1)
    reject(import.plan, "exactly one", project, opts, records)
    opts.mode = "multiple"
    local plan = import.plan(project, opts, records)
    assert(#plan.added == 2)
    assert(tx.update(root, project, plan.project, plan.copies))
    for _, args in ipairs({
        { "cmake", "--preset", "clang-debug" },
        { "cmake", "--build", "--preset", "clang-debug" },
    }) do
        local result = T.system(args, { cwd = root, text = true }):wait(60000)
        print(table.concat(args, " "), "exit", result.code)
        assert(result.code == 0, result.stdout .. result.stderr)
    end
    assert(vim.fn.executable(root .. "/build/clang-debug/Original") == 1)
end)

T.group("managed divergence, rollback, shared paths and recovery primitive", function(dir)
    local root, project, _, _, tx = fixture(dir)
    local items = require("core.project.items")
    local remove = require("core.project.remove")
    local model = require("core.project.model")
    local next_model, files = items.plan(project, {
        name = "Worker", kind = "static", link = true, target = project.name,
    })
    table.insert(next_model.targets[2].headers, "app.hpp")
    local manifest = root .. "/.project.json"
    local fragment = root .. "/cmake/targets.cmake"
    local before, generated = T.read(manifest), T.read(fragment)
    local ok, err = tx.update(root, project, next_model, files, function() return false end)
    assert(not ok and err:find("validation failed"))
    assert(T.read(manifest) == before and T.read(fragment) == generated)
    assert(not uv.fs_lstat(root .. "/Worker.cpp"))
    T.write(fragment, generated .. "# manual edit")
    assert(not tx.update(root, project, next_model, files))
    assert(T.read(fragment) == generated .. "# manual edit")
    T.write(fragment, generated)
    assert(tx.update(root, project, next_model, files))
    local plan = remove.plan(next_model, { targets = { Worker = true } })
    assert(plan.shared[1] == "app.hpp" and #plan.orphaned == 2)
    assert(not tx.remove(root, next_model, plan.project, plan.orphaned, function() return false end))
    assert(T.read(root .. "/Worker.cpp") == files["Worker.cpp"])
    assert(vim.deep_equal(model.load(root), next_model))
    -- Low-level recovery remains testable. The user-facing feature is disabled.
    local result = assert(tx.remove(root, next_model, plan.project, plan.orphaned))
    assert(result.files_moved == 2 and uv.fs_stat(root .. "/app.hpp"))
    assert(T.read(result.recovery .. "/Worker.cpp") == files["Worker.cpp"])
end)
T.finish(3)
