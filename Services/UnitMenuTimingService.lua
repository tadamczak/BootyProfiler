-- Timing at shared native menu boundaries, not attribution to a unit-frame addon.
-- No frames, polling, collection, function-source scanning or roster snapshots.
local P = BootyProfiler
local Service = {}; P.Services.UnitMenuTiming = Service
local genericFactory
-- Only for explicitly selected, infrequent boundaries with unknown signatures.
-- Packs arguments/results to preserve unknown signatures; never use in frame/event loops.
local function Factory()
    if genericFactory then return genericFactory end
    local compiler = loadstring or load
    if type(compiler) ~= "function" then return nil end
    local code = [[
return function(record, begin, finish)
    local function unpackValues(values,index)
        index=index or 1
        -- Native menu calls contain nil before the frame and cursor anchor.
        -- Counted slots must not depend on the client's unpack/getn semantics.
        if index>values.n then return end
        return values[index],unpackValues(values,index+1)
    end
    local function completed(slot, ...)
        local g0,g1,g2,g3,g4,g5,g6,g7,g8,g9,g10=this,event,arg1,arg2,arg3,arg4,arg5,arg6,arg7,arg8,arg9
        finish(record.run, record, slot, arg[1])
        this,event,arg1,arg2,arg3,arg4,arg5,arg6,arg7,arg8,arg9=g0,g1,g2,g3,g4,g5,g6,g7,g8,g9,g10
        if not arg[1] then error(arg[2],0) assert(false,arg[2]) end
        for index=1,arg.n-1 do arg[index]=arg[index+1] end
        arg[arg.n],arg.n=nil,arg.n-1
        return unpackValues(arg)
    end
    return function(...)
        local run=record.run
        if not run or not run.active then return record.original(unpackValues(arg)) end
        local g0,g1,g2,g3,g4,g5,g6,g7,g8,g9,g10=this,event,arg1,arg2,arg3,arg4,arg5,arg6,arg7,arg8,arg9
        local slot=begin(run,record)
        this,event,arg1,arg2,arg3,arg4,arg5,arg6,arg7,arg8,arg9=g0,g1,g2,g3,g4,g5,g6,g7,g8,g9,g10
        return completed(slot,pcall(record.original,unpackValues(arg)))
    end
end
]]
    if not string.find(_VERSION or "", "^Lua 5%.0") then
        code = string.gsub(code, "(function%s*[%w_]*%([^%)]-%.%.%.%))", "%1 local arg={...};arg.n=select('#',...);")
    end
    local ok, chunk = pcall(compiler, code, "=BootyProfiler infrequent invocation")
    if not ok or type(chunk) ~= "function" then return nil end
    local built, factory = pcall(chunk)
    if not built or type(factory) ~= "function" then return nil end
    genericFactory = factory
    return factory
end

local names = {"ToggleDropDownMenu", "UIDropDownMenu_Initialize", "UnitPopup_ShowMenu",
    "UnitPopup_HideButtons", "UIDropDownMenu_AddButton", "HideDropDownMenu", "CloseDropDownMenus"}
local DEPTH_LIMIT, SLOW_LIMIT, THRESHOLD = 32, 32, 0.050
local active, blocked
local function Valid(value)
    return type(value)=="number" and value==value and value>=0 and value<1e300
end
local function Read(run, callback, scale, counter)
    if type(callback)~="function" then return nil end
    local ok,value=pcall(callback)
    if ok and Valid(value) and Valid(value*scale) then return value*scale end
    run.report[counter]=run.report[counter]+1
end
local function Clock(run) return Read(run,run.clock,run.scale,"clockFailures") end
local function Begin(run)
    if run.depth>=DEPTH_LIMIT then
        run.report.depthSkipped=run.report.depthSkipped+1
        run.stack[run.depth].invalid=true
        return nil
    end
    run.depth=run.depth+1
    local slot=run.stack[run.depth]
    slot.children,slot.invalid=0,false
    if run.depth==1 then
        run.sequence=run.sequence+1
        run.at=Read(run,run.uptime,1,"clockFailures")
        slot.heap=Read(run,run.heap,1,"heapFailures")
    else slot.heap=nil end
    slot.started=Clock(run)
    return slot
end
local function Retain(run,record,elapsed,own,heapDelta)
    local report=run.report
    report.slowCount=report.slowCount+1
    local entries=report.slowCalls
    local index=1
    while index<=table.getn(entries) and entries[index].elapsed>=elapsed do index=index+1 end
    if index>SLOW_LIMIT then report.truncated=true;return end
    local entry
    if table.getn(entries)==SLOW_LIMIT then entry=table.remove(entries);report.truncated=true else entry={} end
    entry.name,entry.elapsed,entry.selfTime=record.name,elapsed,own
    entry.sequence,entry.at=run.sequence,run.at and math.max(0,run.at-run.startedAt) or nil
    entry.heapDelta=heapDelta
    table.insert(entries,index,entry)
