local T=dofile("tools/test-env.lua")
T.group("terminal depth respects advertised capabilities and remote boundaries",function()
    local detect=require("core.terminal").detect
    local env={TERM="linux",COLORTERM="truecolor"}
    local ui={rgb=true}
    local function mode(info,override) return detect(env,info,ui,override).mode end
    assert(mode(" colors#8, bold=1,","rgb")=="8")
    assert(mode(" colors#16,")=="16")
    env.TERM="vt100"
    assert(mode(" bold=1,")=="mono")
    env.TERM="tmux-256color"
    assert(mode(" colors#256,")=="256" and mode(" colors#256, Tc,")=="rgb")
    env.TERM="xterm-256color"
    env.SSH_TTY="pts"
    assert(mode(" colors#256,")=="256")
    env.SSH_TTY=nil
    assert(mode(" colors#256,")=="rgb" and mode(" colors#256,","8")=="8")
    assert(mode(" colors#0x1000000,")=="rgb")
    assert(detect({}, "", {rgb=true,native=true}).mode=="rgb")
end)

T.group("IDE terminal roles and syntax stay within the selected color bank",function()
    local t=require("core.terminal")
    local function get(g) return vim.api.nvim_get_hl(0,{name=g,link=false}) end
    for _,n in ipairs({256,16,8,0}) do
        t.cap=t.detect({TERM="test"}," colors#"..n..", bold=1,",{})
        t.apply()
        for _,group in ipairs({"Normal","Keyword","Type","String","Number","Comment","DiagnosticError",
            "DapUIScope","LowLevelPC","Pmenu","PmenuSel","IdePrimary","IdeFocus","IdeDanger","IdeEdge","IdeQuiet"}) do
            local hi=get(group)
            if n==0 then assert(not hi.ctermfg and not hi.ctermbg)
            else
                assert(hi.ctermfg and hi.ctermfg<n,group)
                assert(not hi.ctermbg or hi.ctermbg<math.min(n,256) and hi.ctermbg~=hi.ctermfg,group)
                if n<=16 then assert((hi.ctermbg or 0)<8) end
            end
        end
        if n==0 then assert(get("IdeFocus").cterm.reverse)
        else assert(get("IdeEdge").ctermfg~=get("IdeQuiet").ctermfg) end
    end
end)

T.group("console palette survives colorscheme and renders an accessible ASCII picker",function(_,mock)
    mock(vim,"system",T.system)
    vim.env.TERM="linux"
    vim.g.cpp_color_mode="8"
    local t=require("core.terminal")
    t.setup()
    vim.o.termguicolors=true
    vim.api.nvim_exec_autocmds("ColorScheme",{})
    assert(not vim.o.termguicolors and t.cap.mode=="8")
    local origin=vim.api.nvim_get_current_win()
    require("core.project.dialog").select({"one","two"},{prompt="Pick",active="one"},function(item)
        assert(item=="two")
    end)
    assert(vim.api.nvim_win_get_config(0).relative=="editor")
    local lines=table.concat(vim.api.nvim_buf_get_lines(0,0,-1,false),"\n")
    assert(lines:find("Active") and lines:find("two") and not lines:find("[\128-\255]"),lines)
    vim.fn.maparg("j","n",false,true).callback()
    vim.fn.maparg("<CR>","n",false,true).callback()
    assert(vim.api.nvim_get_current_win()==origin)
end)
T.finish(3)
