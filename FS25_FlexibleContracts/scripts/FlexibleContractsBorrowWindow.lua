--
-- FlexibleContractsBorrowWindow
--
-- The window "Borrowed machines", and the two places it opens from.
--
--   Contracts page, Borrow Items          -> window -> Borrow
--   BetterContracts' list of machine sets -> click a line, or Enter -> window -> Continue
--                                         -> back in its list -> its own OK borrows
--
-- The window never offers another set of machines; that is BetterContracts' job. It only sets
-- options for the set in front of you. Back throws away what was changed.
--
-- A SESSION is one opening of the window: the machines, what each offers, and the choices made
-- so far. It knows nothing about the screen, so it can be tested without the game. The dialog
-- under it only draws a session.
--

local Borrow = FlexibleContractsBorrow
local log, safely = Borrow.log, Borrow.safely

Borrow.WINDOW_NAME = "FlexibleContractsBorrowDialog"
Borrow.WINDOW_XML = "gui/FlexibleContractsBorrowDialog.xml"
Borrow.MOD_DIR = g_currentModDirectory

--------------------------------------------------------------------------------
-- A session
--------------------------------------------------------------------------------

local Session = {}
Session.__index = Session
Borrow.Session = Session

local function machineName(info)
    local storeItem = g_storeManager:getItemByXMLFilename(info.filename)
    local name = storeItem ~= nil and storeItem.name or Borrow.shortFile(info.filename)
    local brand = storeItem ~= nil and g_brandManager ~= nil
        and g_brandManager:getBrandByIndex(storeItem.brandIndex) or nil
    if brand ~= nil and brand.title ~= nil and brand.name ~= "NONE" then
        name = brand.title .. " " .. name
    end
    if FlexibleContractsPlow ~= nil and FlexibleContractsPlow.isPlow(info) then
        name = name .. " (plow)"
    end
    return name
end

--- nil when no machine of the set has anything to choose.
--
-- infos: the machines (shared by all contracts, never changed here). group: the set's number.
-- last: what the player set a moment ago for this same contract and set, or nil.
function Session.new(mission, infos, group, last)
    if Borrow.getApi() == nil or infos == nil then
        return nil
    end
    local self = setmetatable({ mission = mission, infos = infos, group = group, machines = {}, choices = {},
        save = true, loaded = false }, Session)
    self.crop = Borrow.cropOf(mission)
    local trailers, fitFile = Borrow.cropTrailers(infos, self.crop)
    self.hasCropTrailer = next(trailers) ~= nil

    local byFile = {}
    for _, info in ipairs(infos) do
        local machine = byFile[info.filename]
        if machine ~= nil then
            machine.count = machine.count + 1
        else
            local options = Borrow.optionsFor(info, info.filename == fitFile and self.crop.liters or nil)
            if options ~= nil then
                machine = { filename = info.filename, name = machineName(info), options = options, count = 1 }
                byFile[info.filename] = machine
                table.insert(self.machines, machine)
            end
        end
    end
    if #self.machines == 0 then
        return nil
    end

    local saved = Borrow.setups[g_currentMission:getFarmId()] or {}
    for _, machine in ipairs(self.machines) do
        local from = last ~= nil and last.choices or saved
        self.choices[machine.filename] = table.clone(from[machine.filename] or {})
        for _, row in ipairs(Borrow.ROWS) do
            if last == nil and Borrow.indexOf(machine.options[row], self.choices[machine.filename][row]) ~= nil then
                self.loaded = true
            end
        end
    end
    if last ~= nil then
        self.save = last.save
    end
    return self
end

--- The rows this machine has, in the order of the window.
function Session:rowsOf(machine)
    local rows = {}
    for _, row in ipairs(Borrow.ROWS) do
        if machine.options[row] ~= nil then
            table.insert(rows, row)
        end
    end
    return rows
end

--- 1 = Normal, 2 = the first step, ...
function Session:getState(machine, row)
    return (Borrow.indexOf(machine.options[row], self.choices[machine.filename][row]) or 0) + 1
end

