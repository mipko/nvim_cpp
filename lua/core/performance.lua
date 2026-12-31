local M = {}

local api = vim.api

local state = {
    buf = nil,
    busy = false,
    source = nil,
    preset = nil,
    kind = nil,
    header = nil,
}

local function notify(message, level)
    require("core.project.dialog").notify(message, level or vim.log.levels.INFO, {
        title = "Performance",
    })
end

local function valid_buffer()
    return state.buf
        and api.nvim_buf_is_valid(state.buf)
end

local function panel_window()
    if not valid_buffer() then
        return nil
    end

    for _, win in ipairs(api.nvim_list_wins()) do
        if api.nvim_win_get_buf(win) == state.buf then
            return win
        end
    end

    return nil
end

local function escape_bar(value)
    return (tostring(value):gsub("%%", "%%%%"))
end

local function configure_window(win)
    require("core.project.surface").style(win)
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].foldcolumn = "0"
    vim.wo[win].colorcolumn = ""
    vim.wo[win].wrap = false
    vim.wo[win].list = false
    vim.wo[win].winfixheight = true
    local header=state.header or " PERFORMANCE"
    if api.nvim_win_get_width(win)<88 and state.compact then header=state.compact end
    vim.wo[win].winbar=header
    vim.schedule(require("core.workspace").paint)
end

local function open_panel()
    local win = panel_window()
    if win and api.nvim_win_get_tabpage(win)~=api.nvim_get_current_tabpage() then
        assert(pcall(api.nvim_win_hide,win),"Close the old analysis panel first")
        win=nil
    end

    if win then
        api.nvim_set_current_win(win)
    else
        require("core.workspace").bottom(math.min(state.height or 14,math.floor(vim.o.lines*0.45)))

        win = api.nvim_get_current_win()

        api.nvim_win_set_buf(win, state.buf)
    end

    configure_window(win)

    return win
end

function M.detach(tabs)
    if state.tab and tabs[state.tab] then
        if valid_buffer() then api.nvim_buf_delete(state.buf,{}) end
        state.buf,state.tab,state.source,state.view=nil,nil,nil,nil
    end
end

function M.toggle()
    if not valid_buffer() or state.tab~=api.nvim_get_current_tabpage() then
        return notify("No analysis available in this tab")
    end

    local win = panel_window()

    if win then
        state.height=api.nvim_win_get_height(win)
        state.view=api.nvim_win_call(win,vim.fn.winsaveview)
        local ok = pcall(api.nvim_win_hide, win)

        if not ok then
            notify("Cannot hide the last window")
        end
    else
        open_panel()
        if state.view then vim.fn.winrestview(state.view) end
    end
end

local function show_result(
    kind, filetype, source, preset, output, code
)
    if not valid_buffer() then
        state.buf = api.nvim_create_buf(false, true)

        api.nvim_buf_set_name(
            state.buf, "Performance://Output"
        )

        vim.bo[state.buf].buftype = "nofile"
        vim.bo[state.buf].bufhidden = "hide"
        vim.bo[state.buf].swapfile = false
        vim.bo[state.buf].buflisted = false

        vim.keymap.set("n", "q", M.toggle, {
            buffer = state.buf,
            silent = true,
            desc = "Hide performance panel",
        })
    end

    state.tab=api.nvim_get_current_tabpage()
    state.kind = kind
    state.source = source
    state.preset = preset

    local status_hl = code == 0
        and "DiagnosticOk"
        or "DiagnosticError"

    state.compact=("%s Performance | %s %%=%%#%s# EXIT %s | %.1f ms"):format(
        "%#IdeTitle#",escape_bar(kind),status_hl,code,state.duration or 0)
    state.header = table.concat({
        vim.g.cpp_ascii and "%#IdeTitle# Performance | " or "%#IdeTitle# Performance  •  ",
        escape_bar(kind),
        "%#WinBar# | ",
        escape_bar(vim.fs.basename(source)),
        "%#Special# | ",
        escape_bar(preset),
        "%#WinBar# | ",
        state.started or os.date("%H:%M:%S"),
        "%=",
        "%#" .. status_hl .. "#",
        " EXIT " .. code .. ("  |  %.1f ms "):format(state.duration or 0),
        "%*",
    })

    local lines = vim.split(output, "\n", {
        plain = true,
    })

    vim.bo[state.buf].modifiable = true

    api.nvim_buf_set_lines(
        state.buf, 0, -1, false, lines
    )

    vim.bo[state.buf].filetype = filetype
    require("core.context").attach(state.buf,"Performance")
    vim.bo[state.buf].modified = false
    vim.bo[state.buf].modifiable = false

    local win = open_panel()

    api.nvim_win_set_cursor(win, { 1, 0 })
