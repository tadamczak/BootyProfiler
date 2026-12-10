-- Requested captures only. Rendering retained reports never reads a game database.
local P, UI = BootyProfiler, BootyLib.UI.ComponentsAPI
local Diagnostics = {}; P.Modules.BootyDiagnostics = Diagnostics
local serial, PAGE_SIZE = 0, 50
local views={}
function Diagnostics.CancelAll() for _,view in ipairs(views) do if view.databaseBusy then view:Cancel() end end end
P.cancelDatabaseMeasurement=Diagnostics.CancelAll
local function Time(value) return type(value)=="number" and string.format("%.3f ms",value*1000) or "Unavailable" end
local function Count(value) return type(value)=="number" and tostring(value) or "Unavailable" end
local function Signed(value) return type(value)=="number" and (value>0 and "+" or "")..tostring(value) or "Unavailable" end
local function EstimatedSize(value,signed)
    if type(value)~="number" then return "Not measured" end
    local amount,unit=value,"B"
    if math.abs(value)>=1048576 then amount,unit=value/1048576,"MB"
    elseif math.abs(value)>=1024 then amount,unit=value/1024,"KB" end
    return "~ "..(signed and value>0 and "+" or "")..string.format(unit=="B" and "%.0f %s" or "%.2f %s",amount,unit)
end
local function Label(parent,text)
    local label=UI.CreateLabel(parent,nil,"OVERLAY","GameFontHighlightSmall")
    label:SetText(text or "");label:SetJustifyH("LEFT");label:SetJustifyV("MIDDLE")
    if label.SetWordWrap then label:SetWordWrap(false) end
    return label
end
local function Button(parent,text,width,icon)
    local button=UI.CreateButton(parent,nil,text,width or 112,26);UI.StyleActionButton(button)
    button.bootyFlowWidth=width or 112
    if icon then UI.SetActionButtonIcon(button,icon) end
    return button
