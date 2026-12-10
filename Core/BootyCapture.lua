-- Explicit targets are installed only for an on-demand recording.
local P = BootyProfiler
local Capture = {}
P.Core.BootyCapture = Capture
local active, restorationBlocked
local TARGET_LIMIT, PRODUCT_LIMIT, STACK_LIMIT, SLOW_THRESHOLD = 512, 32, 64, 0.005
local StockAssert = assert
local COVERAGE = "Explicit operations in the selected Booty products. Self time excludes nested measured operations; inclusive times overlap. Wrapper and observer overhead can remain included. Uninstrumented work and engine rendering are outside this scope. No memory measurement. Targets are fixed at Start."

local function Finite(value)
    return type(value) == "number" and value == value and value > -1e300 and value < 1e300
end
local function ArrayLength(values, limit)
    if type(values) ~= "table" then return nil end
    local count, largest = 0, 0
    for key in pairs(values) do
        if not Finite(key) or key < 1 or key > limit or key ~= math.floor(key) then return nil end
        count = count + 1
        if key > largest then largest = key end
    end
    if count ~= largest then return nil end
    return count
end
local function CopySelection(values)
    local result = {}
    for index, id in ipairs(values) do result[index] = id end
    return result
end
local function Snapshot(id, descriptor)
    local result = {productId = id, productName = descriptor.productName or id, targetCount = table.getn(descriptor.targets)}
    for key, value in pairs(descriptor) do
        if type(key) == "string" and (type(value) == "string" or type(value) == "boolean" or Finite(value)) then result[key] = value end
    end
    local missing = ArrayLength(descriptor.missingTargets, TARGET_LIMIT)
    if missing then
        local names = {}
        for index, name in ipairs(descriptor.missingTargets) do
            if type(name) == "string" then names[index] = name else names[index] = "Invalid missing-target label" end
        end
        result.missingTargetCount, result.missingTargetsSummary = missing, table.concat(names, "; ")
    end
    return result
end
local function ReadTarget(record)
    if record.kind == "function" then return record.owner[record.key] end
    return record.frame:GetScript(record.script)
end
local function WriteTarget(record, callback)
    if record.kind == "function" then record.owner[record.key] = callback
    else record.frame:SetScript(record.script, callback) end
end
local function SameTarget(record, target)
    return type(target) == "table" and record.kind == target.kind and record.targetName == target.name and
        record.parameters == target.parameters and record.results == target.results and
        (record.kind == "function" and record.owner == target.owner and record.key == target.key or
            record.kind == "script" and record.frame == target.frame and record.script == target.script)
end
local function ReadClock(run)
    if not run.active then return nil end
    local ok, value = pcall(run.clock)
    if ok and Finite(value) and Finite(value * run.scale) then return value * run.scale end
    run.metadata.clockReadFailures = run.metadata.clockReadFailures + 1
    return nil
end
local function SelectClock(metadata)
    if type(debugprofilestop) == "function" then
        local ok, value = pcall(debugprofilestop)
        if ok and Finite(value) then metadata.clock = "debugprofilestop (differences; milliseconds)"; return debugprofilestop, 0.001 end
        metadata.clockProbeFailures = metadata.clockProbeFailures + 1
    end
    if type(GetTime) == "function" then
        local ok, value = pcall(GetTime)
        if ok and Finite(value) then metadata.clock = "GetTime"; return GetTime, 1 end
        metadata.clockProbeFailures = metadata.clockProbeFailures + 1
    end
    return nil
end
local function Begin(run)
    if run.depth >= STACK_LIMIT then
        run.metadata.depthSkipped, run.metadata.partial = run.metadata.depthSkipped + 1, true
        run.stack[run.depth].heapInvalid, run.stack[run.depth].childrenInvalid = true, true
        return nil
    end
    run.depth = run.depth + 1
    local slot = run.stack[run.depth]
    slot.children, slot.childrenInvalid, slot.started = 0, false, ReadClock(run)
    if run.memory then
        slot.heapChildren, slot.heapInvalid = 0, false
        local ok, value = pcall(run.heap)
        slot.heapStarted = ok and Finite(value) and value >= 0 and value or nil
        if not slot.heapStarted then run.metadata.heapReadFailures = run.metadata.heapReadFailures + 1 end
    end
    return slot
