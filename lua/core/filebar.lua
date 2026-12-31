-- The winbar contains only literal, escaped labels and generation-specific IDs.
local M={}
local api,fn=vim.api,vim.fn
local width=fn.strdisplaywidth
local fit=require("core.statusline").fit
local info
function M.metadata()
    if info then return info end
    local path=fn.stdpath("config").."/manifest.json"
    local st,_,code=vim.uv.fs_stat(path)
    info={version=code=="ENOENT" and "Development build" or "Version unavailable"}
    if not st or st.type~="file" or st.size>1024*1024 then return info end
    local f=io.open(path,"rb")
    if not f then return info end
    local bytes=f:read(st.size)
    f:close()
    local ok,m=pcall(vim.json.decode,bytes)
    if ok and type(m)=="table" and m.schema==1 and type(m.version)=="string" and #m.version<=64
        and type(m.commit)=="string" and #m.commit==40 and m.commit:match("^%x+$") then
        local base,id=m.version:match("^([^+]+)%+(%x+)$")
        if id and (#id~=12 or m.commit:sub(1,12)~=id) then return info end
        base=base or m.version
        local rc=base:match("^%d+%.%d+%.%d+%-rc%.%d+$")
        if rc or base:match("^%d+%.%d+%.%d+$") then
            info={version="v"..base,commit=m.commit,channel=id and "Private candidate" or rc and "Pre-release" or "Stable"}
        end
    end
    return info
end

local function label(item,limit,ascii)
    if not item.suffix or limit<9 then return fit(item.file,limit,ascii) end
    local sep=ascii and " : " or " · "
    local suffix=fit(item.suffix,math.max(3,limit-3-math.min(item.width,math.floor(limit*.6))),ascii)
    return fit(item.file,limit-width(sep..suffix),ascii)..sep..suffix
end

-- Grow a contiguous viewport around the active document. Account for
-- disappearing overflow (including a change in the number of digits).
function M.render(model,active,n,click)
    local ascii=vim.g.cpp_ascii
    local list,total=model.list,#model.list
    local more=ascii and "..." or "…"
    local dot=ascii and "*" or "●"
    local function extra(k) return k>0 and more.." +"..k or "" end
    -- Reserve the build link before expanding the viewport. Use the source
    -- window's cells, including the exact worst-case overflow and dirty mark.
    local version=M.metadata().version
    local budget=n-width(extra(total-1))-(total>1 and 1 or 0)
    local minimum=total==0 and 14 or 4+(list[active and active.index or 1].dirty and 2 or 0)
    local link=""
    if budget>=minimum+width(version)+2 then
        link=version
        if n>=56 and budget>=minimum+width(version)+9 then link=version.."  About" end
        n=n-width(link)-2
    end
    local left=active and active.index or 1
    local right=left
    local shown,used={},0
    local function make(i,max)
        local item=list[i]
        local space=item.dirty and width(dot)+1 or 0
        local pad=max>=space+5 and 1 or 0
        local room=math.max(0,max-space-pad*2)
        local s=label(item,math.min(room,item==active and 26 or 18),ascii)
        return {s=s,w=width(s)+space+pad*2,pad=pad==1 and " " or ""}
    end
    if total>0 then
        local limit=n-width(extra(total-1))-(total>1 and 1 or 0)
        if limit<=0 then return click("OpenFiles","%#IdeAccent#"..fit(extra(total),n,ascii)) end
        shown[left]=make(left,limit)
        used=shown[left].w
        if used>limit then return click("OpenFiles","%#IdeAccent#"..fit(extra(total),n,ascii)) end
        for _,dir in ipairs({-1,1}) do
            while true do
                local i=dir<0 and left-1 or right+1
                if not list[i] then break end
                local candidate=make(i,n)
                local rest=total-(right-left+2)
                if used+1+candidate.w+width(extra(rest))+(rest>0 and 1 or 0)>n then break end
                used=used+1+candidate.w
                shown[i]=candidate
                left,right=math.min(left,i),math.max(right,i)
            end
        end
    end
    local quiet="%#IdeQuiet#"
    local out={}
    if total==0 then
        local empty=fit(" No open files",n,ascii)
        out[1]=quiet..empty
        used=width(empty)
    else
        for i=left,right do
            local item,x=list[i],shown[i]
            local bg=item==active and "%#IdeFileActive#" or "%#IdeField#"
            local dirty=item==active and "%#IdeFileChanged#" or "%#IdeFileDirty#"
            local s=bg..x.pad..x.s:gsub("%%","%%%%")..(item.dirty and dirty.." "..dot or "")..x.pad
            out[#out+1]=click(item,s)
        end
        local overflow=extra(total-#out)
        if overflow~="" then
            used=used+1+width(overflow)
            out[#out+1]=click("OpenFiles","%#IdeAccent#"..overflow)
        end
    end
    local tail=link~="" and click("About",quiet..link.." ") or ""
    return table.concat(out,quiet.." ")..quiet.."%="..tail
end

local serial,targets=0,{}
local function click(item,s)
    serial=serial%9999999+1
    targets[serial]=item
    return "%"..serial.."@v:lua.CppFileClick@"..s.."%X"
end
local function regular(w)
    if w and api.nvim_win_is_valid(w) and api.nvim_win_get_tabpage(w)==api.nvim_get_current_tabpage()
        and api.nvim_win_get_config(w).relative=="" and not vim.wo[w].previewwindow then
        local b=api.nvim_win_get_buf(w)
        return vim.bo[b].buftype=="" and not vim.b[b].cpp_panel and vim.bo[b].filetype~="cpp_project"
    end
end
M.regular=regular
local session=require("core.project.session")
local owner,buf,size,revision,tab,bar,ascii,epoch
function _G.CppFileClick(id,count,button)
    local mode=fn.mode(1)
    local insert=mode:sub(1,1)=="i"
    if button~="l" or count~=1 or mode~="n" and mode~="nt" and not insert then return end
    local model=require("core.files")
    model.flush()
    local item,hit=targets[id],fn.getmousepos()
    -- Neovim hit-tests the region in the non-current winbar. Bind that
    -- region to the window that actually rendered it, never the focused pane.
    if not item or tab~=api.nvim_get_current_tabpage() or not regular(owner)
        or epoch~=session.active or session.staging or session.ticket or epoch and not epoch.tabs[tab]
        or not session.includes(buf) or revision~=model.revision or ascii~=vim.g.cpp_ascii
        or hit.winid~=owner or hit.winrow~=1 or hit.line~=0 or hit.wincol<1 or hit.wincol>size
        or api.nvim_win_get_width(owner)~=size or api.nvim_win_get_buf(owner)~=buf or vim.wo[owner].winbar~=bar then return end
    if insert and owner~=api.nvim_get_current_win() then return end
    local header={win=owner,buf=buf,tab=tab,epoch=epoch}
    if type(item)=="string" and not insert then return require("core.open_files").show(item,nil,header) end
    require("core.file_actions").open(item,nil,nil,header)
end

function M.source()
    local w=api.nvim_get_current_win()
    if regular(w) then return w end
    if regular(vim.t.cpp_center) then return vim.t.cpp_center end
    if regular(owner) then return owner end
    return require("core.workspace").source()
end
function M.refresh(model)
    local w=M.source()
    if not regular(w) then w=nil end
    local current=api.nvim_get_current_tabpage()
    for _,win in ipairs(api.nvim_tabpage_list_wins(0)) do
        local title=vim.wo[win].winbar
        if win~=w and (title:find("@v:lua.CppFileClick@",1,true) or title==bar and win==owner) then
            local localbar=regular(win) or vim.bo[api.nvim_win_get_buf(win)].filetype=="oil"
            vim.wo[win].winbar=localbar and "%#IdeQuiet#  %t %m%= %{v:lua.require'core.statusline'.header()}  " or ""
        end
    end
    if not w then targets,owner={},nil return end
    local b,n=api.nvim_win_get_buf(w),api.nvim_win_get_width(w)
    if epoch==session.active and owner==w and buf==b and size==n and revision==model.revision and ascii==vim.g.cpp_ascii
        and vim.wo[w].winbar==bar then return end
    targets={}
    epoch=session.active
    tab,owner,buf,size,revision,ascii=current,w,b,n,model.revision,vim.g.cpp_ascii
    bar=M.render(model,model.by[b],n,click)
    vim.wo[w].winbar=bar
end
return M
