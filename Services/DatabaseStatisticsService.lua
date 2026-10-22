-- Measures current database collections only on request. No frames, file reads,
-- heap inspection, source initialization or source-data copies belong here.
local P = BootyProfiler
local Statistics = {}
P.Services.DatabaseStatistics = Statistics

local function Whole(value, fallback, minimum, maximum)
    value = tonumber(value)
    if not value or value ~= value or value < minimum or value > maximum then return fallback end
    return math.floor(value)
end
local function CopyText(value, fallback, limit)
    if type(value) ~= "string" or value == "" then return fallback end
    return string.sub(value, 1, limit or 160)
end
local function ReadClock(callback)
    if type(callback) ~= "function" then return nil end
    local ok, value = pcall(callback)
    if ok and type(value) == "number" and value == value and value >= 0 and value < 1e300 then return value end
    return nil
end
local function ReadStamp(callback)
    if type(callback) ~= "function" then return nil end
    local ok, value = pcall(callback)
    if ok and type(value) == "string" and value ~= "" then return CopyText(value) end
    return nil
end
local function FieldID(key)
    local kind = type(key)
    if kind == "string" then
        if string.len(key) > 160 then return nil end
        return "field:string:" .. key, key
    end
    if kind == "number" and key == key and key > -1e300 and key < 1e300 then return "field:number:" .. tostring(key), tostring(key) end
    if kind == "boolean" then return "field:boolean:" .. tostring(key), tostring(key) end
    return nil
end
local function Path(root, path)
    local current = root
    for index = 1, table.getn(path) do
        if type(current) ~= "table" then return nil end
        current = rawget(current, path[index])
    end
    return current
end
local function ValidPath(path)
    if type(path) ~= "table" or table.getn(path) < 1 or table.getn(path) > 8 then return false end
    for index = 1, table.getn(path) do
        if type(path[index]) ~= "string" and type(path[index]) ~= "number" then return false end
    end
    return true
end
local function ReadDatabase(self, descriptor)
    local ok, database, failure = pcall(self.readDatabase, descriptor.id)
    if not ok then return nil, CopyText(tostring(database), "Database accessor failed.", 512) end
    if type(database) ~= "table" then return nil, CopyText(failure, "Database is not loaded.") end
    return database
end
local function Revision(descriptor)
    if type(descriptor.readRevision) ~= "function" then return nil, true end
    local ok, value = pcall(descriptor.readRevision, descriptor.id)
    if not ok then return nil, false end
    if type(value) ~= "string" and type(value) ~= "number" and type(value) ~= "boolean" then return nil, false end
    return value, true
end
local function HasProblem(product)
    for _, category in ipairs(product.categories) do if category.state ~= "complete" then return true end end
    return false
end
local function SetProblem(product, state, detail)
    product.state, product.detail = state, CopyText(detail, nil, 512)
end

-- Compact Lua literal payload: { [scalar-key]=value, ... }, without whitespace,
-- global assignment, comments or file headers. Shared tables repeat by value;
-- cycles/unsupported values have no representable estimate. Strings are scanned
-- in bounded chunks rather than allocating a serialized copy of the database.
local SIZE_MODEL = "compact-lua-v1"
local function SizeFailure(job, state, detail)
    job.state, job.detail, job.bytes = state, detail, nil
    job.stack, job.active, job.strings = nil, nil, nil
    return true
end
local function SizeScalar(job, value)
    local kind = type(value)
    if kind == "string" then
        job.bytes = job.bytes + 2
        table.insert(job.strings, {value = value, position = 1})
    elseif kind == "boolean" then job.bytes = job.bytes + (value and 4 or 5)
    elseif kind == "number" and value == value and value > -1e300 and value < 1e300 then
        job.bytes = job.bytes + string.len(string.format("%.17g", value))
    else return false end
    return true
end
local function NewSizeJob(source, depthLimit)
    return {bytes = 2, state = "pending", depthLimit = depthLimit, strings = {}, active = {[source] = true},
        stack = {{source = source}}}