end
local function FinishMemory(run, record, slot)
    if not run.active or not run.memory or not slot then return end
    local ok, value = pcall(run.heap)
    local ended = ok and Finite(value) and value >= 0 and value or nil
    local operation, metadata = record.operation, run.metadata
    if not ended then metadata.heapReadFailures = metadata.heapReadFailures + 1 end
    local delta = ended and slot.heapStarted and ended - slot.heapStarted or nil
    local parent = run.stack[run.depth - 1]
    if delta and delta >= 0 and not slot.heapInvalid and delta >= slot.heapChildren then
        local own = delta - slot.heapChildren
        operation.heapSamples = operation.heapSamples + 1
        operation.heapRise = operation.heapRise + own
        operation.inclusiveHeapRise = operation.inclusiveHeapRise + delta
        operation.heapPeak = math.max(operation.heapPeak, own)
        if parent then parent.heapChildren = parent.heapChildren + delta end
    else
        operation.heapInvalidSamples = operation.heapInvalidSamples + 1
        metadata.partial = true
        if delta and delta < 0 then operation.heapDropCalls = operation.heapDropCalls + 1 end
        if parent then parent.heapInvalid = true end
    end
    slot.heapStarted = nil
end
local function Finish(run, record, slot, ended, success)
    if not run.active then return end
    local operation, metadata = record.operation, run.metadata
    operation.count = operation.count + 1
    if not success then operation.failures = operation.failures + 1 end
    if not slot then
        metadata.depthSkipped, metadata.partial = metadata.depthSkipped + 1, true
        run.stack[run.depth].childrenInvalid = true
        return
    end
    local elapsed
    if slot.started ~= nil and ended ~= nil and ended >= slot.started and Finite(ended - slot.started) then elapsed = ended - slot.started end
    run.depth = run.depth - 1
    local parent = run.stack[run.depth]
    if parent then
        if elapsed and Finite(parent.children + elapsed) then parent.children = parent.children + elapsed
        else parent.childrenInvalid = true end
    end
    local children, invalid = slot.children, slot.childrenInvalid
    slot.started, slot.children, slot.childrenInvalid = nil, 0, false
    if elapsed == nil or not Finite(operation.inclusiveTime + elapsed) then
        metadata.timingFailures, metadata.partial = metadata.timingFailures + 1, true
        return
    end
    operation.inclusiveTime = operation.inclusiveTime + elapsed
    operation.inclusiveTimedCalls = operation.inclusiveTimedCalls + 1
    if elapsed > operation.maxInclusiveTime then operation.maxInclusiveTime = elapsed end
    if not invalid and Finite(children) and children <= elapsed and Finite(operation.time + elapsed - children) then
        local own = elapsed - children
        operation.time = operation.time + own
        operation.timedCalls = operation.timedCalls + 1
        if own > operation.maxTime then operation.maxTime = own end
    else metadata.timingFailures, metadata.partial = metadata.timingFailures + 1, true end
    if elapsed >= SLOW_THRESHOLD then
        operation.slowCalls = operation.slowCalls + 1
        if run.observer then
            local ok = pcall(run.observer, record.name, elapsed, nil)
            if not ok then metadata.observerFailures = metadata.observerFailures + 1 end
        end
    end
end
local function Unpack(values)
    if _VERSION == "Lua 5.0" then return unpack(values) end
    return (unpack or table.unpack)(values, 1, values.n)
end
local function Rethrow(failure)
    error(failure, 0)
    -- Some modified clients report error() without throwing.
    StockAssert(false, failure)
end
local function FinishFixed(run, record, slot, success)
    FinishMemory(run, record, slot)
    Finish(run, record, slot, ReadClock(run), success)
end
local function FinishValues(run, record, slot, ...)
    -- Preserve mutations made by the callback, not by clocks or observers.
    local outThis, outEvent = this, event
    local out1, out2, out3, out4, out5, out6, out7, out8, out9 = arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9
    local ended = ReadClock(run)
    Finish(run, record, slot, ended, arg[1])
    this, event = outThis, outEvent
    arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9 = out1, out2, out3, out4, out5, out6, out7, out8, out9
    if not arg[1] then Rethrow(arg[2]) end
    for index = 1, arg.n - 1 do arg[index] = arg[index + 1] end
    arg[arg.n], arg.n = nil, arg.n - 1
    return Unpack(arg)
