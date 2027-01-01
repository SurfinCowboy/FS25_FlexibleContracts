--
-- FlexibleContracts
--
-- Lets a baling contract be worked with whatever picks the swath up: a round baler, a
-- square baler, or a forage wagon. The game used to be relaxed about this; it is not now.
--
-- HOW THE RESTRICTION ACTUALLY WORKS
--
-- Every field mission carries a set of permitted work area types, and one gate reads it:
--
--     -- AbstractFieldMission.lua:608
--     function AbstractFieldMission:getIsWorkAllowed(farmId, x, z, workAreaType, vehicle)
--         return self:getIsRunning() and (workAreaType == nil or self.workAreaTypes[workAreaType])
--     end
--
-- The set is keyed by work area type -- PlowMission.lua:30 builds {[WorkAreaType.PLOW]=true}
-- -- and there is a single caller, MissionManager:getIsMissionWorkAllowed (:691).
--
-- Note what the parent does NOT do: it never looks at bale shape. But BaleMission overrides
-- getIsWorkAllowed with its own version, and that override is where the round/square rule
-- lives. Confirmed empirically -- flipping a contract's needRoundbaler let a round baler
-- work a square contract.
--
-- BaleMission itself is not in the decompiled dump (missions/field/ has only Plow, Sow and
-- StonePick), so we cannot read that override. We do not need to: replacing it with the
-- parent's logic drops the shape rule, and widening the accepted types adds the forage
-- wagon. One function, both problems.
--
-- WHY THIS WRITES NOTHING
--
-- The obvious alternative was editing each mission's workAreaTypes table, or its
-- needRoundbaler flag, in place. Both are saved (BaleMission.saveToXMLFile), so both would
-- leave permanent marks on the savegame and would have to be undone if the mod were
-- removed. Deciding inside the gate instead means mission state is never touched: delete
-- this mod and every contract behaves exactly as the base game intends, immediately.
--

FlexibleContracts = {}

FlexibleContracts.MOD_NAME = g_currentModName
FlexibleContracts.installed = false

local function log(fmt, ...)
    if select("#", ...) > 0 then
        print("[FlexibleContracts] " .. string.format(fmt, ...))
    else
        print("[FlexibleContracts] " .. tostring(fmt))
    end
end

FlexibleContracts.log = log

-- Routine per-bale/per-contract activity. Silent unless debugLogging is on. Never use this
-- for a warning: a problem the player cannot see is worse than a noisy log. Referencing
-- FlexibleContracts.settings here (defined further down the file) is safe -- debugLog is
-- only ever called later, from hooks that fire well after the whole file has run once.
local function debugLog(fmt, ...)
    if FlexibleContracts.settings.debugLogging then
        log(fmt, ...)
    end
end

FlexibleContracts.debugLog = debugLog

--- Reach a global belonging to ANOTHER mod.
--
-- Every mod runs in its own Lua environment, so writing `BetterContracts` here gets nil no
-- matter how plainly that mod is running. fcInfo and fcWhy both did exactly that, reporting
-- "not present" for a mod sitting in the same game changing the same rewards -- and fcWhy's
-- copy was worse, since BetterContracts' finishField setting is often the real answer to the
-- question fcWhy exists to answer.
--
-- The engine keys each mod environment by name in _G; BaseMission.lua:293 reaches across the
-- same way with _G[modName].g_onCreateUtil. g_modIsLoaded is checked first because that is
-- how BetterContracts itself tests for other mods (betterContracts.lua:163).
function FlexibleContracts.otherModGlobal(modName, globalName)
    if modName == nil or g_modIsLoaded == nil or not g_modIsLoaded[modName] then
        return nil
    end

    -- PLAIN indexing, not rawget(_G, modName). Confirmed live 2026-09-18: g_modIsLoaded
    -- correctly reported BetterContracts loaded, but rawget(_G, "FS25_BetterContracts")
    -- came back nil regardless -- yet the engine's OWN cross-mod reach
    -- (BaseMission.lua:293, _G[modName].g_onCreateUtil.activateOnCreateFunctions(), called
    -- unconditionally for every loaded mod at map load) uses plain _G[modName] and clearly
    -- works, or no mod's onCreate functions would ever run. rawget deliberately skips any
    -- __index metatable fallback -- if each mod's own _G is a private table that only
    -- reaches another mod's environment THROUGH such a fallback, rawget was silently
    -- defeating the one mechanism that makes this work at all. This was never actually
    -- confirmed working before tonight; the original comment cited the right engine
    -- reference but the implementation didn't match it.
    local environment = _G[modName]
    if type(environment) ~= "table" then
        return nil
    end

    return environment[globalName]
end

--- The names Store Options can have: the new one, and the one it had up to 0.9.16.0.
FlexibleContracts.STORE_OPTIONS_MODS = { "FS25_SCG_StoreOptions", "FS25_StoreOptions" }

--- The name Store Options is loaded under, or nil when it is not there.
function FlexibleContracts.storeOptionsMod()
    for _, modName in ipairs(FlexibleContracts.STORE_OPTIONS_MODS) do
        if g_modIsLoaded ~= nil and g_modIsLoaded[modName] then
            return modName
        end
    end
    return nil
end

--- BetterContracts' live config, or nil if it is not running.
function FlexibleContracts.betterContractsConfig()
    local mod = FlexibleContracts.otherModGlobal("FS25_BetterContracts", "BetterContracts")
    if mod ~= nil and type(mod.config) == "table" then
        return mod.config
    end
    return nil
end

-- Work area types accepted on a contract IN ADDITION to whatever the mission itself lists,
-- per mission type, each behind its own setting.
--
-- RESOLVED BY NAME, NEVER BY NUMBER. WorkAreaType entries are registered while vehicle types
-- load, which happens after mods are loaded -- so reading them at file scope gets nil, and
-- writing the indices down as literals (BALER = 1, COMBINECHOPPER = 2, ...) bakes in a
-- registration order that any mod adding a work area type can shift.
FlexibleContracts.WIDENING = {
    {
        setting  = "widenBaling",
        missions = { "baleMission" },
        -- BALER is what drops the round/square rule: both shapes report the same work area
        -- type, so the shape check was never in here to begin with.
        types    = { "BALER", "FORAGEWAGON", "WINDROWER" },

        -- NOT OPTIONAL. This is what the mod is for, so it gets no switch: never read from
        -- or written to the settings file, and no row on the settings page.
        --
        -- It briefly had all three, because giving every widening a switch made them
        -- bisectable while they were untested. That is a reason for a developer affordance,
        -- not a reason to put "turn this mod off" third in a player's settings list.
        alwaysOn = true,
    },
    {
        setting  = "strawFromHarvest",
        missions = { "harvestMission" },
        types    = { "BALER", "FORAGEWAGON", "WINDROWER" },
    },
    {
        setting  = "swathingForHarvest",
        missions = { "harvestMission" },
        types    = { "MOWER" },
    },
    {
        setting  = "grassFromMowing",
        missions = { "mowMission" },
        types    = { "BALER", "FORAGEWAGON", "WINDROWER", "TEDDER" },
    },
    {
        setting  = "hayFromTedder",
        missions = { "tedderMission" },
        types    = { "BALER", "FORAGEWAGON", "WINDROWER" },
    },
    {
        setting  = "stonePicking",
        missions = { "plowMission", "cultivateMission", "sowMission" },
        types    = { "STONEPICKER" },
    },
    {
        setting  = "cultivateOnSow",
        -- For when you sow the wrong crop and want to start again.
        missions = { "sowMission" },
        types    = { "CULTIVATOR" },
    },
}

-- missionTypeName -> { [workAreaTypeIndex] = name }. Rebuilt whenever settings change.
FlexibleContracts.widenCache = nil
FlexibleContracts.warnedTypeNames = {}

function FlexibleContracts.invalidateWidening()
    FlexibleContracts.widenCache = nil
end

--- Which extra work area types does this mission type accept right now?
function FlexibleContracts.getExtraTypesFor(missionTypeName)
    if missionTypeName == nil or WorkAreaType == nil then
        return nil
    end

    if FlexibleContracts.widenCache == nil then
        local cache = {}

        for _, rule in ipairs(FlexibleContracts.WIDENING) do
            if rule.alwaysOn or FlexibleContracts.settings[rule.setting] == true then
                for _, missionName in ipairs(rule.missions) do
                    cache[missionName] = cache[missionName] or {}

                    for _, typeName in ipairs(rule.types) do
                        local typeIndex = WorkAreaType[typeName]
                        if typeIndex ~= nil then
                            cache[missionName][typeIndex] = typeName
                        elseif not FlexibleContracts.warnedTypeNames[typeName] then
                            -- Once per name, not once per rule: several rules list the same
                            -- types and a missing one would otherwise warn repeatedly.
                            FlexibleContracts.warnedTypeNames[typeName] = true
                            log("WARNING: work area type '%s' is not registered; it will " ..
                                "not be accepted on any contract", typeName)
                        end
                    end
                end
            end
        end

        FlexibleContracts.widenCache = cache
    end

    return FlexibleContracts.widenCache[missionTypeName]
end

--- Mission type name, cheaply. BetterContracts reads self.type.name the same way (:119).
local function missionTypeName(mission)
    if type(mission) ~= "table" or type(mission.type) ~= "table" then
        return nil
    end
    return mission.type.name
end

--- Should WE drop the running-check refusal on a FINISHED contract ourselves?
--
-- Relying solely on BetterContracts' own "complete contract field" option
-- (config.finishField, scripts/options.lua:90) for this is exactly what caused the
-- confusion 2026-09-17: keepFinishedFieldAccess restores the field to the mission map, but
-- was never what let you keep WORKING it -- that always needed BetterContracts installed
-- AND that one setting on, with nothing telling you so. Our own keepFinishedFieldWorkable
-- setting below means this now works with or without BetterContracts at all.
--
-- But if BOTH would act on the same decision, only one should -- doing the identical
-- status-faking trick twice, in whichever order the two mods' wrappers happen to nest,
-- risks the two disagreeing or masking each other's bugs in a way neither author tested
-- for. BetterContracts wins when it is already handling it: our own setting simply has no
-- effect in that case, same as it would have looked to Surfin before this existed.
function FlexibleContracts.shouldAllowFinishedFieldWork()
    if not FlexibleContracts.settings.keepFinishedFieldWorkable then
        return false
    end

    local config = FlexibleContracts.betterContractsConfig()
    if config ~= nil and config.finishField == true then
        return false
    end

    return true
end