end
local function StepSize(job)
    local pending = job.strings[table.getn(job.strings)]
    if pending then
        local last = math.min(string.len(pending.value), pending.position + 63)
        for index = pending.position, last do
            local byte = string.byte(pending.value, index)
            if byte == 34 or byte == 92 or byte == 10 or byte == 13 or byte == 9 then job.bytes = job.bytes + 2
            elseif byte < 32 or byte == 127 then job.bytes = job.bytes + 4
            else job.bytes = job.bytes + 1 end
        end
        pending.position = last + 1
        if last == string.len(pending.value) then table.remove(job.strings) end
        return false
    end
    local depth = table.getn(job.stack)
    local frame = job.stack[depth]
    if getmetatable(frame.source) ~= nil then return SizeFailure(job, "unavailable", "A table has a metatable; no plain saved-data estimate.") end
    local ok, key, value = pcall(next, frame.source, frame.cursor)
    if not ok then return SizeFailure(job, "changed", "A table changed during size measurement.") end
    if key == nil then
        if frame.owner and rawget(frame.owner, frame.key) ~= frame.source then
            return SizeFailure(job, "changed", "A nested table was replaced during size measurement.")
        end
        job.active[frame.source] = nil;table.remove(job.stack)
        if depth == 1 then job.state = "complete";job.stack, job.active, job.strings = nil, nil, nil;return true end
        return false
    end
    frame.cursor = key
    job.bytes = job.bytes + 4 -- brackets, equals and trailing comma
    if not SizeScalar(job, key) then return SizeFailure(job, "unavailable", "A table key cannot be represented as a saved Lua literal.") end
    if type(value) == "table" then
        if job.active[value] then return SizeFailure(job, "unavailable", "Cyclic data cannot be represented as a saved Lua literal.") end
        if depth >= job.depthLimit then return SizeFailure(job, "partial", "Size depth limit reached.") end
        job.bytes = job.bytes + 2;job.active[value] = true
        table.insert(job.stack, {source = value, owner = frame.source, key = key})
    elseif not SizeScalar(job, value) then return SizeFailure(job, "unavailable", "A value cannot be represented as a saved Lua literal.") end
    return false
end

local recordStates = {complete = true, partial = true, changed = true, unavailable = true}
local function SafeNumber(value, integer)
    return type(value) == "number" and value == value and value >= 0 and value <= 9007199254740000
        and (not integer or value == math.floor(value))
end
local function Text(value, limit, optional)
    return value == nil and optional or type(value) == "string" and string.len(value) <= limit
end
local function Identifier(value, limit)
    return type(value) == "string" and value ~= "" and string.len(value) <= limit
end
local function Plain(value) return type(value) == "table" and getmetatable(value) == nil end
local function Array(value, limit)
    if not Plain(value) then return nil end
    local count = 0
    for key in next, value do
        count = count + 1
        if count > limit or not SafeNumber(key, true) or key < 1 or key > limit then return nil end
    end
    for index = 1, count do if rawget(value, index) == nil then return nil end end
    return count
end
local function OptionalNumber(record, key, integer)
    local value = rawget(record, key)
    return value == nil or SafeNumber(value, integer)
end
local function SizeFields(record)
    local state, bytes = rawget(record, "sizeState"), rawget(record, "estimatedBytes")
    if state == nil then return bytes == nil and rawget(record, "sizeModel") == nil and rawget(record, "sizeDetail") == nil end
    if not recordStates[state] or not Identifier(rawget(record, "sizeModel"), 80) or not Text(rawget(record, "sizeDetail"), 512, true) then return false end
    return state == "complete" and SafeNumber(bytes, true) or state ~= "complete" and bytes == nil