end
local function Wrapper(record)
    return function(...)
        local run = record.run
        if not run or not run.active then return record.original(Unpack(arg)) end
        local oldThis, oldEvent = this, event
        local old1, old2, old3, old4, old5, old6, old7, old8, old9 = arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9
        local slot
        if run.depth < STACK_LIMIT then slot = Begin(run) end
        this, event = oldThis, oldEvent
        arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9 = old1, old2, old3, old4, old5, old6, old7, old8, old9
        return FinishValues(run, record, slot, pcall(record.original, Unpack(arg)))
    end
end
local function Cleanup(run)
    run.active, run.clock, run.observer, run.heap = false, nil, nil, nil
    local metadata = run.metadata
    for _, record in ipairs(run.records) do
        if record.attempted then
            local read, current = pcall(ReadTarget, record)
            if not read then metadata.restoreFailures = metadata.restoreFailures + 1
            elseif current == record.wrapper then
                local restoreValue = record.original
                if record.kind == "function" then restoreValue = record.originalRaw end
                local written = pcall(WriteTarget, record, restoreValue)
                local checked, restored = pcall(ReadTarget, record)
                local rawRestored = record.kind ~= "function" or rawget(record.owner, record.key) == record.originalRaw
                if written and checked and restored == record.original and rawRestored then metadata.restoredTargets = metadata.restoredTargets + 1
                else metadata.restoreFailures = metadata.restoreFailures + 1 end
            else metadata.replacedTargets = metadata.replacedTargets + 1 end
        end
        -- A wrapper retained by another hook becomes an inert original delegate.
        record.run, record.owner, record.frame, record.key, record.script = nil, nil, nil, nil, nil
        record.wrapper, record.operation, record.name, record.targetName = nil, nil, nil, nil
        record.originalRaw = nil
    end
    run.records, run.stack, run.products, run.resolve = nil, nil, nil, nil
    if metadata.restoreFailures > 0 then restorationBlocked = true end
    metadata.restorationBlocked = restorationBlocked == true
    metadata.restored = metadata.restoreFailures == 0 and metadata.replacedTargets == 0
    metadata.partial = metadata.partial or metadata.restoreFailures > 0 or metadata.replacedTargets > 0
end
local function Resolve(run, id)
    local ok, descriptor, failure = pcall(run.resolve, id)
    if not ok then return nil, tostring(descriptor) end
    if type(descriptor) ~= "table" then return nil, tostring(failure or (id .. " profiling targets are unavailable.")) end
    if descriptor.contractVersion ~= 1 or type(descriptor.productVersion) ~= "string" or descriptor.productVersion == "" or
        (descriptor.productId ~= nil and descriptor.productId ~= id) then return nil, "Unsupported profiling contract: " .. id end
    local count = ArrayLength(descriptor.targets, TARGET_LIMIT)
    if not count or count < 1 then return nil, "No valid timing targets for " .. id .. ". Initialize the relevant feature before recording." end
    if descriptor.productName ~= nil and (type(descriptor.productName) ~= "string" or descriptor.productName == "" or string.len(descriptor.productName) > 96) then
        return nil, "Invalid product name: " .. id
    end
    return descriptor
