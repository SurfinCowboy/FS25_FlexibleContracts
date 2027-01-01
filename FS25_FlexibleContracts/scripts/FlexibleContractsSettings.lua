--
-- FlexibleContractsSettings
--
-- Puts the mod's options on the game's own settings page, under
-- ESC > Settings > General, so the modSettings XML never has to be edited.
--
-- HOW THIS WORKS
--
-- Same technique as NonStopBalerSettings, and for the same reason: there is no "register a
-- mod setting" API, and InGameMenuSettingsFrame is one of the classes missing from the
-- decompiled scripts. The settings page is a layout full of rows, and GuiElement:clone()
-- copies one. So we find a row of the right type, clone it, point its callback at us, and
-- drop the copy back into the layout.
--
-- The traps, all learned the hard way on the baler mod:
--   1. Cloned elements need FRESH focus ids, or keyboard nav breaks page-wide.
--   2. Controls must be handed to the FocusManager when the GUI is shown.
--   3. Values must be pushed in on onFrameOpen; the page never asks for them.
--   4. BinaryOptionElement and CheckedOptionElement are SIBLINGS, both extending
--      MultiTextOptionElement. Rejecting only one still leaves the other matching, which
--      turns every value row into a two-state toggle showing the first two entries.
--
-- Load order matters: this file must come AFTER FlexibleContracts.lua in modDesc, since it
-- calls into it.
--

FlexibleContractsSettings = {}

FlexibleContractsSettings.CONTROLS = {}

local function log(msg)
    print("[FlexibleContracts] " .. tostring(msg))
end

local function tryCall(obj, methodName, ...)
    if obj == nil then
        return nil
    end
    local fn = obj[methodName]
    if type(fn) ~= "function" then
        return nil
    end
    local ok, result = pcall(fn, obj, ...)
    return ok and result or nil
end

-- 0 is its own first-class choice, not the bottom of the percentage range -- it means
-- "deactivated" (installRewardMultiplier skips applying it entirely), not "multiply by
-- zero". The real range starts at 100% (no change) rather than 50%, since anything below
-- 100% is a pay CUT, which is what "Deactivated" is for -- there was no real use case for
-- a partial cut sitting between those two.
local function buildMultiplierChoices()
    local choices = {
        { value = 0, label = "Deactivated" },
    }
    local v = 1.0
    while v <= 5.0 + 0.0001 do
        table.insert(choices, {
            value = v,
            label = string.format("%d %%", math.floor(v * 100 + 0.5)),
        })
        v = v + 0.1
    end
    return choices
end

-- Built from WIDENING so the page can never drift out of step with what the mod actually
-- does. Adding a rule there puts a row here automatically.
local WIDENING_TITLES = {
    widenBaling        = { "Baling: any pickup",         "Work a baling contract with either bale shape, or with a forage wagon. This is the original feature of this mod." },
    strawFromHarvest   = { "Harvest: keep the straw",    "Bale or pick up the straw your combine leaves on a harvest contract, instead of being locked out of the field." },
    swathingForHarvest = { "Harvest: allow swathing",    "Use a mower or swather on a harvest contract rather than only a combine." },
    grassFromMowing    = { "Mowing: keep the grass",     "Ted, rake, bale or load the grass you cut on a mowing contract." },
    hayFromTedder      = { "Tedding: keep the hay",      "Rake, bale or load the hay you turn on a tedding contract." },
    stonePicking       = { "Allow stone picking",        "Pick stones during ploughing, cultivating and sowing contracts." },
    cultivateOnSow     = { "Sowing: allow cultivating",  "For when you planted the wrong crop: lets you cultivate the field under and start the sowing contract over, instead of being locked out." },
}

local BOOLEAN_OPTIONS = {
    {
        id      = "fc_claim",
        key     = "claimContractBales",
        title   = "Claim contract bales",
        tooltip = "Contract bales belong to nobody, so they cannot be loaded or sold. This hands them to your farm as they are made. In multiplayer only the host claims, and only bales that belong to nobody.",
    },
    {
        id      = "fc_keepAccess",
        key     = "keepFinishedFieldAccess",
        title   = "Keep field after completing",
        tooltip = "A contract you have finished but not collected loses access to its field when the savegame reloads. This restores the access the game already had in memory -- for keeping the field WORKABLE the same session it completes, see 'Work a finished field' below.",
    },
    {
        id      = "fc_keepWorkable",
        key     = "keepFinishedFieldWorkable",
        title   = "Work a finished field",
        tooltip = "Once a contract hits 100%, the base game refuses ALL further work there, even to pick up what's left. This lets you keep working it until you collect. Does nothing if BetterContracts is installed with its own 'complete contract field' option already on -- that one already provides this, and only one should be in control at a time.",
    },
}