end
-- Validate only the bounded report schema, never walk user database payloads.
-- Returned references remain the original durable aggregates, not copies.
local function StoredSnapshots(saved)
    local prefix = "Stored Database Statistics reports: "
    if saved == nil then return {} end
    if not Plain(saved) or rawget(saved, "schema") ~= 1 then return nil, prefix .. "unsupported format." end
    local snapshots = rawget(saved, "snapshots")
    local count = Array(snapshots, 8)
    if count == nil or not OptionalNumber(saved, "nextId", true) or rawget(saved, "nextId") == 0 then
        return nil, prefix .. "invalid measurement list or sequence."
    end
    local reportIDs = {}
    for index = 1, count do
        local report = rawget(snapshots, index)
        if not Plain(report) or rawget(report, "schema") ~= 1 or not Identifier(rawget(report, "id"), 80)
            or reportIDs[rawget(report, "id")] or not Text(rawget(report, "label"), 256)
            or not Text(rawget(report, "capturedDate"), 160, true) or not Text(rawget(report, "consistency"), 256, true)
            or (rawget(report, "state") ~= "complete" and rawget(report, "state") ~= "partial")
            or not OptionalNumber(report, "ordinal", true) or not OptionalNumber(report, "visited", true) or not OptionalNumber(report, "sizeVisited", true)
            or not OptionalNumber(report, "startedAt") or not OptionalNumber(report, "endedAt") or not OptionalNumber(report, "duration") then
            return nil, prefix .. "invalid or duplicate measurement."
        end
        reportIDs[rawget(report, "id")] = true
        local products = rawget(report, "products")
        local productCount = Array(products, 32)
        if productCount == nil then return nil, prefix .. "invalid product list." end
        local productIDs = {}
        for productIndex = 1, productCount do
            local product = rawget(products, productIndex)
            if not Plain(product) or not Identifier(rawget(product, "id"), 80) or productIDs[rawget(product, "id")]
                or not Text(rawget(product, "name"), 160) or not Text(rawget(product, "version"), 160, true)
                or not Text(rawget(product, "detail"), 512, true) or not recordStates[rawget(product, "state")] or not SizeFields(product) then
                return nil, prefix .. "invalid or duplicate product."
            end
            productIDs[rawget(product, "id")] = true
            local categories = rawget(product, "categories")
            local categoryCount = Array(categories, 64)
            if categoryCount == nil then return nil, prefix .. "invalid collection list." end
            local categoryIDs = {}
            for categoryIndex = 1, categoryCount do
                local category = rawget(categories, categoryIndex)
                if not Plain(category) or not Identifier(rawget(category, "id"), 224) or categoryIDs[rawget(category, "id")]
                    or not Text(rawget(category, "label"), 160) or not Text(rawget(category, "unit"), 160)
                    or not Text(rawget(category, "detail"), 512, true) or not recordStates[rawget(category, "state")]
                    or not OptionalNumber(category, "scalarFields", true) or not SizeFields(category)
                    or (rawget(category, "entries") == nil and rawget(category, "state") ~= "unavailable")
                    or (rawget(category, "entries") ~= nil and not SafeNumber(rawget(category, "entries"), true)) then
                    return nil, prefix .. "invalid or duplicate collection/count."
                end
                categoryIDs[rawget(category, "id")] = true
            end
        end
    end
    return snapshots
end

