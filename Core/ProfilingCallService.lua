-- Compile only a proven or owner-declared fixed signature, once per shape.
-- No vararg tables or result packing on the measured path in Lua 5.0.
local P = BootyProfiler
local Service, factories, count = {}, {}, 0
P.Core.ProfilingCallService = Service
local function Integer(value)
    return type(value) == "number" and value >= 0 and value <= 16 and value == math.floor(value)
end
function Service.Factory(shape)
    if type(shape) ~= "table" or shape.proven ~= true or not Integer(shape.parameters) or not Integer(shape.results) then return nil end
    local key = shape.parameters * 17 + shape.results
    if factories[key] then return factories[key] end
    local compiler = loadstring or load
    if count >= 128 or type(compiler) ~= "function" then return nil end
    local args, results = {}, {}
    for index = 1, shape.parameters do args[index] = "a" .. index end
    for index = 1, math.max(1, shape.results) do results[index] = "r" .. index end
    local arguments = table.concat(args, ",")
    local direct = "return record.original(" .. arguments .. ")"
    local globals = "this,event,arg1,arg2,arg3,arg4,arg5,arg6,arg7,arg8,arg9"
    local saved = "g0,g1,g2,g3,g4,g5,g6,g7,g8,g9,g10"
    local code = "return function(record,begin,finish) return function(" .. arguments .. ") "
        .. "local run=record.run if not run or not run.active or record.enabled==false then " .. direct .. " end "
        .. "local " .. saved .. "=" .. globals .. " local slot=begin(run,record) " .. globals .. "=" .. saved .. " "
        .. "if not slot then " .. direct .. " end "
        .. "local success," .. table.concat(results, ",") .. "=pcall(record.original" .. (arguments ~= "" and "," .. arguments or "") .. ") "
        .. saved .. "=" .. globals .. " finish(run,record,slot,success,r1) " .. globals .. "=" .. saved .. " "
        .. "if not success then error(r1,0) assert(false,r1) end "
        .. (shape.results > 0 and "return " .. table.concat(results, ",", 1, shape.results) or "return") .. " end end"
    local ok, chunk = pcall(compiler, code, "=BootyProfiler fixed invocation")
    if not ok or type(chunk) ~= "function" then return nil end
    local compiled, factory = pcall(chunk)
    if not compiled or type(factory) ~= "function" then return nil end
    factories[key], count = factory, count + 1
    return factory
end