end
local function Finish(run,record,slot,success)
    -- Stop may be called inside a measured function; retained delegates are inert.
    if not run or not run.active then return end
    local row=record.row
    row.calls=row.calls+1
    if not success then row.failures=row.failures+1 end
    if not slot then return end
    local ended=Clock(run)
    local elapsed=slot.started and ended and ended-slot.started
    local heapDelta
    if run.depth==1 and slot.heap then
        local heap=Read(run,run.heap,1,"heapFailures")
        heapDelta=heap and heap-slot.heap or nil
    end
    run.depth=run.depth-1
    local parent=run.stack[run.depth]
    if not Valid(elapsed) then
        run.report.timingFailures=run.report.timingFailures+1
        if parent then parent.invalid=true end
        return
    end
    if parent then parent.children=parent.children+elapsed end
    local own=not slot.invalid and Valid(elapsed-slot.children) and elapsed-slot.children or nil
    row.time=row.time+elapsed;row.peak=math.max(row.peak,elapsed)
    if own then row.selfTime=row.selfTime+own;row.selfPeak=math.max(row.selfPeak,own)
    else run.report.timingFailures=run.report.timingFailures+1 end
    if elapsed==0 then row.zeroDurations=row.zeroDurations+1 end
    if elapsed>=THRESHOLD then Retain(run,record,elapsed,own,heapDelta) end
end
function Service.Start(session)
    if active then return false,"Unit menu timing is already active." end
    if blocked then return false,"Unit menu hooks could not be restored. Reload the UI before recording again." end
    local report={available=false,partial=false,clockFailures=0,heapFailures=0,timingFailures=0,depthSkipped=0,
        hooked=0,restored=0,replaced=0,restoreFailures=0,slowCount=0,threshold=THRESHOLD,slowCalls={},targets={},
        coverage="Shared native dropdown boundaries, including unit menus. Inclusive times overlap; self time excludes measured children. Native work, hooks and GC inside a boundary are not attributed to an addon. Before/after shared heap is not GC duration. Infrequent variadic wrappers allocate argument/result tables."}
    session.unitMenus=report
    local run={active=false,report=report,records={},stack={},depth=0,sequence=0,startedAt=session.startedAt,
        uptime=GetTime,heap=not session.timingOnly and gcinfo or nil}
    if type(debugprofilestop)=="function" then
        run.clock,run.scale=debugprofilestop,0.001
        if Clock(run)==nil then run.clock=nil end
    end
    if run.clock then report.clock="debugprofilestop (differences; milliseconds)"
    else run.clock,run.scale=GetTime,1;report.clock="GetTime (resolution unverified)";report.partial=true end
    local factory=Factory()
    if not factory or Clock(run)==nil then report.reason="Menu timing clock or wrapper is unavailable.";report.partial=true;return true end
    for index=1,DEPTH_LIMIT do run.stack[index]={} end
    for _,name in ipairs(names) do
        local original=rawget(_G,name)
        local row={name=name,calls=0,time=0,selfTime=0,peak=0,selfPeak=0,failures=0,zeroDurations=0,available=type(original)=="function"}
        table.insert(report.targets,row)
        if row.available then
            local record={name=name,original=original,run=run,row=row}
            record.wrapper=factory(record,Begin,Finish)
            table.insert(run.records,record)
        else report.partial=true end
    end
    active=run
    for _,record in ipairs(run.records) do
        rawset(_G,record.name,record.wrapper)
        report.hooked=report.hooked+1
    end
    report.available=report.hooked>0
    if not report.available then report.reason="Native menu functions are unavailable." end
    run.active=true
    return true
end
function Service.Stop(session)
    local run=active
    if not run or run.report~=session.unitMenus then return true end
    run.active=false
    local report=run.report
    for _,record in ipairs(run.records) do
        if rawget(_G,record.name)==record.wrapper then
            rawset(_G,record.name,record.original)
            if rawget(_G,record.name)==record.original then report.restored=report.restored+1
            else report.restoreFailures=report.restoreFailures+1 end
        else report.replaced=report.replaced+1 end
        record.run,record.row,record.wrapper=nil,nil,nil
    end
    active=nil
    blocked=report.restoreFailures>0 or nil
    report.partial=report.partial or report.replaced>0 or blocked or report.clockFailures>0 or report.heapFailures>0 or report.timingFailures>0 or report.depthSkipped>0
    report.stopped=true
    return not blocked
end