--- Widen the accepted work area types for every field contract, in ONE place.
--
-- Hooked on AbstractFieldMission rather than per class, because all 14 field mission types
-- inherit from it and only BaleMission overrides getIsWorkAllowed at all. One wrapper covers
-- harvest, mow, tedder, plough, cultivate, sow and the rest without naming them.
--
-- Same shape as the BaleMission replacement below and for the same reason: ask the original,
-- and when it refuses one of OUR types, re-ask it with workAreaType = nil to inherit its own
-- answer to "may work happen here at all". That keeps BetterContracts' finishField option
-- working rather than freezing a copy of the running rule.
function FlexibleContracts.installWidening()
    if AbstractFieldMission == nil or AbstractFieldMission.getIsWorkAllowed == nil then
        log("WARNING: AbstractFieldMission.getIsWorkAllowed missing; contracts will only " ..
            "accept the tools the base game allows")
        return false
    end

    local original = AbstractFieldMission.getIsWorkAllowed

    -- Ask `original`, and if it refuses AND the mission is FINISHED AND
    -- shouldAllowFinishedFieldWork() says we should override that, ask it again with the
    -- mission's status temporarily faked as RUNNING for the duration of that one call.
    -- Deliberately does NOT reimplement the decision itself (no local
    -- "workAreaType == nil or self.workAreaTypes[workAreaType]" copy, unlike
    -- BetterContracts' own version of this trick) -- lying about the one fact getIsRunning()
    -- reads means every other rule a subclass adds (BaleMission's bale-shape check today,
    -- anything GIANTS or another mod adds later) still runs exactly as it would mid-contract.
    -- Always restored via the pcall's own return, not a manual guard: pcall never lets an
    -- error skip past the restore line below.
    local function ask(self, farmId, x, z, workAreaType, vehicle)
        local ok, allowed = pcall(original, self, farmId, x, z, workAreaType, vehicle)
        if ok and allowed then
            return true
        end

        if MissionStatus ~= nil and self.status == MissionStatus.FINISHED
            and FlexibleContracts.shouldAllowFinishedFieldWork() then
            local savedStatus = self.status
            self.status = MissionStatus.RUNNING
            local okFinished, allowedFinished = pcall(original, self, farmId, x, z, workAreaType, vehicle)
            self.status = savedStatus
            return okFinished and allowedFinished == true
        end

        return false
    end

    AbstractFieldMission.getIsWorkAllowed = function(self, farmId, x, z, workAreaType, vehicle)
        if ask(self, farmId, x, z, workAreaType, vehicle) then
            return true
        end

        if workAreaType == nil then
            return false
        end

        local extra = FlexibleContracts.getExtraTypesFor(missionTypeName(self))
        if extra == nil or extra[workAreaType] == nil then
            return false
        end

        return ask(self, farmId, x, z, nil, vehicle)
    end

    FlexibleContracts.wideningRef = AbstractFieldMission.getIsWorkAllowed
    return true
end

--- Put our wrapper back on the outside if another mod wrapped the same function after us.
--
-- Runs at map load, when every mod has finished hooking. Wrapping twice is harmless: each
-- layer only ever turns a refusal of one of OUR types into "may work happen here at all".
function FlexibleContracts.ensureWideningOutermost()
    if AbstractFieldMission == nil or FlexibleContracts.wideningRef == nil
        or AbstractFieldMission.getIsWorkAllowed == FlexibleContracts.wideningRef then
        return
    end

    FlexibleContracts.installWidening()
    log("another mod also changes the contract work check; ours now runs on top of it")
end

--- Replacement for BaleMission:getIsWorkAllowed.
--
-- The original, now that we can actually read it:
--
--     function BaleMission:getIsWorkAllowed(farmId, x, z, workAreaType, vehicle)
--         if not BaleMission:superClass().getIsWorkAllowed(self, ...) then return false end
--         if vehicle == nil or vehicle.getIsRoundBaler == nil then return true end
--         return vehicle:getIsRoundBaler() == self.needRoundbaler
--     end
--
-- Only the last line is the bale-shape rule, and note the middle one: a forage wagon has no
-- getIsRoundBaler, so shape never blocked it -- workAreaTypes did. That matches what we saw
-- in game before we could read this.
--
-- ASK THE PARENT, NEVER RE-IMPLEMENT IT.
--
-- This used to start with its own getIsRunning() check and return false early. Redundant --
-- the parent tests that too -- and worse than redundant, because BetterContracts implements
-- its "complete contract field" option by overwriting that very function to DROP the running
-- test (scripts/options.lua:90):
--
--     function getIsWorkAllowed(self, superf, _,_,_, workAreaType)
--         if BetterContracts.config.finishField then
--             return workAreaType==nil or self.workAreaTypes[workAreaType]
--         else
--             return superf(self, _,_,_, workAreaType)
--         end
--     end
--
-- Our early return fired first, so with the option ON the field still locked at 100%. Copying
-- another layer's rule freezes it at the moment you copied it; asking inherits every later
-- change, from Giants or from another mod.
--
-- Hence the second call below. When the parent refuses one of our widened types we re-ask it
-- with workAreaType = nil, which is the parent's own answer to "may work happen here at all"
-- -- getIsRunning() normally, plain true when BetterContracts is relaxing it. We get to widen
-- the type set without ever owning the policy about when a mission is workable.
-- WHY THIS STILL EXISTS ALONGSIDE installWidening
--
-- installWidening hooks AbstractFieldMission, which covers the type set for every contract.
-- It cannot drop the bale SHAPE rule, because that rule runs after the parent has already
-- answered:
--
--     if not BaleMission:superClass().getIsWorkAllowed(self, ...) then return false end
--     ...
--     return vehicle:getIsRoundBaler() == self.needRoundbaler   -- <- after the parent
--
-- So a round baler on a square contract gets past the widened type set and is then refused
-- here. Dropping the shape rule needs this override on BaleMission itself.
--
-- Unconditional, because widenBaling is alwaysOn. It briefly consulted a setting and fell
-- back to the class's own original when that was off; the setting is gone, so the fallback
-- went with it rather than being left as a branch nothing can reach.
function FlexibleContracts.baleMissionGetIsWorkAllowed(self, farmId, x, z, workAreaType, vehicle)
    -- Returning the parent's answer directly is what drops the shape rule: we simply never
    -- ask about getIsRoundBaler.
    local parent = BaleMission:superClass().getIsWorkAllowed
    if parent == nil then
        return false
    end

    local ok, allowed = pcall(parent, self, farmId, x, z, workAreaType, vehicle)
    if ok and allowed == true then
        return true
    end

    -- THE SECOND ASK IS NOT REDUNDANT, even though the AbstractFieldMission wrapper makes the
    -- same one. Another mod can wrap that function after us and answer without calling us:
    -- BetterContracts hooks at validateTypes, once every mod has loaded, and with its
    -- "Complete contract field" on it tests only the mission's own type list. That list is
    -- BALER alone, so both balers kept working and a forage wagon was refused (2026-12-19).
    local extra = FlexibleContracts.getExtraTypesFor("baleMission")
    if workAreaType == nil or extra == nil or extra[workAreaType] == nil then
        return false
    end

    ok, allowed = pcall(parent, self, farmId, x, z, nil, vehicle)
    return ok and allowed == true
end

function FlexibleContracts.install()
    if BaleMission == nil then
        log("ERROR: BaleMission not found; baling contracts are unchanged.")
        return false
    end

    if BaleMission.getIsWorkAllowed == nil then
        log("WARNING: BaleMission.getIsWorkAllowed missing; baling contracts are unchanged.")
        return false
    end

    -- Replacing a plain class function. Safe here, unlike vehicle specializations: those are
    -- copied into each vehicle type before mods load, but mission classes are ordinary
    -- globals resolved through the metatable at call time, so this reaches missions that
    -- already exist as well as ones generated later.
    FlexibleContracts.originalGetIsWorkAllowed = BaleMission.getIsWorkAllowed
    BaleMission.getIsWorkAllowed = FlexibleContracts.baleMissionGetIsWorkAllowed

    FlexibleContracts.installed = true

    -- The per-contract-type widening lives on AbstractFieldMission and must be in place
    -- before the BaleMission override starts delegating to it.
    FlexibleContracts.installWidening()

    local optional = {}
    for _, rule in ipairs(FlexibleContracts.WIDENING) do
        if not rule.alwaysOn and FlexibleContracts.settings[rule.setting] == true then
            table.insert(optional, rule.setting)
        end
    end
    table.sort(optional)

    log("Installed. Baling accepts any pickup. Optional widening: %s",
        #optional > 0 and table.concat(optional, ", ") or "none")
    return true
end


--------------------------------------------------------------------------------
-- Bale ownership
--------------------------------------------------------------------------------
--
-- Contract bales are created owned by nobody -- AccessHandler.NOBODY, which reads as farm 15
-- in the log, NOT farm 0 as this comment used to claim -- so an autoload trailer refuses them
-- and they cannot be sold. This claims them for the farm that took the contract.
--
-- TWO HOOKS, ON PURPOSE
--
-- Creation-time (BaleMission:addBale) catches everything the contract produces, however you
-- later pick it up -- including a front-loader fork, which goes through DynamicMountAttacher
-- and has no ownership check for us to hook.
--
-- Collect-time (BaleLoader:getBaleInRange) is the safety net for anything the first hook
-- missed: bales belonging to a contract that was already running before this mod was
-- installed, or spawned by something other than addBale.
--
-- They need no coordination. The collect-time hook only acts when the bale is not already
-- ours, so once creation-time has claimed it the pickup path is a silent no-op.
--
-- WHY NOT Utils.appendedFunction
--
-- Because it throws the return value away. From utils/Utils.lua:
--
--     function Utils.appendedFunction(oldFunc, newFunc)
--         return oldFunc ~= nil and function(...)
--             oldFunc(...)
--             newFunc(...)
--         end or newFunc
--     end
--
-- No return statement, so the wrapper yields nil whatever either function returned.
--
-- TREAT THAT AS STRONG BUT NOT CERTAIN. It comes from a Luau bytecode decompile, and that
-- decompile is demonstrably lossy: BaleWrapMission:getCompletion in the same dump has an
-- accumulator that is never added to and an "if ... then end" with an empty body, i.e.
-- statements were dropped. A dropped "return" here would invert the conclusion.
--
-- It does not change what we do. getIsPrepared must return a boolean -- nil would mean a
-- wrapping contract never counts as prepared -- so storing the original and calling it
-- explicitly is correct whether or not appendedFunction propagates returns. We only rely on
-- appendedFunction where nothing reads the result, e.g. onUpdateTick.

-- Every boolean setting, so loading and saving is a loop rather than a list that drifts out
-- of step with the table above. The widening keys come from WIDENING itself.
FlexibleContracts.BOOLEAN_SETTINGS = {
    "claimContractBales",
    "keepFinishedFieldAccess",
    "keepFinishedFieldWorkable",
    "debugLogging",
}

for _, rule in ipairs(FlexibleContracts.WIDENING) do
    -- alwaysOn rules are constants, not settings: never loaded, never saved. So a stale
    -- "false" in an old file can never switch the mod's core feature off with no way back.
    if not rule.alwaysOn then
        table.insert(FlexibleContracts.BOOLEAN_SETTINGS, rule.setting)
    end
end

-- Everything EXCEPT debugLogging: a local log-verbosity preference, not a gameplay rule --
-- syncing it would mean a client's own choice gets silently overwritten by the host's every
-- join or change, matching NonStopBaler.SYNCED_BOOLEAN_SETTINGS' same exclusion for the
-- same reason. Persistence (this machine's own savegame file) still uses the full
-- BOOLEAN_SETTINGS list above; only the network stream uses this filtered one. Built AFTER
-- the widening loop above, deliberately -- BOOLEAN_SETTINGS is not complete until then, and
-- this needs the final list, widening keys included.
FlexibleContracts.SYNCED_BOOLEAN_SETTINGS = {}
for _, key in ipairs(FlexibleContracts.BOOLEAN_SETTINGS) do
    if key ~= "debugLogging" then
        table.insert(FlexibleContracts.SYNCED_BOOLEAN_SETTINGS, key)
    end
end

FlexibleContracts.settings = {
    -- Claim bales produced by, or picked up from, a contract.
    claimContractBales = true,

    -- Optional work-area widening, one switch each. All OFF by default, so installing an
    -- update never silently changes how anyone's contracts behave, and so a bad interaction
    -- can be bisected from the settings page rather than by swapping versions.
    --
    -- widenBaling is deliberately absent: it is marked alwaysOn in WIDENING, so it is a
    -- constant rather than a setting and listing a default here would imply otherwise.
    strawFromHarvest   = false,
    swathingForHarvest = false,
    grassFromMowing    = false,
    hayFromTedder      = false,
    stonePicking       = false,
    cultivateOnSow     = false,

    -- Re-paint a completed-but-uncollected contract onto the mission map when a savegame
    -- loads. See installFinishedFieldAccess for why this is restoring parity, not adding
    -- behaviour.
    keepFinishedFieldAccess = true,

    -- Let you keep WORKING a field after its contract hits 100%, not just keep access to
    -- it. Off by default -- unlike keepFinishedFieldAccess above (which only restores state
    -- the game already had in memory), this one changes a real gameplay rule
    -- (getIsWorkAllowed's running check), so it gets the same "ships off" treatment as the
    -- optional widenings rather than defaulting on like the access-restore fix. See
    -- shouldAllowFinishedFieldWork and installWidening's `ask` helper.
    keepFinishedFieldWorkable = false,

    -- Multiplier on every field contract's payout. 1.0 is the base game.
    --
    -- STACKS with BetterContracts' own Reward slider -- both wrap the same function, so the
    -- effective multiplier is the product of the two. That is deliberate rather than a
    -- conflict: BetterContracts caps at 1.55 and this is how you get past it. Set this to
    -- 2.0 with theirs at 1.5 and contracts pay 3x.
    --
    -- Defaults to 1.0 so installing this mod never silently changes anyone's economy.
    rewardMultiplier = 1.0,

    -- Print routine per-bale/per-contract activity (claims, skipped claims, field-access
    -- restores) to the log. Off by default -- see debugLog. Has its own settings-menu row
    -- (FlexibleContractsSettings.lua, "fc_debugLogging"), unlike NonStopFarming's
    -- earlyUnloadThresholdPct, which is XML-only by comparison.
    debugLogging = false,
}

FlexibleContracts.XML_KEY = "flexibleContracts"

--- A schema, because XMLFile refuses to write a path it does not know.
--
-- This is the same trap that made the baler mod's wrapping toggle silently fail to persist:
-- setValue on an unregistered path writes nothing and says nothing. Registering every key up
-- front means a save either works or errors, never quietly no-ops.
function FlexibleContracts.createSchema()
    local schema = XMLSchema.new("flexibleContracts")
    local key = FlexibleContracts.XML_KEY
    local d = FlexibleContracts.settings

    for _, settingKey in ipairs(FlexibleContracts.BOOLEAN_SETTINGS) do
        schema:register(XMLValueType.BOOL, key .. "#" .. settingKey,
            "Flexible Contracts setting", d[settingKey])
    end

    schema:register(XMLValueType.FLOAT, key .. "#rewardMultiplier",
        "Multiplier on every field contract payout [0 = deactivated, 1.0-5.0]", d.rewardMultiplier)

    return schema
end

FlexibleContracts.xmlSchema = FlexibleContracts.createSchema()

--- Where the settings live: IN THE SAVEGAME, one file per world.
--
-- Since 1.8.0.0: g_currentMission.missionInfo.savegameDirectory. The file was renamed with
-- the mod in 1.10.0.0. Only the new name is ever written; see getSettingsReadPath for saves
-- that still have the old one.
--
-- WHY IT IS BETTER THAN modSettings HERE
--
-- These are rules about a WORLD, not preferences about a person. The host's server should
-- have its own answer to "can you bale a harvest contract" and your own farm should have its
-- own, without either overwriting the other. With one shared per-user file, joining someone
-- else's game and then coming home meant carrying their rules back with you -- which is why
-- the old version needed a special "don't save on a client" rule to protect you from it.
-- Settings that belong to the save do not need that protection; there is nothing of yours in
-- the file to damage.
--
-- The cost is that a savegame directory does not exist until a game is loaded, so settings
-- can no longer be read at mod-load time. See installSettingsLoad.
FlexibleContracts.SETTINGS_FILE = "/FS25_SCG_FlexibleContracts.xml"
FlexibleContracts.OLD_SETTINGS_FILE = "/FS25_FlexibleContracts.xml"

function FlexibleContracts.getSettingsPath()
    if g_currentMission == nil or g_currentMission.missionInfo == nil then
        return nil
    end

    local directory = g_currentMission.missionInfo.savegameDirectory
    if directory == nil then
        -- A brand new save has no directory until it is first saved.
        return nil
    end

    return directory .. FlexibleContracts.SETTINGS_FILE
end

--- The file to READ: the new name, or the old one in a save the renamed mod has not saved yet.
-- Second value: true when it is the old one.
--
-- The old file is left where it is. Once the new one exists it is never read again, and
-- someone who goes back to the old version still has their settings.
function FlexibleContracts.getSettingsReadPath()
    local path = FlexibleContracts.getSettingsPath()
    if path == nil or fileExists(path) then
        return path, false
    end

    local oldPath = g_currentMission.missionInfo.savegameDirectory .. FlexibleContracts.OLD_SETTINGS_FILE
    if fileExists(oldPath) then
        return oldPath, true
    end
    return path, false
end

--- The old per-user location, read once to migrate anyone who already had settings there.
function FlexibleContracts.getLegacySettingsPath()
    if getUserProfileAppPath == nil then
        return nil
    end
    return getUserProfileAppPath() .. "modSettings/FS25_FlexibleContracts.xml"
end

local function readSettingsFile(path)
    local xmlFile = XMLFile.loadIfExists("flexibleContractsSettings", path,
        FlexibleContracts.xmlSchema)
    if xmlFile == nil then
        log("WARNING: could not read %s, using defaults", path)
        return false
    end

    local s = FlexibleContracts.settings
    local key = FlexibleContracts.XML_KEY

    for _, settingKey in ipairs(FlexibleContracts.BOOLEAN_SETTINGS) do
        s[settingKey] = xmlFile:getValue(key .. "#" .. settingKey, s[settingKey])
    end

    -- Clamped on read, not just in the UI. A settings file is a text file someone will edit,
    -- and a multiplier above 500% is a broken economy rather than an interesting choice. 0
    -- (Deactivated) is a legitimate value on its own, not the bottom of the range -- see
    -- buildMultiplierChoices and installRewardMultiplier -- so it is left alone here, and only
    -- values strictly between 0 and 100% get pulled up to 100%.
    local multiplier = xmlFile:getValue(key .. "#rewardMultiplier", s.rewardMultiplier)
    if multiplier ~= nil then
        if multiplier == 0 then
            s.rewardMultiplier = 0
        else
            s.rewardMultiplier = math.max(1.0, math.min(5.0, multiplier))
        end
        if s.rewardMultiplier ~= multiplier then
            log("rewardMultiplier %s is outside 0 (Deactivated) or 1.0-5.0, clamped to %s",
                tostring(multiplier), tostring(s.rewardMultiplier))
        end
    end

    xmlFile:delete()
    return true
end

--- Does this machine own the settings FILE? Only the server does.
--
-- Not the same question as canEditSettings() ("may this player use the settings page"). On a
-- hosted game the two always agreed, because the host is both the server and the admin. On a
-- DEDICATED server they split: the admin is a client, and a client's mission info is made with
-- savegame index 0 (JoinGameScreen.lua:562), so its savegameDirectory points at a savegame0
-- folder on the admin's own PC that has nothing to do with the server's world. The admin
-- changes the values; only the server reads and writes the file.
--
-- In singleplayer g_server exists too (BaseMission:getIsServer is just g_server ~= nil), so
-- singleplayer keeps reading and writing as before.
function FlexibleContracts.ownsSettingsFile()
    return g_currentMission ~= nil
       and g_currentMission.getIsServer ~= nil
       and g_currentMission:getIsServer()
end

--- Server only. A client uses whatever the server sends it and never reads a file of its own.
function FlexibleContracts.loadSettings()
    if not FlexibleContracts.ownsSettingsFile() then
        log("joined as a client; using the host's settings rather than any file here")
        FlexibleContracts.settingsLoaded = true
        return
    end

    local path, isOldName = FlexibleContracts.getSettingsReadPath()
    local loadedFrom = nil

    if path ~= nil and fileExists(path) then
        if readSettingsFile(path) then
            loadedFrom = isOldName and "savegame (old file name, the next save writes the new one)" or "savegame"
        end
    else
        -- Migration, once: anyone who used 1.7.0.0 or earlier has a file in modSettings.
        -- Read it, then let the next save write it into the savegame where it now belongs.
        local legacy = FlexibleContracts.getLegacySettingsPath()
        if legacy ~= nil and fileExists(legacy) and readSettingsFile(legacy) then
            loadedFrom = "modSettings (migrating into the savegame)"
        end
    end

    FlexibleContracts.settingsLoaded = true
    FlexibleContracts.invalidateWidening()

    local enabled = {}
    for _, rule in ipairs(FlexibleContracts.WIDENING) do
        if FlexibleContracts.settings[rule.setting] == true then
            table.insert(enabled, rule.setting)
        end
    end
    table.sort(enabled)

    log("settings loaded from %s. Payout %.2fx, widening: %s",
        loadedFrom or "defaults",
        FlexibleContracts.settings.rewardMultiplier or 1.0,
        #enabled > 0 and table.concat(enabled, ", ") or "nothing")
end

--- Write the whole table, so a file from an older version gains any missing key the moment
--- anything is touched.
function FlexibleContracts.saveSettings()
    -- A client has the server's values, not its own. Nothing of its own to write -- and that
    -- includes an admin on a dedicated server: their change travels to the server, which
    -- saves it (see FlexibleContractsSettingsEvent:readStream).
    if not FlexibleContracts.ownsSettingsFile() then
        return false
    end

    local path = FlexibleContracts.getSettingsPath()
    if path == nil then
        -- Brand new save with no directory yet. The next save after the game has written
        -- itself once will pick it up.
        return false
    end

    local xmlFile = XMLFile.create("flexibleContractsSettings", path,
        FlexibleContracts.XML_KEY, FlexibleContracts.xmlSchema)
    if xmlFile == nil then
        log("WARNING: could not write %s", path)
        return false
    end

    local s = FlexibleContracts.settings
    local key = FlexibleContracts.XML_KEY

    for _, settingKey in ipairs(FlexibleContracts.BOOLEAN_SETTINGS) do
        xmlFile:setValue(key .. "#" .. settingKey, s[settingKey] == true)
    end
    xmlFile:setValue(key .. "#rewardMultiplier", s.rewardMultiplier or 1.0)

    -- This writes the whole file new, so everything that lives in it has to be written here.
    if FlexibleContractsBorrow ~= nil then
        local ok, err = pcall(FlexibleContractsBorrow.writeToXML, xmlFile, key)
        if not ok then
            log("WARNING: could not save the options of borrowed machines: %s", tostring(err))
        end
    end

    xmlFile:save()
    xmlFile:delete()

    FlexibleContracts.invalidateWidening()
    return true
end

--- Read at map load, write when the game saves.
--
-- Both are new in 1.8.0.0 and both are forced by the move into the savegame: the directory
-- does not exist at mod-load time, and settings that live beside a save should be written
-- when that save is written.
function FlexibleContracts.installSettingsLoad()
    if BaseMission ~= nil and BaseMission.loadMapFinished ~= nil then
        BaseMission.loadMapFinished = Utils.appendedFunction(BaseMission.loadMapFinished,
            function()
                pcall(FlexibleContracts.loadSettings)
                pcall(FlexibleContracts.ensureWideningOutermost)
                pcall(FlexibleContracts.wrapOwnPriceContracts)
                if FlexibleContractsBorrow ~= nil then
                    FlexibleContractsBorrow.onMapLoaded()
                end
            end)
    else
        log("WARNING: BaseMission.loadMapFinished missing; settings will be read the first " ..
            "time the settings page is opened instead")
    end

    if ItemSystem ~= nil and ItemSystem.save ~= nil then
        ItemSystem.save = Utils.prependedFunction(ItemSystem.save, function()
            if FlexibleContractsBorrow ~= nil then
                pcall(FlexibleContractsBorrow.takeSnapshot)
            end
            pcall(FlexibleContracts.saveSettings)
        end)
    else
        log("WARNING: ItemSystem.save missing; settings are only written when you leave the " ..
            "settings page")
    end

    return true
end

--------------------------------------------------------------------------------
-- Multiplayer settings sync
--------------------------------------------------------------------------------
--
-- THE HOST OWNS THESE SETTINGS. Clients receive them and cannot change them.
--
-- Without this, every machine loads its own modSettings file and they quietly disagree. That
-- is harmless for bale claiming, which only ever runs on the server, and NOT harmless for the
-- work-area widening: getIsWorkAllowed is evaluated on the client too
-- (WorkArea:getIsAccessibleAtWorldPosition, :160 and :539). A client whose "keep the straw"
-- is off while the host's is on gets refused work with no explanation on either machine.
--
-- Two paths, because there are two moments settings can arrive:
--   join time   -- appended to Player streaming, which every client reads on connect
--   change time -- an event the host broadcasts when it leaves the settings page
--
-- A client never writes its own settings file while connected, so its singleplayer
-- preferences survive playing on someone else's server.

--- Everything, in a fixed order, prefixed with a count.
--
-- The count prefix is cheap insurance rather than a real defence: the game enforces mod
-- parity at join, so host and client always run the same build and the counts always match.
-- It costs one byte and turns a mismatch -- which should be impossible -- into a readable
-- message instead of a misread block.
function FlexibleContracts.writeSettingsToStream(streamId)
    local s = FlexibleContracts.settings
    local keys = FlexibleContracts.SYNCED_BOOLEAN_SETTINGS

    streamWriteUInt8(streamId, #keys)
    for _, key in ipairs(keys) do
        streamWriteBool(streamId, s[key] == true)
    end
    streamWriteFloat32(streamId, s.rewardMultiplier or 1.0)
end

--- Read them back. ALWAYS consumes the stream, even when it cannot use the result.
function FlexibleContracts.readSettingsFromStream(streamId)
    local count = streamReadUInt8(streamId)
    local keys = FlexibleContracts.SYNCED_BOOLEAN_SETTINGS

    local values = {}
    for i = 1, count do
        local flag = streamReadBool(streamId)
        local key = keys[i]
        if key ~= nil then
            values[key] = flag
        end
    end
    values.rewardMultiplier = streamReadFloat32(streamId)

    if count ~= #keys then
        log("WARNING: the host sent %d settings and this build expects %d. Versions differ; " ..
            "install the same version on every machine.", count, #keys)
        return nil
    end

    return values
end

--- "Claiming on, payout 1.50x, widening: ..." -- one line for the log, used on both ends.
function FlexibleContracts.settingsSummary()
    local s = FlexibleContracts.settings
    local widenings = {}
    for _, rule in ipairs(FlexibleContracts.WIDENING) do
        if s[rule.setting] == true then
            table.insert(widenings, rule.setting)
        end
    end
    table.sort(widenings)

    return string.format("Claiming %s, work a finished field %s, payout %.2fx, widening: %s",
        s.claimContractBales and "on" or "off",
        s.keepFinishedFieldWorkable and "on" or "off",
        s.rewardMultiplier or 1.0,
        #widenings > 0 and table.concat(widenings, ", ") or "none")
end

--- Copy received values in. Returns true if anything was applied.
--
-- Logging is left to the caller, because the same values mean different things on each end:
-- on a client they are "what the server runs", on the server they are "an admin changed them".
function FlexibleContracts.applySyncedSettings(values)
    if values == nil then
        return false
    end

    local s = FlexibleContracts.settings
    for key, value in pairs(values) do
        s[key] = value
    end

    FlexibleContracts.invalidateWidening()
    return true
end

--- On a CLIENT: take the server's values and say so in this machine's log. Without the line,
--- "did the sync work" is unanswerable from the one machine you can actually look at.
function FlexibleContracts.useServerSettings(values)
    if FlexibleContracts.applySyncedSettings(values) then
        FlexibleContracts.settingsFromHost = true
        log("using the host's settings. %s", FlexibleContracts.settingsSummary())
    end
end

--- On the SERVER: is the player at the other end of this connection an admin?
--
-- connection:getIsLocal() is the host's own game on a hosted server. Otherwise ask the user
-- list: on a dedicated server, typing the admin password makes the server call
-- addMasterUserByConnection (GetAdminEvent.lua:18-21), which is what getIsMasterUser reads.
-- Deliberately NOT UserManager:getIsConnectionMasterUser (UserManager.lua:173): in the 1.26
-- decompile it drops its own return value and always answers false. Same check as
-- Non-Stop Farming 1.11.0.0.
function FlexibleContracts.isAdminConnection(connection)
    if connection == nil then
        return false
    end
    if connection.getIsLocal ~= nil and connection:getIsLocal() then
        return true
    end

    local userManager = g_currentMission ~= nil and g_currentMission.userManager or nil
    if userManager == nil or userManager.getUserByConnection == nil then
        return false
    end

    local user = userManager:getUserByConnection(connection)
    return user ~= nil and user.getIsMasterUser ~= nil and user:getIsMasterUser() == true
end

FlexibleContractsSettingsEvent = {}
local FlexibleContractsSettingsEvent_mt = Class(FlexibleContractsSettingsEvent, Event)
InitEventClass(FlexibleContractsSettingsEvent, "FlexibleContractsSettingsEvent")

function FlexibleContractsSettingsEvent.emptyNew()
    return Event.new(FlexibleContractsSettingsEvent_mt)
end

function FlexibleContractsSettingsEvent.new()
    return FlexibleContractsSettingsEvent.emptyNew()
end

function FlexibleContractsSettingsEvent:writeStream(streamId, connection)
    FlexibleContracts.writeSettingsToStream(streamId)
end

function FlexibleContractsSettingsEvent:readStream(streamId, connection)
    -- Read first, unconditionally: the stream has to be consumed whether or not we intend to
    -- honour it, or every later event on this connection is misaligned.
    local values = FlexibleContracts.readSettingsFromStream(streamId)

    if connection:getIsServer() then
        -- From the server: this is the authoritative copy.
        FlexibleContracts.useServerSettings(values)
        return
    end

    -- From a client, which means WE are the server and someone changed something on their
    -- machine. On a dedicated server that is the only way settings ever change, since nobody
    -- sits at the server itself.
    if values == nil then
        return
    end

    -- Checked here, not only in the UI. The page is greyed for a non-admin, but the server is
    -- the one place a rule can actually be enforced. A refused player is sent the server's
    -- values back, so their game does not keep showing a change that never happened.
    if not FlexibleContracts.isAdminConnection(connection) then
        log("WARNING: refused a settings change from a player who is not an admin; " ..
            "sent them the server's settings back")
        connection:sendEvent(FlexibleContractsSettingsEvent.new())
        return
    end

    FlexibleContracts.applySyncedSettings(values)

    -- Saved now, not at the next game save. Nobody can see or save a dedicated server by
    -- hand, so a change that waited for an autosave would be lost if the server stopped first.
    local okSave, saved = pcall(FlexibleContracts.saveSettings)
    if okSave and saved then
        log("settings changed by an admin and saved on the server. %s",
            FlexibleContracts.settingsSummary())
    else
        log("settings changed by an admin, NOT saved yet (no savegame folder yet; written at " ..
            "the next game save). %s", FlexibleContracts.settingsSummary())
    end

    -- Pass it on to everyone except the sender, who already has it.
    if g_server ~= nil then
        g_server:broadcastEvent(FlexibleContractsSettingsEvent.new(), nil, connection, nil)
    end
end

--- Publish a change. Called when the settings page closes, not on every click.
--
-- Works from either end, because an admin is not necessarily the host: on a dedicated server
-- the admin is a client, so their change has to travel up before it can travel back down.
function FlexibleContracts.broadcastSettings()
    if g_server ~= nil then
        g_server:broadcastEvent(FlexibleContractsSettingsEvent.new())
        return true
    end

    if g_client ~= nil then
        g_client:getServerConnection():sendEvent(FlexibleContractsSettingsEvent.new())
        return true
    end

    return false
end

--- Is this machine allowed to change the settings?
--
-- Server OR admin. The master-user half is not redundant: on a DEDICATED server no player is
-- the server, so gating on getIsServer() alone would mean nobody could ever change anything.
function FlexibleContracts.canEditSettings()
    if not FlexibleContracts.isMultiplayerGame() then
        return true
    end
    if g_currentMission == nil then
        return false
    end

    local isServer = g_currentMission.getIsServer ~= nil and g_currentMission:getIsServer()
    return isServer or g_currentMission.isMasterUser == true
end

--- Join-time sync, appended to Player streaming.
--
-- Every client reads every Player object as it joins, so appending to that stream is a
-- reliable moment to hand the settings over. Both halves must be present, since the writer
-- adds bits the reader must consume -- which is fine, because the game refuses to let anyone
-- join without the host's mods.
--
-- Neither side guards on direction. What stops a client
-- overwriting the server is ownsSettingsFile() (only the server reads or writes the file),
-- canEditSettings() on the settings page, and the admin check in the settings event.
function FlexibleContracts.onWriteStream(streamId, connection)
    FlexibleContracts.writeSettingsToStream(streamId)
end

function FlexibleContracts.onReadStream(streamId, connection)
    local values = FlexibleContracts.readSettingsFromStream(streamId)
    FlexibleContracts.useServerSettings(values)
end

function FlexibleContracts.installSettingsSync()
    if Player == nil or Player.readStream == nil or Player.writeStream == nil then
        log("WARNING: Player streaming unavailable; multiplayer clients will use their own " ..
            "settings instead of the host's")
        return false
    end

    -- The player object itself is not used -- we only want the stream. Named "_" rather than
    -- "player" so it is obvious that ignoring it is deliberate.
    Player.readStream = Utils.appendedFunction(Player.readStream,
        function(_, streamId, connection)
            FlexibleContracts.onReadStream(streamId, connection)
        end)

    Player.writeStream = Utils.appendedFunction(Player.writeStream,
        function(_, streamId, connection)
            FlexibleContracts.onWriteStream(streamId, connection)
        end)

    return true
end

--------------------------------------------------------------------------------
-- Contract payout
--------------------------------------------------------------------------------
--
-- One multiplier on AbstractFieldMission:getReward, which every field contract inherits:
--
--     -- AbstractFieldMission.lua:355
--     function AbstractFieldMission:getReward()
--         local area = self.field:getAreaHa()
--         return AbstractFieldMission:superClass().getReward(self)
--             + self:getRewardPerHa() * area * (1.3 - 0.1 * economicDifficulty)
--     end
--
-- WHY WRAP getReward RATHER THAN THE rewardPerHa CONSTANTS
--
-- The other route is to rewrite the per-type rewardPerHa and rewardPerBale values once at
-- load. That is a wider blast radius -- those constants are shared state that other mods
-- read, and a value written into them persists past our own lifetime. Wrapping the getter changes what contracts pay while the
-- mod is loaded and nothing at all once it is removed.
--
-- BetterContracts wraps the same function (betterContracts.lua:352). Two wrappers around one
-- getter, each multiplying, compose to the product regardless of load order -- so this adds
-- headroom above their 1.55 cap instead of fighting it.
-- CONTRACTS THAT WORK OUT THEIR OWN PRICE
--
-- Some field contracts add their main pay on top of the shared one:
--
--     -- BaleWrapMission.lua:232
--     local base = BaleWrapMission:superClass().getReward(self)   -- area x 1, tiny
--     return base + data.rewardPerBale * self.numOfBales * difficultyMultiplier
--
-- Multiplying only AbstractFieldMission's answer scaled that tiny base and left the per-bale
-- pay alone, so the price barely moved (Surfin, bale wrapping, 2026-12-21). Additional Contracts'
-- bale and fruit collecting do the same, and its field heaps never ask the shared one at all.
-- So every field contract class with its own getReward gets the wrapper too, and a depth
-- counter makes sure only the OUTERMOST of ours multiplies -- the inner AbstractFieldMission
-- call inside BaleWrapMission's price must not multiply a second time.
--
-- Field contracts only, as the setting says. Transport, deadwood, rocks and Additional
-- Contracts' deliveries are not field contracts and keep their own prices.
FlexibleContracts.rewardDepth = 0
FlexibleContracts.rewardWrapped = {}

local function multipliedReward(originalGetReward, self, ...)
    if FlexibleContracts.rewardDepth > 0 then
        return originalGetReward(self, ...)
    end

    FlexibleContracts.rewardDepth = FlexibleContracts.rewardDepth + 1
    local ok, reward = pcall(originalGetReward, self, ...)
    FlexibleContracts.rewardDepth = FlexibleContracts.rewardDepth - 1
    if not ok then
        error(reward, 0)
    end

    -- 0 is "Deactivated" (a first-class choice, not the bottom of a percentage range,
    -- see buildMultiplierChoices) -- skip entirely rather than actually multiplying by
    -- zero, which would zero out every contract's payout instead of just leaving this
    -- feature off.
    local multiplier = FlexibleContracts.settings.rewardMultiplier
    if type(reward) ~= "number" or multiplier == nil or multiplier == 0 or multiplier == 1.0 then
        return reward
    end

    return reward * multiplier
end

local function wrapReward(classObject)
    if FlexibleContracts.rewardWrapped[classObject] then
        return
    end
    FlexibleContracts.rewardWrapped[classObject] = true

    local originalGetReward = classObject.getReward
    classObject.getReward = function(self, ...)
        return multipliedReward(originalGetReward, self, ...)
    end
end

function FlexibleContracts.installRewardMultiplier()
    if AbstractFieldMission == nil or AbstractFieldMission.getReward == nil then
        log("WARNING: AbstractFieldMission.getReward missing; the reward multiplier is inactive")
        return false
    end

    wrapReward(AbstractFieldMission)

    FlexibleContracts.rewardMultiplierRef = AbstractFieldMission.getReward
    return true
end

--- At map load every contract type is registered, Additional Contracts' included.
function FlexibleContracts.wrapOwnPriceContracts()
    if g_missionManager == nil or type(g_missionManager.missionTypes) ~= "table"
        or AbstractFieldMission == nil then
        return
    end

    local names = {}
    for _, missionType in ipairs(g_missionManager.missionTypes) do
        local classObject = missionType.classObject
        if type(classObject) == "table" and classObject ~= AbstractFieldMission
            and rawget(classObject, "getReward") ~= nil
            and type(classObject.isa) == "function" and classObject:isa(AbstractFieldMission)
            and not FlexibleContracts.rewardWrapped[classObject] then
            wrapReward(classObject)
            table.insert(names, tostring(missionType.name))
        end
    end

    if #names > 0 then
        table.sort(names)
        log("payout also covers contracts that work out their own price: %s",
            table.concat(names, ", "))
    end
end

--------------------------------------------------------------------------------
-- Field access after a contract completes
--------------------------------------------------------------------------------
--
-- A completed contract you have not collected yet behaves one way in memory and a different
-- way after a save and reload. In memory it is still workable: finish() only removes access
-- when the contract FAILED --
--
--     -- AbstractMission:finish, :475
--     if finishState ~= MissionFinishState.SUCCESS then
--         self:removeAccess()
--     end
--
-- and a success is only unpainted later, at dismiss(), which is when you collect.
--
-- But the loader does not restore that:
--
--     -- AbstractFieldMission:loadFromXMLFile, :180
--     if self.status == MissionStatus.PREPARING or self.status == MissionStatus.RUNNING then
--         self:addToMissionMap()
--     end
--
-- MissionStatus.FINISHED is not in that list, so after a reload the field is unpainted and
-- getMissionAtWorldPosition returns nil. MissionManager:getIsMissionWorkAllowed (:692) then
-- refuses before any mission gate runs -- which is why BetterContracts' "complete contract
-- field" appears to do nothing in that state: its patch is on getIsWorkAllowed, and nothing
-- ever calls it.
--
-- Observed exactly that: status=4, inMap=false, activeMissionId=0, standing on farmland 56
-- 52m from the field centre, with the contract sitting on the board waiting to be collected.
--
-- So this restores the in-memory state rather than inventing a new one. The mission was
-- painted before the save; it is painted again after the load; collecting still unpaints it
-- through the normal dismiss() path.
--
-- WHAT THIS DOES NOT FIX: being back on the mission map does not make a FINISHED mission
-- WORKABLE again -- getIsWorkAllowed still refuses on the running check regardless of map
-- presence. That is a completely separate problem, solved (optionally) by
-- keepFinishedFieldWorkable / shouldAllowFinishedFieldWork near installWidening. Confusing
-- the two is exactly what happened 2026-09-17: this setting was on, the field was
-- reachable, and picking up the last of a swath was still refused.
--- Re-paint a FINISHED mission that the game declined to paint. Shared by both entry points.
FlexibleContracts.warnedNoActiveId = false

local function restoreFinishedFieldAccess(mission, where)
    if not FlexibleContracts.settings.keepFinishedFieldAccess
        or MissionStatus == nil
        or mission.status ~= MissionStatus.FINISHED
        or mission.isInMissionMap == true
        or mission.addToMissionMap == nil then
        return
    end

    -- Never paint without an id. setValueAtArea(polygon, nil) does not raise: the engine prints
    -- a script error, pcall reports success, isInMissionMap turns true and nothing is painted
    -- (Surfin's joins, 2026-12-21). The id comes from the save on the server and, for a joining
    -- player, from the extra value installFinishedFieldAccess sends.
    if type(mission.activeMissionId) ~= "number" or mission.activeMissionId <= 0 then
        if not FlexibleContracts.warnedNoActiveId then
            FlexibleContracts.warnedNoActiveId = true
            log("WARNING: a completed contract has no map id (%s); its field stays closed here",
                where)
        end
        return
    end

    local ok = pcall(mission.addToMissionMap, mission)

    local fieldId = "?"
    if type(mission.field) == "table" and mission.field.getId ~= nil then
        local okId, id = pcall(mission.field.getId, mission.field)
        fieldId = okId and tostring(id) or "?"
    end

    if ok then
        debugLog("field %s: restored access for a completed contract you have not collected yet (%s)",
            fieldId, where)
    else
        log("WARNING: field %s: could not restore access for a completed contract (%s)",
            fieldId, where)
    end
end

--- Two entry points, because a mission reaches a machine two different ways.
--
-- loadFromXMLFile (:180) is the server reading a savegame. readStream (:202) is a CLIENT
-- being told about a mission when it joins. Both carry the identical status filter:
--
--     if self.status == MissionStatus.PREPARING or self.status == MissionStatus.RUNNING then
--         self:addToMissionMap()
--     end
--
-- so a completed-but-uncollected contract is unpainted on both. Fixing only the savegame path
-- would leave a joining player unable to work a field the host can, which is worse than the
-- original bug because the two machines would disagree.
--
-- Clients need this because getIsAccessibleAtWorldPosition runs on them too (WorkArea.lua:160
-- and :539) -- it is what drives the "farmland not owned" warning and the work-area effects.
function FlexibleContracts.installFinishedFieldAccess()
    if AbstractFieldMission == nil then
        log("WARNING: AbstractFieldMission missing; a completed contract will lose access " ..
            "to its field after a reload")
        return false
    end

    local installed = false

    if AbstractFieldMission.loadFromXMLFile ~= nil then
        local originalLoad = AbstractFieldMission.loadFromXMLFile

        AbstractFieldMission.loadFromXMLFile = function(self, ...)
            local result = originalLoad(self, ...)
            restoreFinishedFieldAccess(self, "savegame")
            return result
        end

        installed = true
    else
        log("WARNING: AbstractFieldMission.loadFromXMLFile missing; a completed contract " ..
            "will lose access to its field after a reload")
    end

    -- THE GAME DOES NOT SEND A FINISHED CONTRACT'S MAP ID to a joining player:
    --
    --     -- AbstractMission:writeStream, :167
    --     if self.status == MissionStatus.RUNNING or self.status == MissionStatus.PREPARING then
    --         streamWriteInt32(streamId, self.activeMissionId)
    --
    -- So we send it ourselves, after the game's own data, only for FINISHED contracts. Both ends
    -- decide from the status the stream itself just carried, so they always agree on whether the
    -- extra value is there. Every field contract (base game and Additional Contracts) sends and
    -- reads through AbstractFieldMission in the same order, so the extra value stays in step.
    if AbstractFieldMission.readStream ~= nil and AbstractFieldMission.writeStream ~= nil then
        local originalReadStream = AbstractFieldMission.readStream
        local originalWriteStream = AbstractFieldMission.writeStream

        AbstractFieldMission.writeStream = function(self, streamId, connection, ...)
            local result = originalWriteStream(self, streamId, connection, ...)
            if MissionStatus ~= nil and self.status == MissionStatus.FINISHED then
                local id = self.activeMissionId
                if streamWriteBool(streamId, type(id) == "number") then
                    streamWriteInt32(streamId, id)
                end
            end
            return result
        end

        AbstractFieldMission.readStream = function(self, streamId, connection, ...)
            local result = originalReadStream(self, streamId, connection, ...)
            if MissionStatus ~= nil and self.status == MissionStatus.FINISHED then
                if streamReadBool(streamId) then
                    self.activeMissionId = streamReadInt32(streamId)
                end
            end
            restoreFinishedFieldAccess(self, "joined game")
            return result
        end

        installed = true
    else
        log("WARNING: AbstractFieldMission.readStream missing; a multiplayer client will " ..
            "lose access to the field of a completed contract")
    end

    return installed
end

function FlexibleContracts.isMultiplayerGame()
    return g_currentMission ~= nil
       and g_currentMission.missionDynamicInfo ~= nil
       and g_currentMission.missionDynamicInfo.isMultiplayer == true
end

FlexibleContracts.claimCount = 0

-- Bales we have already explained ourselves about, so the pickup trace says a thing once
-- rather than every tick. Weak keys: a bale that gets sold or deleted must not be kept alive
-- by our diagnostics.
FlexibleContracts.reportedBales = setmetatable({}, { __mode = "k" })

-- Off by default now that all five hooks are proven against real contracts. Turn it back on
-- with  fcTrace  -- it is what found the creation-time claim bug, and the failure it is built
-- for is a claim that silently declines rather than one that errors.
FlexibleContracts.traceClaims = false

--- Fill type index -> readable name, for the trace. Indices alone tell us nothing.
local function fillTypeName(index)
    if index == nil then
        return "nil"
    end
    if g_fillTypeManager ~= nil then
        local ok, fillType = pcall(g_fillTypeManager.getFillTypeByIndex, g_fillTypeManager, index)
        if ok and type(fillType) == "table" and fillType.name ~= nil then
            return string.format("%s(%s)", tostring(fillType.name), tostring(index))
        end
    end
    return tostring(index)
end

--- Hand one bale to a farm. Returns true if it actually changed hands, plus a reason when
--- it did not. The reason is what makes a silent no-claim diagnosable: every early exit here
--- looks identical from the outside otherwise, and we lost an evening to exactly that.
--- A farm id that means "nobody owns this".
--
-- NOBODY is computed, not a literal: AccessHandler.lua:3 defines it as
-- 2^FarmManager.FARM_ID_SEND_NUM_BITS - 1, which is why it reads as 15 in the log today and
-- why writing 15 here would be a latent bug the day that constant changes.
function FlexibleContracts.isUnownedFarmId(farmId)
    if farmId == nil then
        return true
    end
    if AccessHandler ~= nil and AccessHandler.NOBODY ~= nil and farmId == AccessHandler.NOBODY then
        return true
    end
    if FarmManager ~= nil and FarmManager.SPECTATOR_FARM_ID ~= nil
        and farmId == FarmManager.SPECTATOR_FARM_ID then
        return true
    end
    -- FarmlandManager.NO_OWNER_FARM_ID is 0, same as SPECTATOR_FARM_ID, but check the value
    -- rather than assume they stay equal.
    return farmId == 0
end

--
-- opts.allowMounted: claim even though the bale is physically held by a machine.
--
-- Required on the creation path and wrong on the pickup path. Baler:dropBale calls
-- mission:addBale while the bale is still jointed to the baler and unmounts it on the very
-- next statement (Baler.lua:2128), so a blanket mounted check rejects every bale the contract
-- ever presses -- it did, silently, and the pickup fallback hid it by eventually claiming them
-- anyway once a trailer touched them.
--
-- On the pickup path the check still earns its place: a bale sitting in someone else's
-- wrapper as you drive past is not yours to take.
--
-- opts.onlyIfUnowned: refuse to take a bale that already belongs to a farm.
--
-- THIS IS WHAT MAKES THE PICKUP PATH SAFE IN MULTIPLAYER. Without it the pickup hook claims
-- any bale whose owner differs from the collecting farm -- which in singleplayer is the whole
-- point, and on a server with two farms is theft: farm 2 drives a trailer past farm 1's bales
-- and they change hands on contact. Creation-time and spawn-time claiming are inherently safe
-- because they claim for the mission's own farmId, so this restriction is only needed here.
local function claimBale(bale, farmId, reason, opts)
    opts = opts or {}
    local allowMounted = opts.allowMounted == true
    if type(bale) ~= "table" then
        return false, "not a bale object"
    end
    if farmId == nil then
        return false, "mission has no farmId"
    end

    local spectator = FarmManager ~= nil and FarmManager.SPECTATOR_FARM_ID or 0
    if farmId == spectator then
        return false, "target farm is the spectator farm"
    end

    if bale.setOwnerFarmId == nil then
        return false, "bale has no setOwnerFarmId"
    end
    if bale.ownerFarmId == farmId then
        return false, string.format("already owned by farm %s", tostring(farmId))
    end

    if opts.onlyIfUnowned and not FlexibleContracts.isUnownedFarmId(bale.ownerFarmId) then
        return false, string.format("belongs to farm %s, not ours to take",
            tostring(bale.ownerFarmId))
    end

    -- A nil ownerFarmId used to bail out here. That was wrong: nil means nobody has set an
    -- owner, which is precisely the case we exist to fix. It only ever looked safe because
    -- BaleMission:addBale normally sets NOBODY first -- and it does that ONLY when the bale's
    -- fill type matches the mission windrow, so on a map that converts bales to another fill
    -- type (MountainHill wraps straw into compost) the field stays nil and we did nothing.

    if not allowMounted then
        local ok, mounted = pcall(bale.getIsMounted, bale)
        if ok and mounted then
            return false, "bale is mounted (in a grabber or wrapper)"
        end
    end

    debugLog("bale ownership: farm %s -> %s (%s)",
        tostring(bale.ownerFarmId), tostring(farmId), reason)
    bale:setOwnerFarmId(farmId)
    FlexibleContracts.claimCount = FlexibleContracts.claimCount + 1
    return true
end

FlexibleContracts.claimBale = claimBale

--- Ownership is server state; let it replicate rather than diverging per client.
--
-- Server-only, and that is now the ONLY restriction. This used to also refuse in multiplayer
-- outright, which was over-cautious: Object:setOwnerFarmId already replicates for us.
--
--     -- Object.lua:124
--     if self.isServer and (noEventSend == nil or not noEventSend) then
--         g_server:broadcastEvent(ObjectFarmChangeEvent.new(self, farmId), nil, nil, self)
--     end
--
-- We claim on the server and pass no noEventSend, so every client is told. Claiming on a
-- client would be the actual bug -- it would set ownership locally, send nothing, and drift
-- from the server. Hence isServer, not isMultiplayer.
local function claimingAllowed(isServer)
    return FlexibleContracts.settings.claimContractBales and isServer
end

-- Which class function each hook landed on, and the exact closure we put there.
--
-- Installing a hook is not the same as still owning it. Any mod loaded after us can assign
-- over BaleMission.addBale and ours is simply gone -- no error, no warning, and fcInfo would
-- still cheerfully list it as installed because that list is a record of what we did at boot,
-- not of what survived. AdditionalContracts and BetterContracts both patch mission classes,
-- so this is not hypothetical here. Comparing the live value against ours is the only honest
-- way to answer "is the hook actually in place right now".
FlexibleContracts.hookRefs = {}

local function recordHook(name, owner, key)
    FlexibleContracts.hookRefs[name] = { owner = owner, key = key, fn = owner[key] }
end

--- name -> "intact" | "REPLACED by another mod" | "MISSING"
function FlexibleContracts.checkHooks()
    local report = {}

    for _, name in ipairs(FlexibleContracts.claimHookOrder or {}) do
        local ref = FlexibleContracts.hookRefs[name]
        if ref == nil then
            table.insert(report, name .. "=not installed")
        elseif ref.owner[ref.key] == nil then
            table.insert(report, name .. "=MISSING")
        elseif ref.owner[ref.key] ~= ref.fn then
            table.insert(report, name .. "=REPLACED")
        else
            table.insert(report, name .. "=ok")
        end
    end

    return table.concat(report, "  ")
end

-- How long a wrapping contract's bale list must stay the same before we log the claim.
FlexibleContracts.WRAP_CLAIM_SETTLE_MS = 5000

local function missionFieldName(mission)
    local ok, id = pcall(function() return mission.field:getId() end)
    return ok and tostring(id) or "?"
end

--- Claim the unowned bales on a wrapping contract's own list. Returns how many changed owner.
--
-- Only bales the server still knows: telling the clients about a deleted one (sold or eaten
-- before collecting) would send an object that no longer exists.
local function claimUnownedWrapBales(mission, reason)
    local claimed = 0
    for _, bale in ipairs(mission.bales) do
        if type(bale) == "table" and bale.isRegistered
            and claimBale(bale, mission.farmId, reason, { allowMounted = true, onlyIfUnowned = true }) then
            claimed = claimed + 1
        end
    end
    return claimed
end

--- Runs every frame, so it only walks the list when a bale was added to it.
function FlexibleContracts.claimWrapBales(mission, dt)
    if not claimingAllowed(mission.isServer) or type(mission.bales) ~= "table" then
        return
    end

    local count = #mission.bales
    if count ~= mission.flexSeenBales then
        mission.flexSeenBales = count
        mission.flexSettleMs = 0
        claimUnownedWrapBales(mission, "spawned for wrapping contract")
    elseif mission.flexSettleMs ~= nil and count > 0 then
        mission.flexSettleMs = mission.flexSettleMs + (dt or 0)
        if mission.flexSettleMs >= FlexibleContracts.WRAP_CLAIM_SETTLE_MS then
            mission.flexSettleMs = nil
            local ours = 0
            for _, bale in ipairs(mission.bales) do
                if bale.ownerFarmId == mission.farmId then
                    ours = ours + 1
                end
            end
            log("wrapping contract on field %s: %d of %d bales belong to farm %s",
                missionFieldName(mission), ours, count, tostring(mission.farmId))
        end
    end
end

function FlexibleContracts.installBaleClaim()
    local installed = {}

    -- 1. Creation time: every bale the contract presses.
    if BaleMission ~= nil and BaleMission.addBale ~= nil then
        local originalAddBale = BaleMission.addBale

        BaleMission.addBale = function(self, bale, ...)
            local ownerBefore = type(bale) == "table" and bale.ownerFarmId or nil

            local result = originalAddBale(self, bale, ...)

            -- Traced because "nothing happened" has three indistinguishable causes: this
            -- function was never called, the base body skipped on a fill type mismatch, or
            -- the claim itself refused. Toggle with  fcTrace.
            if FlexibleContracts.traceClaims then
                log("addBale: baleFill=%s missionWindrow=%s farmId=%s isServer=%s owner(before)=%s owner(after)=%s",
                    fillTypeName(type(bale) == "table" and bale.getFillType ~= nil
                        and select(2, pcall(bale.getFillType, bale)) or nil),
                    fillTypeName(self.windrowFillTypeIndex),
                    tostring(self.farmId), tostring(self.isServer),
                    tostring(ownerBefore),
                    tostring(type(bale) == "table" and bale.ownerFarmId or nil))
            end

            if not claimingAllowed(self.isServer) then
                if FlexibleContracts.traceClaims then
                    log("addBale: not claimed (claiming not allowed here)")
                end
            elseif self.farmId == nil then
                debugLog("addBale: not claimed (mission has no farmId)")
            else
                -- allowMounted: the baler is still holding it at this point, always.
                local claimed, why = claimBale(bale, self.farmId, "baled for contract",
                    { allowMounted = true })
                if not claimed and FlexibleContracts.traceClaims then
                    log("addBale: not claimed (%s)", tostring(why))
                end
            end

            return result
        end

        recordHook("addBale", BaleMission, "addBale")
        table.insert(installed, "addBale")
    else
        log("WARNING: BaleMission.addBale missing; bales will not be claimed as they are made")
    end

    -- 2. Wrapping contracts spawn their bales rather than pressing them, so addBale never
    --    sees them. getIsPrepared is where they exist and the field is ready.
    if BaleWrapMission ~= nil and BaleWrapMission.getIsPrepared ~= nil then
        local originalGetIsPrepared = BaleWrapMission.getIsPrepared

        BaleWrapMission.getIsPrepared = function(self, ...)
            local prepared = originalGetIsPrepared(self, ...)

            -- Return the original's answer untouched. We only add a side effect.
            if prepared and claimingAllowed(self.isServer) and self.farmId ~= nil
                and type(self.bales) == "table" then
                for _, bale in ipairs(self.bales) do
                    -- allowMounted: these are bales the mission spawned for this contract, so
                    -- they are ours even if one is already sitting in our own wrapper. The
                    -- creation path taught us what a silent mounted-rejection costs.
                    local claimed, why = claimBale(bale, self.farmId,
                        "spawned for wrapping contract", { allowMounted = true })
                    if not claimed and FlexibleContracts.traceClaims and why ~= nil
                        and why:find("already owned", 1, true) == nil then
                        log("getIsPrepared: not claimed (%s)", tostring(why))
                    end
                end
            end

            return prepared
        end

        recordHook("getIsPrepared", BaleWrapMission, "getIsPrepared")
        table.insert(installed, "getIsPrepared")
    else
        log("WARNING: BaleWrapMission.getIsPrepared missing; wrapping contract bales will " ..
            "only be claimed when you pick them up")
    end

    -- 2b. Keep claiming while the contract runs, because getIsPrepared can come too early.
    --
    -- The bales are spawned over many frames, and finishedBaleSpawning says when that is done.
    -- But BaleWrapMission:loadFromXMLFile sets it to true for EVERY loaded contract, also one
    -- nobody has taken yet. Take such a contract and it counts as ready as soon as the field
    -- is, with none or only some of its bales there. getIsPrepared is never asked again, so
    -- the late bales stayed unowned and were deleted when the money was collected (Surfin's
    -- dedicated server, 2026-12-23). A server keeps contracts across restarts, so it meets
    -- this far more often than a fresh singleplayer session does.
    if BaleWrapMission ~= nil and BaleWrapMission.update ~= nil then
        local originalWrapUpdate = BaleWrapMission.update

        BaleWrapMission.update = function(self, dt, ...)
            local result = originalWrapUpdate(self, dt, ...)
            if self.isServer and self.farmId ~= nil and MissionStatus ~= nil
                and (self.status == MissionStatus.PREPARING or self.status == MissionStatus.RUNNING) then
                FlexibleContracts.claimWrapBales(self, dt)
            end
            return result
        end

        recordHook("update(wrap)", BaleWrapMission, "update")
        table.insert(installed, "update(wrap)")
    else
        log("WARNING: BaleWrapMission.update missing; bales of a wrapping contract loaded " ..
            "from a savegame are only claimed when you collect")
    end

    -- 3. Collect time: the safety net.
    if BaleLoader ~= nil and BaleLoader.getBaleInRange ~= nil then
        local originalGetBaleInRange = BaleLoader.getBaleInRange

        BaleLoader.getBaleInRange = function(self, refNode, balesInTrigger)
            if claimingAllowed(self.isServer) and type(balesInTrigger) == "table" then
                local farmId = self.getActiveFarm ~= nil and self:getActiveFarm() or nil

                if farmId ~= nil then
                    for bale, state in pairs(balesInTrigger) do
                        if state ~= nil and state > 0 then
                            -- onlyIfUnowned: never take a bale that already belongs to a
                            -- farm. In singleplayer this changes nothing; on a server it is
                            -- the difference between a safety net and stealing from the
                            -- other farm's field.
                            local claimed, why = claimBale(bale, farmId, "collected",
                                { onlyIfUnowned = true })

                            -- Once per bale, not per frame: getBaleInRange runs every tick a
                            -- bale sits in the trigger. Without this a correct refusal is
                            -- indistinguishable from a hook that never ran, which is exactly
                            -- how the creation-time claim bug hid for three versions.
                            if not claimed and why ~= nil and FlexibleContracts.traceClaims
                                and FlexibleContracts.reportedBales[bale] == nil then
                                FlexibleContracts.reportedBales[bale] = true
                                log("pickup: left a bale alone (%s)", tostring(why))
                            end
                        end
                    end
                end
            end

            return originalGetBaleInRange(self, refNode, balesInTrigger)
        end

        recordHook("getBaleInRange", BaleLoader, "getBaleInRange")
        table.insert(installed, "getBaleInRange")
    else
        log("WARNING: BaleLoader.getBaleInRange missing; bales will not be claimed on pickup")
    end

    -- 4. Contract completion deletes every bale the mission still tracks:
    --
    --     function BaleMission:finishField()          -- missions/field/BaleMission.lua
    --         if self.isServer then
    --             for _, bale in ipairs(self.bales) do
    --                 bale:delete()
    --
    -- So claiming a bale is not enough -- one you claimed but left on the field is destroyed
    -- when the contract completes. Rather than skipping the deletion wholesale, take OUR
    -- bales out of the list first, so the original still cleans up everything we did not
    -- claim. Base behaviour for unclaimed bales is untouched.
    -- BaleWrapMission:finishField (:167) is the same function again, word for word, and it
    -- matters more there: a wrapping contract's bales are spawned owned by the field owner, so
    -- without this every bale you claimed AND wrapped is destroyed on completion.
    local function installFinishFieldKeep(class, className, hookName)
        if class == nil or class.finishField == nil then
            log("WARNING: %s.finishField missing; claimed bales may be deleted when a " ..
                "contract completes", className)
            return
        end

        local originalFinishField = class.finishField

        class.finishField = function(self, ...)
            if claimingAllowed(self.isServer) and self.farmId ~= nil
                and type(self.bales) == "table" then

                -- Last chance for a wrapping contract's bales. addBale already covers the
                -- baling contract.
                local late = 0
                if class == BaleWrapMission then
                    late = claimUnownedWrapBales(self, "wrapping contract collected")
                end

                local remaining, kept = {}, 0
                for _, bale in ipairs(self.bales) do
                    if type(bale) == "table" and bale.ownerFarmId == self.farmId then
                        kept = kept + 1
                    else
                        table.insert(remaining, bale)
                    end
                end

                -- Always logged: one line per contract, and the only record of a bale going.
                if kept + #remaining > 0 then
                    log("%s on field %s closed: kept %d bale(s) for farm %s, the game removes %d (%d claimed only now)",
                        className, missionFieldName(self), kept, tostring(self.farmId),
                        #remaining, late)
                end
                if kept > 0 then
                    self.bales = remaining
                end
            end

            return originalFinishField(self, ...)
        end

        recordHook(hookName, class, "finishField")
        table.insert(installed, hookName)
    end

    installFinishFieldKeep(BaleMission, "BaleMission", "finishField")
    installFinishFieldKeep(BaleWrapMission, "BaleWrapMission", "finishField(wrap)")

    FlexibleContracts.claimHooks = installed
    FlexibleContracts.claimHookOrder = installed
    return #installed > 0
end

--------------------------------------------------------------------------------
-- Diagnostics
--------------------------------------------------------------------------------

function FlexibleContracts:consoleInfo()
    local out = {}

    table.insert(out, string.format("work-area hook: %s", tostring(FlexibleContracts.installed)))
    table.insert(out, string.format("claim enabled : %s",
        tostring(FlexibleContracts.settings.claimContractBales)))
    table.insert(out, string.format("claim hooks   : %s",
        table.concat(FlexibleContracts.claimHooks or {}, ", ")))
    -- What we installed vs what is still there. These differ the moment another mod
    -- assigns over the same class function after us.
    table.insert(out, string.format("hooks now     : %s", FlexibleContracts.checkHooks()))
    table.insert(out, string.format("work-area fn  : %s",
        (BaleMission ~= nil and BaleMission.getIsWorkAllowed
            == FlexibleContracts.baleMissionGetIsWorkAllowed) and "ours" or "NOT ours"))
    do
        local mine = FlexibleContracts.settings.rewardMultiplier or 1.0
        local config = FlexibleContracts.betterContractsConfig()
        local theirs = config ~= nil and config.rewardMultiplier or nil
        local theirsMow = config ~= nil and config.rewardMultiplierMow or nil

        if mine == 0 then
            -- Deactivated: installRewardMultiplier skips our wrapper's multiply entirely, so
            -- the effective rate is whatever BetterContracts alone produces (or 1.00, none).
            table.insert(out, string.format(
                "reward mult   : Deactivated (ours not applied)%s",
                type(theirs) == "number"
                    and string.format(", %.2f BetterContracts effective", theirs)
                    or ""))
        elseif type(theirs) == "number" then
            table.insert(out, string.format(
                "reward mult   : %.2f ours x %.2f BetterContracts = %.2f effective",
                mine, theirs, mine * theirs))
            -- Mowing contracts get a separate BetterContracts figure (options.lua:119), so
            -- the effective rate is not a single number.
            if type(theirsMow) == "number" and theirsMow ~= theirs then
                table.insert(out, string.format(
                    "                mowing contracts: x %.2f = %.2f effective",
                    theirsMow, mine * theirsMow))
            end
        else
            table.insert(out, string.format(
                "reward mult   : %.2f (BetterContracts not running)", mine))
        end
    end
    table.insert(out, string.format("claim tracing : %s",
        FlexibleContracts.traceClaims and "on" or "off"))
    table.insert(out, string.format("bales claimed : %d this session", FlexibleContracts.claimCount))
    if FlexibleContracts.isMultiplayerGame() then
        local isServer = g_currentMission ~= nil and g_currentMission.getIsServer ~= nil
            and g_currentMission:getIsServer()
        table.insert(out, string.format("multiplayer   : yes, this machine is the %s%s",
            isServer and "SERVER (claims bales here)" or "CLIENT (server claims bales)",
            isServer and "" or " -- run fcInfo on the host to see the claim count"))
    end

    -- Every widening, on or off, with what it actually resolved to. Listing the OFF ones too
    -- is the point: a contract refusing a machine is otherwise indistinguishable from a
    -- setting you forgot you turned off.
    table.insert(out, "widening:")
    for _, rule in ipairs(FlexibleContracts.WIDENING) do
        local on = rule.alwaysOn or FlexibleContracts.settings[rule.setting] == true
        local names = {}

        if on then
            for _, missionName in ipairs(rule.missions) do
                for _, name in pairs(FlexibleContracts.getExtraTypesFor(missionName) or {}) do
                    names[name] = true
                end
            end
        end

        local sorted = {}
        for name in pairs(names) do
            table.insert(sorted, name)
        end
        table.sort(sorted)

        table.insert(out, string.format("  %-3s %-19s %s -> %s",
            rule.alwaysOn and "ALW" or (on and "ON" or "off"), rule.setting,
            table.concat(rule.missions, ","),
            on and (#sorted > 0 and table.concat(sorted, ", ") or "(not resolved yet)") or "-"))
    end

    if g_missionManager == nil or type(g_missionManager.missions) ~= "table" then
        table.insert(out, "no mission manager; load a savegame first")
        return table.concat(out, "\n")
    end

    local found = 0
    for _, mission in pairs(g_missionManager.missions) do
        local ok, typeName = pcall(function()
            return mission:getMissionTypeName()
        end)
        typeName = ok and tostring(typeName) or "?"

        if typeName:lower():find("bale") ~= nil then
            found = found + 1

            local own = {}
            if type(mission.workAreaTypes) == "table" then
                for typeIndex in pairs(mission.workAreaTypes) do
                    table.insert(own, tostring(typeIndex))
                end
            end
            table.sort(own)

            table.insert(out, string.format(
                "  %s id=%s  needRoundbaler=%s  ownTypes=[%s]  %s",
                typeName, tostring(mission.id), tostring(mission.needRoundbaler),
                table.concat(own, ","),
                tostring(mission.progressTitle or mission.title)))
        end
    end

    if found == 0 then
        table.insert(out, "  no bale contracts active")
    end

    -- BetterContracts' finishField is the switch that drops the running check.
    local config = FlexibleContracts.betterContractsConfig()
    if config ~= nil then
        table.insert(out, string.format("BetterContracts finishField=%s fieldCompletion=%s",
            tostring(config.finishField), tostring(config.fieldCompletion)))
    else
        -- TEMPORARY DIAGNOSTIC 2026-09-18: betterContractsConfig() was reporting nil even
        -- though the mod is confirmed loaded. Turned out this whole block was landing in
        -- consoleWhy() instead of consoleInfo() -- fcInfo never reached it at all, hence
        -- never printing anything here, diagnostic included. Moved to the right function;
        -- keeping the walk-each-step diagnostic one more pass to confirm the ACTUAL
        -- betterContractsConfig() question now that fcInfo can reach it. Remove once
        -- confirmed either way.
        table.insert(out, string.format("BetterContracts: not running  [diag: g_modIsLoaded=%s loaded=%s environment=%s BC=%s]",
            tostring(g_modIsLoaded ~= nil),
            tostring(g_modIsLoaded ~= nil and g_modIsLoaded["FS25_BetterContracts"]),
            tostring(type(rawget(_G, "FS25_BetterContracts"))),
            tostring(type((rawget(_G, "FS25_BetterContracts") or {}).BetterContracts))))
    end
    table.insert(out, string.format(
        "keepFinishedFieldWorkable: setting=%s, actually in effect=%s%s",
        tostring(FlexibleContracts.settings.keepFinishedFieldWorkable),
        tostring(FlexibleContracts.shouldAllowFinishedFieldWork()),
        (FlexibleContracts.settings.keepFinishedFieldWorkable
            and not FlexibleContracts.shouldAllowFinishedFieldWork())
            and "  <- suppressed, BetterContracts' finishField is already handling this" or ""))

    return table.concat(out, "\n")
end

--- Where am I standing, in world coordinates?
--
-- Tried in order rather than assumed, because which of these exists depends on whether you
-- are on foot or in a vehicle, and the API moved between game versions.
local function currentWorldPos()
    local candidates = {}

    if g_localPlayer ~= nil then
        if g_localPlayer.getCurrentVehicle ~= nil then
            local ok, vehicle = pcall(g_localPlayer.getCurrentVehicle, g_localPlayer)
            if ok and type(vehicle) == "table" then
                table.insert(candidates, { vehicle, "vehicle" })
            end
        end
        table.insert(candidates, { g_localPlayer, "player" })
    end

    if g_currentMission ~= nil then
        table.insert(candidates, { g_currentMission.controlledVehicle, "controlled vehicle" })
        table.insert(candidates, { g_currentMission.player, "player" })
    end

    for _, entry in ipairs(candidates) do
        local object, label = entry[1], entry[2]
        if type(object) == "table" and object.rootNode ~= nil then
            local ok, x, _, z = pcall(getWorldTranslation, object.rootNode)
            if ok and x ~= nil then
                return x, z, label
            end
        end
    end

    return nil, nil, nil
end

--- Report EVERY gate between a work area and a mission, for the spot you are standing on.
--
-- Five separate things can refuse the work and they are indistinguishable from the seat:
-- nothing painted on the mission map, the mission belonging to another farm, the mission not
-- running, the work area type not being in the mission's set, or our own widening failing to
-- resolve. This prints all five rather than making us bisect them one restart at a time.
function FlexibleContracts:consoleWhy()
    local out = {}

    local x, z, from = currentWorldPos()
    if x == nil then
        return "Could not work out where you are. Sit in the baler on the field and retry."
    end
    table.insert(out, string.format("position      : %.1f, %.1f (from %s)", x, z, from))

    if g_missionManager == nil then
        return table.concat(out, "\n") .. "\nno mission manager"
    end

    local activeId = -1
    if g_missionManager.getMissionMapActiveMissionIdAtWorldPosition ~= nil then
        local ok, id = pcall(g_missionManager.getMissionMapActiveMissionIdAtWorldPosition,
            g_missionManager, x, z)
        activeId = ok and id or -1
    end
    table.insert(out, string.format("mission map   : activeMissionId=%s%s",
        tostring(activeId),
        (activeId == 0) and "  <- NOTHING HERE, work is refused before any gate runs" or ""))

    local mission = nil
    local okM, m = pcall(g_missionManager.getMissionAtWorldPosition, g_missionManager, x, z)
    if okM then
        mission = m
    end

    if mission == nil then
        table.insert(out, "mission here  : none")

        -- "Nothing here" has two very different causes and they need opposite responses:
        -- the mission is gone from the map (a mod or the game unpainted it), or the mission
        -- is alive and painted somewhere else and you are simply off its polygon. Listing
        -- every live bale mission with its field and how far away it is separates them.
        if g_farmlandManager ~= nil then
            local okF, farmlandId = pcall(g_farmlandManager.getFarmlandIdAtWorldPosition,
                g_farmlandManager, x, z)
            table.insert(out, string.format("farmland here : %s",
                okF and tostring(farmlandId) or "unknown"))
        end

        if type(g_missionManager.missions) == "table" then
            local listed = 0
            for _, m in pairs(g_missionManager.missions) do
                local okT, typeName = pcall(m.getMissionTypeName, m)
                typeName = okT and tostring(typeName) or "?"

                if typeName:lower():find("bale", 1, true) ~= nil then
                    listed = listed + 1

                    local fieldId, dist = "?", "?"
                    if type(m.field) == "table" then
                        if m.field.getId ~= nil then
                            local okI, id = pcall(m.field.getId, m.field)
                            fieldId = okI and tostring(id) or "?"
                        end
                        if m.field.getCenterOfFieldWorldPosition ~= nil then
                            local okC, cx, cz = pcall(m.field.getCenterOfFieldWorldPosition,
                                m.field)
                            if okC and cx ~= nil and cz ~= nil then
                                dist = string.format("%.0fm",
                                    math.sqrt((cx - x) ^ 2 + (cz - z) ^ 2))
                            end
                        end
                    end

                    local okR, running = pcall(m.getIsRunning, m)
                    table.insert(out, string.format(
                        "  %s id=%s field=%s status=%s running=%s inMap=%s centre %s away",
                        typeName, tostring(m.id), fieldId, tostring(m.status),
                        okR and tostring(running) or "?",
                        tostring(m.isInMissionMap), dist))
                end
            end

            if listed == 0 then
                table.insert(out, "  no bale missions exist at all -- the contract is gone")
            end
        end

        return table.concat(out, "\n")
    end

    local function call(fn, ...)
        if fn == nil then
            return "n/a"
        end
        local ok, result = pcall(fn, ...)
        return ok and tostring(result) or "error"
    end

    table.insert(out, string.format("mission here  : id=%s type=%s",
        tostring(mission.id), call(mission.getMissionTypeName, mission)))
    table.insert(out, string.format("status        : %s  getIsRunning=%s  isInMissionMap=%s",
        tostring(mission.status), call(mission.getIsRunning, mission),
        tostring(mission.isInMissionMap)))

    local myFarm = g_localPlayer ~= nil and g_localPlayer.farmId or nil
    table.insert(out, string.format("farm          : mission=%s you=%s%s",
        tostring(mission.farmId), tostring(myFarm),
        (myFarm ~= nil and mission.farmId ~= myFarm)
            and "  <- MISMATCH, getIsMissionWorkAllowed refuses on this alone" or ""))

    -- Finally the gate itself, asked exactly as the game asks it.
    local types = { ["(nil)"] = nil }
    for typeIndex, name in pairs(FlexibleContracts.getExtraTypesFor("baleMission") or {}) do
        types[name] = typeIndex
    end

    table.insert(out, "getIsWorkAllowed:")
    local okNil, allowedNil = pcall(mission.getIsWorkAllowed, mission,
        mission.farmId, x, z, nil, nil)
    table.insert(out, string.format("  workAreaType=(nil)      -> %s",
        okNil and tostring(allowedNil) or "error"))

    for name, typeIndex in pairs(types) do
        if typeIndex ~= nil then
            local ok, allowed = pcall(mission.getIsWorkAllowed, mission,
                mission.farmId, x, z, typeIndex, nil)
            table.insert(out, string.format("  workAreaType=%-10s -> %s   (own set has it: %s)",
                name, ok and tostring(allowed) or "error",
                tostring(type(mission.workAreaTypes) == "table"
                    and mission.workAreaTypes[typeIndex] ~= nil)))
        end
    end

    return table.concat(out, "\n")
end

--- Write down WHY when the game says "you don't have access to this land".
--
-- The message has several possible causes that look the same from the seat, and it can come
-- and go. WorkArea sets showFarmlandNotOwnedWarning on the tool just before showing it, so
-- the tool is known for certain. Only for tool types we open up, at most once every ten
-- seconds and twenty times a session.
FlexibleContracts.REFUSAL_LOG_INTERVAL_MS = 10000
FlexibleContracts.REFUSAL_LOG_MAX = 20
FlexibleContracts.refusalLogCount = 0
FlexibleContracts.refusalLogTime = nil

local function describeRefusalAt(tool, farmId, node, workAreaType)
    local x, _, z = getWorldTranslation(node)
    local owner = g_farmlandManager:getFarmlandOwner(
        g_farmlandManager:getFarmlandIdAtWorldPosition(x, z))
    local mission = g_missionManager:getMissionAtWorldPosition(x, z)
    if mission == nil then
        return string.format("(%.1f, %.1f) no contract here, land owner %s", x, z,
            tostring(owner))
    end
    return string.format("(%.1f, %.1f) %s farm %s status %s allowed %s", x, z,
        tostring(missionTypeName(mission)), tostring(mission.farmId), tostring(mission.status),
        tostring(mission:getIsWorkAllowed(farmId, x, z, workAreaType, tool)))
end

function FlexibleContracts.logRefusal()
    local now = g_currentMission.time
    if FlexibleContracts.refusalLogCount >= FlexibleContracts.REFUSAL_LOG_MAX
        or (FlexibleContracts.refusalLogTime ~= nil
            and now - FlexibleContracts.refusalLogTime < FlexibleContracts.REFUSAL_LOG_INTERVAL_MS) then
        return
    end

    local vehicle = g_localPlayer ~= nil and g_localPlayer:getCurrentVehicle() or nil
    if vehicle == nil or vehicle.rootVehicle == nil then
        return
    end

    local extra = FlexibleContracts.getExtraTypesFor("baleMission") or {}
    for _, tool in ipairs(vehicle.rootVehicle.childVehicles or {}) do
        local spec = tool.spec_workArea
        if spec ~= nil and spec.showFarmlandNotOwnedWarning then
            for index, area in ipairs(spec.workAreas) do
                if extra[area.type] ~= nil and area.requiresOwnedFarmland
                    and tool:getIsWorkAreaActive(area) then
                    local farmId = tool:getActiveFarm()
                    FlexibleContracts.refusalLogTime = now
                    FlexibleContracts.refusalLogCount = FlexibleContracts.refusalLogCount + 1

                    local config = FlexibleContracts.betterContractsConfig()
                    log("no access shown for %s, area %d %s, your farm %s, BetterContracts " ..
                        "complete field %s: %s | %s | %s", tostring(tool:getFullName()), index,
                        extra[area.type], tostring(farmId),
                        config == nil and "n/a" or tostring(config.finishField),
                        describeRefusalAt(tool, farmId, area.start, area.type),
                        describeRefusalAt(tool, farmId, area.width, area.type),
                        describeRefusalAt(tool, farmId, area.height, area.type))
                    return
                end
            end
        end
    end
end

function FlexibleContracts.installRefusalLog()
    if BaseMission == nil or BaseMission.showBlinkingWarning == nil then
        return false
    end

    BaseMission.showBlinkingWarning = Utils.appendedFunction(BaseMission.showBlinkingWarning,
        function(_, text)
            if g_i18n ~= nil and text == g_i18n:getText("warning_youDontHaveAccessToThisLand") then
                pcall(FlexibleContracts.logRefusal)
            end
        end)
    return true
end

function FlexibleContracts:consoleTrace()
    FlexibleContracts.traceClaims = not FlexibleContracts.traceClaims
    return "Claim tracing " .. (FlexibleContracts.traceClaims and "ON" or "OFF")
end

if addConsoleCommand ~= nil then
    addConsoleCommand("fcInfo", "Show contract work-area gating and active bale contracts",
        "consoleInfo", FlexibleContracts)
    addConsoleCommand("fcTrace", "Toggle per-bale claim tracing in the log",
        "consoleTrace", FlexibleContracts)
    addConsoleCommand("fcWhy", "Explain why work is or is not allowed where you stand",
        "consoleWhy", FlexibleContracts)
end

-- NOT loadSettings() here: the savegame directory does not exist until a game is loaded, so
-- reading is deferred to BaseMission.loadMapFinished. Everything below runs on defaults until
-- then, which is fine -- no contract is evaluated before a map exists.
FlexibleContracts.installSettingsLoad()
FlexibleContracts.install()
FlexibleContracts.installRefusalLog()
FlexibleContracts.installBaleClaim()
FlexibleContracts.installFinishedFieldAccess()
FlexibleContracts.installRewardMultiplier()
FlexibleContracts.installSettingsSync()