for _, rule in ipairs(FlexibleContracts.WIDENING) do
    -- alwaysOn rules get no row. Offering a switch for the feature the mod exists to provide
    -- reads as "turn this mod off", which is not a choice worth presenting.
    if not rule.alwaysOn then
        local text = WIDENING_TITLES[rule.setting] or { rule.setting, "" }
        table.insert(BOOLEAN_OPTIONS, {
            id      = "fc_" .. rule.setting,
            key     = rule.setting,
            title   = text[1],
            tooltip = text[2],
        })
    end
end

-- Last row, deliberately: an advanced/troubleshooting toggle, not a gameplay rule, so it
-- reads better below the widening options than mixed in with them.
table.insert(BOOLEAN_OPTIONS, {
    id      = "fc_debugLogging",
    key     = "debugLogging",
    title   = "Debug logging",
    tooltip = "Print routine per-bale and per-contract activity (claims, skipped claims, field-access restores) to the log. Leave off unless you're troubleshooting.",
})

local CHOICE_OPTIONS = {
    {
        id      = "fc_reward",
        key     = "rewardMultiplier",
        title   = "Contract payout",
        tooltip = "Multiplies what every field contract pays, 100% (no change) to 500%, or Deactivated to turn this off entirely. This MULTIPLIES with BetterContracts' own Reward slider rather than replacing it, so 200% here with 150% there pays 300%. Run fcInfo to see the combined figure.",
        choices = buildMultiplierChoices(),
    },
}

--------------------------------------------------------------------------------
-- Cloning helpers
--------------------------------------------------------------------------------

local function updateFocusIds(element)
    if element == nil then
        return
    end

    element.focusId = FocusManager:serveAutoFocusId()

    for _, child in pairs(element.elements) do
        updateFocusIds(child)
    end
end

local function isa(element, class)
    if type(element) ~= "table" or type(element.isa) ~= "function" or class == nil then
        return false
    end
    local ok, result = pcall(element.isa, element, class)
    return ok and result == true
end

local function findBooleanTemplate(settingsPage, settingsLayout)
    if type(settingsLayout.elements) == "table" then
        for _, box in ipairs(settingsLayout.elements) do
            if type(box) == "table" and type(box.elements) == "table"
                and isa(box.elements[1], CheckedOptionElement) then
                return box
            end
        end
    end

    return settingsPage.checkWoodHarvesterAutoCutBox
end

--- Is this control limited to two states?
--
-- BinaryOptionElement enforces the limit (BinaryOptionElement.lua:171 rejects a text list
-- that is not exactly 2). CheckedOptionElement is listed because it is the other on/off row
-- type, not because it warns.
local function isTwoStateControl(control)
    return isa(control, BinaryOptionElement) or isa(control, CheckedOptionElement)
end

local function findChoiceTemplate(settingsLayout)
    if type(settingsLayout.elements) ~= "table" then
        return nil
    end

    for _, box in ipairs(settingsLayout.elements) do
        if type(box) == "table" and type(box.elements) == "table" then
            local control = box.elements[1]
            if isa(control, MultiTextOptionElement) and not isTwoStateControl(control) then
                return box
            end
        end
    end

    return nil
end

local function addSectionHeader(settingsPage, settingsLayout, title)
    if type(settingsLayout.elements) == "table" then
        for _, element in ipairs(settingsLayout.elements) do
            if type(element) == "table" and element.name == "sectionHeader" then
                local clone = element:clone(settingsLayout)
                if clone ~= nil then
                    tryCall(clone, "setText", title)
                    clone.focusId = FocusManager:serveAutoFocusId()
                    table.insert(settingsPage.controlsList, clone)
                    return clone
                end
            end
        end
    end

    if TextElement == nil then
        return nil
    end

    local header = TextElement.new()
    header:applyProfile("fs25_settingsSectionHeader", true)
    tryCall(header, "setText", title)
    header.name = "sectionHeader"
    settingsLayout:addElement(header)

    return header