end
local function Targets(run, id, descriptor)
    local productName = descriptor.productName or id
    local product = {id = id, start = table.getn(run.records) + 1, count = table.getn(descriptor.targets)}
    run.products[table.getn(run.products) + 1] = product
    for _, target in ipairs(descriptor.targets) do
        if table.getn(run.records) >= TARGET_LIMIT then return false, "Booty profiling target limit exceeded." end
        if type(target) ~= "table" or type(target.name) ~= "string" or target.name == "" or string.len(target.name) > 160 then
            return false, "Invalid timing target in " .. id
        end
        local record = {kind = target.kind, targetName = target.name, name = productName .. " / " .. target.name, run = run,
            parameters = target.parameters, results = target.results}
        if run.handle.operations[record.name] then return false, "Duplicate timing target name: " .. record.name end
        if target.kind == "function" and type(target.owner) == "table" and type(target.key) == "string" and target.key ~= "" then
            record.owner, record.key = target.owner, target.key
        elseif target.kind == "script" and (type(target.frame) == "table" or type(target.frame) == "userdata") and
            type(target.script) == "string" and target.script ~= "" then record.frame, record.script = target.frame, target.script
        else return false, "Unsupported timing target: " .. record.name end
        for _, previous in ipairs(run.records) do
            if record.kind == previous.kind and (record.owner and record.owner == previous.owner and record.key == previous.key or
                record.frame and record.frame == previous.frame and record.script == previous.script) then return false, "Duplicate timing target reference: " .. record.name end
        end
        local read, original = pcall(ReadTarget, record)
        if not read or type(original) ~= "function" then return false, "Timing target is unavailable: " .. record.name end
        record.original = original
        if record.kind == "function" then record.originalRaw = rawget(record.owner, record.key) end
        record.operation = {productId = id, productName = productName, operation = target.name, count = 0, time = 0,
            maxTime = 0, failures = 0, timedCalls = 0, inclusiveTime = 0, inclusiveTimedCalls = 0, maxInclusiveTime = 0, slowCalls = 0}
        if run.memory then
            local shape = target.parameters ~= nil and {parameters=target.parameters, results=target.results} or nil
            if shape then shape = {parameters = shape.parameters, results = shape.results, proven = true}
            elseif P.FunctionSource then local _, _, _, inferred = P.FunctionSource.Get(original, true); shape = inferred end
            local factory = P.Core.ProfilingCallService and P.Core.ProfilingCallService.Factory(shape)
            record.operation.memorySupported = factory ~= nil
            record.operation.heapSamples, record.operation.heapInvalidSamples = 0, 0
            record.operation.heapRise, record.operation.inclusiveHeapRise, record.operation.heapPeak, record.operation.heapDropCalls = 0, 0, 0, 0
            if factory then
                record.wrapper = factory(record, Begin, FinishFixed)
                run.metadata.memoryTargets = run.metadata.memoryTargets + 1
            else
                record.operation.measurementReason = "Not measured: fixed call signature unavailable."
                run.metadata.skippedTargets, run.metadata.partial = run.metadata.skippedTargets + 1, true
            end
        else record.wrapper = Wrapper(record) end
        record.operation.instrumented = record.wrapper ~= nil
        run.handle.operations[record.name] = record.operation
        run.records[table.getn(run.records) + 1] = record
    end
    return true
end

