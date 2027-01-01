--
-- FlexibleContractsBorrow
--
-- Options for the machines a contract lends you (Borrow Items): tank or trailer size, a crop tank
-- on a forage harvester, working width, working speed and usage. The options themselves belong to the Store Options mod; this
-- file decides which steps a contract offers and what they cost, and gets them onto the
-- borrowed machines. Without Store Options nothing here does anything.
--
-- HOW A CONTRACT LENDS MACHINES (AbstractMission.lua, game 1.26)
--
--     prepare(spawnVehicles)      -- server; walks self.vehiclesToLoad
--       spawnVehicle(info)        -- info = { filename, configurations }
--         VehicleLoadingData      -- configurations only, never configurationData
--       onSpawnedVehicle(...)     -- puts the machine in self.vehicles
--     getIsPrepared()             -- #vehiclesToLoad == #vehicles, then the contract runs
--
-- TWO THINGS TO KNOW BEFORE CHANGING ANYTHING HERE
--
-- 1. vehiclesToLoad and every info in it are SHARED by all contracts that offer the same set
--    (MissionManager.missionVehicles). Writing into them would change every later contract. A
--    contract with options therefore gets its own list with its own infos (Borrow.plan).
-- 2. Tank size and working speed are typed values. They live in configurationData, which the
--    game never fills in for contracts. Our infos carry them as info.fcData, and the wrapper on
--    VehicleLoadingData.setConfigurations hands them over while that one machine is spawned.
--
-- The lease cost has one more part, a flat extra (mission.fcBorrow.fee), added on the outside of
-- getVehicleCosts so that BetterContracts' lease multiplier and the difficulty never touch it.
--

FlexibleContractsBorrow = {}
local Borrow = FlexibleContractsBorrow

-- Several test builds share one version number; this line in the log tells them apart.
Borrow.BUILD = "build 9, new file name"

-- What is offered and what it costs. Flat money, per kind of machine, whatever the difficulty.
Borrow.ROW_PRICE = 10
Borrow.MAX_LITERS = 1000000
Borrow.MAX_WIDTH = 30
Borrow.TRAILER_STEPS = {
    { liters = 50000,   price = 20 },
    { liters = 100000,  price = 40 },
    { liters = 250000,  price = 60 },
    { liters = 500000,  price = 80 },
    { liters = 1000000, price = 100 },
}
-- A crop tank on a harvester that has none of its own: a little cheaper than the same trailer.
Borrow.TANK_STEPS = {
    { liters = 50000,   price = 15 },
    { liters = 100000,  price = 30 },
    { liters = 250000,  price = 45 },
    { liters = 500000,  price = 60 },
    { liters = 1000000, price = 75 },
}
Borrow.CAPACITY_FACTORS = { 1.5, 2, 3, 5, 10 }
Borrow.SPEEDS_MPH = { 10, 15, 20, 25, 30 }
Borrow.KMH_PER_MPH = 1 / 0.621371      -- the game's own number (I18N), also Store Options'

Borrow.ROWS = { "capacity", "tank", "width", "speed", "usage" }
Borrow.FIT = "fit"                     -- "Fits the crop": saved as that, sized per field

-- Only here is there a crop to size a trailer for. By name: Additional Contracts has other
-- contracts with a getMaxCutLiters of their own (bales, heaps).
Borrow.CROP_CONTRACTS = { harvestMission = true, chaffMission = true }

Borrow.savedContracts = {}             -- by contract uniqueId: what the savegame file holds
Borrow.setups = {}                     -- farm id -> machine file -> choices ("Save this setup")
Borrow.setupsRevision = 0
Borrow.testMode = false                -- fcBorrowTest
Borrow.costDepth = 0
Borrow.costWrapped = {}
Borrow.warned = {}
Borrow.mapLoadedSteps = {}             -- what the other two files want done at map load

local function log(fmt, ...)
    FlexibleContracts.log("borrow: " .. fmt, ...)
end

--- Run one of our steps; a failure is one warning line and never stops the game's own code.
local function safely(what, func, ...)
    local ok, result = pcall(func, ...)
    if not ok then
        log("WARNING: %s failed: %s", what, tostring(result))
        return nil
    end
    return result
end

Borrow.log, Borrow.safely = log, safely

--- Store Options' side of this, or nil when it is missing or older than 0.9.16.0.
function Borrow.getApi()
    local api = FlexibleContracts.otherModGlobal(FlexibleContracts.storeOptionsMod(), "SoContractApi")
    if type(api) == "table" and type(api.VERSION) == "number" and api.VERSION >= 1 then
        return api
    end
    return nil
end

--------------------------------------------------------------------------------
-- What can be chosen
--------------------------------------------------------------------------------

--- The crop of a harvest or chaff contract, { liters, fillType }, or nil.
--
-- The game's own estimate for the whole field. A client's can differ a little from the
-- server's; the server's is the one that counts.
function Borrow.cropOf(mission)
    if mission.type == nil or not Borrow.CROP_CONTRACTS[mission.type.name]
        or mission.getMaxCutLiters == nil or mission.fillTypeIndex == nil then
        return nil
    end
    local ok, liters = pcall(mission.getMaxCutLiters, mission)
    if not ok or type(liters) ~= "number" or liters <= 0 then
        return nil
    end
    return { liters = liters, fillType = mission.fillTypeIndex }
end

--- Can this trailer carry the crop? Asked the way the shop does.
local function acceptsCrop(info, crop)
    local storeItem = g_storeManager:getItemByXMLFilename(info.filename)
    if storeItem == nil then
        return false
    end
    StoreItemUtil.loadSpecsFromXML(storeItem)
    if storeItem.specs == nil then
        return false
    end
    local fillTypes = FillUnit.getSpecValueFillTypes(storeItem, nil, info.configurations or {})
    return fillTypes ~= nil and table.find(fillTypes, crop.fillType) ~= nil
end

