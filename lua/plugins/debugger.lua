return {
    "mfussenegger/nvim-dap",

    lazy = false,

    dependencies = {
        "rcarriga/nvim-dap-ui",
        "nvim-neotest/nvim-nio",
        "theHamsta/nvim-dap-virtual-text",
    },

    config = function()
        local dap = require("dap")
        local dapui = require("dapui")
        -- Keep adapter failures in message history without blocking the editor.
        require("dap.utils").notify = require("core.project.dialog").notify

        -- Native LLVM debug adapter
        dap.adapters["lldb-dap"] = {
            type = "executable",
            command = vim.env.NVIM_APPNAME == "nvim-cpp-ide" and vim.env.NVIM_CPP_DAP or "/usr/bin/lldb-dap",
            name = "lldb-dap",
        }

        -- Debugger interface
        dapui.setup({
            icons = vim.g.cpp_ascii and {expanded="-",collapsed="+",current_frame=">"} or nil,
            layouts = {
                {
                    elements = {
                        { id = "stacks", size = 0.65 },
                        { id = "breakpoints", size = 0.35 },
                    },
                    size = math.min(37,math.floor(vim.o.columns*0.23)),
                    position = "right",
                },
            },

            floating = {
                border = "rounded",
            },

            controls = {
                enabled = true,
                icons = vim.g.cpp_ascii and {pause="||",play=">",step_into="v",step_over="->",step_out="^",
                    step_back="<",run_last=">>",terminate="x",disconnect="!"} or nil,
                element = "repl",
            },

            render = {
                indent = 2,
                max_value_lines = 100,
            },
        })

        -- Inline variable values
        require("nvim-dap-virtual-text").setup({
            enabled = true,
            highlight_changed_variables = true,
            highlight_new_as_changed = true,
            show_stop_reason = true,
            commented = false,
            only_first_definition = true,
            all_references = false,
        })

        local inspection=require("core.debug")
        -- Automatically open debugger UI
        local origin
        local runtime=require("core.cmake")
        dap.defaults["lldb-dap"].on_output=function(session,event)
            if event.category=="stdout" or event.category=="stderr" then
                runtime.debug_output(session,event)
            elseif event.category~="telemetry" then
                dap.repl.append(event.output,"$",{newline=false})
            end
        end
        dap.listeners.before.launch.cpp_ui = function(session,err)
            if err or session.config.type~="lldb-dap" then return end
            runtime.debug_start(session)
            origin={win=vim.api.nvim_get_current_win(),buf=vim.api.nvim_get_current_buf()}
            inspection.start(session)
            require("core.lowlevel").rebalance(false)
        end

        dap.listeners.before.attach.cpp_ui = function(session)
            inspection.start(session)
            require("core.lowlevel").rebalance(false)
        end

        local function finished(session,event)
            runtime.debug_end(session,event and event.exitCode)
            inspection.finish(session)
            vim.schedule(function()
                if dap.session() then return end
                require("core.lowlevel").close()
                dapui.close()
                if origin and vim.api.nvim_win_is_valid(origin.win) and vim.api.nvim_buf_is_valid(origin.buf) then
                    local b=vim.api.nvim_win_get_buf(origin.win)
                    if vim.api.nvim_buf_get_name(b):match("^dap%-src://") and not vim.bo[b].modified then
                        vim.api.nvim_win_set_buf(origin.win,origin.buf)
                    end
                end
                origin=nil
            end)
        end
        dap.listeners.after.event_terminated.cpp_ui=finished
        dap.listeners.after.event_exited.cpp_ui=finished
        dap.listeners.after.disconnect.cpp_ui=finished

        -- Breakpoint signs
        vim.fn.sign_define("DapBreakpoint", {
            text = vim.g.cpp_ascii and "B" or "●",
            texthl = "DiagnosticError",
        })

        vim.fn.sign_define("DapBreakpointCondition", {
            text = vim.g.cpp_ascii and "?" or "◆",
            texthl = "DiagnosticWarn",
        })

        vim.fn.sign_define("DapBreakpointRejected", {
            text = vim.g.cpp_ascii and "x" or "○",
            texthl = "DiagnosticError",
        })

        vim.fn.sign_define("DapStopped", {
            text = vim.g.cpp_ascii and ">" or "▶",
            texthl = "DiagnosticOk",
            linehl = "Visual",
        })

        -- CMake-aware debugger launch
        local function debug(restart)
            if not restart and dap.session() then
                if dap.session().stopped_thread_id then dap.continue()
                else require("core.project.dialog").notify("Debugger already running.") end
                return
            end

            require("core.cmake").build_and_resolve(
                function(executable, project)
                    dap.run({
                        name = project.preset ..
                            " | " .. project.target,

                        type = "lldb-dap",
                        request = "launch",

                        program = executable,
                        cwd = project.root,
                        args = {},

                        -- Preserve host ASLR. Restricted kernels can deny personality changes.
                        disableASLR = false,
                        stopOnEntry = false,
                        console = "internalConsole",
                        enableSyntheticChildDebugging = true,
                    
                        initCommands = {
                            "settings set target.x86-disassembly-flavor intel",
                        },
                    })
                end,"Debug",restart
            )
        end

        local function map(key, fn, desc)
            vim.keymap.set("n", key, fn, {
                silent = true,
                desc = desc,
            })
        end

        local function restart()
            debug(dap.session())
        end
        map("<leader>dD",restart,"Restart debugger with build")
        vim.api.nvim_create_user_command("DebugRestart",restart,{force=true})
        -- The stock REPL restart button calls run_last on the old program.
        require("dapui.controls")
        _G._dapui.run_last=restart

        -- Standard debugger function keys
        local function_key = require("core.context").function_key
        function_key(5, debug, "Debug / Continue")
        function_key(9, dap.toggle_breakpoint, "Breakpoint")
        function_key(10, dap.step_over, "Step over")
        function_key(11, dap.step_into, "Step into")
        function_key(12, dap.step_out, "Step out")

        -- Debugger commands
        map("<leader>dc", debug, "Debug / Continue")
        map("<leader>db", dap.toggle_breakpoint, "Breakpoint")
        map("<leader>dx", dap.terminate, "Terminate")
        map("<leader>dp", dap.pause, "Pause")
        map("<leader>dr", dap.run_to_cursor, "Run to cursor")
        map("<leader>du", function()
            inspection.toggle()
        end, "Toggle debugger UI")
        inspection.setup(dap,dapui,map)
        map("<leader>de", dapui.eval, "Evaluate expression")
        map("<leader>dh", require("dap.ui.widgets").hover,
            "Inspect variable")

        map("<leader>ds", dap.step_into, "Step into")
        map("<leader>do", dap.step_over, "Step over")
        map("<leader>df", dap.step_out, "Step out")

        map("<leader>dq", function()
            require("core.debug.dock").console()
        end, "Debug console")

        map("<leader>dB", function()
            vim.ui.input({
                prompt = "Breakpoint condition: ",
            }, function(condition)
                if condition and condition ~= "" then
                    dap.set_breakpoint(condition)
                end
            end)
        end, "Conditional breakpoint")

        map("<leader>dC", dap.clear_breakpoints,
            "Clear all breakpoints")

        -- Assembly-level stepping
        map("<leader>di", function()
            dap.step_into({
                granularity = "instruction",
            })
        end, "Step into instruction")

        map("<leader>dn", function()
            dap.step_over({
                granularity = "instruction",
            })
        end, "Step over instruction")

        -- Native low-level debug panels
        require("core.lowlevel").setup()
    end,
}