end

local function finishRow(settingsPage, settingsLayout, box, control, option, callbackName)
    box.id = option.id .. "box"

    control.target = FlexibleContractsSettings
    control.id = option.id
    control:setCallback("onClickCallback", callbackName)
    control:setDisabled(false)

    if control.elements[1] ~= nil then
        tryCall(control.elements[1], "setText", option.tooltip)
    end
    if box.elements[2] ~= nil then
        tryCall(box.elements[2], "setText", option.title)
    end

    updateFocusIds(box)
    table.insert(settingsPage.controlsList, box)
end

local function addBooleanOption(settingsPage, settingsLayout, option)
    local original = findBooleanTemplate(settingsPage, settingsLayout)
    if original == nil then
        log("WARNING: no boolean row to clone; skipping '" .. option.id .. "'")
        return nil
    end

    local box = original:clone(settingsLayout)
    if box == nil or box.elements[1] == nil then
        log("WARNING: cloning a boolean row failed for '" .. option.id .. "'")
        return nil
    end

    local control = box.elements[1]
    control:setTexts({ g_i18n:getText("ui_off"), g_i18n:getText("ui_on") })
    finishRow(settingsPage, settingsLayout, box, control, option, "onBooleanChanged")

    return control
end

local function addChoiceOption(settingsPage, settingsLayout, option)
    local original = findChoiceTemplate(settingsLayout)
    if original == nil then
        log("WARNING: no multi-value row to clone; skipping '" .. option.id .. "'")
        return nil
    end

    local box = original:clone(settingsLayout)
    if box == nil or box.elements[1] == nil then
        log("WARNING: cloning a value row failed for '" .. option.id .. "'")
        return nil
    end

    local labels = {}
    for _, choice in ipairs(option.choices) do
        table.insert(labels, choice.label)
    end

    -- Checked BEFORE setTexts, because a two-state control warns and prints a callstack on
    -- the way past.
    local control = box.elements[1]
    if isTwoStateControl(control) then
        log("WARNING: value row template resolved to a two-state control; skipping '" .. option.id .. "'")
        tryCall(box, "delete")
        return nil
    end

    control:setTexts(labels)
    finishRow(settingsPage, settingsLayout, box, control, option, "onChoiceChanged")

    return control
end

--------------------------------------------------------------------------------
-- Callbacks
--------------------------------------------------------------------------------

-- Deferred, deliberately. A MultiTextOption fires its callback once per step, so walking the
-- payout slider from 50% to 500% is forty-five changes. Writing the file each time is what
-- produced sixty save-reload cycles in the baler mod before it was debounced. Here a change
-- only updates the table and marks it dirty; the file is written once, on leaving the page.
local pendingSave = false

local function commit()
    pendingSave = true
    -- Cheap, and it has to happen immediately rather than on flush: the widening cache is
    -- read by the work-area gate on the very next tick, while you are still on the page.
    FlexibleContracts.invalidateWidening()
end

local function flush()
    if not pendingSave then
        return
    end
    pendingSave = false

    pcall(FlexibleContracts.saveSettings)

    -- Tell the clients once, on leaving the page, rather than on every step of a slider.
    if FlexibleContracts.isMultiplayerGame() then
        pcall(FlexibleContracts.broadcastSettings)
    end
end

--- Is this option one of the ones a client's own settings page never overrides?
--
-- debugLogging is a local log-verbosity preference, not a gameplay rule -- every machine
-- can always change its own, host or not. Checked against SYNCED_BOOLEAN_SETTINGS directly
-- (not a second, driftable "is this the debug one" flag here), matching the fix
-- NonStopBaler.lua already needed for its own identical setting: that flag was found greyed
-- out for non-host clients too, because refresh() disabled every non-singleplayer control
-- uniformly with no distinction for settings that don't need host authority.
local function isSyncedOption(key)
    for _, syncedKey in ipairs(FlexibleContracts.SYNCED_BOOLEAN_SETTINGS) do
        if syncedKey == key then
            return true
        end
    end
    return false
end

local function isSuppressedByBetterContracts()
    local config = FlexibleContracts.betterContractsConfig()
    return config ~= nil and config.finishField == true
end