function Session:setState(machine, row, state)
    local option = machine.options[row].list[state - 1]
    self.choices[machine.filename][row] = option ~= nil and option.id or nil
end

--- What the contract would cost with these choices, what it costs without, and the plan.
function Session:quote()
    local plan = Borrow.plan(self.infos, self.choices, self.crop)
    return Borrow.costWith(self.mission, plan.list, plan.fee), Borrow.costWith(self.mission, self.infos, 0), plan
end

--------------------------------------------------------------------------------
-- Texts
--------------------------------------------------------------------------------

local function money(amount)
    return g_i18n:formatMoney(amount, 0, true, true)
end

local function liters(amount)
    return g_i18n:formatFluid(amount)
end

local function valueText(row, value)
    if row == "tank" and value == 0 then
        return "no tank"
    elseif row == "capacity" or row == "tank" then
        return liters(value)
    elseif row == "width" then
        return string.format("%.1f m", value)
    elseif row == "speed" then
        return string.format("%.0f %s", g_i18n:getSpeed(value), g_i18n:getSpeedMeasuringUnit())
    end
    return string.format("%.0f%%", value * 100)
end

function Session:titleOf(machine, row)
    if row == "capacity" then
        return machine.options.capacity.isTrailer and "Trailer size" or "Capacity"
    end
    return row == "tank" and "Crop tank" or row == "width" and "Working width" or row == "speed" and "Working speed" or "Usage"
end

function Session:textsOf(machine, row)
    local entry = machine.options[row]
    local texts = { entry.stock ~= nil and string.format("Normal (%s)", valueText(row, entry.stock)) or "Normal" }
    for _, option in ipairs(entry.list) do
        local text = valueText(row, option.value)
        if option.id == Borrow.FIT then
            text = "Fits the crop: " .. text
        end
        if option.price > 0 then
            text = string.format("%s (+%s)", text, money(option.price))
        end
        table.insert(texts, text)
    end
    return texts
end

--- "Krampe SKS 30/1050 (x2)"; (x1) once a chosen size has taken the place of the other one.
function Session:machineTexts(plan)
    local coming = {}
    for _, info in ipairs(plan.list) do
        coming[info.filename] = (coming[info.filename] or 0) + 1
    end
    local texts = {}
    for index, machine in ipairs(self.machines) do
        texts[index] = machine.count > 1
            and string.format("%s (x%d)", machine.name, coming[machine.filename] or 0) or machine.name
    end
    return texts
end

--- The cost line, up to three lines under it, and the plan they come from.
function Session:infoTexts()
    local cost, normal, plan = self:quote()
    local costText = string.format("Lease cost: %s", money(cost))
    if math.abs(cost - normal) >= 0.5 then
        costText = string.format("%s (normally %s)", costText, money(normal))
    end

    local lines = {}
    if self.crop ~= nil and (self.hasCropTrailer or plan.tankLiters > 0) then
        local total = plan.trailerLiters + plan.tankLiters
        table.insert(lines, string.format("Crop: about %s. %s %s: %s.", liters(self.crop.liters),
            plan.tankLiters == 0 and "The trailers hold" or not self.hasCropTrailer and "The crop tank holds"
                or "Trailers and crop tank hold", liters(total),
            total >= self.crop.liters and "one trip" or "will need more than one trip"))
    end
    if #plan.leftOut > 0 then
        local others = #plan.leftOut - plan.leftOutTrailers
        table.insert(lines, string.format("%d extra %s left out%s.", plan.leftOutTrailers,
            plan.leftOutTrailers == 1 and "trailer" or "trailers",
            others > 0 and ", with what pulled " .. (plan.leftOutTrailers == 1 and "it" or "them") or ""))
    end
    local missionInfo = g_currentMission.missionInfo
    if missionInfo ~= nil and missionInfo.trailerFillLimit then
        for _, machine in ipairs(self.machines) do
            if machine.options.capacity ~= nil and machine.options.capacity.isTrailer
                and self:getState(machine, "capacity") > 1 then
                table.insert(lines, "The trailer weight limit is on: a big trailer stops filling early.")
                break
            end
        end
    end
    if self.loaded and #lines < 3 then
        table.insert(lines, "Saved setup loaded.")
    end
    return costText, lines, plan
