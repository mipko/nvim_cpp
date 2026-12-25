local M = {}

local dap = require("dap")
local api = vim.api

local ns = api.nvim_create_namespace("LowLevelDebug")

local state = {
    enabled = false,
    session = nil,
    thread = nil,
    stopped = false,
    generation = 0,
    previous = {},
    buffers = {},
    windows = {},
}

-- Scratch buffers
local function buffer(name, ft)
    local buf = state.buffers[name]

    if buf and api.nvim_buf_is_valid(buf) then
        return buf
    end

    buf = api.nvim_create_buf(false, true)

    api.nvim_buf_set_name(buf, "LLDB://" .. name)

    vim.bo[buf].buftype = "nofile"
    vim.bo[buf].bufhidden = "hide"
    vim.bo[buf].swapfile = false
    vim.bo[buf].filetype = ft
    vim.bo[buf].modifiable = false

    if name=="Registers" then
        vim.keymap.set("n","i",function()
            local value=api.nvim_get_current_line():match("^%s*[%w_]+%s*=%s*(0x%x+)%s*$")
            if value and state.stopped then require("core.debug.memory").address(value)
            else require("core.project.dialog").notify("Select a paused register with an exact address") end
        end,{buffer=buf,desc="Inspect register address"})
    end
    require("core.context").attach(buf,name)
    state.buffers[name] = buf

    return buf
end

local function valid_window(name)
    local win = state.windows[name]
    return win and api.nvim_win_is_valid(win)
end

local function set_title(name, title)
    if valid_window(name) then
        vim.wo[state.windows[name]].winbar = "%#IdeTitle#"..title
        vim.schedule(require("core.workspace").paint)
    end
end

local function render(name, lines)
    local buf = buffer(
        name,
        name == "Disassembly" and "asm" or "text"
    )

    vim.bo[buf].modifiable = true

    api.nvim_buf_clear_namespace(buf, ns, 0, -1)

    api.nvim_buf_set_lines(
        buf, 0, -1, false, lines
    )

    vim.bo[buf].modifiable = false

    return buf
end

local function configure_window(win, wrap)
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].signcolumn = "no"
    vim.wo[win].foldcolumn = "0"
    vim.wo[win].colorcolumn = ""
    vim.wo[win].spell = false
    vim.wo[win].list = false
    vim.wo[win].wrap = wrap
    vim.wo[win].cursorline = false
    require("core.project.surface").style(win)
    vim.wo[win].winfixwidth = false
    vim.wo[win].winfixheight = true
end

local function panel_width()
    return math.min(
        76,
        math.floor(vim.o.columns * 0.235)
    )
end

-- Open both panels without stealing editor focus
function M.open()
    local original = api.nvim_get_current_win()

    if not valid_window("Disassembly") then
        local dock=require("core.debug.dock")
        dock.clear_bottom("low")
        dock.bottom(math.floor(vim.o.lines*0.28))

        local win = api.nvim_get_current_win()

        state.windows.Disassembly = win

        api.nvim_win_set_buf(
            win, buffer("Disassembly", "asm")
        )

        configure_window(win, false)
    end

    if not valid_window("Registers") then
        api.nvim_set_current_win(
            state.windows.Disassembly
        )

        vim.cmd("aboveleft vertical "..panel_width().."split")

        local win = api.nvim_get_current_win()

        state.windows.Registers = win

        api.nvim_win_set_buf(
            win, buffer("Registers", "text")
        )

        configure_window(win, true)
    end

    set_title("Disassembly", " DISASSEMBLY | Intel")
    set_title("Registers", " CPU REGISTERS")

    if api.nvim_win_is_valid(original) then
        api.nvim_set_current_win(original)
    end

    state.enabled = true
end

function M.close()
    state.enabled = false
    state.generation = state.generation + 1

    for _, win in pairs(state.windows) do
        if api.nvim_win_is_valid(win) then
            pcall(api.nvim_win_close, win, true)
        end
    end

    state.windows = {}
end

-- Reject responses belonging to an older debug stop
local function current(session, generation)
    return state.enabled
        and state.stopped
        and state.session == session
        and state.generation == generation
        and dap.session() == session
end