end
function Diagnostics.Create(parent,options)
    options=options or {};serial=serial+1
    local frame=UI.CreateContainer(nil,parent);frame:SetAllPoints(parent);frame:Hide()
    local canvas=UI.CreateResponsiveCanvas(frame,"BootyDiagnosticsBody"..serial)
    local view={frame=frame,canvas=canvas,rows={},entries={},checks={},selection={},expanded={},databaseExpanded={},page=1,mode="Profile Booty",sortColumn=1,descending=false}
    table.insert(views,view)
    local catalog=P.Core.DiagnosticsCatalog
    local heading=UI.CreateHeading(canvas,"Profile Booty",2,"gold")
    local note=Label(canvas,"Measurements start only after Start. Times cover registered operations, not total addon CPU.")
    if note.SetWordWrap then note:SetWordWrap(true) end
    local controls=UI.CreateContainer(nil,canvas)
    local choices=UI.CreateContainer(nil,canvas)
    local status=Label(canvas,"");if status.SetWordWrap then status:SetWordWrap(true) end
    local summaryHeading=UI.CreateHeading(canvas,"Database sizes",3,"gold");summaryHeading:Hide()
    local start=Button(controls,"Start",108,"start")
    local update=Button(controls,"Update ranking",150,"refresh")
    local export=Button(controls,"Export",100,"save")
    local capture=Button(controls,"Take measurement",170,"analyze")
    local cancel=Button(controls,"Cancel",100,"stop")
    local compare=Button(controls,"Compare",110,"guild_stats")
    local all=Button(choices,"Select all",112,"groups")
    local none=Button(choices,"Clear",90,"reset")
    local baseline=UI.CreateDropdownButton(controls,nil,"Baseline",220);baseline.bootyFlowWidth=220
    local current=UI.CreateDropdownButton(controls,nil,"Measurement",220);current.bootyFlowWidth=220
    local previous=Button(canvas,"Previous",104,"chevron_left")
    local nextPage=Button(canvas,"Next",84,"chevron_right")
    local pageLabel=Label(canvas,"")
    view.controls={start=start,update=update,export=export,capture=capture,cancel=cancel,compare=compare,baseline=baseline,current=current,all=all,none=none}
    view.heading,view.status,view.note,view.summaryHeading=heading,status,note,summaryHeading
    local profileColumns={"Addon / operation","Calls","Self","Inclusive","Average self","Peak self"}
    local memoryColumns={"Addon / operation","Calls","Self time","Heap growth","KiB / s","Coverage"}
    local databaseColumns={"Addon / collection","Baseline","Measurement","Change","Status"}
    local headers={}
    local function Source() return P.diagnosticsSource end
    local function OwnSession()
        local session=P.GetState().session
        return session and session.sourceName=="Booty Diagnostics" and session or nil
    end
    local function Recording() return P.GetState().recording end
    local function CloseMenus()
        for _,choice in ipairs({baseline,current}) do if choice.panel then choice.panel:Hide() end end
    end
    local function ChangedSelection(check)
        if Recording() or not check.productAvailable then check:SetChecked(view.selection[check.productId] and true or false);return end
        view.selection[check.productId]=check:GetChecked() and true or false
        view:RefreshControls()
    end
    function view:RefreshCatalog()
        self.products=catalog.Enumerate()
        for index,product in ipairs(self.products) do
            local cell=self.checks[index]
            if not cell then
                cell=UI.CreateContainer(nil,choices);cell:SetWidth(190);cell:SetHeight(26);cell.bootyFlowWidth=190
                cell.check=UI.CreateCheckButton(nil,cell,"UICheckButtonTemplate");cell.check:SetWidth(18);cell.check:SetHeight(18)
                cell.check:SetPoint("LEFT",cell,"LEFT",0,0);cell.check.label=Label(cell,"")
                cell.check.label:SetPoint("LEFT",cell.check,"RIGHT",2,0);cell.check.label:SetWidth(160);cell.check.label:SetHeight(24)
                UI.BindCheckboxLabel(cell.check,ChangedSelection,166);self.checks[index]=cell
            end
            cell.product=product;cell.check.productId=product.id
            cell.check.label:SetText(product.name)
            local available=product.available~=false and product.profilingAvailable~=false
            cell.available=available
            cell.check.productAvailable=available
            if self.selection[product.id]==nil or not available and not Recording() then self.selection[product.id]=available end
            cell.check:SetChecked(self.selection[product.id]);cell:Show()
            UI.AttachTooltip(cell,product.name,(product.status or "").."\n"..(product.coverage or "Registered operations only; coverage is not total addon CPU."))
        end
        for index=table.getn(self.products)+1,table.getn(self.checks) do self.checks[index]:Hide() end
    end
    function view:GetSelected()
        local selected={}
        for _,product in ipairs(self.products or {}) do if self.selection[product.id] then table.insert(selected,product.id) end end
        return selected
    end
    function view:SetSelection(ids)
        self.notice=nil
        for _,product in ipairs(self.products or {}) do self.selection[product.id]=false end
        for _,id in ipairs(ids or {}) do self.selection[id]=true end
        for _,cell in ipairs(self.checks) do if cell.product then cell.check:SetChecked(self.selection[cell.product.id]) end end
        self:RefreshControls()
    end
    function view:EnsureDatabase()
        if self.database then return self.database end
        local db=P.Core.Settings.Ensure()
        self.database=P.Services.DatabaseStatistics.New({catalog=catalog.Enumerate,readDatabase=catalog.ReadDatabase,store=db,
            stamp=function() local _,date=P.CaptureDate();return date end,now=GetTime})
        return self.database
    end
    local function Snapshots()
        local snapshots,failure=view:EnsureDatabase():GetSnapshots()
        if failure then view.notice=failure end
        return snapshots
    end
    local function FindSnapshot(id)
        for _,snapshot in ipairs(Snapshots()) do if snapshot.id==id then return snapshot end end
    end
    local function SnapshotText(id,fallback)
        local snapshot=FindSnapshot(id)
        return snapshot and (snapshot.label or snapshot.capturedDate or tostring(snapshot.id)) or fallback
    end
    local function OpenSnapshots(choice,field)
        if view.databaseBusy then return end
        CloseMenus()
        if not choice.panel then choice.panel=UI.CreateDropdownPanel(frame,choice,280,30);choice.panel.buttons={} end
        local panel=choice.panel;local count=0
        for index,snapshot in ipairs(Snapshots()) do
            local button=panel.buttons[index]
            if not button then
                button=Button(panel,"",272);button.bootyActionAlign="LEFT";button.bootyLabelJustify="LEFT"
                button:SetScript("OnClick",function() view[field]=this.snapshotId;CloseMenus();view:BuildDatabase();view:RefreshControls();view:Layout() end)
                panel.buttons[index]=button
            end
            button.snapshotId=snapshot.id;button:SetText(snapshot.label or snapshot.capturedDate or tostring(snapshot.id))
            button:ClearAllPoints();button:SetPoint("TOPLEFT",panel,"TOPLEFT",4,-4-(index-1)*28);button:Show();count=index
        end
        for index=count+1,table.getn(panel.buttons) do panel.buttons[index]:Hide() end
        panel:SetHeight(8+math.max(1,count)*28);panel:Show()
    end
    baseline:SetScript("OnClick",function() OpenSnapshots(baseline,"baselineId") end)
    current:SetScript("OnClick",function() OpenSnapshots(current,"currentId") end)
    local function Expansion(entry) return entry.databaseGroup and view.databaseExpanded or view.expanded end
    function view:Sort()
        local column,descending=self.sortColumn,self.descending
        local function Less(a,b)
            local av,bv=a.values[column],b.values[column]
            if av==bv then return a.key<b.key end
            if av==nil then return false elseif bv==nil then return true end
            if type(av)~=type(bv) then av,bv=tostring(av),tostring(bv) end
            if descending then return av>bv end
            return av<bv
        end
        local groups
        if self.mode=="Profile Booty" then groups=self.profileGroups else groups=self.databaseGroups end
        if groups then
            table.sort(groups,Less);self.entries={}
            for _,group in ipairs(groups) do
                table.insert(self.entries,group)
                if Expansion(group)[group.productId] then
                    table.sort(group.children,Less)
                    for _,entry in ipairs(group.children) do
                        if group.databaseGroup then entry.parentGroup=group end
                        table.insert(self.entries,entry)
                    end
                end
            end
        else table.sort(self.entries,Less) end
    end
    function view:BuildProfile()
        self.entries={};self.profileGroups={};self.databaseGroups=nil;self.page=1
        local byProduct={}
        local session=OwnSession()
        if session then for name,operation in pairs(session.operations) do
            local id=operation.productId or "unknown"
            local group=byProduct[id]
            if not group then
                group={key=id,productId=id,group=true,children={},values={operation.productName or id}}
                byProduct[id]=group;table.insert(self.profileGroups,group)
            end
            table.insert(group.children,{key=name,operation=operation,name=name,values={operation.operation or name}})
        end end
        self:UpdateProfileValues();self:Sort()
    end
    function view:UpdateProfileValues()
        local session=OwnSession()
        local memory=session and session.profileMetadata and session.profileMetadata.memoryMeasured
        self.memoryProfile=memory==true
        for _,group in ipairs(self.profileGroups or {}) do
            local calls,total,maximum,timed=0,0,0,0
            local growth,samples,invalid,skipped=0,0,0,0
            for _,entry in ipairs(group.children) do
                local op=entry.operation
                entry.values[2]=op.count;entry.values[3]=op.time;entry.values[4]=op.inclusiveTime
                entry.values[5]=(op.timedCalls or op.count or 0)>0 and op.time/(op.timedCalls or op.count) or 0
                entry.values[6]=op.maxTime
                if (op.count or 0)>0 and op.timedCalls==0 then entry.values[3],entry.values[5],entry.values[6]=nil,nil,nil end
                if (op.count or 0)>0 and op.inclusiveTimedCalls==0 then entry.values[4]=nil end
                calls,total,timed=calls+(op.count or 0),total+(op.time or 0),timed+(op.timedCalls or 0)
                maximum=math.max(maximum,op.maxTime or 0)
                if memory then
                    local measured=(op.heapSamples or 0)>0
                    local missed=op.instrumented==false
                    local bad=(op.heapInvalidSamples or 0)>0
                    entry.values[2]=not missed and op.count or nil
                    entry.values[4]=measured and op.heapRise or nil
                    entry.values[5]=measured and session.elapsed>0 and op.heapRise/session.elapsed or nil
                    entry.values[6]=missed and "Not measured" or bad and "Partial" or measured and "Measured" or "No calls"
                    if missed then entry.values[3]=nil end
                    growth=growth+(op.heapRise or 0);samples=samples+(op.heapSamples or 0)
                    invalid=invalid+(op.heapInvalidSamples or 0);skipped=skipped+(missed and 1 or 0)
                end
            end
            group.values[2],group.values[3],group.values[4]=calls,total,nil
            group.values[5],group.values[6]=timed>0 and total/timed or 0,maximum
            if calls>0 and timed==0 then group.values[3],group.values[5],group.values[6]=nil,nil,nil end
            if memory then
                group.values[4]=samples>0 and growth or nil
                group.values[5]=samples>0 and session.elapsed>0 and growth/session.elapsed or nil
                group.values[6]=(skipped>0 or invalid>0) and "Partial" or samples>0 and "Measured" or "No calls"
                if skipped>0 then group.values[6]="Partial: "..skipped.." unmeasured" end
            end
        end
    end
    function view:BuildDatabase()
        self.entries={};self.profileGroups=nil;self.databaseGroups={};self.page=1
        local byProduct={}
        local function Group(id,name)
            local group=byProduct[id]
            if not group then
                group={key=id..":estimate:total",productId=id,databaseGroup=true,group=true,metric="estimatedBytes",children={},values={name,nil,nil,nil,"not measured"}}
                byProduct[id]=group;table.insert(self.databaseGroups,group)
            end
            return group
        end
        local snapshots=Snapshots();local count=table.getn(snapshots)
        if not FindSnapshot(self.currentId) then self.currentId=count>0 and snapshots[count].id or nil end
        if not FindSnapshot(self.baselineId) then self.baselineId=count>1 and snapshots[count-1].id or self.currentId end
        local snapshot=FindSnapshot(self.currentId)
        if self.comparing and self.baselineId and self.currentId then
            local compared,failure=self.database:Compare(self.baselineId,self.currentId)
            if failure then self.notice=failure end
            for _,row in ipairs(compared and (compared.rows or compared) or {}) do
                local id=row.productId or row.addonId or row.addon or ""
                local category=row.categoryId or row.category or ""
                local group=Group(id,row.productName or row.addonName or row.addon or row.productId or "")
                if category=="estimate:total" then
                    group.values[2],group.values[3],group.values[4],group.values[5]=row.before,row.after,row.delta,row.status or row.state
                else
                    table.insert(group.children,{key=id..":"..category,child=true,metric=row.metric,
                        values={(row.label or row.categoryName or row.category or row.name or "").." ("..(row.unit or "Entries")..")",row.before,row.after,row.delta,row.status or row.state or "Measured"}})
                end
            end
        elseif snapshot then
            for _,product in ipairs(snapshot.products or {}) do
                local group=Group(product.id,product.name)
                group.detail=product.sizeDetail
                group.values[3],group.values[5]=product.estimatedBytes,product.sizeState or "not measured"
                for _,category in ipairs(product.categories or {}) do
                    table.insert(group.children,{key=product.id..":"..category.id,child=true,values={category.label.." ("..(category.unit or "Entries")..")",nil,category.entries,nil,category.state or product.state or "Measured"}})
                    if category.id~="root:fields" then
                        table.insert(group.children,{key=product.id..":estimate:"..category.id,child=true,metric="estimatedBytes",detail=category.sizeDetail,
                            values={category.label.." — estimated Lua size",nil,category.estimatedBytes,nil,category.sizeState or "not measured"}})
                    end
                end
                if table.getn(product.categories or {})==0 then table.insert(group.children,{key=product.id,child=true,values={"Database unavailable",nil,nil,nil,product.state or "Unavailable"}}) end
            end
        end
        self:Sort()
    end
    local function Row(index)
        local row=view.rows[index]
        if not row then
            row=UI.CreateControl(nil,canvas);row:SetHeight(24);row.labels={}
            for column=1,6 do row.labels[column]=Label(row,"") end
            row:SetScript("OnClick",function()
                local entry=this.entry
                if entry and entry.group then
                    local expanded=Expansion(entry);expanded[entry.productId]=not expanded[entry.productId]
                    view:Sort();view:Layout()
                end
            end)
            view.rows[index]=row
        end
        return row
    end
    function view:PaintRow(row,entry,columns,narrow)
        local profile=self.mode=="Profile Booty"
        for column=1,table.getn(columns) do
            local value=entry.values[column];local text
            if column==1 then text=(entry.group and (Expansion(entry)[entry.productId] and "- " or "+ ") or (profile or entry.child) and "    " or "")..(value or "Unavailable")
            elseif not profile and column==5 then text=entry.metric=="estimatedBytes" and (value=="complete" or value=="comparable") and "Estimated" or value or "Unavailable"
            elseif not profile and entry.metric=="estimatedBytes" then text=EstimatedSize(value,column==4)
            elseif profile and self.memoryProfile and column==6 then text=value or "Not measured"
            elseif profile and self.memoryProfile and column>=4 then text=type(value)=="number" and string.format("%.2f",value)..(column==4 and " KiB" or "") or "Not measured"
            elseif profile and column>=3 then text=entry.group and column==4 and "—" or Time(value)
            elseif not profile and column==4 then text=Signed(value) else text=Count(value) end
            if narrow and column>1 then text=columns[column]..": "..text end
            if row.labels[column]:GetText()~=text then row.labels[column]:SetText(text) end
        end
    end
    function view:BindRows(width,top)
        local profile=self.mode=="Profile Booty";local columns=profile and (self.memoryProfile and memoryColumns or profileColumns) or databaseColumns
        local fractions=profile and {0.40,0.10,0.12,0.13,0.13,0.12} or {0.44,0.13,0.13,0.12,0.18}
        local narrow=width<640
        if profile then summaryHeading:Hide()
        else
            summaryHeading:ClearAllPoints();summaryHeading:SetPoint("TOPLEFT",canvas,"TOPLEFT",8,-top)
            summaryHeading:SetWidth(width);summaryHeading:SetHeight(26);summaryHeading:Show();top=top+34
        end
        local x=0
        for index,title in ipairs(columns) do
            local header=headers[index]
            if not header then header=UI.Table.CreateHeader(canvas,{onSort=function(column)
                if view.sortColumn==column then view.descending=not view.descending else view.sortColumn=column;view.descending=false end
                view:Sort();view:Layout()
            end},title,0,0,50,index,true);headers[index]=header end
            header.label:SetText(title);header:ClearAllPoints();header:SetPoint("TOPLEFT",canvas,"TOPLEFT",8+x,-top)
            header:SetWidth(narrow and width or width*fractions[index])
            if narrow and index>1 then header:Hide() else header:Show() end
            x=x+width*fractions[index]
        end
        for index=table.getn(columns)+1,table.getn(headers) do headers[index]:Hide() end
        top=top+26
        self.page=math.max(1,math.min(self.page,math.max(1,math.ceil(table.getn(self.entries)/PAGE_SIZE))))
        local first=(self.page-1)*PAGE_SIZE+1;local shown=0
        local context=not profile and first>1 and self.entries[first] and self.entries[first].parentGroup
        for index=context and first-1 or first,math.min(table.getn(self.entries),first+PAGE_SIZE-1) do
            shown=shown+1;local row,entry=Row(shown),context and index==first-1 and context or self.entries[index];x=0
            row.entry=entry
            row:ClearAllPoints();row:SetPoint("TOPLEFT",canvas,"TOPLEFT",8,-top);row:SetWidth(width)
            local rowHeight=narrow and 8+table.getn(columns)*20 or 24;row:SetHeight(rowHeight)
            UI.StyleSelectableTableRow(row,math.mod(index,2)==0,false)
            for column=1,6 do
                local label=row.labels[column]
                if column<=table.getn(columns) then
                    label:ClearAllPoints()
                    if narrow then label:SetPoint("TOPLEFT",row,"TOPLEFT",column==1 and 4 or 14,-4-(column-1)*20);label:SetWidth(math.max(1,width-22))
                    else label:SetPoint("LEFT",row,"LEFT",x+4,0);label:SetWidth(math.max(1,width*fractions[column]-8)) end
                    label:SetHeight(22)
                    label:Show();x=x+width*fractions[column]
                else label:Hide() end
            end
            self:PaintRow(row,entry,columns,narrow);row:Show();top=top+rowHeight
            if not profile then UI.AttachTooltip(row,entry.values[1],entry.detail or (entry.metric=="estimatedBytes"
                and "Estimated compact Lua payload, not disk usage or RAM. Collection sizes overlap; use the addon summary for its whole database. Old reports may have no size measurement."
                or "Direct collection entries observed during the requested measurement.")) end
        end
        for index=shown+1,table.getn(self.rows) do self.rows[index].entry=nil;self.rows[index]:Hide() end
        if shown==0 then status:SetText(self.notice or (profile and "Select addons and press Start to record operations." or "No measurements. Press Take measurement.")) end
        top=top+8;previous:ClearAllPoints();previous:SetPoint("TOPLEFT",canvas,"TOPLEFT",8,-top)
        nextPage:ClearAllPoints();nextPage:SetPoint("TOPLEFT",canvas,"TOPLEFT",120,-top)
        pageLabel:ClearAllPoints();pageLabel:SetPoint("TOPLEFT",canvas,"TOPLEFT",214,-top);pageLabel:SetWidth(220);pageLabel:SetHeight(26)
        pageLabel:SetText("Page "..self.page.." / "..math.max(1,math.ceil(table.getn(self.entries)/PAGE_SIZE)))
        UI.SetButtonEnabled(previous,self.page>1);UI.SetButtonEnabled(nextPage,first+PAGE_SIZE<=table.getn(self.entries))
        return top+36
    end
    function view:RefreshControls()
        local profile=self.mode=="Profile Booty";local recording=Recording();local session=OwnSession()
        start:SetText(recording and session and "Stop" or "Start");UI.SetActionButtonIcon(start,recording and session and "stop" or "start")
        UI.SetButtonEnabled(start,not self.databaseBusy and (not recording and table.getn(self:GetSelected())>0 or recording and session~=nil))
        UI.SetButtonEnabled(export,not recording and session~=nil);UI.SetButtonEnabled(update,session~=nil)
        UI.SetButtonEnabled(capture,not recording and not self.databaseBusy);UI.SetButtonEnabled(cancel,self.databaseBusy and true or false)
        UI.SetButtonEnabled(compare,not self.databaseBusy and self.baselineId~=nil and self.currentId~=nil)
        if not profile then baseline:SetText(SnapshotText(self.baselineId,"Baseline"));current:SetText(SnapshotText(self.currentId,"Measurement")) end
        UI.SetButtonEnabled(baseline,not self.databaseBusy);UI.SetButtonEnabled(current,not self.databaseBusy)
        for _,cell in ipairs(self.checks) do UI.SetButtonEnabled(cell.check,not recording and cell.available) end
        UI.SetButtonEnabled(all,not recording);UI.SetButtonEnabled(none,not recording)
        local metadata=session and session.profileMetadata
        local message=profile and (recording and session and "Recording selected operations. " or session and "Stopped. " or "Ready. ") or "Each addon row shows its total database size. Click + to show its collections. "
        if profile and metadata then message=message..(metadata.clock or "Clock unavailable")..(metadata.partial and " | Partial coverage" or " | Registered operations only") end
        if profile and metadata and metadata.memoryMeasured then
            message=message.." | Memory contracts: "..(metadata.memoryTargets or 0).."; not measured: "..(metadata.skippedTargets or 0)
        end
        if self.databaseBusy then message="Measuring entries and estimated Lua size in bounded batches..." end
        status:SetText(self.notice or message)
    end
    function view:Start()
        if self.mode~="Profile Booty" then return false end
        if not frame:IsVisible() or options.isAvailable and not options.isAvailable() or P.Product and (P.Product.stopped or P.Product.failure) then return false end
        if self.databaseBusy or Recording() then return false end
        local source=Source();if not source then self.notice="Booty capture is unavailable.";self:RefreshControls();return false end
        local ok,reason=source.SetSelection(self:GetSelected())
        if ok==false then self.notice=reason;self:RefreshControls();return false end
        local memory=type(source.SetMemory)=="function"
        if memory then ok,reason=source.SetMemory(true);if not ok then self.notice=reason;self:RefreshControls();return false end end
        P.Enable(true);ok,reason=P.Start({source="Booty Diagnostics",callbacks=false,timingOnly=not memory})
        if ok and memory then self.sortColumn,self.descending=4,true end
        self.notice=reason;self:BuildProfile();self:RefreshControls();self:Layout();return ok
    end
    function view:Stop() if not OwnSession() then return false end;local ok=P.Stop();self.notice=not ok and P.GetState().error or nil;self:BuildProfile();self:RefreshControls();self:Layout();return ok end
    function view:Export()
        if Recording() or not OwnSession() then return false end
        local report,reason=P.Export();self.notice=report and "Report exported; reload or logout writes it to disk." or reason;self:RefreshControls();return report
    end
    function view:Reset()
        if self.mode~="Profile Booty" or not OwnSession() then return false end
        local ok=P.Reset();self.notice=P.GetState().error;self:BuildProfile();self:RefreshControls();self:Layout();return ok~=false
    end
    function view:Cancel()
        frame:SetScript("OnUpdate",nil)
        if self.database then self.database:Cancel() end
        self.databaseBusy=false;self.notice="Measurement cancelled; previous reports retained.";self:RefreshControls()
    end
    function view:CaptureDatabase()
        if not frame:IsVisible() or options.isAvailable and not options.isAvailable() or P.Product and (P.Product.stopped or P.Product.failure) then return false end
        if Recording() or self.databaseBusy then return false end
        local database=self:EnsureDatabase();local ok,reason=database:Start()
        if not ok then self.notice=reason;self:RefreshControls();return false end
        self.databaseBusy=true;self.notice=nil;self:RefreshControls()
        frame:SetScript("OnUpdate",function()
            local done,result,failure=database:Step()
            if done then
                frame:SetScript("OnUpdate",nil);view.databaseBusy=false
                local snapshots=database:GetSnapshots();local count=table.getn(snapshots)
                view.currentId=count>0 and snapshots[count].id or nil;view.baselineId=count>1 and snapshots[count-1].id or view.currentId
                view.notice=failure or result and result.state~="complete" and "Measurement "..result.state..". Review collection statuses; counts describe the observed interval."
                    or "Measurement complete. Counts describe the observed scan interval."
                view:BuildDatabase();view:RefreshControls();view:Layout()
            end
        end)
        return true
    end
    function view:SetMode(mode)
        if self.mode~=mode and self.databaseBusy then self:Cancel() end
        self.mode=mode;self.sortColumn=1;self.descending=false;self.page=1;self.notice=nil
        heading:SetText(mode)
        note:SetText(mode=="Profile Booty" and "Select addons, then Start and Stop. Sorted by observed heap growth; self metrics exclude nested selected operations. Not measured is not zero. Shared heap changes do not prove total allocation or GC duration."
            or "Addon rows show total database sizes. Click + for collection details. Estimates use ~ B/KB/MB, not disk usage or RAM. Collections overlap. Up to 8 reports are retained.")
        if mode=="Profile Booty" then self:RefreshCatalog();self:BuildProfile() else self:BuildDatabase() end
        self:RefreshControls()
    end
    function view:Update()
        if not frame:IsVisible() then return end
        if self.mode=="Profile Booty" then
            self:UpdateProfileValues();self:RefreshControls()
            for _,row in ipairs(self.rows) do if row:IsShown() and row.entry then self:PaintRow(row,row.entry,self.memoryProfile and memoryColumns or profileColumns,(self.lastTableWidth or 640)<640) end end
        end
    end
    function view:Layout(width,height)
        self.width,self.height=width or self.width or parent:GetWidth(),height or self.height or parent:GetHeight()
        frame:SetWidth(self.width);frame:SetHeight(self.height)
        local function Measure(available)
            local width=math.max(1,available-16);heading:ClearAllPoints();heading:SetPoint("TOPLEFT",canvas,"TOPLEFT",8,-8)
            heading:SetWidth(width);note:ClearAllPoints();note:SetPoint("TOPLEFT",canvas,"TOPLEFT",8,-38);note:SetWidth(width);note:SetHeight(UI.MeasureTextHeight(note,width))
            local top=42+note:GetHeight();local profile=self.mode=="Profile Booty"
            choices:ClearAllPoints();choices:SetPoint("TOPLEFT",canvas,"TOPLEFT",0,-top);choices:SetWidth(available)
            local selectionFlow={all,none}
            if profile then
                for _,cell in ipairs(self.checks) do if cell.product then table.insert(selectionFlow,cell) end end
                choices:Show()
                local selectionHeight=UI.LayoutFlow(choices,selectionFlow,8,4,width,6)+4
                choices:SetHeight(selectionHeight);top=top+selectionHeight+4
            else choices:Hide() end
            controls:ClearAllPoints();controls:SetPoint("TOPLEFT",canvas,"TOPLEFT",0,-top);controls:SetWidth(available)
            local flow=profile and {start,update,export} or {capture,cancel,baseline,current,compare}
            for _,button in ipairs({start,update,export,capture,cancel,baseline,current,compare}) do button:Hide() end
            for _,button in ipairs(flow) do button:Show() end
            -- Native scroll rendering needs nonempty bounds on intermediate frames.
            local controlHeight=UI.LayoutFlow(controls,flow,8,4,width,6)+4
            controls:SetHeight(controlHeight);top=top+controlHeight+4
            status:ClearAllPoints();status:SetPoint("TOPLEFT",canvas,"TOPLEFT",8,-top);status:SetWidth(width);status:SetHeight(math.max(22,UI.MeasureTextHeight(status,width)))
            top=top+status:GetHeight()+8;self.lastTableWidth,self.lastTableTop=width,top
            return self:BindRows(width,top)
        end
        UI.LayoutResponsiveCanvas(canvas,Measure,self,self.width,self.height)
    end
    function view:Show(mode)
        local entering=not frame:IsShown()
        if mode and (self.mode~=mode or not self.initialized) then self:SetMode(mode);self.initialized=true end
        if entering and self.mode=="Profile Booty" then self:RefreshCatalog();self:RefreshControls() end
        frame:Show();canvas.layoutViewport:Show();self:Layout()
    end
    function view:Hide() if self.databaseBusy then self:Cancel() end;CloseMenus();frame:Hide() end
    start:SetScript("OnClick",function() if Recording() and OwnSession() then view:Stop() else view:Start() end end)
    update:SetScript("OnClick",function() view:BuildProfile();view:RefreshControls();view:Layout() end)
    export:SetScript("OnClick",function() view:Export() end)
    capture:SetScript("OnClick",function() view:CaptureDatabase() end);cancel:SetScript("OnClick",function() view:Cancel() end)
    compare:SetScript("OnClick",function() view.comparing=not view.comparing;compare:SetText(view.comparing and "Show counts" or "Compare");view:BuildDatabase();view:RefreshControls();view:Layout() end)
    all:SetScript("OnClick",function() if not Recording() then local ids={};for _,cell in ipairs(view.checks) do if cell.available then table.insert(ids,cell.product.id) end end;view:SetSelection(ids) end end)
    none:SetScript("OnClick",function() if not Recording() then view:SetSelection({}) end end)
    previous:SetScript("OnClick",function() view.page=math.max(1,view.page-1);view:Layout() end)
    nextPage:SetScript("OnClick",function() view.page=view.page+1;view:Layout() end)
    frame:SetScript("OnHide",function() if view.databaseBusy then view:Cancel() end;CloseMenus() end)
    return view
end