end

local function execute(args, options, callback)
    if state.busy then
        return notify(
            "Analysis is already running",
            vim.log.levels.WARN
        )
    end

    local ok_to_start,reason=require("core.cmake").can_switch_project()
    if not ok_to_start then return notify(reason,vim.log.levels.WARN) end
    local safety=require("core.execution")
    local cwd,tab=vim.fn.getcwd(),api.nvim_get_current_tabpage()
    local root=safety.root() or cwd
    local identity=safety.identity(root)
    if not identity or (options.cwd and options.cwd~=root) then return notify("Wrong analysis workspace") end
    local ticket={time=vim.uv.hrtime(),stamp=os.date("%Y-%m-%d %H:%M:%S")}
    state.ticket=ticket
    state.busy = true
    options.timeout=300000
    local delivered = false

    local ok, err = pcall(
        vim.system,
        args,
        options,
        function(result)
            vim.schedule(function()
                if delivered then return end
                delivered = true
                if ticket~=state.ticket then return end
                state.busy,state.ticket=false,nil
                if ticket.cancelled or cwd~=vim.fn.getcwd() or tab~=api.nvim_get_current_tabpage()
                    or identity~=safety.identity(root) or (safety.root() or cwd)~=root
                    or (result.signal or 0)~=0 then
                    local msg=args[2]=="record" and "Cancelled perf report" or "Analysis cancelled"
                    return notify(msg..": operation or context changed",vim.log.levels.WARN)
                end
                state.started,state.duration=ticket.stamp,(vim.uv.hrtime()-ticket.time)/1e6
                local success,why=pcall(callback,result)
                if not success then notify(tostring(why),vim.log.levels.ERROR) end
            end)
        end
    )

    ticket.handle=err
    if not ok or not err then
        state.busy,state.ticket = false,nil

        notify(
            tostring(err),
            vim.log.levels.ERROR
        )
    end
end

local function current_source()
    if api.nvim_get_current_buf() == state.buf then
        return state.source
    end

    if vim.bo.buftype ~= "" then
        return nil
    end

    local source = api.nvim_buf_get_name(0)

    if source == "" then
        return nil
    end

    return source
end

local function compilation_database(source)
    local found = vim.fs.find(
        "compile_commands.json",
        {
            path = vim.fs.dirname(source),
            upward = true,
            limit = 1,
        }
    )

    return found[1]
end

local modes = {
    asm = {
        title = "INTEL ASM",
        filetype = "asm",
    },

    ir = {
        title = "LLVM IR",
        filetype = "llvm",
    },

    vector = {
        title = "VECTORIZATION",
        filetype = "text",
    },

    optimization = {
        title = "OPTIMIZATION",
        filetype = "text",
    },
}