function Statistics.New(options)
    options = options or {}
    if type(options.catalog) ~= "function" or type(options.readDatabase) ~= "function" or type(options.store) ~= "table" then
        return nil, "Database Statistics needs a catalogue, a read-only database accessor and report storage."
    end
    local self = { catalog = options.catalog, readDatabase = options.readDatabase, store = options.store,
        now = options.now or time, stamp = options.stamp or (type(date) == "function" and function() return date("%Y-%m-%d %H:%M:%S") end),
        budget = Whole(options.budget, 250, 1, 10000), maxSnapshots = Whole(options.maxSnapshots, 8, 1, 8),
        maxProducts = Whole(options.maxProducts, 32, 1, 32), maxCollections = Whole(options.maxCollections, 64, 2, 64),
        maxEntries = Whole(options.maxEntries, 500000, 1, 10000000),
        maxSizeWork = Whole(options.maxSizeWork, 2000000, 1, 10000000),
        maxSizeDepth = Whole(options.maxSizeDepth, 64, 1, 128), running = false }
    function self:GetSnapshots()
        local snapshots, failure = StoredSnapshots(rawget(self.store, "databaseStatistics"))
        if not snapshots then
            self.storageError, self.error = failure, failure
            return {}, failure
        end
        if self.storageError and self.error == self.storageError then self.error = nil end
        self.storageError = nil
        return snapshots
    end
    function self:GetProgress()
        return {running = self.running, visited = self.visited or 0, sizeVisited = self.sizeVisited or 0, products = self.productIndex or 0,
            totalProducts = self.descriptors and table.getn(self.descriptors) or self.result and table.getn(self.result.products) or 0,
            current = self.current and self.current.product.name, cancelled = self.cancelled == true, error = self.error}
    end
    function self:Cancel()
        if not self.running then return false end
        self.running, self.cancelled = false, true
        self.descriptors, self.current, self.pending, self.result = nil, nil, nil, nil
        return true
    end
    function self:Start(label)
        if self.running then return false, "A database measurement is already running." end
        local _, storageFailure = self:GetSnapshots()
        if storageFailure then return false, storageFailure end
        local ok, rows = pcall(self.catalog)
        if not ok or type(rows) ~= "table" then return false, tostring(ok and "Database catalogue is unavailable." or rows) end
        local descriptors, seen = {}, {}
        for _, row in ipairs(rows) do
            if type(row) == "table" and Identifier(row.id, 80) and not seen[row.id] then
                if table.getn(descriptors) >= self.maxProducts then return false, "Database catalogue exceeds the supported product limit." end
                seen[row.id] = true; descriptors[table.getn(descriptors) + 1] = row
            else return false, "Database catalogue contains an invalid or duplicate product." end
        end
        if table.getn(descriptors) == 0 then return false, "No Booty databases are available in the catalogue." end
        self.descriptors, self.productIndex, self.visited, self.sizeVisited = descriptors, 0, 0, 0
        self.running, self.cancelled, self.error, self.current, self.result = true, false, nil, nil, nil
        self.pending = {schema = 1, label = CopyText(label), startedAt = ReadClock(self.now), capturedDate = ReadStamp(self.stamp),
            state = "complete", consistency = "Observed during the measurement interval; not an atomic database copy.",
            products = {}, visited = 0}
        return true
    end
    local function AddCategory(current, id, label, path, unit, source, valueType, emptyWhenMissing)
        local category = {id = id, label = label, unit = unit or "Entries", entries = 0, state = "pending"}
        current.product.categories[table.getn(current.product.categories) + 1] = category
        if source == nil and emptyWhenMissing then
            category.state = "complete"
            category.sizeState, category.estimatedBytes, category.sizeModel = "complete", 0, SIZE_MODEL
        elseif type(source) ~= "table" then
            category.entries, category.state, category.detail = nil, "unavailable", "Collection is not present as a table."
            category.sizeState, category.sizeModel, category.sizeDetail = "unavailable", SIZE_MODEL, category.detail
        else
            current.jobs[table.getn(current.jobs) + 1] = {source = source, path = path, category = category, valueType = valueType}
            current.sizeJobs[table.getn(current.sizeJobs) + 1] = {source = source, path = path, target = category}
        end
        return category
    end
    local function BeginProduct()
        self.productIndex = self.productIndex + 1
        local descriptor = self.descriptors[self.productIndex]
        if not descriptor then return false end
        local product = {id = descriptor.id, name = CopyText(descriptor.name, descriptor.id), version = CopyText(descriptor.version),
            state = "complete", categories = {}}
        self.pending.products[table.getn(self.pending.products) + 1] = product
        local database, failure = ReadDatabase(self, descriptor)
        if not database then
            SetProblem(product, "unavailable", failure)
            product.sizeState, product.sizeModel, product.sizeDetail = "unavailable", SIZE_MODEL, failure
            return true
        end
        local revision, revisionOK = Revision(descriptor)
        local current = {descriptor = descriptor, product = product, database = database, revision = revision,
            jobs = {}, jobIndex = 1, sizeJobs = {{source = database, target = product}}, sizeIndex = 1,
            phase = "root", rootCount = 0, rootScalarCount = 0}
        self.current = current
        if not revisionOK then SetProblem(product, "partial", "Database revision could not be read.") end
        local metadata = descriptor.statistics
        if type(metadata) == "function" then
            local ok, value = pcall(metadata)
            if ok then metadata = value else metadata = nil; SetProblem(product, "partial", "Collection metadata could not be read.") end
        end
        local definitions = type(metadata) == "table" and metadata.collections
        local ids = {}
        for index = 1, math.min(type(definitions) == "table" and table.getn(definitions) or 0, self.maxCollections - 1) do
            local definition = definitions[index]
            if type(definition) == "table" and Identifier(definition.id, 160) and not ids[definition.id] and ValidPath(definition.path) then
                ids[definition.id] = true
                local path = {}; for part = 1, table.getn(definition.path) do path[part] = definition.path[part] end
                AddCategory(current, "collection:" .. CopyText(definition.id), CopyText(definition.label, definition.id), path,
                    CopyText(definition.unit, "Entries"), Path(database, path), definition.valueType, definition.emptyWhenMissing == true)
            else SetProblem(product, "partial", "Collection metadata is invalid.") end
        end
        if type(definitions) == "table" and table.getn(definitions) >= self.maxCollections then
            SetProblem(product, "partial", "Collection limit reached.")
        end
        return true
    end
    local function EndProduct()
        local current = self.current
        if not current then return end
        local product, descriptor = current.product, current.descriptor
        local database, failure = ReadDatabase(self, descriptor)
        local revision, revisionOK = Revision(descriptor)
        if database ~= current.database or not revisionOK or revision ~= current.revision then
            SetProblem(product, "changed", failure or "Database identity or revision changed during measurement.")
            for _, category in ipairs(product.categories) do if category.state == "complete" then category.state = "changed" end end
            for _, item in ipairs(current.sizeJobs) do
                item.target.sizeState, item.target.estimatedBytes, item.target.sizeModel, item.target.sizeDetail = "changed", nil, SIZE_MODEL, product.detail
            end
        elseif product.state == "complete" and HasProblem(product) then SetProblem(product, "partial", "Some collections could not be measured completely.") end
        if product.state ~= "complete" then self.pending.state = "partial" end
        for _, item in ipairs(current.sizeJobs) do if item.target.sizeState ~= "complete" then self.pending.state = "partial" end end
        self.current = nil
    end
    local function Complete()
        local report = self.pending
        report.endedAt, report.visited, report.sizeVisited = ReadClock(self.now), self.visited, self.sizeVisited
        if report.startedAt and report.endedAt and report.endedAt >= report.startedAt then report.duration = report.endedAt - report.startedAt end
        local saved = self.store.databaseStatistics
        local _, storageFailure = StoredSnapshots(saved)
        if storageFailure then
            self.running, self.error, self.storageError = false, storageFailure, storageFailure
            self.pending, self.current, self.descriptors = nil, nil, nil
            return true, nil, self.error
        end
        if saved == nil then saved = {schema = 1, snapshots = {}, nextId = 1} end
        local ordinal = Whole(saved.nextId, 1, 1, 9007199254740000)
        local used = {}; for _, previous in ipairs(saved.snapshots) do if type(previous) == "table" and type(previous.id) == "string" then used[previous.id] = true end end
        while used["database-" .. tostring(ordinal)] do ordinal = ordinal + 1 end
        report.id, report.ordinal = "database-" .. tostring(ordinal), ordinal
        report.label = report.label or (report.capturedDate and report.capturedDate .. " #" .. tostring(ordinal)) or "Measurement " .. tostring(ordinal)
        saved.nextId = ordinal + 1
        table.insert(saved.snapshots, report)
        while table.getn(saved.snapshots) > self.maxSnapshots do table.remove(saved.snapshots, 1) end
        self.store.databaseStatistics = saved
        self.running, self.result = false, report
        self.pending, self.current, self.descriptors = nil, nil, nil
        return true, report
    end
    local function Truncate()
        if self.current then
            local current = self.current
            SetProblem(current.product, "partial", "Measurement work limit reached.")
            for _, category in ipairs(current.product.categories) do if category.state == "pending" then category.state, category.detail = "partial", "Measurement work limit reached." end end
            for _, item in ipairs(current.sizeJobs) do if not item.target.sizeState then
                item.target.sizeState, item.target.sizeModel, item.target.sizeDetail = "partial", SIZE_MODEL, "Measurement work limit reached."
            end end
            EndProduct()
        end
        while self.productIndex < table.getn(self.descriptors) do
            self.productIndex = self.productIndex + 1
            local descriptor = self.descriptors[self.productIndex]
            self.pending.products[table.getn(self.pending.products) + 1] = {id = descriptor.id, name = CopyText(descriptor.name, descriptor.id),
                version = CopyText(descriptor.version), state = "unavailable", detail = "Measurement work limit reached.", categories = {}}
        end
        self.pending.state = "partial"
        return Complete()
    end
    function self:Step(requestedBudget)
        if not self.running then return true, self.result, self.error end
        local budget = Whole(requestedBudget, self.budget, 1, 10000)
        for work = 1, budget do
            if self.current and self.current.phase == "jobs" and not self.current.jobs[self.current.jobIndex] then self.current.phase = "size" end
            if self.visited >= self.maxEntries and not (self.current and self.current.phase == "size") then
                if not self.current and self.productIndex >= table.getn(self.descriptors) then return Complete() end
                return Truncate()
            end
            if not self.current then
                if self.productIndex >= table.getn(self.descriptors) then return Complete() end
                BeginProduct()
                -- An unavailable product has no source table to inspect.
                if not self.current then self.pending.state = "partial" end
            else
                local current, key, value, ok = self.current
                if current.phase == "root" then
                    ok, key, value = pcall(next, current.database, current.rootCursor)
                    self.visited = self.visited + 1
                    if not ok then
                        SetProblem(current.product, "changed", "Top-level fields changed during measurement.")
                        current.phase = "jobs"
                    elseif key == nil then current.phase = "jobs"
                    else
                        current.rootCursor, current.rootCount = key, current.rootCount + 1
                        if type(value) == "table" then
                            local id, label = FieldID(key)
                            if not id then SetProblem(current.product, "partial", "A database field has an unsupported key.")
                            elseif table.getn(current.product.categories) < self.maxCollections - 1 then
                                AddCategory(current, id, label, {key}, "Entries", value)
                            else SetProblem(current.product, "partial", "Collection limit reached.") end
                        else current.rootScalarCount = current.rootScalarCount + 1 end
                    end
                    if current.phase == "jobs" then
                        table.insert(current.product.categories, 1, {id = "root:fields", label = "Top-level fields", unit = "Fields",
                            entries = current.rootCount, scalarFields = current.rootScalarCount,
                            state = current.product.state == "changed" and "changed" or "complete"})
                    end
                elseif current.phase == "size" then
                    local item = current.sizeJobs[current.sizeIndex]
                    if not item then EndProduct()
                    else
                        local target, done = item.target, false
                        if self.sizeVisited >= self.maxSizeWork then
                            target.sizeState, target.sizeModel, target.sizeDetail = "partial", SIZE_MODEL, "Size work limit reached."
                            done = true
                        elseif item.path and Path(current.database, item.path) ~= item.source then
                            target.sizeState, target.sizeModel, target.sizeDetail = "changed", SIZE_MODEL, "Collection was replaced during measurement."
                            done = true
                        else
                            current.sizeJob = current.sizeJob or NewSizeJob(item.source, self.maxSizeDepth)
                            self.sizeVisited = self.sizeVisited + 1
                            done = StepSize(current.sizeJob)
                            if done then
                                local job = current.sizeJob
                                target.sizeState, target.estimatedBytes, target.sizeDetail, target.sizeModel = job.state, job.bytes, job.detail, SIZE_MODEL
                            end
                        end
                        if done then current.sizeJob = nil;current.sizeIndex = current.sizeIndex + 1 end
                    end
                else
                    local job = current.jobs[current.jobIndex]
                    if not job then current.phase = "size"
                    else
                        ok, key, value = pcall(next, job.source, job.cursor)
                        self.visited = self.visited + 1
                        if not ok then
                            job.category.state, job.category.detail = "changed", "Collection changed during measurement."
                            current.jobIndex = current.jobIndex + 1
                        elseif key == nil then
                            job.category.state = Path(current.database, job.path) == job.source and "complete" or "changed"
                            if job.category.state == "changed" then job.category.detail = "Collection was replaced during measurement." end
                            current.jobIndex = current.jobIndex + 1
                        else
                            job.cursor = key
                            if not job.valueType or type(value) == job.valueType then job.category.entries = job.category.entries + 1 end
                        end
                    end
                end
            end
        end
        return false
    end
    function self:Compare(beforeID, afterID)
        local before, after
        local snapshots, failure = self:GetSnapshots()
        if failure then return nil, failure end
        for _, snapshot in ipairs(snapshots) do
            if snapshot.id == beforeID then before = snapshot end
            if snapshot.id == afterID then after = snapshot end
        end
        if not before or not after then return nil, "Choose two available database measurements." end
        local products, order = {}, {}
        for position, snapshot in ipairs({before, after}) do for _, product in ipairs(snapshot.products or {}) do
            if not products[product.id] then products[product.id] = {}; table.insert(order, product.id) end
            products[product.id][position] = product
        end end
        table.sort(order)
        local rows = {}
        local function AddSize(id, name, categoryID, label, left, right, first, last)
            local row = {addonId = id, addonName = name, categoryId = "estimate:" .. categoryID,
                label = label .. " — estimated Lua size", unit = "Bytes", metric = "estimatedBytes",
                beforeState = left and left.sizeState or "not measured", afterState = right and right.sizeState or "not measured"}
            row.before = left and left.sizeState == "complete" and left.estimatedBytes or nil
            row.after = right and right.sizeState == "complete" and right.estimatedBytes or nil
            if not first then row.state = "added"
            elseif not last then row.state = "removed"
            elseif first.state == "unavailable" or last.state == "unavailable" then row.state = "unavailable"
            elseif not left then row.state = "added"
            elseif not right then row.state = "removed"
            elseif row.beforeState ~= "complete" or row.afterState ~= "complete" then
                row.state = (row.beforeState == "not measured" or row.afterState == "not measured") and "not measured" or "unavailable"
            elseif left.sizeModel ~= right.sizeModel then row.state = "model changed"
            else row.state, row.delta = "comparable", row.after - row.before end
            rows[table.getn(rows) + 1] = row
        end
        for _, id in ipairs(order) do
            local first, last = products[id][1], products[id][2]
            AddSize(id, (last or first).name, "total", "Total database", first, last, first, last)
            local categories, categoryOrder = {}, {}
            for position, product in ipairs({first or false, last or false}) do if product then for _, category in ipairs(product.categories or {}) do
                if not categories[category.id] then categories[category.id] = {}; table.insert(categoryOrder, category.id) end
                categories[category.id][position] = category
            end end end
            if table.getn(categoryOrder) == 0 then categoryOrder[1] = "database"; categories.database = {} end
            table.sort(categoryOrder)
            for _, categoryID in ipairs(categoryOrder) do
                local left, right = categories[categoryID][1], categories[categoryID][2]
                local row = {addonId = id, addonName = (last or first).name, categoryId = categoryID,
                    label = (right or left) and (right or left).label or "Database", unit = (right or left) and (right or left).unit or "Entries",
                    before = left and left.entries, after = right and right.entries,
                    beforeState = first and (left and left.state or first.state) or "absent",
                    afterState = last and (right and right.state or last.state) or "absent"}
                if not first then row.state = "added"
                elseif not last then row.state = "removed"
                elseif first.state ~= "complete" or last.state ~= "complete" then row.state = "unavailable"
                elseif not left then row.state = "added"
                elseif not right then row.state = "removed"
                elseif left.state ~= "complete" or right.state ~= "complete" then row.state = "unavailable"
                elseif left.unit ~= right.unit then row.state = "unit changed"
                else row.state, row.delta = "comparable", right.entries - left.entries end
                rows[table.getn(rows) + 1] = row
                if categoryID ~= "root:fields" and categoryID ~= "database" then
                    AddSize(id, (last or first).name, categoryID, row.label, left, right, first, last)
                end
            end
        end
        return rows
    end
    return self
end
