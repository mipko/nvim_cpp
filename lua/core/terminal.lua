-- Select the most conservative advertised display depth once at startup.
-- A multiplexer's inner terminal is the endpoint, even when the outer
-- terminal exports COLORTERM. Never change TERM or the hardware palette.
local M={}
local api=vim.api
local depths={rgb=16777216,["256"]=256,["16"]=16,["8"]=8,mono=0}

function M.detect(env,info,ui,override)
    local term=env.TERM or ""
    local linux=term=="linux" or term:match("^linux%-")~=nil
    local remote=env.TMUX or env.SSH_CONNECTION or env.SSH_TTY or term:match("^screen") or term:match("^tmux")
    local count=tonumber(info:match("colors#([x%da-fA-F]+)")) or 0
    local direct=count>=16777216 or info:match("%sRGB[#,]") or info:match("%sTc,")
        or info:find("setrgbf=",1,true) and info:find("setrgbb=",1,true)
    local hint=(env.COLORTERM or ""):lower()
    local auto=not remote and (ui.rgb and ui.native or count>=256 and
        (hint=="truecolor" or hint=="24bit") and (ui.rgb or term:match("^xterm") or term:match("^alacritty")))
    local mode
    if linux then
        mode=count>=16 and "16" or count>=8 and "8" or "mono"
    elseif direct or auto then mode="rgb"
    elseif count>=256 then mode="256"
    elseif count>=16 then mode="16"
    elseif count>=8 then mode="8"
    else mode="mono" end
    if depths[override] and (not linux or depths[override]<=depths[mode]) then mode=override end
    return {mode=mode,term=term,count=count,linux=linux,bold=info:find("bold=",1,true)~=nil or mode=="rgb",
        remote=not not remote,rgb=mode=="rgb",ascii=depths[mode]<=16}
end

local function inspect()
    local term=vim.env.TERM
    local info=""
    if term and term:match("^[%w][%w_+%.%-]*$") and vim.fn.executable("infocmp")==1 then
        local ok,r=pcall(function()
            return vim.system({"infocmp","-1","-x",term},{text=true,timeout=600}):wait()
        end)
        if ok and r.code==0 then info=r.stdout end
    end
    local ui={rgb=vim.o.termguicolors}
    for _,u in ipairs(api.nvim_list_uis()) do
        local client=api.nvim_get_chan_info(u.chan).client
        if u.rgb then
            ui.rgb=true
            ui.native=not client or client.name~="nvim-tui"
        end
    end
    local override=vim.g.cpp_color_mode
    local o=api.nvim_get_option_info2("termguicolors",{})
    if not override and o.was_set and not vim.o.termguicolors then
        local n=tonumber(info:match("colors#([x%da-fA-F]+)")) or 0
        override=n>=256 and "256" or nil
    end
    return M.detect(vim.env,info,ui,tostring(override))
end

-- Mocha RGB, xterm-256, ANSI-16 and ANSI-8. Background roles in ANSI
-- modes use the base bank only. Bright foreground is a style on Linux.
local palette={
    base={"#1e1e2e",235,0,0},panel={"#181825",234,0,0},edge={"#242436",236,0,0},
    field={"#313244",237,0,0},select={"#45475a",239,4,4},ink={"#11111b",232,0,0},
    text={"#cdd6f4",189,15,7},label={"#a6adc8",146,7,7},muted={"#9399b2",103,7,6},
    green={"#a6e3a1",150,10,2},blue={"#89b4fa",111,14,6},cyan={"#94e2d5",116,14,6},
    yellow={"#f9e2af",223,11,3},orange={"#fab387",216,11,3},red={"#f38ba8",211,9,1},
    purple={"#cba6f7",183,13,5},neutral={"#9399b2",103,7,7},
    positive={"#a6e3a1",150,2,2},danger={"#f38ba8",211,1,1},action={"#89b4fa",111,6,6},
}
local columns={rgb=1,["256"]=2,["16"]=3,["8"]=4,mono=4}
function M.color(name)
    local mode=M.cap and M.cap.mode or "rgb"
    return mode=="mono" and "NONE" or palette[name][columns[mode]]
end