--- Say in the log when the "Work a finished field" row becomes greyed out or free again.
--
-- Only on a change, so opening the menu ten times writes one line. It makes the grey-out
-- checkable from log.txt instead of by eye, and it names what we actually read from
-- BetterContracts, which is the first question when the row looks wrong.
local lastFinishedRowState = nil

local function logFinishedRowState(editable)
    local config = FlexibleContracts.betterContractsConfig()
    local state = string.format("Work a finished field row: %s (BetterContracts complete contract field: %s, may edit: %s)",
        (editable and not isSuppressedByBetterContracts()) and "available" or "GREYED OUT",
        config == nil and "not found" or tostring(config.finishField),
        tostring(editable))

    if state ~= lastFinishedRowState then
        lastFinishedRowState = state
        log(state)
    end
end

function FlexibleContractsSettings:onBooleanChanged(state, element)
    local id = element ~= nil and element.id or nil
    if id == nil then
        return
    end

    for _, option in ipairs(BOOLEAN_OPTIONS) do
        if option.id == id then
            local synced = isSyncedOption(option.key)

            -- Belt and braces: a synced row is disabled on a client, but a disabled row is a
            -- UI state and this is the only place that actually writes.
            if synced and not FlexibleContracts.canEditSettings() then
                FlexibleContractsSettings.refresh()
                return
            end

            FlexibleContracts.settings[option.key] = (state == CheckedOptionElement.STATE_CHECKED)

            if synced then
                commit()
            else
                -- Not a gameplay rule, so no widening-cache invalidation and no
                -- broadcastSettings() round-trip to the server -- just this machine's own
                -- copy. saveSettings() already no-ops safely for a client with nothing of
                -- its own to write (the file is per-savegame, host-owned); a host writes it
                -- normally.
                pcall(FlexibleContracts.saveSettings)
            end
            return
        end
    end
end

function FlexibleContractsSettings:onChoiceChanged(state, element)
    local id = element ~= nil and element.id or nil
    if id == nil then
        return
    end

    if not FlexibleContracts.canEditSettings() then
        FlexibleContractsSettings.refresh()
        return
    end

    for _, option in ipairs(CHOICE_OPTIONS) do
        if option.id == id then
            local choice = option.choices[state]
            if choice ~= nil then
                FlexibleContracts.settings[option.key] = choice.value
                commit()
            end
            return
        end
    end
end

--- Push current values into the controls when the settings page opens.
function FlexibleContractsSettings.refresh()
    local s = FlexibleContracts.settings

    -- On a client these show the HOST's settings and are read-only. Shown rather than hidden,
    -- so a player can see what the server is running instead of wondering why baling a
    -- harvest contract works for them and not for someone else.
    local editable = FlexibleContracts.canEditSettings()
    logFinishedRowState(editable)

    for _, option in ipairs(BOOLEAN_OPTIONS) do
        local control = FlexibleContractsSettings.CONTROLS[option.id]
        if control ~= nil then
            local checked = s[option.key] == true
            -- A non-synced option (debugLogging) is always editable, host or client -- see
            -- isSyncedOption.
            local optionEditable = editable or not isSyncedOption(option.key)
            if option.key == "keepFinishedFieldWorkable" and isSuppressedByBetterContracts() then
                checked = false
                optionEditable = false
            end
            tryCall(control, "setIsChecked", checked)
            tryCall(control, "setDisabled", not optionEditable)
        end
    end

    for _, option in ipairs(CHOICE_OPTIONS) do
        local control = FlexibleContractsSettings.CONTROLS[option.id]
        if control ~= nil then
            -- Nearest match, so a hand-edited file with an off-grid value lands on something
            -- sensible instead of resetting to the first entry.
            local current = s[option.key] or option.choices[1].value
            local bestIndex, bestDelta = 1, math.huge
            for i, choice in ipairs(option.choices) do
                local delta = math.abs(choice.value - current)
                if delta < bestDelta then
                    bestIndex, bestDelta = i, delta
                end
            end
            tryCall(control, "setState", bestIndex)
            tryCall(control, "setDisabled", not editable)
        end
    end
end

--------------------------------------------------------------------------------
-- Installation, at mod load
--------------------------------------------------------------------------------