function M.generate(mode)
    local source = current_source()

    if not source then
        return notify("Select a C++ source file")
    end

    local database = compilation_database(source)

    if not database then
        return notify(
            "No compile_commands.json found",
            vim.log.levels.ERROR
        )
    end

    local real_database =
        vim.uv.fs_realpath(database) or database

    local preset = vim.fs.basename(
        vim.fs.dirname(real_database)
    )

    local safety = require("core.execution")
    local root = vim.uv.fs_realpath(vim.fs.dirname(database))
    local path = vim.uv.fs_realpath(source)
    if not root or not path then return notify("Invalid source or database root") end
    local identity = safety.identity(root)
    local io=require("core.project.observation_io")
    local ctx=require("core.cmake").project_context()
    if not ctx or ctx.root~=root or path~=source or not io.inside(root,path)
        or (ctx.preset and real_database~=(ctx.dir or root.."/build/"..ctx.preset).."/compile_commands.json") then
        return notify("Source or compiler database outside selected context")
    end
    local function fingerprint()
        local bytes=io.read(root,real_database,8*1024^2)
        if bytes and not bytes:find("%z") then return vim.fn.sha256(bytes) end
    end
    local digest=fingerprint()
    if not digest then return notify("Unsafe compilation database") end
    local cwd = vim.uv.cwd()
    local ok, err = safety.prepare(root,
        function()
            return identity and safety.identity(root) == identity and cwd == vim.uv.cwd()
                and vim.uv.fs_realpath(database) == real_database
                and vim.uv.fs_realpath(source) == path and fingerprint()==digest
        end, false, path)
    if not ok then return notify(err, vim.log.levels.WARN) end
    if not require("core.cmake").analysis_database(root,real_database,digest) then
        return notify("Compilation database unverified or changed. Configure again",vim.log.levels.WARN)
    end

    local script = vim.fn.stdpath("config")
        .. "/tools/compiler_probe.py"

    local config = modes[mode]

    execute({
        "/usr/bin/python3", "-I", script, mode, path, real_database, root,digest,
    }, {
        cwd = root, text = true, clear_env = true,
        env = { PATH="/usr/bin:/bin", LC_ALL = "C" },
    }, function(result)
        local stdout = result.stdout or ""
        local stderr = result.stderr or ""

        local output
        local filetype = config.filetype

        if result.code ~= 0 then
            output = stderr .. "\n" .. stdout
            filetype = "text"

        elseif mode == "vector"
            or mode == "optimization"
        then
            output = stderr .. stdout

            if vim.trim(output) == "" then
                output = "No compiler remarks emitted."
            end

        else
            output = stdout

            if vim.trim(stderr) ~= "" then
                notify(stderr, vim.log.levels.WARN)
            end
        end

        show_result(
            config.title,
            filetype,
            source,
            preset,
            output,
            result.code
        )
    end)
end

-- Analyze a selected sequence of Intel instructions.

function M.mca()
    if api.nvim_get_current_buf() ~= state.buf
        or state.kind ~= "INTEL ASM"
    then
        return notify(
            "Generate Intel assembly and select instructions"
        )
    end

    local first = vim.fn.line("v")
    local last = vim.fn.line(".")

    if first > last then
        first, last = last, first
    end

    local lines = api.nvim_buf_get_lines(
        state.buf,
        first - 1,
        last,
        false
    )

    if #lines>4096 then return notify("Assembly size limit") end
    for _,line in ipairs(lines) do
        -- Disallow assembler directives, statement separators and macros.
        if #line>4096 or line:match("^%s*[^%s%a]") or line:find("[;:\\]") then
            return notify("Select instruction lines only")
        end
    end
    local root=vim.uv.cwd()
    if not require("core.execution").prepare(root,
        function() return root==vim.uv.cwd() and state.source~=nil end,true) then return end
    local assembly =
        ".intel_syntax noprefix\n"
        .. table.concat(lines, "\n")
        .. "\n"

    local source = state.source
    local preset = state.preset

    -- Leave Visual mode.
    vim.cmd("normal! " .. string.char(27))

    execute({
        "/usr/bin/llvm-mca",
        "-iterations=100",
        "-timeline",
        "-timeline-max-iterations=3",
        "-output-asm-variant=1",
    }, {
        stdin = assembly, clear_env = true,
        text = true,
        env = { PATH="/usr/bin:/bin", LC_ALL = "C" },
    }, function(result)
        local output =
            (result.stdout or "")
            .. "\n"
            .. (result.stderr or "")

        show_result(
            "LLVM-MCA",
            "text",
            source,
            preset,
            output,
            result.code
        )
    end)
