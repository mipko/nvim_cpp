-- Shared read-only pages for exact CMake change previews.
local api=vim.api
local function warn(msg) require("core.project.dialog").notify(msg,vim.log.levels.WARN) end
return function(title,epoch,invalidate)
    local current
    local function close()
        local s=current
        current=nil
        if not s then return end
        if api.nvim_win_is_valid(s.win) then api.nvim_win_close(s.win,true) end
        if api.nvim_win_is_valid(s.origin) and api.nvim_win_get_tabpage(s.origin)==api.nvim_get_current_tabpage() then
            api.nvim_set_current_win(s.origin)
        end
    end

    local function show(lines,actions)
        close()
        local w,h=math.min(vim.o.columns-6,110),math.min(vim.o.lines-6,32)
        if w<35 or h<6 then invalidate() return warn("Enlarge the editor for review") end
        local s={origin=api.nvim_get_current_win(),buf=api.nvim_create_buf(false,true),page=1,serial=epoch()}
        vim.bo[s.buf].bufhidden="wipe"
        s.win=api.nvim_open_win(s.buf,true,{relative="editor",border="rounded",style="minimal",
            width=w,height=h,row=math.floor((vim.o.lines-h-2)/2),col=math.floor((vim.o.columns-w-2)/2),title=" "..title.." ",title_pos="center"})
        vim.w[s.win].project_review=true
        require("core.project.surface").style(s.win)
        vim.wo[s.win].wrap=true
        current=s
        local function render(page)
            local pages=math.max(1,math.ceil(#lines/60))
            s.page=math.min(pages,math.max(1,page))
            local rows={("Page %d/%d   [ ] pages    j/k scroll    q cancel"):format(s.page,pages)}
            for i=(s.page-1)*60+1,math.min(s.page*60,#lines) do
                local line=type(lines[i])=="function" and lines[i]() or lines[i]
                rows[#rows+1]=line:gsub("%c",function(c) return ("\\x%02x"):format(c:byte()) end)
            end
            vim.bo[s.buf].modifiable=true
            api.nvim_buf_set_lines(s.buf,0,-1,false,rows)
            vim.bo[s.buf].modifiable=false
            api.nvim_win_set_cursor(s.win,{1,0})
        end
        s.render=render
        local function bind(key,fn)
            vim.keymap.set("n",key,function()
                if current~=s or api.nvim_get_current_win()~=s.win or not api.nvim_win_is_valid(s.win) then return end
                if epoch()~=s.serial then close() return warn("Stale review. Reopen "..title..".") end
                fn()
            end,{buffer=s.buf,silent=true})
        end
        bind("]",function() render(s.page+1) end)
        bind("[",function() render(s.page-1) end)
        for _,key in ipairs({"q","<Esc>","<C-c>","<C-q>"}) do bind(key,function() close() invalidate() end) end
        for key,fn in pairs(actions) do bind(key,fn) end
        api.nvim_create_autocmd("WinClosed",{once=true,pattern=tostring(s.win),callback=function()
            if current==s then current=nil invalidate() end
        end})
        render(1)
    end
    return show,close,function() return current end
end