--- The trailers of a set that can carry the crop: by position, their own size in liters.
-- Also returns the file of the largest one, the one that "Fits the crop" is offered on.
function Borrow.cropTrailers(infos, crop)
    local api = Borrow.getApi()
    local trailers, largestFile, largest = {}, nil, 0
    if crop == nil or api == nil then
        return trailers, nil
    end
    for index, info in ipairs(infos) do
        local rows = api.getRows(info.filename, info.configurations)
        if rows ~= nil and rows.capacity ~= nil and rows.capacity.isTrailer and acceptsCrop(info, crop) then
            trailers[index] = rows.capacity.stockLiters
            if rows.capacity.stockLiters > largest then
                largestFile, largest = info.filename, rows.capacity.stockLiters
            end
        end
    end
    return trailers, largestFile
end

--- "Fits the crop" as an option: the smallest size that holds the crop. When the trailer's own
--- size is enough it stays as it is and costs nothing. Over 1 million liters: 1 million.
local function fitOption(stock, liters)
    local best = { id = Borrow.FIT, value = stock, price = 0 }
    if stock >= liters then
        return best
    end
    for _, step in ipairs(Borrow.TRAILER_STEPS) do
        if step.liters > stock then
            best = { id = Borrow.FIT, value = step.liters, price = step.price,
                stepId = string.format("l%d", step.liters) }
            if step.liters >= liters then
                break
            end
        end
    end
    return best
end

--- The steps offered for one machine of a set, or nil when it has none.
--
-- { capacity = { isTrailer, stock, list }, tank = ..., width = ..., speed = ..., usage = ... }
-- list = { { id, value, price }, ... }, without "Normal". The id is what gets saved and sent:
-- it means the same on every machine and after an update, an option number would not.
-- fitLiters: the crop, only for the trailer that "Fits the crop" is offered on.
function Borrow.optionsFor(info, fitLiters)
    local api = Borrow.getApi()
    local rows = api ~= nil and api.getRows(info.filename, info.configurations) or nil
    if rows == nil then
        return nil
    end
    local result = {}

    -- A harvester with a Crop tank row gets no Capacity row next to it: what is left there is an
    -- additive tank, or the spare 15,000 l tank of Additional Contracts' Jaguar that nothing uses.
    if rows.capacity ~= nil and rows.cropTank == nil then
        local stock, list = rows.capacity.stockLiters, {}
        if rows.capacity.isTrailer then
            if fitLiters ~= nil then
                table.insert(list, fitOption(stock, fitLiters))
            end
            for _, step in ipairs(Borrow.TRAILER_STEPS) do
                if step.liters > stock then
                    table.insert(list, { id = string.format("l%d", step.liters),
                        value = step.liters, price = step.price })
                end
            end
        else
            for _, factor in ipairs(Borrow.CAPACITY_FACTORS) do
                if stock * factor <= Borrow.MAX_LITERS then
                    table.insert(list, { id = string.format("x%g", factor),
                        value = stock * factor, price = Borrow.ROW_PRICE })
                end
            end
        end
        result.capacity = { isTrailer = rows.capacity.isTrailer, stock = stock, list = list }
    end

    if rows.cropTank ~= nil then
        local list = {}
        for _, step in ipairs(Borrow.TANK_STEPS) do
            table.insert(list, { id = string.format("l%d", step.liters), value = step.liters, price = step.price })
        end
        result.tank = { stock = 0, list = list }
    end

    if rows.width ~= nil then
        local list = {}
        for _, option in ipairs(rows.width.options) do
            if option.width <= Borrow.MAX_WIDTH then
                table.insert(list, { id = option.saveId, value = option.width, price = Borrow.ROW_PRICE })
            end
        end
        result.width = { stock = rows.width.ownWidth, list = list }
    end

    if rows.speed ~= nil then
        local list = {}
        for _, mph in ipairs(Borrow.SPEEDS_MPH) do
            local kmh = mph * Borrow.KMH_PER_MPH
            -- Half a km/h, or a 16 km/h tool would offer 10 mph (16.1 km/h) for money.
            if kmh > rows.speed.stockKmh + 0.5 and kmh <= rows.speed.maxKmh + 0.05 then
                table.insert(list, { id = string.format("mph%d", mph), value = kmh, price = Borrow.ROW_PRICE })
            end
        end
        result.speed = { stock = rows.speed.stockKmh, list = list }
    end

    if rows.usage ~= nil then
        local list = {}
        for _, option in ipairs(rows.usage.options) do
            table.insert(list, { id = option.saveId, value = option.factor, price = Borrow.ROW_PRICE })
        end
        result.usage = { stock = 1, list = list }
    end

    for _, row in ipairs(Borrow.ROWS) do
        if result[row] ~= nil and #result[row].list == 0 then
            result[row] = nil
        end
    end
    return next(result) ~= nil and result or nil
end

--- The position of an id in one row's list, or nil.
function Borrow.indexOf(entry, id)
    if entry ~= nil and id ~= nil then
        for index, option in ipairs(entry.list) do
            if option.id == id then
                return index
            end
        end
    end
    return nil
end

--- Look choices up in what this machine really offers.
--
-- choices: { capacity = "l100000", width = "w15", speed = "mph20", usage = "u050" }
-- Anything not offered (module switched off, an id somebody made up) is dropped, not guessed.
-- Returns nil when nothing is left, or
-- { kept = the choices that count, wanted = their numbers, price, trailer = its size was chosen }
-- "Fits the crop" is replaced by the size it comes to: a contract must keep that size when it is
-- loaded again with half the field cut.
function Borrow.resolve(info, choices, fitLiters)
    local options = Borrow.optionsFor(info, fitLiters)
    if options == nil then
        return nil
    end
    local result, any = { kept = {}, wanted = {}, price = 0, trailer = false }, false
    for _, row in ipairs(Borrow.ROWS) do
        local index = Borrow.indexOf(options[row], choices[row])
        if index ~= nil then
            local option = options[row].list[index]
            any = true
            result.price = result.price + option.price
            if option.id ~= Borrow.FIT then
                result.kept[row], result.wanted[row] = option.id, option.value
            elseif option.stepId ~= nil then
                result.kept[row], result.wanted[row] = option.stepId, option.value
            end
            result.trailer = result.trailer or (row == "capacity" and options.capacity.isTrailer)
        end
    end
    return any and result or nil
end