end

--------------------------------------------------------------------------------
-- The dialog
--------------------------------------------------------------------------------

if MessageDialog ~= nil then
    FlexibleContractsBorrowDialog = {}
    local Dialog = FlexibleContractsBorrowDialog
    local Dialog_mt = Class(Dialog, MessageDialog)
    Dialog.NUM_ROWS = 5
    Dialog.INPUT_DELAY = 250           -- ms; the click that opened the window must not press a button in it

    function Dialog.new(target, custom_mt)
        local self = MessageDialog.new(target, custom_mt or Dialog_mt)
        self.rows = {}
        return self
    end

    --- rawget: MessageDialog has an INSTANCE of its own that this class would inherit.
    function Dialog.getInstance()
        if rawget(Dialog, "INSTANCE") == nil then
            local dialog = Dialog.new()
            g_gui:loadGui(Utils.getFilename(Borrow.WINDOW_XML, Borrow.MOD_DIR), Borrow.WINDOW_NAME, dialog)
            -- Not loadGui's own answer: FS25_Financing wraps that function and loses it.
            if g_gui.guis[Borrow.WINDOW_NAME] == nil then
                error("the window file could not be loaded", 0)
            end
            Dialog.INSTANCE = dialog
        end
        return rawget(Dialog, "INSTANCE")
    end

    --- callback(session), only when the player goes on.
    function Dialog.show(session, okText, callback)
        local dialog = Dialog.getInstance()
        dialog.session, dialog.okText, dialog.callback = session, okText, callback
        dialog.machine = session.machines[1]
        dialog.failure = nil
        g_gui:showDialog(Borrow.WINDOW_NAME)
        if dialog.failure ~= nil then
            -- Half a window is worse than none: close it, the contract then starts normally.
            local failure = dialog.failure
            dialog:close()
            error(failure, 0)
        end
    end

    function Dialog:onOpen()
        Dialog:superClass().onOpen(self)
        self.openedAt = g_time
        if self.session == nil then
            return
        end
        local ok, err = pcall(self.fill, self)
        if not ok then
            self.failure = tostring(err)
        end
    end

    function Dialog:fill()
        self.okButton:setText(self.okText)
        self.buttonBox:invalidateLayout()
        self.machineOption:setTexts(self.session:machineTexts(select(3, self.session:quote())))
        self.machineOption:setState(1)
        self:showRows()
        -- With one machine there is nothing to step through, and that row takes no focus.
        FocusManager:setFocus(#self.session.machines > 1 and self.machineOption or self.rowOption1)
    end

    --- Fill the rows from the top with what this machine has, "Save this setup" last.
    function Dialog:showRows()
        local session, machine = self.session, self.machine
        self.rows = session:rowsOf(machine)
        local count = #self.rows + 1
        for index = 1, Dialog.NUM_ROWS do
            self["row" .. index]:setVisible(index <= count)
            local option, row = self["rowOption" .. index], self.rows[index]
            if row ~= nil then
                self["rowTitle" .. index]:setText(session:titleOf(machine, row))
                option:setTexts(session:textsOf(machine, row))
                option:setState(session:getState(machine, row))
            elseif index == count then
                self["rowTitle" .. index]:setText("Save this setup")
                option:setTexts({ "Off", "On" })
                option:setState(session.save and 2 or 1)
            end
        end
        self:showInfo()
    end

    function Dialog:showInfo()
        local costText, lines, plan = self.session:infoTexts()
        self.costText:setText(costText)
        local position = table.find(self.session.machines, self.machine) or 1
        self.machineOption:setTexts(self.session:machineTexts(plan))
        self.machineOption:setState(position)
        for index = 1, 3 do
            self["infoText" .. index]:setText(lines[index] or "")
        end
    end

    function Dialog:onClickMachine(state)
        self.machine = self.session.machines[state] or self.machine
        safely("showing a machine", self.showRows, self)
    end

    function Dialog:onClickRow(state, element)
        for index = 1, Dialog.NUM_ROWS do
            if element == self["rowOption" .. index] then
                local row = self.rows[index]
                if row ~= nil then
                    self.session:setState(self.machine, row, state)
                else
                    self.session.save = state == 2
                end
            end
        end
        safely("showing the cost", self.showInfo, self)
    end

    function Dialog:onClickOk()
        if self.session == nil or g_time - (self.openedAt or 0) < Dialog.INPUT_DELAY then
            return true
        end
        -- Close first: what comes next may open the game's own message.
        local callback, session = self.callback, self.session
        self:close()
        if callback ~= nil then
            callback(session)
        end
        return false
    end

    function Dialog:onClickCancel()
        if self.session ~= nil then
            log("window closed with Back, nothing changed")
        end
        self:close()
        return false
    end

    function Dialog:onClickBack()
        return self:onClickCancel()
    end

    function Dialog:onClose()
        Dialog:superClass().onClose(self)
        self.session, self.callback, self.machine = nil, nil, nil
    end
end

--- Open the window for one set. True when it opened; false when there is nothing to choose.
function Borrow.openWindow(mission, infos, group, okText, callback)
    if Borrow.noWindow or FlexibleContractsBorrowDialog == nil then
        return false
    end
    local last = Borrow.lastChoice
    if last ~= nil and (last.mission ~= mission or last.group ~= group) then
        last = nil
    end
    local session = Session.new(mission, infos, group, last)
    if session == nil then
        log("no window for %s, set %s: no machine with options", Borrow.missionName(mission), tostring(group))
        return false
    end
    FlexibleContractsBorrowDialog.show(session, okText, callback)
    log("window opened for %s, set %s: %d machine(s) with options%s", Borrow.missionName(mission), tostring(group),
        #session.machines, session.loaded and ", saved setup loaded" or "")
    return true
end

--- "sks30_150: capacity l500000", or "everything normal"
function Borrow.sessionText(session)
    local parts = {}
    for filename, choices in pairs(session.choices) do
        if next(choices) ~= nil then
            table.insert(parts, Borrow.shortFile(filename) .. ": " .. Borrow.choicesText(choices))
        end
    end
    return #parts > 0 and table.concat(parts, "; ") or "everything normal"
end

--- Send the choice. The game's own start event has to follow right after it.
function Borrow.sendChoice(session)
    log("sending the choice for %s, set %s (%s), save %s", Borrow.missionName(session.mission), tostring(session.group),
        Borrow.sessionText(session), session.save and "on" or "off")
    g_client:getServerConnection():sendEvent(FlexibleContractsBorrowChoiceEvent.new(session.mission,
        g_currentMission:getFarmId(), session.group or 0, session.choices, session.save))
end

--- Hand over to the game's (or BetterContracts') own start: the choice first, then start().
--
-- Room at the shop is checked with the machines that will really come. Without room nothing is
-- sent, or the choice would wait on the server for a later start it wasn't meant for; start()
-- then finds the same and shows the game's message.
local function startWith(session, start)
    local mission = session.mission
    safely("sending the choice", function()
        Borrow.spawnCheck = { mission = mission, list = select(3, session:quote()).list }
        if mission:isSpawnSpaceAvailable() then
            Borrow.sendChoice(session)
        else
            log("no room at the shop, nothing sent")
        end
    end)
    local ok, err = pcall(start)
    Borrow.spawnCheck = nil
    if not ok then
        error(err, 0)
    end
end

--- Is this contract still the one on offer? It can expire while the window is open.
local function isStillOffered(mission)
    return mission.status == MissionStatus.CREATED and table.find(g_missionManager.missions, mission) ~= nil
end

--------------------------------------------------------------------------------
-- Contracts page, Borrow Items
--------------------------------------------------------------------------------

--- Will BetterContracts put up its own list?
function Borrow.chooserIsOn()
    local bc = FlexibleContracts.otherModGlobal("FS25_BetterContracts", "BetterContracts")
    return bc ~= nil and bc.isOn and type(bc.config) == "table" and bc.config.vecSelect == true
end

--- True when the window opened and the contract has to wait for it.
function Borrow.beforeStart(frame, original)
    local contract = frame:getSelectedContract()
    if contract == nil or Borrow.chooserIsOn() then
        return false
    end
    -- The game's own message is the better answer here.
    if g_missionManager:hasFarmReachedMissionLimit(g_currentMission:getFarmId()) then
        return false
    end
    local mission = contract.mission
    return Borrow.openWindow(mission, mission.vehiclesToLoad, mission.vehicleGroupIdentifier, "Borrow", function(session)
        Borrow.lastChoice = session
        -- The list behind the window goes on changing. Never start whatever is selected by now.
        local now = frame:getSelectedContract()
        if now == nil or now.mission ~= mission or not isStillOffered(mission) then
            log("contract changed while the window was open, nothing started")
            InfoDialog.show(g_i18n:getText("contract_notAvailableAnymore"), nil, nil, DialogElement.TYPE_WARNING)
            return
        end
        startWith(session, function()
            original(frame, true)
        end)
    end)
end

function Borrow.installMenu()
    if Borrow.menuInstalled or InGameMenuContractsFrame == nil or InGameMenuContractsFrame.startContract == nil then
        return
    end
    Borrow.menuInstalled = true
    local original = InGameMenuContractsFrame.startContract
    InGameMenuContractsFrame.startContract = function(self, leaseVehicles, ...)
        if leaseVehicles == true then
            safely("the BetterContracts connection", Borrow.connectChooser)
            if safely("opening the window", Borrow.beforeStart, self, original) then
                return
            end
        end
        return original(self, leaseVehicles, ...)
    end
end

--------------------------------------------------------------------------------
-- BetterContracts' list of machine sets
--------------------------------------------------------------------------------
--
-- Only its dialog object is used, and only by adding to it from outside: which contract it shows
-- (mission), the sets in it (groups), its list (vehiclesList) and its start (startLeasing). When
-- one of those is missing we leave it alone; saved setups still count then.

--- Our window for one line of the list. True when it opened.
function Borrow.openForLine(chooser, index)
    local group = type(chooser.groups) == "table" and chooser.groups[index] or nil
    local mission = chooser.mission
    if group == nil or mission == nil then
        return false
    end
    local seen = chooser.fcSessions or {}
    if seen[index] ~= nil then
        Borrow.lastChoice = seen[index]
    end
    return Borrow.openWindow(mission, group.vehicles, group.identifier, "Continue", function(session)
        chooser.fcSessions = chooser.fcSessions or {}
        chooser.fcSessions[index] = session
        Borrow.lastChoice = session
        local plan = select(3, session:quote())
        log("set %s is ready (%s), %d of %d machines come, OK in the list borrows it", tostring(session.group),
            Borrow.sessionText(session), #plan.list, #session.infos)
        safely("redrawing BetterContracts' list", Borrow.redrawChooser, chooser, index)
    end)
end

--- Call one of its drawing functions with the machines that will really come.
--
-- Its sets are shared by all contracts, so nothing is changed in them: while it draws, the dialog
-- holds copies of the sets that went through our window, and its own list goes back right after.
function Borrow.drawChosen(chooser, draw, ...)
    local groups, sessions = chooser.groups, chooser.fcSessions
    if type(groups) ~= "table" or sessions == nil or next(sessions) == nil then
        return draw(chooser, ...)
    end
    local shown = table.clone(groups)
    safely("the machines in BetterContracts' list", function()
        for index, session in pairs(sessions) do
            if groups[index] ~= nil and session.mission == chooser.mission then
                local copy = table.clone(groups[index])
                copy.vehicles = select(3, session:quote()).list
                shown[index] = copy
            end
        end
    end)
    chooser.groups = shown
    local ok, err = pcall(draw, chooser, ...)
    chooser.groups = groups
    if not ok then
        error(err, 0)
    end
end

--- Its text line and its pictures again, after Continue.
function Borrow.redrawChooser(chooser, index)
    chooser.vehiclesList:reloadData()
    if chooser.onListSelectionChanged ~= nil then
        chooser:onListSelectionChanged(chooser.vehiclesList, 1, index)
    end
end

--- Enter. In this dialog it means OK wherever you are, so it would accept the contract before
--- our window was ever seen. The first Enter on a line opens the window; once that line went
--- through it, Enter is OK again.
function Borrow.onChooserEnter(chooser)
    local focused = FocusManager:getFocusedElement()
    if focused ~= nil and (focused == chooser.yesButton or focused == chooser.noButton) then
        return false
    end
    local _, index = chooser.vehiclesList:getSelectedPath()
    if index == nil or (chooser.fcSessions ~= nil and chooser.fcSessions[index] ~= nil) then
        return false
    end
    return Borrow.openForLine(chooser, index)
end

function Borrow.connectChooser()
    if Borrow.chooserConnected or Borrow.noWindow then
        return
    end
    local bc = FlexibleContracts.otherModGlobal("FS25_BetterContracts", "BetterContracts")
    local chooser = bc ~= nil and bc.vehicleSelect or nil
    if chooser == nil then
        return
    end
    Borrow.chooserConnected = true
    local list = chooser.vehiclesList
    if type(list) ~= "table" or list.getSelectedPath == nil or chooser.init == nil or chooser.startLeasing == nil
        or chooser.inputEvent == nil then
        log("WARNING: BetterContracts' list has changed; the window doesn't open from it. Saved setups still count.")
        return
    end

    local originalInit = chooser.init
    chooser.init = function(self, ...)
        self.fcSessions = nil
        return originalInit(self, ...)
    end

    local originalClick = list.onClickCallback
    list.onClickCallback = function(target, clickedList, section, index, ...)
        if originalClick ~= nil then
            originalClick(target, clickedList, section, index, ...)
        end
        safely("opening the window from BetterContracts' list", Borrow.openForLine, chooser, index)
    end

    local originalInput = chooser.inputEvent
    chooser.inputEvent = function(self, action, value, eventUsed)
        if not eventUsed and action == InputAction.MENU_ACCEPT
            and safely("Enter in BetterContracts' list", Borrow.onChooserEnter, self) then
            return true
        end
        return originalInput(self, action, value, eventUsed)
    end

    -- What it shows for a set: the text of the line, and the pictures under the list.
    for _, name in ipairs({ "populateCellForItemInSection", "onListSelectionChanged" }) do
        local originalDraw = chooser[name]
        if originalDraw ~= nil then
            chooser[name] = function(self, ...)
                return Borrow.drawChosen(self, originalDraw, ...)
            end
        end
    end

    local originalStart = chooser.startLeasing
    chooser.startLeasing = function(self, index, ...)
        local session = self.fcSessions ~= nil and self.fcSessions[index] or nil
        if session == nil or session.mission ~= self.mission then
            return originalStart(self, index, ...)
        end
        startWith(session, function()
            originalStart(self, index)
        end)
    end
    log("connected to BetterContracts' list of machines")
end

--------------------------------------------------------------------------------
-- Install
--------------------------------------------------------------------------------

if not Borrow.isOff and g_dedicatedServer == nil then
    -- At map load, so that our wrapper sits outside BetterContracts' own.
    table.insert(Borrow.mapLoadedSteps, Borrow.installMenu)
    table.insert(Borrow.mapLoadedSteps, Borrow.connectChooser)
    -- BetterContracts makes its list at map load too. Which of us comes first depends on the
    -- load order, so try again later; once connected this does nothing.
    local function tryAgain()
        safely("the BetterContracts connection", Borrow.connectChooser)
    end
    if InGameMenuContractsFrame ~= nil and InGameMenuContractsFrame.onFrameOpen ~= nil then
        InGameMenuContractsFrame.onFrameOpen = Utils.appendedFunction(InGameMenuContractsFrame.onFrameOpen, tryAgain)
    end
    if Mission00 ~= nil and Mission00.onStartMission ~= nil then
        Mission00.onStartMission = Utils.appendedFunction(Mission00.onStartMission, tryAgain)
    end
end