local function error_message(err)
    if type(err) == "table" then
        return err.message or vim.inspect(err)
    end

    return tostring(err or "No response")
end

-- Normalize hexadecimal addresses without
-- converting them to floating-point numbers
local function address(value)
    local s = tostring(value):lower()

    if s:match("^0x%x+$") then
        s = s:sub(3):gsub("^0+", "")
        return s ~= "" and s or "0"
    end

    return s
end

-- Structured DAP disassembly request
local function disassemble(session, frame, generation)
    local pc = frame.instructionPointerReference

    if not pc then
        render("Disassembly", {
            "Instruction pointer unavailable",
        })
        return
    end

    if not session.capabilities.supportsDisassembleRequest then
        render("Disassembly", {
            "Adapter does not support disassembly",
        })
        return
    end

    session:request("disassemble", {
        memoryReference = pc,
        instructionOffset = -8,
        instructionCount = 40,
        resolveSymbols = true,
    }, function(err, response)
        if not current(session, generation) then
            return
        end

        if err or not response then
            render("Disassembly", {
                "Disassembly failed:",
                error_message(err),
            })
            return
        end

        local lines = {
            "PC: " .. pc,
            frame.name or "",
            "",
        }

        local pc_line = nil

        for _, ins in ipairs(response.instructions or {}) do
            local addr = tostring(ins.address or "?")

            local is_pc =
                address(addr) == address(pc)

            local instruction = (
                ins.instruction or ""
            ):gsub("[\r\n]", " ")

            lines[#lines + 1] = string.format(
                "%s %-18s %s",
                is_pc and "▶" or " ",
                addr,
                instruction
            )

            if is_pc then
                pc_line = #lines
            end
        end

        local buf = render("Disassembly", lines)

        if pc_line then
            api.nvim_buf_set_extmark(
                buf, ns, pc_line - 1, 0, {
                    line_hl_group = "LowLevelPC",
                    priority = 200,
                }
            )

            if valid_window("Disassembly") then
                local win = state.windows.Disassembly

                api.nvim_win_set_cursor(
                    win, { pc_line, 0 }
                )

                api.nvim_win_call(win, function()
                    vim.cmd("normal! zz")
                end)
            end
        end

        set_title(
            "Disassembly",
            " DISASSEMBLY | Intel | STOPPED"
        )
    end)
end

