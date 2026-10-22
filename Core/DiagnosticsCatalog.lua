-- Read-only product discovery. No Ensure(), hooks, frame enumeration or scans.
local P, Lib = BootyProfiler, BootyLib
local Catalog = {}
P.Core.DiagnosticsCatalog = Catalog
local priority = {"lib", "suite", "guild", "raider", "actionbars", "frame", "focus", "chat", "map", "profiler"}
local function Product(id)
    if id == "lib" then return Lib, "BootyLib", Lib.version end
    if id == "suite" then
        local suite = _G.BootySuite
        if type(suite) == "table" then return suite, "BootySuite", suite.version end
        return nil
    end
    local product = type(Lib.GetProduct) == "function" and Lib.GetProduct(id)
    if type(product) == "table" then return product, product.name, product.version end
end
local function RawDatabase(id)
    local owner = Lib.Data and Lib.Data.GetOwner(id)
    if not owner then return nil, "This loaded product has no registered database owner." end
    local store = _G[owner.dbGlobal]
    if type(store) ~= "table" then return nil, "The product database has not been initialized." end
    return store
end
local function Row(id)
    local product, name, version = Product(id)
    if not product then return nil end
    local available = type(product.GetProfilingTargets) == "function" and not product.stopped and not product.failure
    local status = product.failure and tostring(product.failure) or product.stopped and "Paused"
        or not available and "Profiling instrumentation unavailable" or "Ready"
    local statistics
    if type(product.GetDatabaseStatistics) == "function" then statistics = product.GetDatabaseStatistics() end
    return {id = id, name = name, version = version, available = available and true or false,
        status = status, databaseAvailable = RawDatabase(id) ~= nil, statistics = statistics,
        coverage = "Selected explicit Lua entry points. Start inspects the live targets; this is not total addon CPU or native rendering."}
end
function Catalog.Enumerate()
    local rows, seen = {}, {}
    for _, id in ipairs(priority) do
        local row = Row(id)
        if row then table.insert(rows, row); seen[id] = true end
    end
    local extra = {}
    for _, id in ipairs(type(Lib.GetProducts) == "function" and Lib.GetProducts() or {}) do
        if not seen[id] then table.insert(extra, id) end
    end
    table.sort(extra)
    for _, id in ipairs(extra) do local row = Row(id); if row then table.insert(rows, row) end end
    return rows
end
function Catalog.ReadTargets(id)
    local product, name, version = Product(id)
    if not product then return nil, "The selected Booty product is not loaded." end
    if product.stopped or product.failure then return nil, product.failure or "The selected product is paused." end
    if type(product.GetProfilingTargets) ~= "function" then return nil, "Update this product to expose Booty profiling targets." end
    local descriptor, failure = product.GetProfilingTargets()
    if type(descriptor) ~= "table" then return nil, failure or "The product returned no profiling descriptor." end
    -- Copy the descriptor shell: product-owned target references remain read-only.
    local result = {}
    for key, value in pairs(descriptor) do result[key] = value end
    result.productId, result.productName = id, name
    result.productVersion = result.productVersion or version
    return result
end
function Catalog.ReadDatabase(id) return RawDatabase(id) end