--- What a machine does in a set: "tractor" (trucks too), "weight", "none" (drives itself, or a
--- header that sits on a harvester) or "pulled". Anything unknown counts as pulled, so that a
--- tractor is rather kept than missing.
local function partOf(info)
    local storeItem = g_storeManager:getItemByXMLFilename(info.filename)
    if storeItem == nil then
        return "pulled"
    end
    local category = string.upper(tostring(storeItem.categoryName))
    if string.sub(category, 1, 8) == "TRACTORS" or category == "TRUCKS" then
        return "tractor"
    elseif category == "WEIGHTS" then
        return "weight"
    elseif string.match(category, "CUTTERS$") ~= nil or string.match(category, "HEADERS$") ~= nil then
        return "none"
    end
    -- By engine, not by category: some forage harvesters are carried by a tractor.
    StoreItemUtil.loadSpecsFromXML(storeItem)
    local hasEngine = storeItem.specs ~= nil and storeItem.specs.power ~= nil
        or storeItem.configurations ~= nil and storeItem.configurations.motor ~= nil
    return hasEngine and "none" or "pulled"
end

--- The tractors and trucks nobody needs once these trailers are left out: a set of positions.
--
-- At most one per trailer, the one listed closest before it, and only while there are more
-- tractors than things left to pull (often one tractor pulls two trailers, or another one
-- carries the harvester). Its front weight goes along when every tractor has one.
function Borrow.spareTractors(infos, leftOut)
    local parts, gone, spare = {}, {}, {}
    local count = { tractor = 0, weight = 0, pulled = 0, none = 0 }
    for _, index in ipairs(leftOut) do
        gone[index] = true
    end
    for index, info in ipairs(infos) do
        if not gone[index] then
            parts[index] = partOf(info)
            count[parts[index]] = count[parts[index]] + 1
        end
    end
    local takeWeight = count.weight >= count.tractor
    for _, trailer in ipairs(leftOut) do
        if count.tractor <= math.max(count.pulled, 1) then
            break
        end
        for index = trailer - 1, 1, -1 do
            if parts[index] == "tractor" and not spare[index] then
                spare[index] = true
                count.tractor = count.tractor - 1
                if takeWeight and parts[index + 1] == "weight" then
                    spare[index + 1] = true
                end
                break
            end
        end
    end
    return spare
end

--- Work out a contract's own machine list. Changes nothing that is passed in.
--
-- choicesByFile: machine file -> choices. Every machine of that file gets them, and they are
-- charged once. crop: see cropOf. leftOut: for a contract from the savegame, the positions that
-- were left out when it started; nothing is worked out again then.
--
-- Returns { list, machines = the choices that count (by file), fee, leftOut = positions in order,
--           leftOutTrailers = how many of those are trailers (0 for a saved contract),
--           crop, trailerLiters = what the crop trailers in the list hold together,
--           tankLiters = the same for crop tanks put on harvesters }
function Borrow.plan(infos, choicesByFile, crop, leftOut)
    local api = Borrow.getApi()
    local result = { list = {}, machines = {}, fee = 0, leftOut = {}, leftOutTrailers = 0, crop = crop,
        trailerLiters = 0, tankLiters = 0 }
    local trailers, fitFile = Borrow.cropTrailers(infos, crop)
    local prices, single, skip, positions = {}, {}, {}, {}
    for _, index in ipairs(leftOut or {}) do
        skip[index] = true
    end
    for index, info in ipairs(infos) do
        if skip[index] or single[info.filename] then
            table.insert(result.leftOut, index)
        else
            local ownInfo, liters = info, trailers[index]
            local choices = choicesByFile[info.filename]
            local chosen = nil
            if choices ~= nil and api ~= nil then
                chosen = Borrow.resolve(info, choices, info.filename == fitFile and crop.liters or nil)
            end
            if chosen ~= nil then
                local built, reason = true, nil
                if next(chosen.kept) ~= nil then
                    local configurations, data = api.build(info.filename, info.configurations, {
                        capacityLiters = chosen.wanted.capacity,
                        cropTankLiters = chosen.wanted.tank,
                        speedKmh = chosen.wanted.speed,
                        widthId = chosen.kept.width,
                        usageId = chosen.kept.usage,
                    })
                    if configurations ~= nil then
                        ownInfo = {}
                        for key, value in pairs(info) do
                            ownInfo[key] = value
                        end
                        ownInfo.configurations = configurations
                        ownInfo.fcData = data
                        ownInfo.fcWanted = chosen.wanted
                        result.machines[info.filename] = chosen.kept
                    else
                        built, reason = false, data
                    end
                end
                if built then
                    result.tankLiters = result.tankLiters + (chosen.wanted.tank or 0)
                    prices[info.filename] = math.max(prices[info.filename] or 0, chosen.price)
                    if liters ~= nil and chosen.trailer then
                        -- One trailer with a chosen size takes the place of its exact doubles.
                        single[info.filename] = true
                        liters = chosen.wanted.capacity or liters
                    end
                elseif not Borrow.warned[info.filename] then
                    Borrow.warned[info.filename] = true
                    log("WARNING: %s stays normal and costs nothing extra: %s", info.filename, tostring(reason))
                end
            end
            result.trailerLiters = result.trailerLiters + (liters or 0)
            table.insert(result.list, ownInfo)
            table.insert(positions, index)
        end
    end
    if leftOut == nil and #result.leftOut > 0 then
        result.leftOutTrailers = #result.leftOut
        local spare = Borrow.spareTractors(infos, result.leftOut)
        for i = #positions, 1, -1 do
            if spare[positions[i]] then
                table.insert(result.leftOut, positions[i])
                table.remove(result.list, i)
            end
        end
        table.sort(result.leftOut)
    end
    for _, price in pairs(prices) do
        result.fee = result.fee + price
    end
    return result
end

--- Does a plan change anything at all?
function Borrow.changesAnything(plan)
    return next(plan.machines) ~= nil or #plan.leftOut > 0
end

--------------------------------------------------------------------------------
-- Texts for the log
--------------------------------------------------------------------------------

function Borrow.missionName(mission)
    local parts = {}
    if type(mission.field) == "table" and mission.field.getId ~= nil then
        local ok, id = pcall(mission.field.getId, mission.field)
        if ok and id ~= nil then
            table.insert(parts, "field " .. tostring(id))
        end
    end
    table.insert(parts, tostring(mission.type ~= nil and mission.type.name or "contract"))
    return table.concat(parts, " ")