-- Read all CPU registers exposed by LLDB.
-- Compare their displayed values between stops.
local function registers(session, frame, generation)
    local prefix =
        session.config.commandEscapePrefix

    if prefix == nil then
        prefix = "`"
    end

    session:request("evaluate", {
        expression = prefix .. "register read --all",
        frameId = frame.id,
        context = "repl",
    }, function(err, response)
        if not current(session, generation) then
            return
        end

        if err or not response then
            render("Registers", {
                "Register read failed:",
                error_message(err),
            })
            return
        end

        local output = (response.result or "")
            :gsub("\27%[[0-9;]*m", "")

        local lines = vim.split(output, "\n", {
            plain = true,
        })

        local changed = {}
        local values = {}

        local thread = tostring(state.thread)
        local previous = state.previous[thread] or {}

        for i, line in ipairs(lines) do
            local name, value = line:match(
                "^%s*([%w_]+)%s*=%s*(.*)$"
            )

            if name then
                values[name] = value

                if previous[name] ~= nil
                    and previous[name] ~= value
                then
                    changed[#changed + 1] = i
                end
            end
        end

        if next(values) then
            state.previous[thread] = values
        end

        local buf = render("Registers", lines)

        for _, line in ipairs(changed) do
            api.nvim_buf_set_extmark(
                buf, ns, line - 1, 0, {
                    end_col = #lines[line],
                    hl_group = "LowLevelChanged",
                    priority = 200,
                }
            )
        end

        set_title(
            "Registers",
            " CPU REGISTERS | STOPPED"
        )
    end)
end

-- Request the top frame of the stopped thread.
-- Do not depend on nvim-dap completing its own
-- asynchronous stackTrace request first.
function M.refresh()
    local session = state.session

    if not state.enabled
        or not state.stopped
        or not session
        or dap.session() ~= session
    then
        return
    end

    local thread =
        state.thread or session.stopped_thread_id

    if not thread then
        return
    end

    state.thread = thread
    state.generation = state.generation + 1

    local generation = state.generation

    session:request("stackTrace", {
        threadId = thread,
        startFrame = 0,
        levels = 1,
    }, function(err, response)
        if not current(session, generation) then
            return
        end

        if err or not response then
            render("Disassembly", {
                "Stack frame unavailable:",
                error_message(err),
            })
            return
        end

        local frame = response.stackFrames
            and response.stackFrames[1]

        if not frame then
            return
        end

        disassemble(session, frame, generation)
        registers(session, frame, generation)
    end)
end

-- Coordinate DAP UI and low-level panel geometry
function M.rebalance(reset)
    if state.enabled and valid_window("Disassembly") and valid_window("Registers") then
        local asm,regs=state.windows.Disassembly,state.windows.Registers
        if reset or api.nvim_win_get_height(asm)>vim.o.lines*0.4 then
            api.nvim_win_set_height(asm,math.floor(vim.o.lines*0.28))
            api.nvim_win_set_width(regs,panel_width())
        end
    end
    local left={}
    local titles={dapui_scopes="Scopes",dapui_stacks="Stack",dapui_breakpoints="Breakpoints"}
    local total=0
    for _,win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local title=titles[vim.bo[api.nvim_win_get_buf(win)].filetype]
        if title then
            left[title]=win
            total=total+api.nvim_win_get_height(win)
            vim.wo[win].winbar="%#IdeTitle#  "..title
            vim.schedule(require("core.workspace").paint)
        end
    end
    if left.Scopes and left.Stack and left.Breakpoints then
        api.nvim_win_set_width(left.Scopes,math.min(37,math.floor(vim.o.columns*0.235)))
        api.nvim_win_set_height(left.Scopes,math.floor(total*0.46))
        api.nvim_win_set_height(left.Breakpoints,math.max(3,math.floor(total*0.23)))
    end
end

function M.toggle_ui()
    require("core.debug").toggle()
end

function M.toggle()
    if state.enabled then
        M.close()
    else
        M.open()

        render("Disassembly", {
            "Waiting for debugger stop...",
        })

        render("Registers", {
            "Waiting for debugger stop...",
        })

        M.refresh()
    end

    M.rebalance(true)
end

function M.setup()
    -- Breakpoint or completed stepping operation
    dap.listeners.after.event_stopped.lowlevel =
        function(session, body)
            if session.config.type ~= "lldb-dap" then
                return
            end

            if state.session ~= session then
                state.previous = {}
            end

            state.session = session
            state.thread = body.threadId
                or session.stopped_thread_id

            state.stopped = true

            if state.enabled then
                M.refresh()
            end
        end

    -- Keep last values visible, but label them stale
    dap.listeners.after.event_continued.lowlevel =
        function(session)
            if state.session ~= session then
                return
            end

            state.stopped = false
            state.generation = state.generation + 1

            set_title(
                "Disassembly",
                " DISASSEMBLY | RUNNING (last stop)"
            )

            set_title(
                "Registers",
                " REGISTERS | RUNNING (last stop)"
            )
        end

    local function finished(session)
        if state.session ~= session then
            return
        end

        state.stopped = false
        state.session = nil
        state.thread = nil
        state.previous = {}

        state.generation = state.generation + 1

        set_title(
            "Disassembly",
            " DISASSEMBLY | FINISHED"
        )

        set_title(
            "Registers",
            " REGISTERS | FINISHED"
        )
    end

    dap.listeners.after.event_terminated.lowlevel =
        finished

    dap.listeners.after.event_exited.lowlevel =
        finished

    dap.listeners.after.disconnect.lowlevel =
        finished

    vim.keymap.set("n", "<leader>dl", M.toggle, {
        silent = true,
        desc = "Toggle low-level debugger",
    })

    vim.keymap.set("n", "<leader>dR", M.refresh, {
        silent = true,
        desc = "Refresh registers and assembly",
    })

    api.nvim_create_autocmd("VimResized", {
        group = api.nvim_create_augroup(
            "LowLevelResize",
            { clear = true }
        ),

        callback = function()
            vim.schedule(function() M.rebalance(true) end)
        end,
    })
end

return M
