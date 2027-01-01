--
-- FlexibleContractsBorrowNet
--
-- Getting the options of borrowed machines from the player to the server, and back to everyone.
--
--   choice   player -> server   what was set in the window. Sent right before the game's own
--                               MissionStartEvent; events arrive in the order they were sent.
--   lock     server -> players  what a contract that just started really got: price, set number,
--                               machines left out. Players who join later get the same inside the
--                               contract's own stream.
--   setups   server -> players  the farms' saved setups, when joining and on every change
--
-- MissionStartEvent itself is left alone: BetterContracts writes its own fields into it.
--
-- IN SINGLE PLAYER NOTHING IS WRITTEN OR READ. Connection:sendEvent calls event:run() straight
-- away. So everything an event does is in run(); readStream only fills the event.
--
-- THE SERVER DECIDES. A player only sends ids ("w15"). Whether those are offered, what they
-- cost, how big the crop is and what gets left out is worked out on the server.
--

local Borrow = FlexibleContractsBorrow
local log, safely = Borrow.log, Borrow.safely

Borrow.pending = {}                    -- user id -> the choice that waits for its contract start
Borrow.PENDING_MS = 120000

--------------------------------------------------------------------------------
-- Streams. Always read exactly what was written, also when it can't be used.
--------------------------------------------------------------------------------

local function writeChoices(streamId, choices)
    for _, row in ipairs(Borrow.ROWS) do
        if streamWriteBool(streamId, choices[row] ~= nil) then
            streamWriteString(streamId, choices[row])
        end
    end
end

local function readChoices(streamId)
    local choices = {}
    for _, row in ipairs(Borrow.ROWS) do
        if streamReadBool(streamId) then
            choices[row] = streamReadString(streamId)
        end
    end
    return choices
end