end

local function shortFile(filename)
    return string.match(tostring(filename), "([^/\\]+)%.xml$") or tostring(filename)
end

--- "capacity l100000, width w15"
local function choicesText(choices)
    local parts = {}
    for _, row in ipairs(Borrow.ROWS) do
        if choices[row] ~= nil then
            table.insert(parts, row .. " " .. choices[row])
        end
    end
    return table.concat(parts, ", ")
end

Borrow.shortFile, Borrow.choicesText = shortFile, choicesText

--- Two texts: what the machine really has, and what differs from what was asked (nil = nothing).
local function measure(vehicle, wanted)
    local api = Borrow.getApi()
    if api == nil then
        return "not measured, Store Options is missing", nil
    end
    local real = api.read(vehicle)
    local parts, wrong = {}, {}

    local function add(row, value, stock, format, tolerance)
        if value ~= nil then
            table.insert(parts, string.format("%s " .. format .. " (normal " .. format .. ")", row, value, stock or value))
        end
        local want = wanted ~= nil and wanted[row] or nil
        if want ~= nil and (value == nil or math.abs(value - want) > tolerance) then
            table.insert(wrong, string.format("%s asked " .. format .. ", got %s", row, want,
                value ~= nil and string.format(format, value) or "nothing to measure"))
        end
    end
    add("capacity", real.capacity, real.stockCapacity, "%.0f l", math.max(1, (real.capacity or 0) * 0.005))
    add("tank", real.cropTank, 0, "%.0f l", 1)
    add("width", real.width, real.stockWidth, "%.1f m", 0.1)
    add("speed", real.speedKmh, real.stockSpeedKmh, "%.1f km/h", 0.1)
    add("usage", real.usageFactor, 1, "x%.2f", 0.01)
    if real.sprayerFillLevel ~= nil then
        table.insert(parts, string.format("sprayer tank holds %.0f l", real.sprayerFillLevel))
    elseif real.fillLevel ~= nil then
        table.insert(parts, string.format("holds %.0f l", real.fillLevel))
    end
    return #parts > 0 and table.concat(parts, ", ") or "nothing to measure",
        #wrong > 0 and table.concat(wrong, "; ") or nil
end

--- 420800 -> "420,800". For the log, where the game's own number format would differ per player.
local function thousands(number)
    local text = string.format("%.0f", number)
    local count
    repeat
        text, count = string.gsub(text, "^(-?%d+)(%d%d%d)", "%1,%2")
    until count == 0
    return text
end

--- "crop 420,800 l, trailer 500,000 l, 2 doubles left out and 1 more they needed"
function Borrow.cropText(plan)
    local others = #plan.leftOut - plan.leftOutTrailers
    return string.format("crop %s l, trailer %s l, %d doubles left out%s%s", thousands(plan.crop.liters),
        thousands(plan.trailerLiters), plan.leftOutTrailers,
        others > 0 and string.format(" and %d more they needed", others) or "",
        plan.tankLiters > 0 and string.format(", crop tank %s l", thousands(plan.tankLiters)) or "")
end

local function vehicleName(vehicle)
    return tostring(vehicle.getFullName ~= nil and vehicle:getFullName() or shortFile(vehicle.configFileName))
end

--- Everything in a machine list as one text, to see whether somebody changed it.
local function signature(infos)
    local parts = {}
    for _, info in ipairs(infos) do
        local names = {}
        for name, index in pairs(info.configurations or {}) do
            table.insert(names, name .. "=" .. tostring(index))
        end
        table.sort(names)
        table.insert(parts, info.filename .. "{" .. table.concat(names, ",") .. "}" .. tostring(info.fcData ~= nil))
    end
    return table.concat(parts, "|")
end

--------------------------------------------------------------------------------
-- The lease cost
--------------------------------------------------------------------------------

--- The flat extra of this contract, 0 without options.
function Borrow.extraFor(mission)
    return mission.fcBorrow ~= nil and mission.fcBorrow.fee or 0
end

--- The farm whose contracts page this machine is looking at, or nil (a dedicated server).
local function viewingFarmId()
    if g_dedicatedServer ~= nil or g_currentMission == nil or g_currentMission.getFarmId == nil then
        return nil
    end
    return g_currentMission:getFarmId()
end