end

-- ==========================================
-- Runtime performance analysis
-- ==========================================

local last_perf_data
local function recording(file)
    local s=vim.uv.fs_lstat(file)
    if s and s.type=="file" and s.nlink==1 and s.uid==vim.uv.getuid() and vim.uv.fs_realpath(file)==file then
        return {path=file,stamp=require("core.project.observation_io").stamp(s)}
    end
end
local function discard(record)
    if record and vim.deep_equal(recording(record.path),record) then vim.uv.fs_unlink(record.path) end
end

local function profiling_allowed(p,executable)
    local r=require("core.cmake").build_evidence(executable)
    if not r or not r.artifact or not (r.optimization=="-O2" or r.optimization=="-O3"
        or r.optimization=="-Ofast") then
        notify("Select an executable with observed optimization flags",vim.log.levels.WARN)
        return false
    end
    if r.compile~="none seen" or r.link~="none seen" or (r.configured~="" and r.configured~="unknown") then
        notify("Sanitizer flags present or compile/link evidence incomplete",vim.log.levels.WARN)
        return false
    end
    return true
end

local function process_output(result)
    return (result.stdout or "")
        .. "\n"
        .. (result.stderr or "")
end

-- Reuse the existing performance panel,
-- but preserve the last C++ source reference.
local function show_runtime_result(
    kind, executable, preset, source, output, code
)
    show_result(
        kind,
        "text",
        executable,
        preset,
        output,
        code
    )

    state.source = source
end

local function workload_args(executable)
    if vim.fs.basename(executable) == "benchmarks" then
        return {
            "--benchmark_min_time=0.5s",
            "--benchmark_repetitions=1",
            "--benchmark_color=false",
        }
    end

    return {}
end

-- ==========================================
-- Perf stat
-- ==========================================

function M.perf_stat()
    if state.busy then
        return notify("Analysis is already running")
    end

    local source = current_source() or state.source

    require("core.cmake").build_and_resolve(
        function(executable, p)
            if not profiling_allowed(p,executable) then
                return
            end

            local preset = p.preset

            local args = {
                "perf",
                "stat",

                "-e",
                table.concat({
                    "task-clock",
                    "cycles:u",
                    "instructions:u",
                    "branches:u",
                    "branch-misses:u",
                    "cache-references:u",
                    "cache-misses:u",
                }, ","),

                "--",
                executable,
            }

            vim.list_extend(
                args,
                workload_args(executable)
            )

            execute(args, {
                cwd = p.root,
                text = true,
                stdin = "",
                env = { LC_ALL = "C" },
            }, function(result)
                show_runtime_result(
                    "PERF STAT",
                    executable,
                    preset,
                    source,
                    process_output(result),
                    result.code
                )
            end)
        end
    )
end

-- ==========================================
-- Perf record + report
-- ==========================================