local function writeLock(streamId, borrow)
    streamWriteInt32(streamId, borrow.group or 0)
    streamWriteInt32(streamId, borrow.fee)
    streamWriteUInt8(streamId, #borrow.leftOut)
    for _, index in ipairs(borrow.leftOut) do
        streamWriteUInt8(streamId, index)
    end
end

local function readLock(streamId)
    local borrow = { group = streamReadInt32(streamId), fee = streamReadInt32(streamId), leftOut = {}, machines = {} }
    for _ = 1, streamReadUInt8(streamId) do
        table.insert(borrow.leftOut, streamReadUInt8(streamId))
    end
    return borrow
end

--------------------------------------------------------------------------------
-- choice: player -> server
--------------------------------------------------------------------------------

FlexibleContractsBorrowChoiceEvent = {}
local ChoiceEvent = FlexibleContractsBorrowChoiceEvent
local ChoiceEvent_mt = Class(ChoiceEvent, Event)
InitEventClass(ChoiceEvent, "FlexibleContractsBorrowChoiceEvent")

function ChoiceEvent.emptyNew()
    return Event.new(ChoiceEvent_mt)
end

function ChoiceEvent.new(mission, farmId, group, choices, save)
    local self = ChoiceEvent.emptyNew()
    self.mission, self.farmId, self.group, self.choices, self.save = mission, farmId, group, choices, save
    return self
end

function ChoiceEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.mission)
    streamWriteUIntN(streamId, self.farmId, FarmManager.FARM_ID_SEND_NUM_BITS)
    streamWriteInt32(streamId, self.group)
    streamWriteBool(streamId, self.save)
    local files = {}
    for filename in pairs(self.choices) do
        table.insert(files, filename)
    end
    streamWriteUInt8(streamId, #files)
    for _, filename in ipairs(files) do
        streamWriteString(streamId, NetworkUtil.convertToNetworkFilename(filename))
        writeChoices(streamId, self.choices[filename])
    end
end

function ChoiceEvent:readStream(streamId, connection)
    self.mission = NetworkUtil.readNodeObject(streamId)
    self.farmId = streamReadUIntN(streamId, FarmManager.FARM_ID_SEND_NUM_BITS)
    self.group = streamReadInt32(streamId)
    self.save = streamReadBool(streamId)
    self.choices = {}
    for _ = 1, streamReadUInt8(streamId) do
        local filename = NetworkUtil.convertFromNetworkFilename(streamReadString(streamId))
        self.choices[filename] = readChoices(streamId)
    end
    self:run(connection)
end

function ChoiceEvent:run(connection)
    if not connection:getIsServer() then
        safely("taking a player's choice", Borrow.receiveChoice, self, connection)
    end
end

--- On the server. A choice that isn't in order is dropped; the contract then starts normally.
function Borrow.receiveChoice(event, connection)
    local userId = g_currentMission.userManager:getUserIdByConnection(connection)
    local farm = g_farmManager:getFarmByUserId(userId)
    -- Without a user the permission check below refuses it on a server; alone in your own game
    -- it doesn't matter who you are.
    userId = userId or 0
    Borrow.pending[userId] = nil

    local mission = event.mission
    if mission == nil or mission.vehiclesToLoad == nil or mission.status ~= MissionStatus.CREATED then
        log("choice dropped: the contract is gone or already started")
        return
    end
    if farm == nil or farm.farmId ~= event.farmId
        or not g_currentMission:getHasPlayerPermission("manageContracts", connection, event.farmId) then
        log("choice REFUSED: this player may not manage contracts for farm %s", tostring(event.farmId))
        return
    end
    Borrow.pending[userId] = { mission = mission, farmId = event.farmId, group = event.group,
        choices = event.choices, save = event.save, time = g_time }
    log("choice received for %s, set %s, save %s", Borrow.missionName(mission), tostring(event.group),
        event.save and "on" or "off")
end

--- Find the choice that belongs to a start, and forget every other one for this contract.
function Borrow.takePending(mission, farmId, spawnVehicles)
    local found = nil
    for userId, pending in pairs(Borrow.pending) do
        local tooOld = g_time - pending.time > Borrow.PENDING_MS
        if pending.mission == mission or tooOld then
            Borrow.pending[userId] = nil
            if spawnVehicles and not tooOld and pending.farmId == farmId
                and pending.group == mission.vehicleGroupIdentifier
                and (found == nil or pending.time > found.time) then
                found = pending
            end
        end
    end
    return found
end

function Borrow.installPending()
    local originalStart = MissionManager.startMission
    MissionManager.startMission = function(self, mission, farmId, spawnVehicles, ...)
        if mission == nil then
            return originalStart(self, mission, farmId, spawnVehicles, ...)
        end
        local pending = safely("finding the player's choice", Borrow.takePending, mission, farmId, spawnVehicles)
        local infos = mission.vehiclesToLoad
        local crop = pending ~= nil and safely("the crop estimate", Borrow.cropOf, mission) or nil

        mission.fcPending = pending
        local state = originalStart(self, mission, farmId, spawnVehicles, ...)
        mission.fcPending = nil

        if pending ~= nil and state ~= MissionStartState.OK then
            log("%s was not started (%s), choice dropped", Borrow.missionName(mission), tostring(state))
        elseif pending ~= nil and pending.save then
            safely("saving the setup", Borrow.storeSetups, farmId, infos, pending.choices, crop)
        end
        return state
    end
end

--------------------------------------------------------------------------------
-- lock: server -> players
--------------------------------------------------------------------------------

FlexibleContractsBorrowLockEvent = {}
local LockEvent = FlexibleContractsBorrowLockEvent
local LockEvent_mt = Class(LockEvent, Event)
InitEventClass(LockEvent, "FlexibleContractsBorrowLockEvent")

function LockEvent.emptyNew()
    return Event.new(LockEvent_mt)
end

function LockEvent.new(mission)
    local self = LockEvent.emptyNew()
    self.mission, self.borrow = mission, mission.fcBorrow
    return self
end

function LockEvent:writeStream(streamId, connection)
    NetworkUtil.writeNodeObject(streamId, self.mission)
    writeLock(streamId, self.borrow)
end

function LockEvent:readStream(streamId, connection)
    self.mission = NetworkUtil.readNodeObject(streamId)
    self.borrow = readLock(streamId)
    self:run(connection)
end

function LockEvent:run(connection)
    if connection:getIsServer() and self.mission ~= nil then
        safely("the server's options", Borrow.applyLock, self.mission, self.borrow)
    end
end

function Borrow.sendLock(mission)
    if g_server ~= nil and g_server.broadcastEvent ~= nil then
        g_server:broadcastEvent(LockEvent.new(mission))
    end
end

--- On a player's machine: the same price and the same number of machines as on the server.
function Borrow.applyLock(mission, borrow)
    if g_currentMission:getIsServer() then
        return
    end
    Borrow.coverClass(mission:class())
    local shared = mission:getVehicleGroupFromIdentifier(borrow.group)
    if shared ~= nil then
        mission.vehicleGroupIdentifier = borrow.group
        mission.vehiclesToLoad = Borrow.plan(shared, {}, nil, borrow.leftOut).list
    end
    mission.fcBorrow = borrow
    log("from the server: %s, set %d, %d machines, $%.0f extra, lease cost $%.0f", Borrow.missionName(mission),
        borrow.group, #(mission.vehiclesToLoad or {}), borrow.fee, mission:getVehicleCosts())
end

-- For players who join while a contract runs. Every contract type writes and reads its shared
-- part through these two, so our fields sit in the same place on both sides.
function Borrow.installStream()
    local originalWrite = AbstractMission.writeStream
    AbstractMission.writeStream = function(self, streamId, connection, ...)
        originalWrite(self, streamId, connection, ...)
        if streamWriteBool(streamId, self.fcBorrow ~= nil) then
            writeLock(streamId, self.fcBorrow)
        end
    end

    local originalRead = AbstractMission.readStream
    AbstractMission.readStream = function(self, streamId, connection, ...)
        originalRead(self, streamId, connection, ...)
        if streamReadBool(streamId) then
            safely("the server's options", Borrow.applyLock, self, readLock(streamId))
        end
    end
end

--------------------------------------------------------------------------------
-- setups: "Save this setup"
--------------------------------------------------------------------------------

FlexibleContractsBorrowSetupsEvent = {}
local SetupsEvent = FlexibleContractsBorrowSetupsEvent
local SetupsEvent_mt = Class(SetupsEvent, Event)
InitEventClass(SetupsEvent, "FlexibleContractsBorrowSetupsEvent")

function SetupsEvent.emptyNew()
    return Event.new(SetupsEvent_mt)
end

--- entries: { { farmId, filename, choices }, ... }; empty choices = the setup was removed.
function SetupsEvent.new(entries)
    local self = SetupsEvent.emptyNew()
    self.entries = entries
    return self
end

function SetupsEvent:writeStream(streamId, connection)
    streamWriteUInt16(streamId, #self.entries)
    for _, entry in ipairs(self.entries) do
        streamWriteUIntN(streamId, entry.farmId, FarmManager.FARM_ID_SEND_NUM_BITS)
        streamWriteString(streamId, NetworkUtil.convertToNetworkFilename(entry.filename))
        writeChoices(streamId, entry.choices)
    end
end

function SetupsEvent:readStream(streamId, connection)
    self.entries = {}
    for _ = 1, streamReadUInt16(streamId) do
        local farmId = streamReadUIntN(streamId, FarmManager.FARM_ID_SEND_NUM_BITS)
        local filename = NetworkUtil.convertFromNetworkFilename(streamReadString(streamId))
        table.insert(self.entries, { farmId = farmId, filename = filename, choices = readChoices(streamId) })
    end
    self:run(connection)
end

function SetupsEvent:run(connection)
    if connection:getIsServer() and not g_currentMission:getIsServer() then
        for _, entry in ipairs(self.entries) do
            Borrow.setSetup(entry.farmId, entry.filename, entry.choices)
        end
        log("%d saved setup(s) from the server", #self.entries)
    end
end

function Borrow.setSetup(farmId, filename, choices)
    Borrow.setups[farmId] = Borrow.setups[farmId] or {}
    Borrow.setups[farmId][filename] = next(choices) ~= nil and choices or nil
    Borrow.setupsRevision = Borrow.setupsRevision + 1
end

--- Save what was set in the window (server). A row this machine doesn't offer right now (its
--- module is off, or "Fits the crop" outside a harvest) wasn't on the screen, so it stays saved.
function Borrow.storeSetups(farmId, infos, choicesByFile, crop)
    local _, fitFile = Borrow.cropTrailers(infos, crop)
    local entries, done = {}, {}
    for _, info in ipairs(infos) do
        local filename = info.filename
        local options = not done[filename]
            and Borrow.optionsFor(info, filename == fitFile and crop.liters or nil) or nil
        done[filename] = true
        if options ~= nil then
            local old = Borrow.setups[farmId] ~= nil and Borrow.setups[farmId][filename] or {}
            local asked, new, changed = choicesByFile[filename] or {}, {}, false
            for _, row in ipairs(Borrow.ROWS) do
                if options[row] == nil or (asked[row] ~= nil and Borrow.indexOf(options[row], asked[row]) == nil) then
                    new[row] = old[row]
                else
                    new[row] = asked[row]
                end
                changed = changed or new[row] ~= old[row]
            end
            if changed then
                Borrow.setSetup(farmId, filename, new)
                table.insert(entries, { farmId = farmId, filename = filename, choices = new })
                log("setup %s for farm %d: %s %s", next(new) ~= nil and "saved" or "removed", farmId,
                    Borrow.shortFile(filename), Borrow.choicesText(new))
            end
        end
    end
    if #entries > 0 and g_server ~= nil and g_server.broadcastEvent ~= nil then
        g_server:broadcastEvent(SetupsEvent.new(entries))
    end
end

function Borrow.sendAllSetups(connection)
    local entries = {}
    for farmId, setups in pairs(Borrow.setups) do
        for filename, choices in pairs(setups) do
            table.insert(entries, { farmId = farmId, filename = filename, choices = choices })
        end
    end
    if #entries > 0 then
        connection:sendEvent(SetupsEvent.new(entries))
    end
end

--- The number of a deleted farm is given to the next new one.
function Borrow:onFarmDeleted(farmId)
    Borrow.setups[farmId] = nil
    Borrow.setupsRevision = Borrow.setupsRevision + 1
end

--------------------------------------------------------------------------------
-- Install
--------------------------------------------------------------------------------

function Borrow.installNet()
    if Borrow.isOff then
        return
    end
    if MissionManager == nil or MissionManager.startMission == nil
        or AbstractMission.writeStream == nil or AbstractMission.readStream == nil
        or FSBaseMission == nil or FSBaseMission.sendInitialClientState == nil then
        log("WARNING: the game's contract start changed; the window for borrowed machines is off")
        Borrow.noWindow = true
        return
    end
    Borrow.installPending()
    Borrow.installStream()
    FSBaseMission.sendInitialClientState = Utils.appendedFunction(FSBaseMission.sendInitialClientState,
        function(_, connection)
            safely("sending the saved setups", Borrow.sendAllSetups, connection)
        end)
    table.insert(Borrow.mapLoadedSteps, function()
        g_messageCenter:subscribe(MessageType.FARM_DELETED, Borrow.onFarmDeleted, Borrow)
    end)
end

Borrow.installNet()