--- What a contract that nobody has accepted yet would come to with the farm's saved setups, so
--- that the contracts page never shows less than what will be charged. nil = nothing saved.
function Borrow.previewFor(mission)
    local farmId = viewingFarmId()
    local setups = farmId ~= nil and Borrow.setups[farmId] or nil
    if setups == nil or next(setups) == nil or mission.vehiclesToLoad == nil then
        return nil
    end
    -- Asked for every contract on the board, over and over (BetterContracts' list): kept 2 s.
    local cached = mission.fcPreview
    if cached == nil or cached.infos ~= mission.vehiclesToLoad or cached.farmId ~= farmId
        or cached.revision ~= Borrow.setupsRevision or math.abs((g_time or 0) - cached.time) > 2000 then
        cached = { infos = mission.vehiclesToLoad, farmId = farmId, revision = Borrow.setupsRevision, time = g_time or 0 }
        mission.fcPreview = cached
        cached.plan = Borrow.plan(mission.vehiclesToLoad, setups, Borrow.cropOf(mission))
    end
    return cached.plan
end

-- Several contract classes work out their own lease cost, and some of those ask the shared one
-- on the way. The depth counter makes sure only the outermost of our wrappers adds the extra.
local function costsWithExtra(original, self, ...)
    if Borrow.costDepth > 0 then
        return original(self, ...)
    end
    local extra, list = Borrow.extraFor(self), nil
    if Borrow.quotedFee ~= nil then
        extra = Borrow.quotedFee
    elseif self.fcBorrow == nil and self.status == MissionStatus.CREATED then
        local preview = safely("the price with saved setups", Borrow.previewFor, self)
        if preview ~= nil then
            extra, list = preview.fee, preview.list
        end
    end
    local shared = self.vehiclesToLoad
    if list ~= nil then
        self.vehiclesToLoad = list
    end
    Borrow.costDepth = Borrow.costDepth + 1
    local ok, cost = pcall(original, self, ...)
    Borrow.costDepth = Borrow.costDepth - 1
    self.vehiclesToLoad = shared
    if not ok then
        error(cost, 0)
    end
    if type(cost) ~= "number" then
        return cost
    end
    return cost + extra
end

--- The lease cost this contract would have with this machine list and this extra.
function Borrow.costWith(mission, list, fee)
    Borrow.coverClass(mission:class())
    local shared = mission.vehiclesToLoad
    mission.vehiclesToLoad, Borrow.quotedFee = list, fee
    local ok, cost = pcall(mission.getVehicleCosts, mission)
    mission.vehiclesToLoad, Borrow.quotedFee = shared, nil
    if not ok then
        error(cost, 0)
    end
    return cost
end

--- Wrap every class from this one up that has its own getVehicleCosts.
function Borrow.coverClass(classObject)
    local current = classObject
    while type(current) == "table" do
        if rawget(current, "getVehicleCosts") ~= nil and not Borrow.costWrapped[current] then
            Borrow.costWrapped[current] = true
            local original = current.getVehicleCosts
            current.getVehicleCosts = function(self, ...)
                return costsWithExtra(original, self, ...)
            end
        end
        current = type(current.superClass) == "function" and current:superClass() or nil
    end
end

--- "$600 + $40 extra = $640"
local function costText(mission)
    local total, extra = mission:getVehicleCosts(), Borrow.extraFor(mission)
    return string.format("lease cost $%.0f + $%.0f extra = $%.0f", total - extra, extra, total)
end

--------------------------------------------------------------------------------
-- Starting a contract (server)
--------------------------------------------------------------------------------

--- machine file -> choices for a contract about to start, or nil; and where they come from.
--
-- What the player set in the window wins, also when that is "everything normal". The farm's
-- saved setups are for a contract accepted without the window (talking to the farmer).
function Borrow.choicesFor(mission)
    if mission.fcPending ~= nil then
        return mission.fcPending.choices, "the window"
    end
    if Borrow.testMode then
        return Borrow.testChoices(mission.vehiclesToLoad), "fcBorrowTest"
    end
    return Borrow.setups[mission.farmId], "saved setups"
end

--- Fix the options and their price on the contract, and give it its own machine list. All or
--- nothing: the contract is only touched once everything has been worked out.
function Borrow.lock(mission)
    local choicesByFile, source = Borrow.choicesFor(mission)
    if choicesByFile == nil or next(choicesByFile) == nil then
        return
    end
    local plan = Borrow.plan(mission.vehiclesToLoad, choicesByFile, Borrow.cropOf(mission))
    if not Borrow.changesAnything(plan) then
        return
    end
    -- A contract type that isn't in the mission manager's own list (Additional Contracts has
    -- some) is only met here.
    Borrow.coverClass(mission:class())

    mission.fcBorrow = { fee = plan.fee, group = mission.vehicleGroupIdentifier, machines = plan.machines,
        leftOut = plan.leftOut }
    mission.vehiclesToLoad = plan.list
    log("options from %s", tostring(source or "a test"))
    if plan.crop ~= nil and plan.trailerLiters + plan.tankLiters > 0 then
        log(Borrow.cropText(plan))
    end
    if Borrow.sendLock ~= nil then
        safely("telling the other players", Borrow.sendLock, mission)
    end
end

function Borrow.installStart()
    local originalPrepare = AbstractMission.prepare
    AbstractMission.prepare = function(self, spawnVehicles, ...)
        if not (self.isServer and spawnVehicles and self.vehiclesToLoad ~= nil) then
            return originalPrepare(self, spawnVehicles, ...)
        end

        local shared = self.vehiclesToLoad
        local before = signature(shared)
        local ok, err = pcall(Borrow.lock, self)
        if not ok then
            self.fcBorrow = nil
            self.vehiclesToLoad = shared
            log("WARNING: options left out, the contract starts normally and costs nothing extra: %s", tostring(err))
        end

        originalPrepare(self, spawnVehicles, ...)

        if self.fcBorrow ~= nil then
            safely("the log line", function()
                log("%s %s, set %s, %d machines", Borrow.missionName(self), costText(self),
                    tostring(self.fcBorrow.group), #self.vehiclesToLoad)
                for filename, choices in pairs(self.fcBorrow.machines) do
                    log("  asked for %s: %s", shortFile(filename), choicesText(choices))
                end
                if signature(shared) ~= before then
                    log("WARNING: the machine list shared by all contracts was changed")
                else
                    log("  the machine list shared by all contracts is unchanged")
                end
            end)
        end
    end

    -- The typed values of the one machine being spawned right now.
    local pendingData = nil

    local originalSetConfigurations = VehicleLoadingData.setConfigurations
    VehicleLoadingData.setConfigurations = function(self, configurations, ...)
        originalSetConfigurations(self, configurations, ...)
        if pendingData ~= nil then
            local data = self.configurationData or {}
            for row, values in pairs(pendingData) do
                data[row] = table.clone(values, math.huge)
            end
            self:setConfigurationData(data)
        end
    end

    local originalSpawnVehicle = AbstractMission.spawnVehicle
    AbstractMission.spawnVehicle = function(self, info, ...)
        if self.fcCheckAfterLoad then
            self.fcRespawned = (self.fcRespawned or 0) + 1
        end
        if info.fcData == nil then
            return originalSpawnVehicle(self, info, ...)
        end
        pendingData = info.fcData
        local ok, err = pcall(originalSpawnVehicle, self, info, ...)
        pendingData = nil
        if not ok then
            error(err, 0)
        end
    end

    local originalOnSpawned = AbstractMission.onSpawnedVehicle
    AbstractMission.onSpawnedVehicle = function(self, vehicles, loadState, loadingInfo, ...)
        originalOnSpawned(self, vehicles, loadState, loadingInfo, ...)
        if self.fcBorrow == nil and not Borrow.testUsed then
            return
        end
        safely("measuring a machine", function()
            local info = loadingInfo ~= nil and loadingInfo.vehicleInfo or {}
            if loadState ~= VehicleLoadingState.OK then
                log("WARNING: %s could not be loaded (state %s); the contract fails, as in the base game",
                    shortFile(info.filename), tostring(loadState))
                return
            end
            for _, vehicle in ipairs(vehicles) do
                if not vehicle.isDeleted then
                    local text, wrong = measure(vehicle, info.fcWanted)
                    log("%s spawned with %s", vehicleName(vehicle), text)
                    if wrong ~= nil then
                        log("WARNING: %s is NOT as asked: %s", vehicleName(vehicle), wrong)
                    elseif info.fcWanted ~= nil then
                        log("  %s: as asked", vehicleName(vehicle))
                    end
                end
            end
        end)
    end

    -- A borrowed machine that was reset, or reloaded by Store Options.
    local originalOnReset = AbstractMission.onVehicleReset
    AbstractMission.onVehicleReset = function(self, oldVehicle, newVehicle, ...)
        local mine = self.fcBorrow ~= nil and table.find(self.vehicles, oldVehicle) ~= nil
        originalOnReset(self, oldVehicle, newVehicle, ...)
        if mine then
            safely("measuring a machine", function()
                log("%s: %s was rebuilt, %d of %d machines; now %s", Borrow.missionName(self), vehicleName(newVehicle),
                    #self.vehicles, #self.vehiclesToLoad, (measure(newVehicle)))
            end)
        end
    end

    -- Room at the shop is only needed for the machines that really come. The window sets
    -- spawnCheck while it hands over to the game.
    local originalSpawnSpace = AbstractMission.isSpawnSpaceAvailable
    AbstractMission.isSpawnSpaceAvailable = function(self, ...)
        local check = Borrow.spawnCheck
        if check == nil or check.mission ~= self then
            return originalSpawnSpace(self, ...)
        end
        local shared = self.vehiclesToLoad
        self.vehiclesToLoad = check.list
        local ok, result = pcall(originalSpawnSpace, self, ...)
        self.vehiclesToLoad = shared
        if not ok then
            error(result, 0)
        end
        return result
    end

    local originalDismiss = AbstractMission.dismiss
    AbstractMission.dismiss = function(self, ...)
        if self.fcBorrow == nil or not self.isServer or self.status == MissionStatus.DISMISSED then
            return originalDismiss(self, ...)
        end
        local farm = g_farmManager:getFarmById(self.farmId)
        local moneyBefore = farm ~= nil and farm.money or 0
        local text = safely("the log line", function()
            return string.format("pays $%.0f, %s", self:getActualReward(),
                self.spawnedVehicles and costText(self) or "no lease cost")
        end)
        originalDismiss(self, ...)
        log("%s collected: %s, farm money changed by $%.0f", Borrow.missionName(self), tostring(text),
            (farm ~= nil and farm.money or 0) - moneyBefore)
    end
end

--------------------------------------------------------------------------------
-- Savegame (server)
--------------------------------------------------------------------------------
--
-- In FS25_SCG_FlexibleContracts.xml, next to the settings:
--
--     <borrowed>
--         <contract uniqueId="mission..." group="3" fee="70" leftOut="3 4">
--             <machine filename="..." capacity="l100000" speed="mph20"/>
--         <setup farmId="1" filename="..." capacity="fit" speed="mph20"/>
--
-- The game's own missions.xml keeps the set number and the machines' ids, and each machine keeps
-- its own options in vehicles.xml. What is missing there is the extra cost and which options a
-- machine should get if the game has to spawn it again.
--
-- This file is also written when somebody leaves the settings page, missions.xml is not. So the
-- contracts are only collected when the game really saves (takeSnapshot), or this file would be
-- ahead of missions.xml after a quit without saving.

function Borrow.registerXMLPaths(schema, key)
    local contract = key .. ".borrowed.contract(?)"
    schema:register(XMLValueType.STRING, contract .. "#uniqueId", "Contract id")
    schema:register(XMLValueType.INT, contract .. "#group", "Machine set")
    schema:register(XMLValueType.INT, contract .. "#fee", "Extra lease cost")
    schema:register(XMLValueType.STRING, contract .. "#leftOut", "Machines of the set that were left out")
    schema:register(XMLValueType.STRING, contract .. ".machine(?)#filename", "Machine")
    for _, row in ipairs(Borrow.ROWS) do
        schema:register(XMLValueType.STRING, contract .. ".machine(?)#" .. row, "Chosen " .. row)
    end
    local setup = key .. ".borrowed.setup(?)"
    schema:register(XMLValueType.INT, setup .. "#farmId", "Farm")
    schema:register(XMLValueType.STRING, setup .. "#filename", "Machine")
    for _, row in ipairs(Borrow.ROWS) do
        schema:register(XMLValueType.STRING, setup .. "#" .. row, "Saved " .. row)
    end
end

function Borrow.takeSnapshot()
    local contracts = {}
    for _, mission in ipairs(g_missionManager.missions) do
        local uniqueId = mission:getUniqueId()
        if mission.fcBorrow ~= nil and uniqueId ~= nil then
            contracts[uniqueId] = mission.fcBorrow
        end
    end
    Borrow.savedContracts = contracts
end

function Borrow.writeToXML(xmlFile, key)
    local index = 0
    for uniqueId, borrow in pairs(Borrow.savedContracts) do
        local contractKey = string.format("%s.borrowed.contract(%d)", key, index)
        xmlFile:setValue(contractKey .. "#uniqueId", uniqueId)
        if borrow.group ~= nil then
            xmlFile:setValue(contractKey .. "#group", borrow.group)
        end
        xmlFile:setValue(contractKey .. "#fee", borrow.fee)
        if borrow.leftOut ~= nil and #borrow.leftOut > 0 then
            xmlFile:setValue(contractKey .. "#leftOut", table.concat(borrow.leftOut, " "))
        end
        local machineIndex = 0
        for filename, choices in pairs(borrow.machines) do
            local machineKey = string.format("%s.machine(%d)", contractKey, machineIndex)
            xmlFile:setValue(machineKey .. "#filename", NetworkUtil.convertToNetworkFilename(filename))
            for row, id in pairs(choices) do
                xmlFile:setValue(machineKey .. "#" .. row, id)
            end
            machineIndex = machineIndex + 1
        end
        index = index + 1
    end

    local setupIndex = 0
    for farmId, setups in pairs(Borrow.setups) do
        for filename, choices in pairs(setups) do
            local setupKey = string.format("%s.borrowed.setup(%d)", key, setupIndex)
            xmlFile:setValue(setupKey .. "#farmId", farmId)
            xmlFile:setValue(setupKey .. "#filename", NetworkUtil.convertToNetworkFilename(filename))
            for row, id in pairs(choices) do
                xmlFile:setValue(setupKey .. "#" .. row, id)
            end
            setupIndex = setupIndex + 1
        end
    end
end

local function readChoices(xmlFile, key)
    local choices = {}
    for _, row in ipairs(Borrow.ROWS) do
        choices[row] = xmlFile:getValue(key .. "#" .. row)
    end
    return choices
end

--- farm id -> machine file -> choices, and how many machines that is.
function Borrow.readSetups(xmlFile, key)
    local setups, count = {}, 0
    for _, setupKey in xmlFile:iterator(key .. ".borrowed.setup") do
        local farmId, filename = xmlFile:getValue(setupKey .. "#farmId"), xmlFile:getValue(setupKey .. "#filename")
        local choices = readChoices(xmlFile, setupKey)
        if farmId ~= nil and filename ~= nil and next(choices) ~= nil then
            setups[farmId] = setups[farmId] or {}
            setups[farmId][NetworkUtil.convertFromNetworkFilename(filename)] = choices
            count = count + 1
        end
    end
    return setups, count
end

function Borrow.readFromXML(xmlFile, key)
    local contracts, count = {}, 0
    for _, contractKey in xmlFile:iterator(key .. ".borrowed.contract") do
        local uniqueId = xmlFile:getValue(contractKey .. "#uniqueId")
        local fee = xmlFile:getValue(contractKey .. "#fee")
        if uniqueId ~= nil and fee ~= nil then
            local machines = {}
            for _, machineKey in xmlFile:iterator(contractKey .. ".machine") do
                local filename = xmlFile:getValue(machineKey .. "#filename")
                if filename ~= nil then
                    machines[NetworkUtil.convertFromNetworkFilename(filename)] = readChoices(xmlFile, machineKey)
                end
            end
            local leftOut = {}
            for index in string.gmatch(xmlFile:getValue(contractKey .. "#leftOut") or "", "%d+") do
                table.insert(leftOut, tonumber(index))
            end
            contracts[uniqueId] = { fee = math.max(0, fee), group = xmlFile:getValue(contractKey .. "#group"),
                machines = machines, leftOut = leftOut }
            count = count + 1
        end
    end
    return contracts, count
end

function Borrow.loadSaved()
    if not FlexibleContracts.ownsSettingsFile() then
        return
    end
    local path = FlexibleContracts.getSettingsReadPath()
    if path == nil or not fileExists(path) then
        return
    end
    local xmlFile = XMLFile.load("flexibleContractsBorrowed", path, FlexibleContracts.xmlSchema)
    if xmlFile == nil then
        return
    end
    local ok, contracts, count = pcall(Borrow.readFromXML, xmlFile, FlexibleContracts.XML_KEY)
    local okSetups, setups, setupCount = pcall(Borrow.readSetups, xmlFile, FlexibleContracts.XML_KEY)
    xmlFile:delete()
    if okSetups then
        Borrow.setups = setups
        Borrow.setupsRevision = Borrow.setupsRevision + 1
        if setupCount > 0 then
            log("%d saved setup(s) in the savegame", setupCount)
        end
    else
        log("WARNING: the saved setups could not be read: %s", tostring(setups))
    end
    if not ok then
        error(contracts, 0)
    end
    Borrow.savedContracts = contracts
    if count > 0 then
        log("%d running contract(s) with options in the savegame", count)
    end
end

--- Put the options back on a contract that was just read from the savegame. The price is the one
--- agreed at the start, whatever the settings say now.
function Borrow.restore(mission)
    local saved = mission:getUniqueId() ~= nil and Borrow.savedContracts[mission:getUniqueId()] or nil
    if saved == nil or not mission:getWasStarted() then
        return
    end
    Borrow.coverClass(mission:class())
    mission.fcBorrow = { fee = saved.fee, group = saved.group, machines = saved.machines, leftOut = saved.leftOut }
    if saved.group ~= mission.vehicleGroupIdentifier then
        log("WARNING: %s came back with machine set %s instead of %s", Borrow.missionName(mission),
            tostring(mission.vehicleGroupIdentifier), tostring(saved.group))
    end
    if mission.vehiclesToLoad ~= nil then
        mission.vehiclesToLoad = Borrow.plan(mission.vehiclesToLoad, saved.machines, nil, saved.leftOut).list
    end
    mission.fcCheckAfterLoad = mission.spawnedVehicles
end

function Borrow.installRestore()
    -- Missions are read after loadMapFinished, so loadSaved has run by now. The contract types
    -- all come through here by way of superClass(), and before the first update, which is where
    -- the game spawns machines that went missing.
    local originalLoad = AbstractMission.loadFromXMLFile
    AbstractMission.loadFromXMLFile = function(self, ...)
        local loaded = originalLoad(self, ...)
        if loaded then
            safely("putting a contract's options back", Borrow.restore, self)
        end
        return loaded
    end

    -- Once per loaded contract, when the game has found (or spawned again) all its machines.
    local originalUpdate = AbstractMission.update
    AbstractMission.update = function(self, dt, ...)
        originalUpdate(self, dt, ...)
        -- The game waits for good for a machine whose saved id isn't there any more.
        if self.fcCheckAfterLoad and self.pendingVehicleUniqueIds ~= nil then
            self.fcWaited = (self.fcWaited or 0) + (dt or 0)
            if self.fcWaited > 30000 then
                self.fcCheckAfterLoad = false
                log("WARNING: %s: %d of its %d machines are not in the savegame", Borrow.missionName(self),
                    #self.pendingVehicleUniqueIds, #self.vehiclesToLoad)
            end
            return
        end
        if self.fcCheckAfterLoad and not self.tryToAddMissingVehicles and #self.pendingVehicleLoadingData == 0 then
            self.fcCheckAfterLoad = false
            safely("the check after loading", function()
                log("after loading: %s %s, %d of %d machines, %d spawned again", Borrow.missionName(self), costText(self),
                    #self.vehicles, #self.vehiclesToLoad, self.fcRespawned or 0)
                for _, vehicle in ipairs(self.vehicles) do
                    log("  %s has %s", vehicleName(vehicle), (measure(vehicle)))
                end
            end)
        end
    end
end

--------------------------------------------------------------------------------
-- Test commands
--------------------------------------------------------------------------------

local TEST_IDS = { capacity = { "x2", "l100000", "l250000" }, tank = { "l50000" }, width = {}, speed = { "mph20" }, usage = { "u050" } }

--- One changed step on every row of every machine.
function Borrow.testChoices(infos)
    local choicesByFile = {}
    for _, info in ipairs(infos or {}) do
        local options = Borrow.optionsFor(info)
        if options ~= nil then
            local choices = {}
            for row, entry in pairs(options) do
                choices[row] = entry.list[1].id
                for _, wantedId in ipairs(TEST_IDS[row]) do
                    local found = false
                    for _, option in ipairs(entry.list) do
                        found = found or option.id == wantedId
                    end
                    if found then
                        choices[row] = wantedId
                        break
                    end
                end
            end
            choicesByFile[info.filename] = choices
        end
    end
    return choicesByFile
end

function Borrow:consoleTest(argument)
    if g_server == nil or g_missionManager == nil then
        return "Only in your own game, not on a server"
    end
    if argument == "off" then
        Borrow.testMode = false
        log("test options OFF, new contracts lend normal machines")
        return "Test options OFF"
    end
    local api = Borrow.getApi()
    if api == nil then
        log("test: Store Options 0.9.16.0 or newer not found")
        return "Store Options 0.9.16.0 or newer is needed"
    end
    Borrow.testMode = true
    Borrow.testUsed = true
    log("test options ON (%s, connector version %d)", Borrow.BUILD, api.VERSION)

    -- Name a few contracts that together have every kind of row.
    local seen, picks = {}, {}
    for _, mission in ipairs(g_missionManager.missions) do
        if mission.status == MissionStatus.CREATED and mission.vehiclesToLoad ~= nil then
            local isNew, parts = false, {}
            for filename, choices in pairs(Borrow.testChoices(mission.vehiclesToLoad)) do
                table.insert(parts, shortFile(filename) .. " (" .. choicesText(choices) .. ")")
                for row in pairs(choices) do
                    isNew = isNew or not seen[row]
                    seen[row] = true
                end
            end
            if #parts > 0 then
                log("  %s: %s", Borrow.missionName(mission), table.concat(parts, "; "))
                if isNew then
                    table.insert(picks, Borrow.missionName(mission))
                end
            end
        end
    end
    if #picks == 0 then
        return "Test options ON, but no contract on the board lends a machine with options"
    end
    return "Test options ON. Borrow Items on: " .. table.concat(picks, ", ")
end

function Borrow:consoleInfo()
    if g_missionManager == nil then
        return "No game loaded"
    end
    log("info (%s): Store Options connector %s, test options %s", Borrow.BUILD,
        Borrow.getApi() ~= nil and "found" or "NOT found", Borrow.testMode and "ON" or "OFF")
    local count, lentFiles = 0, {}
    for _, mission in ipairs(g_missionManager.missions) do
        if mission:getWasStarted() and mission.vehiclesToLoad ~= nil and mission.spawnedVehicles then
            count = count + 1
            log("%s: %s, %d of %d machines%s", Borrow.missionName(mission), costText(mission),
                #mission.vehicles, #mission.vehiclesToLoad, mission.fcBorrow ~= nil and "" or ", no options")
            for _, vehicle in ipairs(mission.vehicles) do
                lentFiles[vehicle.configFileName] = true
                log("  %s has %s", vehicleName(vehicle), (measure(vehicle)))
            end
        end
    end
    -- The same machines bought in the shop must have stayed normal.
    for _, vehicle in ipairs(g_currentMission.vehicleSystem.vehicles) do
        if lentFiles[vehicle.configFileName] and vehicle.propertyState ~= VehiclePropertyState.MISSION then
            log("  not borrowed: %s has %s", vehicleName(vehicle), (measure(vehicle)))
        end
    end
    return string.format("%d contract(s) with borrowed machines, details in log.txt", count)
end

--------------------------------------------------------------------------------
-- Install
--------------------------------------------------------------------------------

--- At map load every contract type is registered, and other mods have put their own wrappers on
--- (BetterContracts' lease multiplier), so ours goes on the outside.
function Borrow.onMapLoaded()
    safely("reading the saved options", Borrow.loadSaved)
    safely("covering the lease costs", function()
        Borrow.coverClass(AbstractMission)
        for _, missionType in ipairs(g_missionManager.missionTypes) do
            Borrow.coverClass(missionType.classObject)
        end
    end)
    for _, step in ipairs(Borrow.mapLoadedSteps) do
        safely("getting ready", step)
    end
    log("ready (%s), Store Options connector %s", Borrow.BUILD, Borrow.getApi() ~= nil and "found" or "not found")
end

function Borrow.install()
    for _, name in ipairs({ "prepare", "spawnVehicle", "onSpawnedVehicle", "onVehicleReset", "dismiss",
        "getVehicleCosts", "loadFromXMLFile", "update", "isSpawnSpaceAvailable" }) do
        if AbstractMission == nil or AbstractMission[name] == nil then
            log("WARNING: AbstractMission.%s missing; options for borrowed machines are off", name)
            Borrow.onMapLoaded = function() end
            Borrow.isOff = true
            return
        end
    end
    if VehicleLoadingData == nil or VehicleLoadingData.setConfigurations == nil
        or VehicleLoadingData.setConfigurationData == nil then
        log("WARNING: VehicleLoadingData changed; options for borrowed machines are off")
        Borrow.onMapLoaded = function() end
        Borrow.isOff = true
        return
    end
    Borrow.registerXMLPaths(FlexibleContracts.xmlSchema, FlexibleContracts.XML_KEY)
    Borrow.installStart()
    Borrow.installRestore()
    if addConsoleCommand ~= nil then
        addConsoleCommand("fcBorrowTest", "Test options on every machine of the next contracts (off = stop)",
            "consoleTest", Borrow)
        addConsoleCommand("fcBorrowInfo", "Measure the borrowed machines of all running contracts",
            "consoleInfo", Borrow)
    end
end

Borrow.install()