function M.perf_record()
    if state.busy then
        return notify("Analysis is already running")
    end

    local source = current_source() or state.source

    require("core.cmake").build_and_resolve(
        function(executable, p)
            if not profiling_allowed(p,executable) then
                return
            end

            local preset = p.preset
            local root = p.root
            local operation = p.operation
            local data = vim.fn.tempname() .. ".data"

            local args = {
                "perf",
                "record",
                "--no-buildid-cache", -- perf otherwise hard-links the executable into ~/.debug

                "-e", "cycles:u",
                "-F", "199",

--                "--call-graph", "dwarf",

                "-o", data,

                "--",
                executable,
            }

            vim.list_extend(
                args,
                workload_args(executable)
            )

            execute(args, {
                cwd = root,
                text = true,
                stdin = "",
                env = { LC_ALL = "C" },
            }, function(record)
                if record.code ~= 0 then
                    -- A partial or substituted recording has no trusted receipt.
                    return show_runtime_result(
                        "PERF RECORD",
                        executable,
                        preset,
                        source,
                        process_output(record),
                        record.code
                    )
                end

                if not require("core.execution").valid(operation) then
                    return notify("Cancelled perf report: project or operation changed",
                        vim.log.levels.WARN)
                end

                local receipt=recording(data)
                if not receipt then return notify("Missing or unsafe perf recording") end
                discard(last_perf_data)
                last_perf_data=receipt

                execute({
                    "perf",
                    "report",
                    "--stdio",
                    "--no-children",
                    "--show-nr-samples",
                    "--percent-limit", "1.0",
                    "--sort", "symbol,dso",
                    "-i", data,
                }, {
                    cwd = root,
                    text = true,
                    env = { LC_ALL = "C" },
                }, function(report)
                        local output = table.concat({
                            "=== CPU HOTSPOTS ===",
                            "",
                            process_output(report),
                            "",
                            "=== PROFILING CONFIGURATION ===",
                            "Event: CPU cycles (user space)",
                            "Sampling frequency: 199 Hz",
                            "Call stack sampling: OFF",
                            "PERF DATA: " .. data,
                            "",
                            "=== PROGRAM OUTPUT ===",
                            process_output(record),
                        }, "\n")
                    show_runtime_result(
                        "PERF REPORT",
                        executable,
                        preset,
                        source,
                        output,
                        report.code
                    )
                end)
            end)
        end
    )
end

-- ==========================================
-- Google Benchmark
-- ==========================================

function M.benchmark()
    if state.busy then
        return notify("Analysis is already running")
    end

    local source = current_source() or state.source

    require("core.cmake").build_benchmarks(
        function(executable, p)
            if not profiling_allowed(p,executable) then
                return
            end

            local preset = p.preset

            execute({
                executable,

                "--benchmark_min_time=0.3s",
                "--benchmark_min_warmup_time=0.1",
                "--benchmark_repetitions=5",
                "--benchmark_report_aggregates_only=true",
                "--benchmark_color=false",

            }, {
                cwd = p.root,
                text = true,
                env = { LC_ALL = "C" },
            }, function(result)
                show_runtime_result(
                    "GOOGLE BENCHMARK",
                    executable,
                    preset,
                    source,
                    process_output(result),
                    result.code
                )
            end)
        end
    )
end


function M.setup()
    local function map(lhs, rhs, desc)
        vim.keymap.set("n", lhs, rhs, {
            silent = true,
            desc = desc,
        })
    end

    map("<leader>ps", M.perf_stat,
        "Perf hardware counters")

    map("<leader>pr", M.perf_record,
        "Perf record and report")

    map("<leader>pb", M.benchmark,
        "Google Benchmark")

    map("<leader>pa", function()
        M.generate("asm")
    end, "Intel assembly")

    map("<leader>pi", function()
        M.generate("ir")
    end, "LLVM IR")

    map("<leader>pv", function()
        M.generate("vector")
    end, "Vectorization report")

    map("<leader>po", function()
        M.generate("optimization")
    end, "Optimization report")

    map("<leader>pq", M.toggle,
        "Toggle performance output")

    map("<leader>pm", function()
        notify(
            "Select assembly instructions with V, then Space p m"
        )
    end, "LLVM-MCA analysis")

    vim.keymap.set("x", "<leader>pm", M.mca, {
        silent = true,
        desc = "LLVM-MCA selected instructions",
    })

    vim.api.nvim_create_autocmd("VimLeavePre", {
        callback = function()
            discard(last_perf_data)
        end,
    })
end

function M.cancel()
    local ticket=state.ticket
    if not ticket or ticket.cancelled then return end
    ticket.cancelled=true
    if ticket.handle and ticket.handle.kill then pcall(ticket.handle.kill,ticket.handle,15) end
end

function M.is_busy()
    return state.busy
end

return M