function Capture.Create(options)
    if type(options) ~= "table" or type(options.resolve) ~= "function" then error("Booty capture requires a target resolver.") end
    local selected, source, memory = {}, {}, false
    function source.SetMemory(enabled)
        if active then return false, "Stop recording before changing measurement mode." end
        memory = enabled == true
        return true
    end
    function source.SetSelection(values)
        if active then return false, "Stop recording before changing selected products." end
        local count = ArrayLength(values, PRODUCT_LIMIT)
        if not count or count < 1 then return false, "Select at least one Booty addon." end
        local seen, replacement = {}, {}
        for index, id in ipairs(values) do
            if type(id) ~= "string" or not string.find(id, "^[a-z][a-z0-9_]*$") or seen[id] then return false, "Invalid or duplicate Booty addon selection." end
            seen[id], replacement[index] = true, id
        end
        selected = replacement
        return true
    end
    function source.GetSelection() return CopySelection(selected) end
    function source.start(observer)
        if restorationBlocked then return nil, "Booty timing target restoration failed. Reload the UI before recording again." end
        if active then return nil, "Booty diagnostics is already recording." end
        if table.getn(selected) < 1 then return nil, "Select at least one Booty addon." end
        if observer ~= nil and type(observer) ~= "function" then return nil, "Invalid Booty timing observer." end
        local metadata = {coverage = COVERAGE, clockResolution = "Not verified in this client; zero and invalid durations are reported.",
            clockReadFailures = 0, clockProbeFailures = 0, timingFailures = 0, observerFailures = 0, depthSkipped = 0,
            restoreFailures = 0, restoredTargets = 0, replacedTargets = 0, hookedTargets = 0, partial = false,
            memoryMeasured = memory, memoryTargets = 0, skippedTargets = 0, heapReadFailures = 0, restored = false, restorationBlocked = false,
            selectedProducts = CopySelection(selected), products = {}, endProducts = {}}
        local clock, scale = SelectClock(metadata)
        if not clock then return nil, "Booty profiling clock is unavailable." end
        if memory then
            if type(gcinfo) ~= "function" then return nil, "Shared Lua heap measurement is unavailable." end
            local ok, value = pcall(gcinfo)
            if not ok or not Finite(value) or value < 0 then return nil, "Shared Lua heap reading failed." end
            metadata.coverage = "Registered Booty operations with fixed call contracts. Memory is observed shared-heap growth in KiB, not retained addon RAM or gross allocations. Self growth excludes measured children. Heap-drop and invalid nested windows are excluded; collections hidden by net growth may remain undetected. Unmeasured targets are not zero-cost."
        end
        local handle = {operations = {}, metadata = metadata}
        local run = {handle = handle, metadata = metadata, records = {}, products = {}, stack = {}, depth = 0,
            resolve = options.resolve, clock = clock, scale = scale, observer = observer, active = false, source = source,
            memory = memory, heap = memory and gcinfo or nil}
        for index = 1, STACK_LIMIT do run.stack[index] = {children = 0, childrenInvalid = false} end
        for _, id in ipairs(selected) do
            local descriptor, failure = Resolve(run, id)
            if not descriptor then Cleanup(run); return nil, failure end
            metadata.products[table.getn(metadata.products) + 1] = Snapshot(id, descriptor)
            if descriptor.partial or Finite(descriptor.specialConfiguredCount) and descriptor.specialConfiguredCount > 0 then metadata.partial = true end
            local valid, reason = Targets(run, id, descriptor)
            if not valid then Cleanup(run); return nil, reason end
        end
        if memory and metadata.memoryTargets == 0 then Cleanup(run); return nil, "No targets have a safe memory measurement contract. Update the selected addons." end
        active = run
        for _, record in ipairs(run.records) do
          if record.wrapper then
            record.attempted = true
            local written, failure = pcall(WriteTarget, record, record.wrapper)
            local read, current = pcall(ReadTarget, record)
            if not written or not read or current ~= record.wrapper then
                metadata.partial = true
                Cleanup(run); active = nil
                return nil, tostring(not written and failure or "Booty timing target installation could not be verified.")
            end
            metadata.hookedTargets = metadata.hookedTargets + 1
          end
        end
        run.active, handle.capture = true, run
        return handle
    end
    function source.stop(handle)
        if type(handle) ~= "table" or type(handle.capture) ~= "table" or handle.capture ~= active or active.source ~= source then
            return false, "Invalid or stopped Booty diagnostics handle."
        end
        local run, metadata, snapshotFailure = handle.capture, handle.metadata, nil
        run.active = false
        for index, product in ipairs(run.products) do
            local descriptor, failure = Resolve(run, product.id)
            if descriptor then
                local first, last = metadata.products[index], Snapshot(product.id, descriptor)
                metadata.endProducts[index] = last
                if table.getn(descriptor.targets) ~= product.count then metadata.targetsChanged, metadata.partial = true, true
                else
                    for offset = 1, product.count do
                        if not SameTarget(run.records[product.start + offset - 1], descriptor.targets[offset]) then metadata.targetsChanged, metadata.partial = true, true; break end
                    end
                end
                for key, value in pairs(first) do
                    if key ~= "targetCount" and last[key] ~= value then metadata.configurationChanged, metadata.partial = true, true end
                end
                for key, value in pairs(last) do
                    if key ~= "targetCount" and first[key] ~= value then metadata.configurationChanged, metadata.partial = true, true end
                end
            else
                metadata.endStateUnavailable, metadata.partial = true, true
                snapshotFailure = snapshotFailure or failure
            end
        end
        metadata.endStateError = snapshotFailure
        Cleanup(run)
        handle.capture, run.handle, run.source = nil, nil, nil
        active = nil
        if metadata.restoreFailures > 0 then return false, "Booty timing targets could not be restored. Reload the UI before recording again." end
        if snapshotFailure then return false, snapshotFailure end
        return true
    end
    function source.capabilities()
        return {available = not restorationBlocked, restorationBlocked = restorationBlocked == true,
            memoryMeasured = memory, coverage = active and active.metadata.coverage or COVERAGE, selectedProductCount = table.getn(selected),
            targetCount = active and active.source == source and active.metadata.hookedTargets or nil}
    end
    return source
end