function M.apply()
    local cap=M.cap or {mode="rgb",rgb=true,bold=true}
    local col=math.max(2,columns[cap.mode])
    local function set(groups,fg,bg,bold,emphasis)
        local hi={fg=fg and palette[fg][1],bg=bg and palette[bg][1],bold=bold}
        hi.cterm={bold=cap.bold and bold and fg~="ink" or nil}
        if cap.mode=="mono" then
            hi.cterm.reverse=emphasis or nil
            hi.cterm.underline=bold and not emphasis or nil
        else
            hi.ctermfg=fg and palette[fg][col]
            hi.ctermbg=bg and palette[bg][col]
        end
        for name in groups:gmatch("%S+") do api.nvim_set_hl(0,name,hi) end
    end
    set("IdePanel","text","panel")
    set("IdeStrong","text",nil,true)
    set("IdeBar","green",cap.ascii and "select" or "edge",true,true)
    set("IdeTitle","green","panel",true)
    set("IdeEdge","green","edge",true,true)
    set("IdeQuiet","neutral","edge")
    set("IdeAccent","blue",nil,true)
    set("IdeLabel","label")
    set("IdeMuted","muted")
    set("IdeFileRowDirty","yellow","select",true)
    set("IdeFileCurrent","blue","select",true)
    set("IdeFileActive","ink","action",true,true)
    set("IdeFileDirty","yellow","field",true)
    set("IdeFileChanged","yellow","action",true,true)
    set("IdeFileBorder","blue","panel",true)
    set("IdeField","text","field")
    set("IdePlaceholder","label","field")
    set("IdeFocus","text","select",true,true)
    set("IdePrimary","ink","positive",true,true)
    set("IdeDanger",cap.ascii and "text" or "ink","danger",true,true)
    set("IdeOk","green",nil,true)
    set("IdeAmber","ink","yellow",true,true)
    set("IdeWarn","yellow",nil,true)
    set("IdeError","red",nil,true)
    set("LowLevelPC","green","field",true,true)
    set("LowLevelChanged","orange",nil,true)
    set("IdeInspectionRow",nil,"select",true,true)
    set("IdeChanged","yellow",nil,true)
    set("IdeValue","cyan")
    set("IdeAnchor","blue","field",true,true)
    if cap.rgb then return end

    set("Normal NormalNC EndOfBuffer","text","base")
    set("NormalFloat Pmenu BlinkCmpMenu BlinkCmpDoc BlinkCmpSignatureHelp TelescopeNormal","text","panel")
    set("FloatBorder FloatTitle BlinkCmpDocBorder BlinkCmpMenuBorder BlinkCmpSignatureHelpBorder TelescopeBorder","cyan","panel",true)
    set("PmenuSel BlinkCmpMenuSelection TelescopeSelection Visual Search IncSearch QuickFixLine WildMenu","text","select",true,true)
    set("CursorLine ColorColumn",nil,"field")
    set("SignColumn FoldColumn LineNr NonText Whitespace WinSeparator","neutral","base")
    set("StatusLine StatusLineNC TabLine TabLineFill WinBar WinBarNC","text","field")
    set("TabLineSel CursorLineNr MatchParen","green","base",true,true)
    set("Comment @comment SpecialComment Folded BlinkCmpGhostText","muted")
    set("Keyword Statement Conditional Repeat Exception Operator PreProc Include Define Macro @keyword @operator @keyword.directive","purple",nil,true)
    set("Type Typedef StorageClass Structure Function @type @type.builtin @function @function.call @function.method @constructor @module","cyan",nil,true)
    set("Identifier @variable @variable.parameter @property @variable.member Delimiter @punctuation","text")
    set("String Character @string @character SpecialChar","green")
    set("Number Constant Float Boolean @number @boolean @constant","yellow")
    set("Special Title Directory MoreMsg ModeMsg Question DiagnosticOk DiagnosticVirtualTextOk DiffAdd GitSignsAdd","green",nil,true)
    set("Error ErrorMsg DiagnosticError DiagnosticVirtualTextError DiagnosticSignError DiffDelete GitSignsDelete","red",nil,true)
    set("WarningMsg DiagnosticWarn DiagnosticVirtualTextWarn DiagnosticSignWarn DiffChange GitSignsChange","yellow",nil,true)
    set("DiagnosticInfo DiagnosticHint DiagnosticVirtualTextInfo DiagnosticVirtualTextHint LspInlayHint DiffText","blue")
    set("DapUIVariable DapUIValue DapUIFrameName DapUIFloatNormal DapUIWatchesEmpty","text")
    set("DapUIScope DapUIType DapUIThread DapUISource DapUILineNumber DapUIBreakpointsPath WhichKey WhichKeyGroup","cyan",nil,true)
    set("DapUIStoppedThread DapUIBreakpointsCurrentLine DapUIWatchesValue DapUIPlayPause","green",nil,true)
    set("DapUIStop DapUIWatchesError DapUIBreakpointsDisabled","red",nil,true)
    if cap.ascii then
        set("CursorLine",nil,"base")
        for _,g in ipairs({"DiagnosticUnderlineWarn","DiagnosticUnderlineError","DiagnosticUnderlineInfo","DiagnosticUnderlineHint"}) do
            api.nvim_set_hl(0,g,{underline=true,cterm={underline=true}})
        end
        set("PmenuThumb","ink","action",false,true)
        set("PmenuSbar","text","field")
    end
end

function M.statusline()
    if not M.cap or M.cap.rgb then return "catppuccin-mocha" end
    local theme={}
    for mode,color in pairs({normal="action",insert="positive",visual="select",replace="danger",command="action",inactive="field"}) do
        theme[mode]={
            a={fg=M.color((mode=="normal" or mode=="insert" or mode=="command") and "ink" or "text"),
                bg=M.color(color),gui=M.cap.mode=="mono" and "reverse" or "bold"},
            b={fg=M.color("text"),bg=M.color("field")},
            c={fg=M.color("text"),bg=M.color("base")},
        }
    end
    return theme
end

function M.setup()
    M.cap=inspect()
    if vim.g.cpp_ascii==nil then vim.g.cpp_ascii=M.cap.ascii or vim.env.NVIM_CPP_ASCII=="1" end
    local function refresh()
        vim.o.termguicolors=M.cap.rgb
        M.apply()
    end
    refresh()
    local group=api.nvim_create_augroup("CppPalette",{clear=true})
    api.nvim_create_autocmd("ColorScheme",{group=group,callback=refresh})
    api.nvim_create_autocmd("UIEnter",{group=group,callback=function()
        if vim.o.termguicolors~=M.cap.rgb then vim.o.termguicolors=M.cap.rgb end
    end})
    api.nvim_create_user_command("IdeTerminal",function()
        local c=M.cap
        api.nvim_echo({{("IDE %s | TERM=%s | colors=%d | RGB %s | ASCII %s"):format(
            c.mode,c.term,c.count,vim.o.termguicolors and "on" or "off",vim.g.cpp_ascii and "on" or "off"),"IdeAccent"}},false,{})
    end,{force=true})
end
return M
