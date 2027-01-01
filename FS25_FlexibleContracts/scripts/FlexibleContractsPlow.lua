--
-- FlexibleContractsPlow
--
-- Plowing contracts can also lend a cultivator that Store Options has turned into a plow. The
-- machines are listed in missionVehicles/plowCultivators.xml, and those that need another mod's
-- tractor in a file of their own.
--
-- WHY IT WORKS
--   A plowing contract asks for a tool with PLOW work areas (PlowMission.lua:14) and for plowed
--   ground at the end. Store Options' Tool type option gives a cultivator both.
--
-- WHY IT IS DONE THIS WAY
--   * The sets are added to the game's own list, next to the normal plows. Without
--     BetterContracts a new contract picks one at random; with it they are lines in its list.
--     We never choose for the player.
--   * After MissionManager.loadMapData, so behind the sets of the map and of every other mod. A
--     contract saves and sends only the NUMBER of its set: in front, ours would move the others.
--   * Not without the option. The game's loader takes some other option when it can't find
--     "plow", and a cultivator that stays a cultivator can never finish the contract.
--   * When Store Options is removed later, a saved contract with one of these sets gets a normal
--     one from the game (AbstractMission.loadFromXMLFile).
--

FlexibleContractsPlow = {}
local Plow = FlexibleContractsPlow

Plow.MISSION = "plowMission"
-- In this order, new files at the end. mod: only with that mod, and file names without $ are
-- looked for in its folder (the game's loader takes one folder per file).
Plow.FILES = {
    { xml = "missionVehicles/plowCultivators.xml" },
    { xml = "missionVehicles/plowFendtMole.xml", mod = "FS25_Fendt_Mole" },
}
Plow.OPTION = "soToolType"
Plow.SAVE_ID = "plow"
Plow.MOD_DIR = g_currentModDirectory

local function log(fmt, ...)
    FlexibleContracts.log("plowing: " .. fmt, ...)
end

--- The number of Tool type "Plow" on this machine, or nil when it has no such option.
function Plow.optionNumber(filename)
    local storeItem = g_storeManager:getItemByXMLFilename(filename)
    local items = storeItem ~= nil and storeItem.configurations ~= nil and storeItem.configurations[Plow.OPTION] or nil
    for index, item in ipairs(items or {}) do
        if item.saveId == Plow.SAVE_ID then
            return index
        end
    end
    return nil
end

--- Is this machine of a set a cultivator set to Plow?
function Plow.isPlow(info)
    local chosen = info.configurations ~= nil and info.configurations[Plow.OPTION] or nil
    return chosen ~= nil and chosen == Plow.optionNumber(info.filename)
end

--- What is wrong with one option of a machine, or nil. The game doesn't check numbers, so an engine
--- another mod no longer has would only show up as an error when the machine is lent.
local function optionProblem(filename, name, id)
    local storeItem = g_storeManager:getItemByXMLFilename(filename)
    if storeItem == nil then
        return tostring(filename) .. " is not in the shop"
    elseif name == Plow.OPTION then
        return Plow.optionNumber(filename) == nil and tostring(filename) .. " has no Tool type Plow" or nil
    end
    local items = storeItem.configurations ~= nil and storeItem.configurations[name] or nil
    if tonumber(id) ~= nil and (items == nil or items[tonumber(id)] == nil) then
        return string.format("%s has no %s %s", tostring(filename), tostring(name), tostring(id))
    end
    return nil
end

--- True when every set in the file has a tool that can become a plow, else false + the reason.
function Plow.check(path, baseDirectory)
    local xmlFile = XMLFile.load("FlexibleContractsPlow", path, MissionManager.xmlSchema)
    if xmlFile == nil then
        return false, "the list of machines could not be read"
    end
    local problem = nil
    for _, missionKey in xmlFile:iterator("missionVehicles.mission") do
        for _, groupKey in xmlFile:iterator(missionKey .. ".group") do
            local tools = 0
            for _, vehicleKey in xmlFile:iterator(groupKey .. ".vehicle") do
                local filename = Utils.getFilename(xmlFile:getValue(vehicleKey .. "#filename"), baseDirectory)
                for _, configKey in xmlFile:iterator(vehicleKey .. ".configuration") do
                    local name = xmlFile:getValue(configKey .. "#name")
                    tools = tools + (name == Plow.OPTION and 1 or 0)
                    problem = problem or optionProblem(filename, name, xmlFile:getValue(configKey .. "#id"))
                end
            end
            if tools == 0 then
                problem = problem or (groupKey .. " has no tool set to Plow")
            end
        end
    end
    xmlFile:delete()
    return problem == nil, problem
end

--- How many sets there are per field size, and that as text for the log.
local function countSets(manager)
    local total, parts = 0, {}
    for _, size in ipairs({ "small", "medium", "large" }) do
        local count = #((manager.missionVehicles[Plow.MISSION] or {})[size] or {})
        total = total + count
        table.insert(parts, string.format("%s %d", size, count))
    end
    return total, table.concat(parts, ", ")
end

--- Add the sets of one file, or say in the log why not.
local function addFile(manager, file)
    local baseDirectory = Plow.MOD_DIR
    if file.mod ~= nil then
        baseDirectory = g_modIsLoaded[file.mod] and g_modNameToDirectory[file.mod] or nil
        if baseDirectory == nil then
            return
        end
    end
    local path = Utils.getFilename(file.xml, Plow.MOD_DIR)
    local usable, reason = Plow.check(path, baseDirectory)
    if not usable then
        log("nothing added from %s: %s", file.xml, tostring(reason))
        return
    end
    local before = countSets(manager)
    manager:loadVehicleGroups(path, baseDirectory)
    local after, text = countSets(manager)
    if after == before then
        -- BetterContracts does this when the player has a machine list of their own.
        log("nothing added from %s: another mod keeps its own list of machines", file.xml)
    else
        log("%d set(s) with a cultivator set to Plow added%s, sets now: %s", after - before,
            file.mod ~= nil and " with " .. file.mod or "", text)
    end
end

function Plow.addSets(manager)
    if FlexibleContracts.storeOptionsMod() == nil then
        log("Store Options is not installed, contracts lend the normal plows only")
        return
    end
    if manager.missionVehicles == nil or manager.missionVehicles[Plow.MISSION] == nil then
        log("this map lends no machines for plowing contracts, nothing added")
        return
    end
    for _, file in ipairs(Plow.FILES) do
        addFile(manager, file)
    end
end

if MissionManager ~= nil and MissionManager.loadMapData ~= nil then
    MissionManager.loadMapData = Utils.appendedFunction(MissionManager.loadMapData, function(manager)
        local ok, err = pcall(Plow.addSets, manager)
        if not ok then
            log("WARNING: adding the cultivators failed: %s", tostring(err))
        end
    end)
end