local function install()
    if g_gui == nil or InGameMenu == nil or FlexibleContracts == nil then
        return false
    end

    local inGameMenu = g_gui.screenControllers[InGameMenu]
    local settingsPage = inGameMenu ~= nil and inGameMenu.pageSettings or nil
    local settingsLayout = settingsPage ~= nil and settingsPage.generalSettingsLayout or nil

    if settingsLayout == nil then
        log("WARNING: general settings layout unavailable; options will not appear in game settings")
        return false
    end

    addSectionHeader(settingsPage, settingsLayout, "Flexible Contracts")

    for _, option in ipairs(BOOLEAN_OPTIONS) do
        FlexibleContractsSettings.CONTROLS[option.id] = addBooleanOption(settingsPage, settingsLayout, option)
    end

    for _, option in ipairs(CHOICE_OPTIONS) do
        FlexibleContractsSettings.CONTROLS[option.id] = addChoiceOption(settingsPage, settingsLayout, option)
    end

    settingsLayout:invalidateLayout()

    if InGameMenuSettingsFrame ~= nil then
        if InGameMenuSettingsFrame.onFrameClose ~= nil then
            InGameMenuSettingsFrame.onFrameClose = Utils.appendedFunction(
                InGameMenuSettingsFrame.onFrameClose, flush)
        else
            log("WARNING: InGameMenuSettingsFrame.onFrameClose missing; settings will save " ..
                "on every change instead of once")
        end

        InGameMenuSettingsFrame.onFrameOpen = Utils.appendedFunction(
            InGameMenuSettingsFrame.onFrameOpen,
            function()
                if not FlexibleContracts.settingsLoaded then
                    pcall(FlexibleContracts.loadSettings)
                end

                FlexibleContractsSettings.refresh()
                if not FlexibleContractsSettings.hookedModSettingsHub then
                    FlexibleContractsSettings.hookedModSettingsHub = true
                    local modSettingsHubPage = FlexibleContracts.otherModGlobal("FS25_ModSettingsHub", "ModSettingsHubPage")
                    if modSettingsHubPage ~= nil and modSettingsHubPage.openModTab ~= nil then
                        modSettingsHubPage.openModTab = Utils.appendedFunction(
                            modSettingsHubPage.openModTab,
                            function()
                                FlexibleContractsSettings.refresh()
                            end)
                    else
                        log("WARNING: ModSettingsHub not present or its openModTab changed; if you " ..
                            "use that mod's \"GO TO MOD\" shortcut, our settings row may show stale values")
                    end
                end
            end)

        -- Refresh when the player switches back to our tab with the menu still open.
        --
        -- Hooked on the tab control itself, NOT on InGameMenuSettingsFrame.updateSubCategoryPages.
        -- The menu is built before any mod loads (main.lua:539), and GuiElement:addCallback
        -- (:999) copies the function into the control at that moment. Replacing the class
        -- function afterwards changes a copy that tab clicks never use, so turning on
        -- BetterContracts' option and switching back left our row stale (seen 2026-12-19).
        local paging = settingsPage.subCategoryPaging
        if paging ~= nil and paging.onClickCallback ~= nil then
            paging.onClickCallback = Utils.appendedFunction(paging.onClickCallback,
                function(_, state)
                    local index = paging.texts ~= nil and tonumber(paging.texts[state]) or nil
                    if index == InGameMenuSettingsFrame.SUB_CATEGORY.GENERAL_SETTINGS then
                        FlexibleContractsSettings.refresh()
                    end
                end)
        else
            log("WARNING: the settings tab control has no click callback; switching " ..
                "sub-tabs without closing the menu will show stale values")
        end
    end

    -- Registering with the FocusManager any earlier than this does not stick.
    FocusManager.setGui = Utils.appendedFunction(FocusManager.setGui, function(_, gui)
        if gui ~= "ingameMenuSettings" then
            return
        end

        for _, control in pairs(FlexibleContractsSettings.CONTROLS) do
            if control.focusId == nil
                or FocusManager.currentFocusData.idToElementMapping[control.focusId] == nil then
                FocusManager:loadElementFromCustomValues(control, nil, nil, false, false)
            end
        end

        settingsLayout:invalidateLayout()
    end)

    return true
end

-- Wrapped: everything above reaches into base game internals a patch could move. Losing the
-- settings rows is survivable; taking the mod down with them is not.
local ok, err = pcall(install)
if not ok then
    log("ERROR: could not add options to the game settings: " .. tostring(err))
end
