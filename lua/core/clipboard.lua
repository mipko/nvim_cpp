-- Explicit IDE copies only. Native y, p and the +/* registers stay native.
local M={}
local active
local function report(ok)
    local short=vim.o.columns<84
    local success=short and "IDE saved. Clipboard unverified" or "IDE register saved. Clipboard request sent (unverified)"
    local failure=short and "IDE only. Clipboard unavailable" or "Copied to IDE register. System clipboard unavailable"
    require("core.project.dialog").notify(ok and success or failure,not ok and vim.log.levels.WARN or nil)
end

-- Native setreg('+') can discard errors, block on a command or read X11
-- during detection (xsel -o). Use native provider selection where safe,
-- but send to command providers asynchronously, without a paste probe.
local function provider()
    local custom=vim.g.clipboard
    if type(custom)=="table" then
        local copy=custom.copy and custom.copy["+"]
        if type(copy)=="string" then return vim.split(copy,"%s+",{trimempty=true}) end
        return copy
    end
    local name=custom
    if not name then
        if vim.g.loaded_clipboard_provider==1 then return end
        local function has(key) return (vim.env[key] or "")~="" end
        if has("TMUX") or has("DISPLAY") and vim.fn.executable("xsel")==1 then
            if has("WAYLAND_DISPLAY") and vim.fn.executable("wl-copy")==1 and vim.fn.executable("wl-paste")==1 then
                name="wl-copy"
            elseif has("WAYLAND_DISPLAY") and vim.fn.executable("waycopy")==1 and vim.fn.executable("waypaste")==1 then
                name="wayclip"
            elseif has("DISPLAY") and vim.fn.executable("xsel")==1 then name="xsel"
            elseif has("DISPLAY") and vim.fn.executable("xclip")==1 then name="xclip" end
        else
            name=vim.fn["provider#clipboard#Executable"]()
        end
    end
    if name=="OSC 52" or name=="osc52" then
        if #vim.api.nvim_list_uis()>0 then return require("vim.ui.clipboard.osc52").copy("+") end
    elseif name=="wl-copy" then return {"wl-copy","--type","text/plain"}
    elseif name=="wayclip" then return {"waycopy"}
    elseif name=="xclip" then return {"xclip","-i","-selection","clipboard"}
    elseif name=="xsel" then return {"xsel","-i","-b"}
    elseif name=="pbcopy" then return {"pbcopy"} end
end

function M.copy(text)
    -- Explicit register 0 avoids implicit system transfers even when the
    -- user opts into unnamedplus. Keep the exact final line ending.
    local kind=text:sub(-1)=="\n" and "V" or "v"
    if vim.fn.setreg("0",text,kind)~=0 then
        return require("core.project.dialog").notify("Could not save IDE register",vim.log.levels.ERROR)
    end
    vim.fn.setreg('"',{points_to="0"})
    if active then return report(false) end
    local ok,target=pcall(provider)
    if not ok or not target then return report(false) end
    if type(target)=="function" then
        local sent,value=pcall(target,vim.split(text,"\n",{plain=true}),kind)
        return report(sent and value~=false and value~=0)
    end
    if type(target)~="table" or not vim.islist(target) or type(target[1])~="string" then return report(false) end
    local found,exe=pcall(vim.fn.exepath,target[1])
    if not found or exe:sub(1,1)~="/" then return report(false) end
    target[1]=exe
    local started,job=pcall(vim.system,target,{stdin=text,cwd="/",stdout=false,stderr=false,timeout=1500},
        vim.schedule_wrap(function(result)
            active=nil
            report(result.code==0 and result.signal==0)
        end))
    if not started then return report(false) end
    active=job
end
return M
