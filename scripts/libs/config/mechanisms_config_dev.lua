--[[
Developer configuration for libs/mechanisms. mechanisms.init loads it in developer mode only; the saved entries it edits are read
by libs/mechanisms in every mode.

    Disable Mechanisms: everything works as usual (prompts, reaching, hands put on their spots, letting go) but the game's
    button is never pressed, so the game doesn't act. It is saved with the panel.

    "In front of you" names a thing and the mechanism that handles it. Find With (saved with the panel) chooses how it is found:
    Game, the game adapter's answer (what the game offers now, else what the player is using, shown "in use"); Pointing, with
    no game code (what the right controller points at, else the thing nearest that hand; kept while the menu is open, since the
    controller then points at the menu); or Nearby, the thing picked in a list of every interactable within Radius of the camera
    (mechanisms.getNearbyActors), nearest first, so nothing has to be looked or pointed at. The list is kept up to date while the
    menu is open, the pick stays on the same thing as it changes, and a laser from the right hand to it shows where it is (libs/laser).
    With no game adapter, only Pointing. If no mechanism handles it, Add either makes a new mechanism for it or puts it under an existing one ("Handle it with"). If one does,
    Select It shows that mechanism and the thing's variation.

    Current Mechanism lists every mechanism. A mechanism made here has a Type (how it is worked, one of the library's;
    the line under it lists the game code that type still needs, or says Ready), only that type's own settings (its panel:
    see Type settings), and a Variation dropdown listing actor classes. The Type Settings tree contains the mechanism defaults.
    Each variation and instance inherits game interaction, physical configuration and hand locations independently. Variations are
    listed as they are seen (every half second, of the things loaded around the player); one not listed yet uses the Default.


    A mechanism made in code shows only its Engage With, its reach, its release and release time, and its hand spots.

    Engage With: Reach (reaching a hand spot starts it) or Grip (a grip pressed within reach of one starts it). Release's When I
    release grip is offered only with Grip. Engage With is not offered while System Toggle is a grip (Left or Right Bumper), nor
    for a mechanism with a grip engagement of its own.

    System Toggle (Button, and Ladder's Getting on): what engaging tells the game (mechanisms.getButtonSystemToggles): a button,
    tapped or held as Activation says, Start Interaction, or one of the game code's own. Saved by id; a saved id the game code no
    longer offers is listed as not available.

    Prompt Text: what the game's prompt says for it, for the Default or a variation of its own. Until it is edited it shows the
    game code's text for its Engage With (and follows it); once edited, the text is its own from then on, kept as typed (an empty
    one too). Not shown for a mechanism with no prompt.

    Hand spots are libs/accessories accessories under the selection's accessory key, edited with that library's editor. A hand
    reaches the mechanism at its nearest spot and is put on it, so something worked from several places has a spot at each.
]]

local uevrUtils = require("libs/uevr_utils")
local configui = require("libs/configui")
local accessories = require("libs/accessories")
local controllers = require("libs/controllers")
local common = require("libs/mechanisms/common")

local M = {}

local detection = require("libs/mechanisms/detection")
local preview = {items = {}, selected = nil}
local instanceUI = require("libs/config/instances")
local presets = require("libs/mechanisms/presets")
local configFileName = "dev/mechanisms_config_dev"
local configTabLabel = "Mechanisms Dev Config"
local widgetPrefix = "uevr_mechanism_"
local STATUS_INTERVAL = 500 -- ms between updates of the status lines and the search for new variations
-- The Variation frame's widgets (after widgetPrefix), shown only while a variation is selected.
local VARIATION_FRAME_IDS = {"variation_title", "variation_rect", "variation_group", "variation_indent", "variation_unindent",
	"variation_rect_end", "variation_delete_group"}

local ACTION_LABELS = {"Tap the button once", "Hold the button"}
local RELEASE_LABELS = {"When game animation finishes", "After a set time", "When I pull my hand back", "When I release grip"}
-- Release without Engage With: Grip (When I release grip is only for Grip).
local REACH_RELEASE_LABELS = {RELEASE_LABELS[1], RELEASE_LABELS[2], RELEASE_LABELS[3]}
local ENGAGE_LABELS = {"Reach", "Grip"}
-- Button's settings set by refreshButtonSettings' loop (System Toggle, saved by id, is set on its own).
local SETTING_WIDGETS = {"action", "contactDistance", "engageWith", "release", "releaseAfter", "promptText"}
-- Each Button settings panel's System Toggle ids in the order listed, by widget ID prefix (Button's, and Ladder's Getting on).
local buttonToggleIDs = {}
local FIND_WITH_LABELS = {"Game", "Pointing", "Nearby"}
local FindWith = {Game = 1, Pointing = 2, Nearby = 3}
local NEARBY_RADIUS = 5 -- m, Nearby's default radius
local SPOT_COMPONENT_DEFAULT_LABEL = "Default (game code)"
local POINT_DISTANCE = 1000 -- cm, how far the right controller points
local NEAR_HAND_RADIUS = 30 -- cm, pointing at nothing: how near the right hand a thing has to be

-- Each type's own settings UI, by type name (see Type settings, below).
local typeUIs, sharedUIs, classUIs = {}, {}, {}
local sharedPrefix = widgetPrefix .. "shared_"
local classPrefix = widgetPrefix .. "class_"
local function getTypeGroupID(typeName, prefix)
	return prefix .. "type_" .. typeName .. "_group"
end

---@type any
local mechanismsModule = nil
---@type any
local paramManager = nil
local panelBuilt = false
local wiredKeys = {}
local status = {entryIDs = {}, handleWithIDs = {}, variationNames = {}, variation = {}, offered = nil, offeredMechanism = nil,
	offeredClass = nil, frontText = nil, handsText = nil, typeNames = {}, pointed = nil,
	-- Nearby: the list shown (getNearbyActors), its labels as last set, the picked actor's address, and the pick to point the laser
	-- at, with where it is worked (the adapter's component, or nil).
	nearby = {list = {}, labels = nil, picked = nil, target = nil, targetComponent = nil},
	-- Hand Spots On: the saved ids behind its entries, whether it is shown, and the address of the thing they were listed from.
	sharedComponent = {ids = {""}, shown = false},
	classComponent = {ids = {""}, shown = false},
	spotComponent = {ids = {""}, shown = false, actor = nil}}

local currentLogLevel = LogLevel.Error
function M.setLogLevel(val)
	currentLogLevel = val
end
function M.print(text, logLevel)
	if logLevel == nil then logLevel = LogLevel.Debug end
	if logLevel <= currentLogLevel then
		uevrUtils.print("[mechanisms config] " .. text, logLevel)
	end
end

local helpText = "A mechanism is one way of working things, like Sliding Door. Variation lists actor classes. Choose an Instance to set Perform Action for that actor. Each checkbox inherits one category from the level above. Clear it to edit that category. To handle something new, stand at it so its prompt shows: if it works like an existing mechanism, pick that under Handle it with and press Add; otherwise leave A new mechanism and press Add. Find With: Game shows what the game offers now, or what you are using (in use); Pointing shows what the right controller points at, or the nearest thing to that hand, and keeps it while this menu is open; Nearby lists everything you can interact with within Radius, nearest first: pick one in the list (a laser from your right hand points to it) instead of looking or pointing at it. Type says how the mechanism is worked (Button: reach a hand spot and a button is pressed); Activate: Native presses the Button below it for the game, Custom has the game code start the thing instead, with no need to look at it (being within reach of a hand spot is enough); Engage With: Reach starts it as a hand reaches its spot, Grip only when a grip is pressed within Reach of it, and Release then says when the hands let go (When I release grip, offered with Grip: as the grip is let go of); the line under it says what game code that type still needs, or Ready. Ladder: Getting on is pressing a button to get on, as a Button does (untick Use Getting On Stage when walking up to a ladder puts you on it); Climbing is while you are on it: a grip on the rungs takes hold and pulling down climbs. With Snap Hands To Hand Spots, a hand that takes hold is put on its hand spot, moved to the rung it took, so place the spots on one rung. Grip Animation is the pose of a hand holding the rungs: Default uses the hand spot's own Grip Animation; any other choice replaces it. Dial: a grip within Reach of a hand spot takes hold, and rolling your wrist turns it, whether the game shows its icon or not. System Toggle is what the mechanism tells the game as the dial turns: a stick axis it reads, a button pressed at each position, Custom (its game code), or an entry the game code adds; supported custom controls can choose it automatically. Positions is its number of steps (0: none), each marked by a pulse; Turn Mode From Where I Grab It turns it from where it is, Wrist Angle Picks Where It Is sets it by how far the wrist is rolled; Turn Range is how far the wrist rolls from one end to the other. Switch: a grip within Reach of a hand spot takes hold, and moving your hand Throw Distance the way set in Moves To On (Up, Down, Left or Right, as you see it; Toward Me or Away From Me, along the line from your head to your hand as you take hold) turns it On; moving it back the other way turns it Off. System Toggle is what the mechanism tells the game at each throw: a stick axis it reads, a button pressed once, Custom (its game code), or an entry the game code adds. Release says when the hand lets go: as you let go of the grip, a set time after you throw it, or when the game finishes what it was told; with the last two the hand stays on once you have thrown it, even if you let go. PushButton: a hand at its hand spot (one for each hand) presses it once. User Toggle is what you do there: Reach Only presses it as the hand reaches the spot (pull back Pull Back Distance past Reach to press it again); Grip, Trigger, Button A/X or Button B/Y presses it with that press of the same hand, started within Reach (press again to press it again; the game doesn't see that press). System Toggle is what the mechanism presses for the game at each press (None: nothing), and Perform Action what the game code does. With Snap Hand To Hand Spot the hand is put on its spot while it presses, and Release says when it lets go: as User Toggle lets go, after a set time, or when the game finishes what it was told; without it, the spot only measures how near the hand is."
local handSpotHelp = "Hand Spots On chooses what the hand spots are on: Default is the game code's choice; pick another component of the thing, or of what it is attached to (e.g. a vehicle's mesh for its door handle), to give the spots its bones as sockets, so a spot on a moving part moves with it. Spots already placed keep their offsets, so place them again after changing it. Each hand spot is an accessory: add one per hand with Left Hand Always or Right Hand Always as the activation, pick a socket if the hand should move with a part of it, tick Test Left or Test Right to put the hand there, and tune its position. For something worked from more than one place, like both sides of a door, add a spot at each place: the hand uses the nearest one."

local function getMechanism(entryID)
	for _, mechanism in ipairs(mechanismsModule.getMechanisms()) do
		if mechanism:getEntryID() == entryID then return mechanism end
	end
	return nil
end

local function getActiveMechanism()
	local mechanism = getMechanism(paramManager:get({"_profileState", "currentEditingProfile"}))
	return mechanism or mechanismsModule.getMechanisms()[1]
end

-- Shared editing is separate from the remembered actor class.
local function getActiveVariation(mechanism)
	if mechanism == nil or not mechanism:isDataDefined() then return nil end
	local id = mechanism:getEntryID()
	local names = mechanism:getVariations()
	for _, name in ipairs(names) do
		if name == status.variation[id] then return name end
	end
	status.variation[id] = names[1]
	return names[1]
end

local function addAll(target, list)
	for _, widget in ipairs(list or {}) do target[#target + 1] = widget end
end

-- Every accessory key in use, in mechanism order.
local function getAccessoryKeys()
	local keys, seen = {}, {}
	for _, mechanism in ipairs(mechanismsModule.getMechanisms()) do
		for _, key in ipairs(mechanism:getAccessoryKeys()) do
			if not seen[key] then
				seen[key] = true
				keys[#keys + 1] = key
			end
		end
	end
	return keys
end

-- Every Ladder's side accessory key (its Climbing's side hand spots), in mechanism order.
local function getSideAccessoryKeys()
	local keys, seen = {}, {}
	for _, mechanism in ipairs(mechanismsModule.getMechanisms()) do
		for _, key in ipairs(mechanism:getSideAccessoryKeys()) do
			if not seen[key] then
				seen[key] = true
				keys[#keys + 1] = key
			end
		end
	end
	return keys
end

local function getSpotsGroupID(key)
	return mechanismsModule.getAccessoryWidgetPrefix(key) .. "group"
end

-- The section supplies the main tree. Keep the accessory editor's nested trees.
local function getSpotWidgets(key, label)
	local prefix = mechanismsModule.getAccessoryWidgetPrefix(key)
	local widgets = {{widgetType = "begin_group", id = getSpotsGroupID(key), isHidden = true}}
	local editor = accessories.getConfigWidgets(key, prefix, 300) or {}
	local outer = editor[1] and editor[1].id == prefix .. "accessory_tree"
	if label and outer then
		editor[1].label = label
		widgets[#widgets + 1] = editor[1]
	end
	widgets[#widgets + 1] = {widgetType = "checkbox", id = prefix .. "show_debug_location", label = "Show Debug Location", initialValue = false}
	for i = outer and 2 or 1, (outer and not label) and #editor - 1 or #editor do
		widgets[#widgets + 1] = editor[i]
	end
	widgets[#widgets + 1] = {widgetType = "end_group"}
	return widgets
end

-- Each accessory editor must appear exactly once, under its own settings.
local function scopedKeys(shared, side)
	local defaults = {}
	for _, mechanism in ipairs(mechanismsModule.getMechanisms()) do
		if mechanism:isDataDefined() then
			local key = mechanism:getAccessoryKey()
			if key then defaults[side and key .. common.SIDE_SPOTS_SUFFIX or key] = true end
		end
	end
	local result = {}
	for _, key in ipairs(side and getSideAccessoryKeys() or getAccessoryKeys()) do
		if (defaults[key] == true) == shared then result[#result + 1] = key end
	end
	return result
end

local function beginSection(layout, id, label)
	layout[#layout + 1] = {widgetType = "begin_group", id = id}
	layout[#layout + 1] = {widgetType = "tree_node", id = id .. "_tree", label = label, initialOpen = false}
end

local function endSection(layout)
	layout[#layout + 1] = {widgetType = "tree_pop"}
	layout[#layout + 1] = {widgetType = "end_group"}
end

-- Move complete input groups together so nested visibility and indentation stay balanced.
local function addTypeWidgets(layout, widgets, groupID)
	local sections = {game = {}, physical = {}, action = {}}
	local gameDepth = 0
	for _, item in ipairs(widgets) do
		local id = item.id or ""
		local kind = item.widgetType
		local category = presets.category(id:match("([^_]+)$"))
		if kind == "begin_group" and (gameDepth > 0 or id:match("_input_group$") or id:match("_switch_stick_group$")
			or id:match("_data_group$") or id:match("_prompt_group$")) then
			gameDepth = gameDepth + 1
		end
		if gameDepth > 0 then
			category = "game"
			if kind == "end_group" then gameDepth = gameDepth - 1 end
		end
		local section = sections[category]
		section[#section + 1] = item
	end
	addAll(layout, sections.action)
	beginSection(layout, groupID .. "_game", "Game Interaction")
	addAll(layout, sections.game)
	endSection(layout)
	beginSection(layout, groupID .. "_physical", "Physical Configuration")
	addAll(layout, sections.physical)
	endSection(layout)
end

local function showOverrides(prefix, typeName, inherited)
	local groupID = getTypeGroupID(typeName, prefix)
	configui.setHidden(groupID .. "_game", inherited.game == true)
	configui.setHidden(groupID .. "_physical", inherited.physical == true)
end

local function addSettings(layout, panels, prefix)
	for _, info in ipairs(mechanismsModule.getTypes()) do
		local typeUI = panels[info.name]
		if typeUI then
			local id = getTypeGroupID(info.name, prefix)
			layout[#layout + 1] = {widgetType = "begin_group", id = id, isHidden = true}
			addTypeWidgets(layout, typeUI.getWidgets(), id)
			layout[#layout + 1] = {widgetType = "end_group"}
		end
	end
	beginSection(layout, prefix .. "hands_section", "Hand Locations")
	addAll(layout, {
		{widgetType = "begin_group", id = prefix .. "spot_component_group", isHidden = true},
			{widgetType = "combo", id = prefix .. "spot_component", label = "Attach Hands To", selections = {SPOT_COMPONENT_DEFAULT_LABEL}, initialValue = 1, width = 300},
		{widgetType = "end_group"},
	})
end

local function getLayout()
	local layout = {}
	addAll(layout, {
		{widgetType = "checkbox", id = widgetPrefix .. "paused", label = "Disable Mechanisms", initialValue = false},
		{widgetType = "new_line"},
		{widgetType = "tree_node", id = widgetPrefix .. "detect_tree", label = "Detect Existing Mechanisms", initialOpen = true},
			{widgetType = "drag_float", id = widgetPrefix .. "detect_radius", label = "Search Radius (ft)", speed = 0.5, range = {1, 50}, initialValue = 10, width = 90},
			--{widgetType = "indent", width = 140},
			{ widgetType = "same_line"},
				{widgetType = "button", id = widgetPrefix .. "detect", label = "Detect Existing Mechanisms"},
			--{widgetType = "unindent", width = 140},
			{widgetType = "begin_group", id = widgetPrefix .. "detect_profile_group", isHidden = true}, {widgetType = "indent", width = 10}, {widgetType = "text", label = "Detected Mechanisms"}, {widgetType = "begin_rect"},
				{widgetType = "indent", width = 20},
				{widgetType = "begin_group", id = widgetPrefix .. "detect_group", isHidden = true},
					{widgetType = "combo", id = widgetPrefix .. "detect_match", label = "Matches", selections = {}, initialValue = 1},
				{widgetType = "end_group"},
				{widgetType = "text", id = widgetPrefix .. "detect_note", label = "", wrapped = true, isHidden = true},
				{widgetType = "begin_group", id = widgetPrefix .. "detect_actions", isHidden = true},
					{widgetType = "combo", id = widgetPrefix .. "detect_choice", label = "Handle this instance", selections = {}, initialValue = 1},
					{widgetType = "begin_group", id = widgetPrefix .. "detect_details", isHidden = true},
						{widgetType = "indent", width = 20},
						{widgetType = "combo", id = widgetPrefix .. "detect_target", label = "Mechanism", selections = {}, initialValue = 1},
						{widgetType = "text", id = widgetPrefix .. "detect_scope", label = "", wrapped = true},
						{widgetType = "unindent", width = 20},
					{widgetType = "end_group"},
					{ widgetType = "indent", width = 100},
						{widgetType = "button", id = widgetPrefix .. "detect_apply", label = "  Add  "},
						{widgetType = "same_line"},
						{widgetType = "button", id = widgetPrefix .. "detect_cancel", label = "Cancel"},
					{widgetType = "unindent", width = 100},
				{widgetType = "end_group"},
				{widgetType = "unindent", width = 20},
			{widgetType = "end_rect", additionalSize = 12, rounding = 5}, {widgetType = "unindent", width = 10}, {widgetType = "end_group"},
			{widgetType = "new_line"},
		{widgetType = "tree_pop"},
		{widgetType = "tree_node", id = widgetPrefix .. "manual_tree", label = "Manual Identification", initialOpen = false},
			{widgetType = "combo", id = widgetPrefix .. "find_with", label = "Find With", selections = FIND_WITH_LABELS, initialValue = 1, width = 200},
			{widgetType = "begin_group", id = widgetPrefix .. "nearby_group", isHidden = true},
				{widgetType = "drag_float", id = widgetPrefix .. "nearby_radius", label = "Radius (m)", speed = 0.1, range = {1, 50}, initialValue = NEARBY_RADIUS},
				{widgetType = "combo", id = widgetPrefix .. "nearby", label = "Nearby", selections = {"Nothing nearby"}, initialValue = 1, width = 400},
			{widgetType = "end_group"},
			{widgetType = "text", id = widgetPrefix .. "in_front", wrapped = true, label = "In front of you: nothing the game offers"},
			{widgetType = "begin_group", id = widgetPrefix .. "add_group", isHidden = true},
				{widgetType = "button", id = widgetPrefix .. "add_here", label = "Add It As"},
				{widgetType = "same_line"},
				{widgetType = "combo", id = widgetPrefix .. "handle_with", label = "Handle it with", selections = {"A new mechanism"}, initialValue = 1, width = 300},
			{widgetType = "end_group"},
			{widgetType = "begin_group", id = widgetPrefix .. "select_group", isHidden = true},
				{widgetType = "button", id = widgetPrefix .. "select_here", label = "Select It As"},
				{widgetType = "same_line"},
				{widgetType = "combo", id = widgetPrefix .. "matched_entry", label = "Mechanism using it", selections = {}, initialValue = 1, width = 300},
			{widgetType = "end_group"},
		{widgetType = "tree_pop"},
		{widgetType = "new_line"},
	})
	-- Current Mechanism and Rename (libs/core/params' profile widgets).
	addAll(layout, paramManager.getProfilePreConfigurationWidgets(widgetPrefix, "Mechanism"))
	addAll(layout, {
		{widgetType = "begin_group", id = widgetPrefix .. "profile_group", isHidden = false}, {widgetType = "indent", width = 10}, {widgetType = "text", label = "Mechanism Configuration"}, {widgetType = "begin_rect"},
		--{widgetType = "text", id = widgetPrefix .. "applies_to", wrapped = true, label = ""},
		{widgetType = "begin_group", id = widgetPrefix .. "type_group", isHidden = false},
			{widgetType = "combo", id = widgetPrefix .. "type", label = "Type", selections = {"Button"}, initialValue = 1},
			{widgetType = "indent", width = 20},
			{widgetType = "text", id = widgetPrefix .. "type_status", wrapped = true, label = ""},
			{widgetType = "unindent", width = 20},
		{widgetType = "end_group"},
		-- Everything under the Type dropdown is indented to type_unindent; both are hidden with type_group.
		{widgetType = "indent", id = widgetPrefix .. "type_indent", width = 20},
		{widgetType = "begin_group", id = widgetPrefix .. "shared_group"},
		{widgetType = "tree_node", id = widgetPrefix .. "shared_tree", label = "Type Settings", initialOpen = false},
	})
	addSettings(layout, sharedUIs, sharedPrefix)
	for _, key in ipairs(scopedKeys(true, false)) do addAll(layout, getSpotWidgets(key)) end
	for _, key in ipairs(scopedKeys(true, true)) do addAll(layout, getSpotWidgets(key, "Side Hand Locations")) end
	endSection(layout)
	addAll(layout, {
		{widgetType = "tree_pop"}, {widgetType = "end_group"},
		-- The Variation dropdown, then the selected variation's frame (like Mechanism Configuration) with Delete Variation below it.
		-- The frame widgets are not one group because the instance and type settings inside it also show without a variation:
		-- VARIATION_FRAME_IDS hides them together.
		{widgetType = "begin_group", id = widgetPrefix .. "variation_group", isHidden = false},
			{widgetType = "combo", id = widgetPrefix .. "variation", label = "Variation", selections = {}, initialValue = 1},
		{widgetType = "end_group"},
		{widgetType = "indent", id = widgetPrefix .. "variation_indent", width = 10},
		{widgetType = "text", id = widgetPrefix .. "variation_title", label = "Variation Configuration"},
		{widgetType = "begin_rect", id = widgetPrefix .. "variation_rect"},
		{widgetType = "indent", width = 20},
		-- Variation Label: the name the dropdown shows (empty: the class name). Class: the variation's class, shown, not edited.
		{widgetType = "input_text", id = widgetPrefix .. "variation_label", label = "Variation Label", initialValue = ""},
		{widgetType = "input_text", id = widgetPrefix .. "variation_class", label = "Class", initialValue = ""},
		-- All Instances Of This Class: ticked, every instance of the class belongs (its scan goes through the class: the count beside
		-- it, empty while unticked); unticked, only the instances listed under the variation, each found by its path.
		{widgetType = "checkbox", id = widgetPrefix .. "variation_all", label = "All Instances Of This Class", initialValue = true},
		{widgetType = "same_line"},
		{widgetType = "text", id = widgetPrefix .. "variation_count", label = ""},
		{widgetType = "begin_group", id = classPrefix .. "group"},
		{widgetType = "tree_node", id = classPrefix .. "tree", label = "Variation Settings", initialOpen = false},
	})
	addAll(layout, instanceUI.checkboxes("Type"))
	addAll(layout, {
			{widgetType = "begin_group", id = classPrefix .. "settings"},
	})
	addSettings(layout, classUIs, classPrefix)
	local classKeys = {}
	for _, mechanism in ipairs(mechanismsModule.getMechanisms()) do
		if mechanism:isDataDefined() then
			local variations = paramManager:get({mechanism:getEntryID(), "variations"}) or {}
			for _, variation in pairs(variations) do
				if type(variation) == "table" and variation.accessoryKey then
					classKeys[variation.accessoryKey] = true
					classKeys[variation.accessoryKey .. common.SIDE_SPOTS_SUFFIX] = true
				end
			end
		end
	end
	local function addSpotEditors(forClass)
		for _, key in ipairs(scopedKeys(false, false)) do
			if (classKeys[key] == true) == forClass then addAll(layout, getSpotWidgets(key)) end
		end
		for _, key in ipairs(scopedKeys(false, true)) do
			if (classKeys[key] == true) == forClass then addAll(layout, getSpotWidgets(key, "Side Hand Locations")) end
		end
	end
	addSpotEditors(true)
	endSection(layout)
	layout[#layout + 1] = {widgetType = "end_group"}
	addAll(layout, {{widgetType = "tree_pop"}, {widgetType = "end_group"}})
	addAll(layout, instanceUI.widgets())
	layout[#layout + 1] = {widgetType = "indent", width = 10}
	addAll(layout, instanceUI.settings())
	layout[#layout + 1] = {widgetType = "begin_group", id = widgetPrefix .. "config_group", isHidden = false}
	addSettings(layout, typeUIs, widgetPrefix)
	addSpotEditors(false)
	endSection(layout)
	addAll(layout, {
			{ widgetType = "new_line"},
			{widgetType = "text", id = widgetPrefix .. "hands_status", wrapped = true, label = ""},
		{widgetType = "end_group"},
	})
	addAll(layout, instanceUI.footer())
	addAll(layout, {
		{widgetType = "unindent", width = 20},
		{widgetType = "end_rect", id = widgetPrefix .. "variation_rect_end", additionalSize = 12, rounding = 5},
		{widgetType = "unindent", id = widgetPrefix .. "variation_unindent", width = 10},
		{widgetType = "begin_group", id = widgetPrefix .. "variation_delete_group", isHidden = false},
			{widgetType = "new_line"},
			{widgetType = "indent", width = 140},
				{widgetType = "button", id = widgetPrefix .. "remove_variation", label = "Delete Variation"},
			{widgetType = "unindent", width = 140},
			{widgetType = "new_line"},
		{widgetType = "end_group"},
		{widgetType = "unindent", id = widgetPrefix .. "type_unindent", width = 20},
		{widgetType = "end_rect", additionalSize = 12, rounding = 5}, {widgetType = "unindent", width = 10}, {widgetType = "end_group"},
		{widgetType = "new_line"},
		{ widgetType = "indent", width = 140},
			{widgetType = "button", id = widgetPrefix .. "delete_entry", label = "Delete Mechanism"},
		{widgetType = "unindent", width = 140},
		{widgetType = "new_line"},
		{widgetType = "tree_node", id = widgetPrefix .. "help_tree", initialOpen = true, label = "Help"},
			{widgetType = "text", id = widgetPrefix .. "help", label = helpText, wrapped = true},
			{widgetType = "text", id = widgetPrefix .. "help_spots", label = handSpotHelp, wrapped = true},
		{widgetType = "tree_pop"},
	})
	return layout
end

-- Whether a type's hand spots are edited on the editor actor, with Hand Spots On (its editorSpots, libs/mechanisms' getTypes).
local function usesEditorSpots(typeName)
	for _, info in ipairs(mechanismsModule.getTypes()) do
		if info.name == typeName then return info.editorSpots == true end
	end
	return false
end

-- Refresh at editor/status cadence so per-hand preview never searches for an actor.
function M.selectedActor(mechanism, variation)
	if instanceUI.path() and mechanism == status.editorMechanism and getActiveVariation(mechanism) == variation then
		return true, uevrUtils.getValid(status.editorActor)
	end
	return false
end

local function updateEditorActor(active, variation)
	status.editorMechanism = active
	status.editorActor = nil
	if active and active:isDataDefined() then
		status.editorActor = instanceUI.editorActor(active:getEditorActor(variation, status.offered))
	elseif active then
		status.editorActor = active:getActor() or active:findNearest()
	end
end

local function getEditorComponent(key)
	local active = status.editorMechanism
	if not active or not key then return nil end
	if key == status.shownSpotKey or key == status.classSpotKey or key == status.sharedSpotKey
		or key == status.shownSideSpotKey or key == status.classSideSpotKey or key == status.sharedSideSpotKey then
		return active:getAccessoryComponent(status.editorActor)
	end
end

local function checkedKey(key, suffix)
	if key and configui.getValue(mechanismsModule.getAccessoryWidgetPrefix(key) .. suffix) == true then return key end
end

-- Hand tests and the sphere use the same visible groups, in the same order.
local function previewKey(suffix)
	return checkedKey(status.shownSideSpotKey, suffix) or checkedKey(status.shownSpotKey, suffix)
		or checkedKey(status.classSideSpotKey, suffix) or checkedKey(status.classSpotKey, suffix)
		or checkedKey(status.sharedSideSpotKey, suffix) or checkedKey(status.sharedSpotKey, suffix)
end

function M.getTestTarget(hand)
	local suffix = hand == Handed.Left and "accessory_item_test_left_hand" or "accessory_item_test_right_hand"
	local key = previewKey(suffix)
	if key then return getEditorComponent(key), key end
end

local function spotActor(active)
	if active:isDataDefined() then return uevrUtils.getValid(status.editorActor) end
	return active:getActor() or active:findNearest()
end

-- Accessory editor callbacks and socket lists, once per accessory key.
local function wireAccessoryKeys()
	local keys = getAccessoryKeys()
	for _, key in ipairs(getSideAccessoryKeys()) do keys[#keys + 1] = key end
	for _, key in ipairs(keys) do
		if not wiredKeys[key] then
			wiredKeys[key] = true
			local prefix = mechanismsModule.getAccessoryWidgetPrefix(key)
			accessories.createConfigCallbacks(key, prefix)
			accessories.setSocketProvider(key, function(callback)
				local component = getEditorComponent(key)
				if component ~= nil then uevrUtils.getSocketNames(component, callback) else callback(nil) end
			end)
			-- A Test box left ticked in an earlier session would keep that hand on the mechanism.
			configui.setValue(prefix .. "accessory_item_test_left_hand", false, true)
			configui.setValue(prefix .. "accessory_item_test_right_hand", false, true)
		end
	end
end

-- Hand Spots On: Default (the game code's), then the components of the thing the selection's hand spots are tested on (its actor,
-- else its nearest) and of what it is attached to. A saved choice not on that thing is kept and listed as not found. Listed again
-- when that thing changes (updateStatus), e.g. on walking up to one.
local function refreshSpotComponentChoices(active, variation, prefix, state)
	local actor = spotActor(active)
	local path = prefix == widgetPrefix and instanceUI.path() or nil
	local saved = active:getSettings(variation, path).spotComponent
	local ids, labels, current = {""}, {SPOT_COMPONENT_DEFAULT_LABEL}, 1
	for _, choice in ipairs(mechanismsModule.getSpotComponentChoices(actor)) do
		ids[#ids + 1], labels[#labels + 1] = choice.id, choice.label
		if choice.id == saved then current = #ids end
	end
	if current == 1 and type(saved) == "string" and saved ~= "" then
		ids[#ids + 1], labels[#labels + 1] = saved, saved .. " (not found nearby)"
		current = #ids
	end
	state.ids = ids
	state.actor = actor ~= nil and actor:get_address() or nil
	configui.setSelections(prefix .. "spot_component", labels)
	configui.setValue(prefix .. "spot_component", current, true)
end

-- The mechanism list, the selection's values, and its hand spots shown (the others hidden).
local function refreshUI()
	local active = getActiveMechanism()
	local ids, labels, current = {}, {}, 1
	local handleIDs, handleLabels = {false}, {"A new mechanism"}
	for i, mechanism in ipairs(mechanismsModule.getMechanisms()) do
		ids[i] = mechanism:getEntryID()
		labels[i] = mechanism:getLabel()
		if mechanism == active then current = i end
		if mechanism:isDataDefined() then
			handleIDs[#handleIDs + 1] = mechanism:getEntryID()
			handleLabels[#handleLabels + 1] = mechanism:getLabel()
		end
	end
	status.entryIDs, status.handleWithIDs = ids, handleIDs
	configui.setSelections(widgetPrefix .. "active_profile", labels)
	configui.setValue(widgetPrefix .. "active_profile", current, true)
	configui.setSelections(widgetPrefix .. "handle_with", handleLabels)
	if (configui.getValue(widgetPrefix .. "handle_with") or 1) > #handleLabels then configui.setValue(widgetPrefix .. "handle_with", 1, true) end

	configui.setHidden(widgetPrefix .. "profile_group", active == nil)
	status.sharedSpotKey, status.sharedSideSpotKey = nil, nil
	status.classSpotKey, status.classSideSpotKey = nil, nil
	status.editorMechanism, status.editorActor = nil, nil
	status.shownSpotKey = nil
	status.shownSideSpotKey = nil
	if active == nil then
		for _, key in ipairs(getAccessoryKeys()) do configui.setHidden(getSpotsGroupID(key), true) end
		return
	end

	local isData = active:isDataDefined()
	local variation = getActiveVariation(active)
	local candidate = variation and active:getEditorActor(variation, status.offered)
	local classInheritance, instanceInheritance = instanceUI.refresh(active, variation, candidate)
	updateEditorActor(active, variation)
	local path = instanceUI.path()
	local data = variation and paramManager:get({active:getEntryID(), "variations", variation})
	local inherited = classInheritance.game and classInheritance.physical and classInheritance.hands
	local instanceOverride = path and presets.resolve(data, path)
	local classKey, activeKey
	if variation and not classInheritance.hands then
		local classOverride = presets.resolve(data)
		classKey = classOverride and classOverride.accessoryKey
	end
	if not isData then
		activeKey = active:getAccessoryKey()
	elseif path and not instanceInheritance.hands then
		activeKey = instanceOverride and instanceOverride.accessoryKey
	end
	local hasSideSpots = active:getSideAccessoryKey(variation) ~= nil
	local sideKey = activeKey and hasSideSpots and activeKey .. common.SIDE_SPOTS_SUFFIX
	local classSideKey = classKey and hasSideSpots and classKey .. common.SIDE_SPOTS_SUFFIX

	-- Variation contains only actor classes.
	local names, variationLabels, currentVariation = {}, {}, 1
	if isData then
		for _, className in ipairs(active:getVariations()) do
			names[#names + 1] = className
			local label = mechanismsModule.getVariationLabel(active, className) or mechanismsModule.getShortClassName(className) or className
			variationLabels[#variationLabels + 1] = label .. (active:usesDefault(className) and "" or " (own settings)")
			if className == variation then currentVariation = #names end
		end
	end
	status.variationNames = names
	if variation ~= nil then
		configui.setValue(widgetPrefix .. "variation_label", mechanismsModule.getVariationLabel(active, variation) or "", true)
		configui.setValue(widgetPrefix .. "variation_class", variation, true)
		-- While ticked, how many objects the scan of its class goes through: counted once when the variation is shown.
		local all = active:isAllInstances(variation)
		configui.setValue(widgetPrefix .. "variation_all", all, true)
		local countKey = active:getEntryID() .. "|" .. variation
		if all and status.countKey ~= countKey then
			status.countKey = countKey
			local total, own = mechanismsModule.countClassObjects(variation)
			status.countText = total ~= nil and string.format("(%d objects scanned now: %d of this class, %d of classes derived from it)",
				total, own, total - own) or "(class not loaded now)"
		end
		configui.setLabel(widgetPrefix .. "variation_count", all and status.countText or "")
	else
		status.countKey = nil
	end
	configui.setHidden(widgetPrefix .. "shared_group", not isData)
	for _, id in ipairs(VARIATION_FRAME_IDS) do configui.setHidden(widgetPrefix .. id, variation == nil) end
	if #names > 0 then
		configui.setSelections(widgetPrefix .. "variation", variationLabels)
		configui.setValue(widgetPrefix .. "variation", currentVariation, true)
	end
	configui.setHidden(classPrefix .. "group", variation == nil)
	configui.setHidden(classPrefix .. "settings", inherited)

	-- The type, and what game code it still needs (a mechanism made in code has neither).
	local typeName = active:getType() or mechanismsModule.DEFAULT_TYPE
	local typeNames, typeLabels, currentType, typeLabel = {}, {}, 1, typeName
	for i, info in ipairs(mechanismsModule.getTypes()) do
		typeNames[i], typeLabels[i] = info.name, info.label
		if info.name == typeName then currentType, typeLabel = i, info.label end
	end
	status.typeNames = typeNames
	configui.setHidden(widgetPrefix .. "type_group", not isData)
	configui.setHidden(widgetPrefix .. "type_indent", not isData)
	configui.setHidden(widgetPrefix .. "type_unindent", not isData)
	configui.setSelections(widgetPrefix .. "type", typeLabels)
	configui.setValue(widgetPrefix .. "type", currentType, true)
	local missing = mechanismsModule.getMissingAdapterFunctions(active)
	configui.setLabel(widgetPrefix .. "type_status", #missing == 0 and "Ready" or (typeLabel .. " needs game code: " .. table.concat(missing, ", ")))

	-- Shared settings and the current selection can be edited at the same time.
	local sharedKey = isData and active:getAccessoryKey() or nil
	for name in pairs(typeUIs) do
		configui.setHidden(getTypeGroupID(name, widgetPrefix), name ~= typeName or (isData and not path))
	end
	for name in pairs(sharedUIs) do
		configui.setHidden(getTypeGroupID(name, sharedPrefix), name ~= typeName)
	end
	for name in pairs(classUIs) do
		configui.setHidden(getTypeGroupID(name, classPrefix), name ~= typeName)
	end
	if variation and classUIs[typeName] then
		showOverrides(classPrefix, typeName, classInheritance)
		classUIs[typeName].refresh({mechanism = active, variation = variation, usesDefault = false,
			isData = true, settings = active:getSettings(variation), sideKey = classSideKey})
	end
	if isData and sharedUIs[typeName] then
		sharedUIs[typeName].refresh({mechanism = active, usesDefault = false, isData = true,
			settings = active:getSettings(), sideKey = active:getSideAccessoryKey()})
	end
	local typeUI = typeUIs[typeName]
	if typeUI ~= nil then
		showOverrides(widgetPrefix, typeName, instanceInheritance)
		typeUI.refresh({mechanism = active, variation = variation, usesDefault = false, isData = isData,
			settings = active:getSettings(variation, path), sideKey = sideKey})
	end
	configui.setHidden(sharedPrefix .. "hands_section", sharedKey == nil)
	configui.setHidden(classPrefix .. "hands_section", classKey == nil)
	configui.setHidden(widgetPrefix .. "hands_section", activeKey == nil)
	status.shownSpotKey, status.sharedSpotKey, status.classSpotKey = activeKey, sharedKey, classKey
	status.classSideSpotKey = classSideKey
	for _, key in ipairs(getAccessoryKeys()) do
		configui.setHidden(getSpotsGroupID(key), key ~= activeKey and key ~= classKey and key ~= sharedKey)
	end
	for _, key in ipairs(scopedKeys(false, true)) do
		configui.setHidden(getSpotsGroupID(key), key ~= sideKey and key ~= classSideKey)
	end
	status.classComponent.shown = classKey ~= nil and usesEditorSpots(typeName)
	configui.setHidden(classPrefix .. "spot_component_group", not status.classComponent.shown)
	if status.classComponent.shown then refreshSpotComponentChoices(active, variation, classPrefix, status.classComponent) end
	status.sharedComponent.shown = sharedKey ~= nil and usesEditorSpots(typeName)
	configui.setHidden(sharedPrefix .. "spot_component_group", not status.sharedComponent.shown)
	if status.sharedComponent.shown then refreshSpotComponentChoices(active, nil, sharedPrefix, status.sharedComponent) end
	status.spotComponent.shown = isData and usesEditorSpots(typeName) and activeKey ~= nil
	configui.setHidden(widgetPrefix .. "spot_component_group", not status.spotComponent.shown)
	if status.spotComponent.shown then refreshSpotComponentChoices(active, variation, widgetPrefix, status.spotComponent) end
	-- local note = ""
	-- if usesDefault then
	-- 	note = "Hand spots: the Default's."
	-- elseif activeKey == nil then
	-- 	note = "This mechanism has no hand spots."
	-- end
	--configui.setLabel(widgetPrefix .. "spots_note", note)
	configui.setLabel(widgetPrefix .. "delete_entry", isData and "Delete Mechanism" or "Reset Settings")
end

local function buildPanel()
	preview.items, preview.selected = {}, nil
	-- The layout starts with its status lines and groups as new.
	status.frontText, status.handsText = nil, nil
	configui.update({{panelLabel = configTabLabel, saveFile = configFileName, layout = getLayout()}})
	panelBuilt = true
	mechanismsModule.setPaused(configui.getValue(widgetPrefix .. "paused") == true)
	-- With no game adapter, things are found by pointing only.
	configui.setHidden(widgetPrefix .. "find_with", not mechanismsModule.hasGameAdapter())
	-- Nearby's radius and list only with Nearby; the list starts as new.
	configui.setHidden(widgetPrefix .. "nearby_group", not mechanismsModule.hasGameAdapter()
		or tonumber(configui.getValue(widgetPrefix .. "find_with")) ~= FindWith.Nearby)
	status.nearby.labels = nil
	wireAccessoryKeys()
	refreshUI()
end

local function setActive(entryID, className)
	paramManager:set({"_profileState", "currentEditingProfile"}, entryID, true)
	status.variation[entryID] = className
	refreshUI()
end

local function formatHand(mechanism, hand, name)
	local distance, label = mechanism:getHandSpotDistance(hand)
	if distance == nil then return name .. " hand: no spot here" end
	if type(label) ~= "string" or label == "" then label = "its nearest spot" end
	return string.format("%s hand: %.0f cm from %s", name, distance, label)
end

------------------- Show Debug Location -------------------
-- A sphere where the accessory selected in the shown Hand Locations editor puts a hand, while that editor's Show Debug Location
-- box is ticked.
local DEBUG_SPHERE_MESH = "StaticMesh /Engine/BasicShapes/Sphere.Sphere"
local DEBUG_SPHERE_SCALE = 0.05 -- the engine sphere is 100 cm across
local debugSphere = {component = nil, key = nil, target = nil, shown = false}

local function setDebugSphereShown(shown)
	local component = uevrUtils.getValid(debugSphere.component)
	if component == nil or debugSphere.shown == shown then return end
	component:SetVisibility(shown, false)
	debugSphere.shown = shown
end

local function forgetDebugSphere()
	debugSphere.component, debugSphere.target, debugSphere.shown = nil, nil, false
end

local function destroyDebugSphere()
	local component = uevrUtils.getValid(debugSphere.component)
	if component ~= nil then uevrUtils.destroyComponent(component, true) end
	forgetDebugSphere()
end

-- Refresh after the editor actor so the sphere and hand tests follow the same selection.
local function updateDebugSphereTarget()
	-- The side hand spots' editor (a Ladder's) first, when its box is ticked.
	local key = previewKey("show_debug_location")
	local target = key and getEditorComponent(key)
	-- The sphere is made first: forgetting the old one clears what it marks.
	if target ~= nil and uevrUtils.getValid(debugSphere.component) == nil then
		forgetDebugSphere()
		local component = uevrUtils.createStaticMeshComponent(DEBUG_SPHERE_MESH, {visible = false, collisionEnabled = false})
		if component ~= nil then
			component:SetWorldScale3D(uevrUtils.vector(DEBUG_SPHERE_SCALE, DEBUG_SPHERE_SCALE, DEBUG_SPHERE_SCALE))
			debugSphere.component = component
		end
	end
	debugSphere.key = key
	debugSphere.target = target
end

-- Every frame: the sphere on the selected accessory's location (so it follows a location being dragged), or hidden.
local function updateDebugSphere()
	-- Nothing to do with no sphere, or with no box ticked and the sphere already hidden.
	if debugSphere.component == nil or (debugSphere.key == nil and not debugSphere.shown) then return end
	local key, target = debugSphere.key, uevrUtils.getValid(debugSphere.target)
	local location = nil
	if key ~= nil and target ~= nil then
		local id = configui.getValue(mechanismsModule.getAccessoryWidgetPrefix(key) .. "accessory_item_id")
		if type(id) == "string" and id ~= "" then location = accessories.getTargetAccessoryLocation(key, id, target) end
	end
	local component = location ~= nil and uevrUtils.getValid(debugSphere.component) or nil
	if component ~= nil then component:K2_SetWorldLocation(uevrUtils.vector(location), false, reusable_hit_result, false) end
	setDebugSphereShown(component ~= nil)
end

------------------- Nearby laser -------------------
-- A laser from the right hand to where the thing picked in Nearby is worked (getPickLocation), while this menu is open, so it can
-- be found without looking for it.
-- Made when first needed (libs/laser, required then).
local PICK_LASER_COLOR = "#00FF00FF"
local pickLaser = {laser = nil, shown = false}

local function setPickLaserShown(shown)
	if pickLaser.laser == nil or pickLaser.shown == shown then return end
	pickLaser.laser:setVisibility(shown)
	pickLaser.shown = shown
end

local function destroyPickLaser()
	if pickLaser.laser ~= nil then pickLaser.laser:destroy() end
	pickLaser.laser, pickLaser.shown = nil, false
end

-- Where the pick is worked: the component the game adapter gave for it (e.g. its interaction point, where the game shows its icon),
-- else the actor's origin (which can be far from it, under the floor or inside a vehicle).
local function getPickLocation(pick)
	local selected = preview.selected
	local component = uevrUtils.getValid(selected and selected.part or (not selected and status.nearby.targetComponent or nil))
	if component ~= nil then return component:K2_GetComponentLocation() end
	return pick:K2_GetActorLocation()
end

-- Every frame: from the right hand to the pick (so it follows the hand and a moving vehicle), or hidden.
local function updatePickLaser()
	local selected = preview.selected
	local pick = selected and selected.actor or status.nearby.target
	if pick == nil and pickLaser.laser == nil then return end
	local drawingUI = uevr.params.functions.is_drawing_ui ~= nil and uevr.params.functions.is_drawing_ui()
	pick = drawingUI and uevrUtils.getValid(pick) or nil
	local hand = pick ~= nil and not pick.bActorIsBeingDestroyed and controllers.getControllerLocation(Handed.Right) or nil
	if hand == nil or pick == nil then
		setPickLaserShown(false)
		return
	end
	if pickLaser.laser == nil then
		local laser = require("libs/laser")
		pickLaser.laser = laser.new({laserColor = PICK_LASER_COLOR, useEmissive = true, lengthSettings = {type = laser.LengthType.FIXED, fixedLength = 1}})
		pickLaser.shown = true
	end
	pickLaser.laser:draw(uevrUtils.vector(hand.X, hand.Y, hand.Z), getPickLocation(pick))
	setPickLaserShown(true)
end

------------------- Find With -------------------
-- Game: what the game offers now, or else what the player is using (the game adapter). Pointing (no game code): what the right
-- controller points at, or with nothing there the thing nearest the right hand. With no game adapter, only Pointing.
local function getFindWith()
	if not mechanismsModule.hasGameAdapter() then return FindWith.Pointing end
	return tonumber(configui.getValue(widgetPrefix .. "find_with")) or FindWith.Game
end

-- The actor of the thing nearest a location, within NEAR_HAND_RADIUS (a short sphere sweep there).
local function getActorNear(location)
	local world = uevrUtils.get_world()
	if world == nil then return nil end
	local finish = uevrUtils.vector(location.X, location.Y, location.Z + 1)
	local hit = kismet_system_library:SphereTraceSingle(world, location, finish, NEAR_HAND_RADIUS, 0, false, {uevrUtils.getValid(pawn)}, 0,
		reusable_hit_result, true, zero_color, zero_color, 1.0)
	if not hit then return nil end
	local details = uevrUtils.getCleanHitResult(reusable_hit_result)
	return details ~= nil and uevrUtils.getValid(details.Actor) or nil
end

local function tracePointedActor()
	local origin = controllers.getControllerLocation(Handed.Right)
	local direction = controllers.getControllerDirection(Handed.Right)
	if origin == nil or direction == nil then return nil end
	local hit = uevrUtils.getLineTraceHitResult(origin, direction, 0, false, {uevrUtils.getValid(pawn)}, nil, POINT_DISTANCE, true)
	local actor = hit ~= nil and uevrUtils.getValid(hit.Actor) or nil
	if actor == nil then actor = getActorNear(origin) end
	return actor
end

-- While this menu is open the controller points at it, so what was pointed at before is kept.
local function getPointedActor()
	local drawingUI = uevr.params.functions.is_drawing_ui ~= nil and uevr.params.functions.is_drawing_ui()
	if not drawingUI then
		local ok, actor = pcall(tracePointedActor)
		status.pointed = ok and actor or nil
	end
	return uevrUtils.getValid(status.pointed)
end

-- A Nearby entry's label: its name (a placed copy's generated suffix left out), class, distance, the mechanism handling it, and
-- what the game is doing with it.
local function matchLabels(matches)
	local labels = {}
	for i, mechanism in ipairs(matches) do labels[i] = mechanism:getLabel() end
	return labels
end

local function getNearbyLabel(item)
	local actor = item.actor
	local name = (actor:get_fname():to_string():gsub("_GEN_VARIABLE.*$", ""))
	local class = mechanismsModule.getShortClassName(actor:get_class():get_full_name()) or "?"
	local labels = matchLabels(mechanismsModule.getMechanismsForActor(actor))
	local handled = #labels > 0 and ("handled by " .. table.concat(labels, ", ")) or "not handled"
	local state = ""
	if item.state == mechanismsModule.State.Offered then state = ", offered" elseif item.state ~= nil then state = ", in use" end
	return string.format("%s (%s), %.1f m, %s%s", name, class, item.distance / 100, handled, state)
end

-- Nearby: the thing picked in the list of interactables within Radius of the camera. The list is updated while this menu is open
-- (only then: nothing is searched with it closed); the pick stays on the same thing (by address) as the list changes, and goes to
-- the nearest when there was none or it has gone.
local function getNearbyActor()
	local nearby = status.nearby
	local drawingUI = uevr.params.functions.is_drawing_ui ~= nil and uevr.params.functions.is_drawing_ui()
	if drawingUI then
		local radius = (tonumber(configui.getValue(widgetPrefix .. "nearby_radius")) or NEARBY_RADIUS) * 100
		nearby.list = mechanismsModule.getNearbyActors(radius)
		local labels, index = {}, nil
		for i, item in ipairs(nearby.list) do
			labels[i] = getNearbyLabel(item)
			if index == nil and nearby.picked ~= nil and item.actor:get_address() == nearby.picked then index = i end
		end
		if #labels == 0 then labels[1] = string.format("Nothing within %.0f m", radius / 100) end
		local joined = table.concat(labels, "\n")
		if joined ~= nearby.labels then
			nearby.labels = joined
			configui.setSelections(widgetPrefix .. "nearby", labels)
		end
		index = index or 1
		local item = nearby.list[index]
		nearby.picked = item ~= nil and item.actor:get_address() or nil
		if tonumber(configui.getValue(widgetPrefix .. "nearby")) ~= index then configui.setValue(widgetPrefix .. "nearby", index, true) end
	end
	-- The pick, and where it is worked (the adapter's component, or nil).
	for _, item in ipairs(nearby.list) do
		if item.actor:get_address() == nearby.picked then return uevrUtils.getValid(item.actor), item.component end
	end
	return nil, nil
end

-- "In front of you", how far each hand is from the current mechanism's spots, and new variations. Only while UEVR's menu is open,
-- where they show: a run took 60 to 70 ms of the game thread (findNearest twice, about 20 ms each, getCurrentActor, about 10, and
-- discoverVariations, about 8; profiled 2026-12-14), a hitch every STATUS_INTERVAL during play.
local function updateStatus()
	if not panelBuilt then return end
	if uevr.params.functions.is_drawing_ui ~= nil and not uevr.params.functions.is_drawing_ui() then return end
	if mechanismsModule.discoverVariations() then refreshUI() end

	local findWith = getFindWith()
	local pointing, nearby = findWith == FindWith.Pointing, findWith == FindWith.Nearby
	local offered, inUse, pickComponent = nil, false, nil
	if pointing then
		offered = getPointedActor()
	elseif nearby then
		offered, pickComponent = getNearbyActor()
	else
		local state = nil
		offered, state = mechanismsModule.getCurrentActor()
		inUse = offered ~= nil and state ~= mechanismsModule.State.Offered
	end
	-- The laser points to the pick (Nearby laser).
	status.nearby.target = nearby and offered or nil
	status.nearby.targetComponent = nearby and pickComponent or nil
	local matches, className = mechanismsModule.getMechanismsForActor(offered)
	local labels = matchLabels(matches)
	local mechanism = matches[1]
	status.offeredMatches = matches
	local prefix = nearby and "Picked: " or "In front of you: "
	local text = prefix .. (pointing and "nothing pointed at" or (nearby and "nothing nearby" or "nothing the game offers"))
	if offered ~= nil then
		local name = (mechanismsModule.getShortClassName(className) or "?") .. (inUse and " (in use)" or "")
		if mechanism ~= nil then
			local own = mechanism:isDataDefined() and not mechanism:usesDefault(className) and ", own settings" or ""
			text = prefix .. name .. ", handled by " .. table.concat(labels, ", ") .. own .. (mechanism:isEngaged() and " (hands on it)" or "")
		else
			text = prefix .. name .. ", not handled yet"
		end
	end
	local address = offered and offered:get_address()
	local changedPick = address and address ~= status.offeredAddress
	status.offeredAddress = address
	status.offered, status.offeredMechanism, status.offeredClass = offered, mechanism, className
	if pointing and changedPick and mechanism and mechanism:isDataDefined() then
		instanceUI.select(offered)
		setActive(mechanism:getEntryID(), className)
	end
	if text ~= status.frontText then
		status.frontText = text
		configui.setLabel(widgetPrefix .. "in_front", text)
		configui.setHidden(widgetPrefix .. "add_group", offered == nil)
		configui.setSelections(widgetPrefix .. "matched_entry", labels)
		configui.setHidden(widgetPrefix .. "matched_entry", #matches < 2)
		configui.setHidden(widgetPrefix .. "select_group", mechanism == nil)
	end

	local active = getActiveMechanism()
	local variation = getActiveVariation(active)
	-- The selected class can be known before its actors are available on script load.
	if variation and not instanceUI.path() then
		local candidate = uevrUtils.getValid(active:getEditorActor(variation, offered))
		if candidate and candidate:get_class():get_full_name() == variation and presets.path(candidate) then
			instanceUI.select(candidate)
			refreshUI()
		end
	end
	local hands = ""
	if active ~= nil and #active:getAccessoryKeys() > 0 then
		local reach = tonumber(active:getSettings(getActiveVariation(active), instanceUI.path()).contactDistance) or 0
		hands = formatHand(active, Handed.Left, "Left") .. ". " .. formatHand(active, Handed.Right, "Right") .. string.format(". Reach is %.0f cm.", reach)
	end
	if hands ~= status.handsText then
		status.handsText = hands
		configui.setLabel(widgetPrefix .. "hands_status", hands)
	end

	-- Hand Spots On listed again when the thing it lists from changes.
	if active then
		updateEditorActor(active, variation)
		local actor = spotActor(active)
		local address = actor and actor:get_address()
		if status.spotComponent.shown and address ~= status.spotComponent.actor then
			refreshSpotComponentChoices(active, getActiveVariation(active), widgetPrefix, status.spotComponent)
		end
		if status.classComponent.shown and address ~= status.classComponent.actor then
			refreshSpotComponentChoices(active, getActiveVariation(active), classPrefix, status.classComponent)
		end
		if status.sharedComponent.shown and address ~= status.sharedComponent.actor then
			refreshSpotComponentChoices(active, nil, sharedPrefix, status.sharedComponent)
		end
	end
	updateDebugSphereTarget()
end

-- Saves a setting of the selection (a variation with settings of its own, else the Default).
local function saveSetting(key, value)
	local active = getActiveMechanism()
	if active == nil then return end
	if active:isDataDefined() then
		instanceUI.save(key, value)
	else
		mechanismsModule.setSetting(active, nil, key, value)
	end
end

------------------- Type settings -------------------
-- Each type has its own settings panel: getWidgets() -> widgets, refresh(ctx) shows the selection's values, and
-- registerHandlers(helpers) saves changes. Button's is here (the core's own type); every other type's is
-- libs/config/mechanisms/<type>_config_dev, which new(ui) makes (loadTypePanels; ui: the internals below they use). Types don't
-- share UI, except Button's settings, which Ladder's Getting on shows too. The panel shows only the selection's type's.
--   ctx: {mechanism, variation (nil: the Default), usesDefault, isData, settings (the selection's, as they apply)}
--   helpers: {saveSetting(key, value) (to the selected variation, or the Default), refresh()}

-- Button's settings (Engage With, Reach, System Toggle, Activation, Release, Let go after, Prompt Text), under a widget ID prefix:
-- the widgets of each type that has them are its own (Button's, and Ladder's Getting on), but they edit the same saved settings.
local function getButtonSettingWidgets(prefix)
	return {
		{widgetType = "begin_group", id = prefix .. "engage_group", isHidden = false},
			{widgetType = "combo", id = prefix .. "engageWith", label = "Engage With", selections = ENGAGE_LABELS, initialValue = 1},
		{widgetType = "end_group"},
		{widgetType = "drag_float", id = prefix .. "contactDistance", label = "Reach (cm)", speed = 0.5, range = {1, 1000}, initialValue = 20},
		{widgetType = "begin_group", id = prefix .. "data_group", isHidden = false},
			-- System Toggle: a button (tapped or held as Activation says), Start Interaction, or one of the game code's own.
			{widgetType = "combo", id = prefix .. "systemToggle", label = "System Toggle", selections = mechanismsModule.BUTTONS, initialValue = 1},
			{widgetType = "begin_group", id = prefix .. "native_group", isHidden = false}, {widgetType = "indent", width = 20},
				{widgetType = "combo", id = prefix .. "action", label = "Activation", selections = ACTION_LABELS, initialValue = 1, },
			{widgetType = "unindent", width = 20}, {widgetType = "end_group"},
		{widgetType = "end_group"},
		{widgetType = "begin_group", id = prefix .. "release_group", isHidden = false},
			{widgetType = "combo", id = prefix .. "release", label = "Release", selections = RELEASE_LABELS, initialValue = 1},
		{widgetType = "end_group"},
		{widgetType = "begin_group", id = prefix .. "release_after_group", isHidden = false}, {widgetType = "indent", width = 20},
			{widgetType = "drag_float", id = prefix .. "releaseAfter", label = "Time (secs)", speed = 0.05, range = {0, 30}, initialValue = 0},
		{widgetType = "unindent", width = 20}, {widgetType = "end_group"},
		{widgetType = "begin_group", id = prefix .. "prompt_group", isHidden = false},
			{widgetType = "input_text", id = prefix .. "promptText", label = "Prompt Text", initialValue = ""},
		{widgetType = "end_group"},
	}
end

-- hidden: none shown (a variation using the Default). A mechanism made in code shows all but Button and Activation. Engage With
-- is shown only where it applies (not while Button is a grip), and When I release grip only with Grip.
local function refreshButtonSettings(prefix, ctx, hidden)
	local isData, settings = ctx.isData, ctx.settings
	configui.setHidden(prefix .. "data_group", not isData or hidden)
	-- System Toggle: its choices, and the saved one (listed as not available when the game code no longer offers it). Activation
	-- only with a button.
	local toggle = type(settings.systemToggle) == "string" and settings.systemToggle or common.BUTTON_IDS[1]
	local ids, labels, selected = {}, {}, nil
	for _, entry in ipairs(mechanismsModule.getButtonSystemToggles()) do
		ids[#ids + 1], labels[#labels + 1] = entry.id, entry.label
		if entry.id == toggle then selected = #ids end
	end
	if selected == nil then
		ids[#ids + 1], labels[#labels + 1] = toggle, toggle .. " (not available)"
		selected = #ids
	end
	buttonToggleIDs[prefix] = ids
	configui.setSelections(prefix .. "systemToggle", labels)
	configui.setValue(prefix .. "systemToggle", selected, true)
	local isButton = common.buttonIndexOf(toggle) ~= nil
	configui.setHidden(prefix .. "native_group", not isButton)
	configui.setHidden(prefix .. "contactDistance", hidden)
	-- Engage With is hidden while System Toggle is a grip.
	local canGrip = ctx.mechanism ~= nil and ctx.mechanism:canEngageWithGrip()
		and not (isData and mechanismsModule.isGripToggle(toggle))
	configui.setHidden(prefix .. "engage_group", hidden or not canGrip)
	local engageGrip = canGrip and tonumber(settings.engageWith) == mechanismsModule.EngageWith.Grip
	configui.setHidden(prefix .. "release_group", hidden)
	configui.setSelections(prefix .. "release", engageGrip and RELEASE_LABELS or REACH_RELEASE_LABELS)
	-- Kept as saved: without Grip, When I release grip works as when the game finishes, and is shown so.
	local release = tonumber(settings.release) or 1
	if release == mechanismsModule.Release.GripReleased and not engageGrip then release = mechanismsModule.Release.GameFinishes end
	configui.setHidden(prefix .. "release_after_group", hidden or release ~= mechanismsModule.Release.AfterTime)
	-- Prompt Text: its own text once edited, else the prompt's own for its Engage With. None without a prompt.
	local text, gripText = nil, nil
	if ctx.mechanism ~= nil then text, gripText = ctx.mechanism:getPromptTexts() end
	configui.setHidden(prefix .. "prompt_group", hidden or text == nil)
	local custom = settings.promptTextCustom == true
	for _, key in ipairs(SETTING_WIDGETS) do
		local value = settings[key]
		if key == "promptText" then
			if custom then value = type(value) == "string" and value or "" else value = (engageGrip and gripText) or text or "" end
		elseif key == "contactDistance" or key == "releaseAfter" then
			value = tonumber(value) or 0
		else
			value = tonumber(value) or 1
		end
		if key == "release" then value = release end
		configui.setValue(prefix .. key, value, true)
	end
end

local function registerButtonSettingHandlers(prefix, helpers)
	-- The id is saved, not the list position. Activation shows only with a button, and Engage With isn't offered while it is a grip.
	configui.onUpdate(prefix .. "systemToggle", function(value)
		local id = (buttonToggleIDs[prefix] or {})[tonumber(value) or 1]
		if id ~= nil then helpers.saveSetting("systemToggle", id) end
		helpers.refresh()
	end)
	configui.onUpdate(prefix .. "action", function(value) helpers.saveSetting("action", tonumber(value) or 1) end)
	configui.onUpdate(prefix .. "engageWith", function(value)
		helpers.saveSetting("engageWith", tonumber(value) or 1)
		-- When I release grip is offered only with Grip, and a Prompt Text not edited follows Engage With.
		helpers.refresh()
	end)
	-- An edit makes the text its own from then on, kept as typed.
	configui.onUpdate(prefix .. "promptText", function(value)
		helpers.saveSetting("promptText", type(value) == "string" and value or "")
		local active = getActiveMechanism()
		if active and (helpers.shared and active:getSettings() or active:getSettings(getActiveVariation(active), not helpers.class and instanceUI.path() or nil)).promptTextCustom ~= true then
			helpers.saveSetting("promptTextCustom", true)
		end
	end)
	configui.onUpdate(prefix .. "contactDistance", function(value) helpers.saveSetting("contactDistance", tonumber(value)) end)
	configui.onUpdate(prefix .. "releaseAfter", function(value) helpers.saveSetting("releaseAfter", tonumber(value)) end)
	configui.onUpdate(prefix .. "release", function(value)
		helpers.saveSetting("release", tonumber(value) or 1)
		helpers.refresh()
	end)
end

-- Button. A mechanism made in code shows it too, in part.
-- Independent widget IDs and handlers keep shared edits separate from the selected actor.
local function loadTypePanels(panels, prefix, shared)
	panels.button = {
		getWidgets = function() return getButtonSettingWidgets(prefix) end,
		refresh = function(ctx) refreshButtonSettings(prefix, ctx, ctx.usesDefault) end,
		registerHandlers = function(helpers) registerButtonSettingHandlers(prefix, helpers) end,
	}
	local ui = {
		mechanisms = mechanismsModule,
		widgetPrefix = prefix,
		instance = panels == typeUIs,
		refresh = function() refreshUI() end,
		isPanelBuilt = function() return panelBuilt end,
		getButtonSettingWidgets = getButtonSettingWidgets,
		refreshButtonSettings = refreshButtonSettings,
		registerButtonSettingHandlers = registerButtonSettingHandlers,
		getSideAccessoryKeys = function() return shared and scopedKeys(true, true) or {} end,
		getSpotsGroupID = getSpotsGroupID,
		setShownSideSpotKey = function(key)
			if shared then status.sharedSideSpotKey = key else status.shownSideSpotKey = key end
		end,
	}
	for _, info in ipairs(mechanismsModule.getTypes()) do
		if panels[info.name] == nil then
			local ok, module = pcall(require, "libs/config/mechanisms/" .. info.name .. "_config_dev")
			local made, panel = false, nil
			if ok and type(module) == "table" and type(module.new) == "function" then made, panel = pcall(module.new, ui) end
			if made and type(panel) == "table" then
				panels[info.name] = panel
			else
				M.print("No settings panel for " .. info.name .. ": " .. tostring(ok and panel or module), LogLevel.Warning)
			end
		end
	end
end
local function updateDetectionChoice(choice, target)
	if not preview.selected then return end
	preview.choice = choice
	local different = choice == 2
	local empty = #preview.targets == 1
	configui.setHidden(widgetPrefix .. "detect_details", choice == 1)
	configui.setHidden(widgetPrefix .. "detect_target", not different or empty)
	local note = ""--"This change applies only to this instance. Other objects of the same class are unaffected."
	if different and empty then note = "No other saved mechanisms are available. Choose Create a new mechanism instead." end
	configui.setLabel(widgetPrefix .. "detect_scope", note)
	configui.disableWidget(widgetPrefix .. "detect_apply", different and not preview.targets[target])
end

local function showDetection(index, message)
	local item = preview.items[index]
	preview.selected = item
	if item then
		local labels = {"Select a mechanism"}
		preview.targets = {false}
		for _, target in ipairs(mechanismsModule.getMechanisms()) do
			if target:isDataDefined() and target:getEntryID() ~= item.id then
				preview.targets[#preview.targets + 1] = target:getEntryID()
				labels[#labels + 1] = target:getLabel() .. " (" .. target:getType() .. ")"
			end
		end
		configui.setSelections(widgetPrefix .. "detect_target", labels)
		configui.setValue(widgetPrefix .. "detect_target", 1, true)
		configui.setSelections(widgetPrefix .. "detect_choice", {
			"Use existing mechanism (" .. item.label .. ")", "Use a different mechanism", "Create a new mechanism",
		})
		configui.setValue(widgetPrefix .. "detect_choice", 1, true)
		updateDetectionChoice(1, 1)
		message = "Instance Name:   " .. (item.path:match("[^.]+$") or item.path)
		if item.kind == 3 then
			message = message .. "  (from " .. mechanismsModule.getShortClassName(item.source) .. ")"
		end
		if item.gap then message = message .. string.format("  |  %.0f cm from nearest target component", item.gap) end
	else
		preview.items = {}
	end
	configui.setHidden(widgetPrefix .. "detect_profile_group", not item and not message)
	configui.setHidden(widgetPrefix .. "detect_group", not item)
	configui.setHidden(widgetPrefix .. "detect_actions", not item)
	configui.setHidden(widgetPrefix .. "detect_note", not message)
	configui.setLabel(widgetPrefix .. "detect_note", message or "")
end

local function registerHandlers()
	configui.onUpdate(widgetPrefix .. "detect", function()
		local feet = tonumber(configui.getValue(widgetPrefix .. "detect_radius")) or 10
		preview.items = detection.scan(mechanismsModule, mechanismsModule.getDetectionOrigin(),
			feet * 30.48, status.offered, status.nearby.targetComponent)
		local labels = {}
		for i, item in ipairs(preview.items) do
			labels[i] = string.format("%d. %s  |  %s  |  %.1f ft away", i, item.label,
				({"Saved instance", "Same class", "Same mesh"})[item.kind], item.distance / 30.48)
		end
		if #labels > 0 then
			configui.setSelections(widgetPrefix .. "detect_match", labels)
			configui.setValue(widgetPrefix .. "detect_match", 1, true)
		end
		showDetection(1, "No saved mechanisms matched within the search radius.")
	end)
	configui.onUpdate(widgetPrefix .. "detect_match", function(value) showDetection(tonumber(value)) end)
	configui.onUpdate(widgetPrefix .. "detect_cancel", function() showDetection(nil) end)
	configui.onUpdate(widgetPrefix .. "detect_choice", function(value)
		updateDetectionChoice(tonumber(value), configui.getValue(widgetPrefix .. "detect_target"))
	end)
	configui.onUpdate(widgetPrefix .. "detect_target", function(value)
		updateDetectionChoice(preview.choice, tonumber(value))
	end)
	configui.onUpdate(widgetPrefix .. "detect_apply", function()
		local item = preview.selected
		if not item then return end
		local source, origin = getMechanism(item.id), mechanismsModule.getDetectionOrigin()
		local id
		if preview.choice == 1 then
			if detection.apply(mechanismsModule, source, item, origin) then id = item.id end
		elseif preview.choice == 3 then
			id = detection.assign(mechanismsModule, source, item, origin)
		else
			local target = preview.targets[configui.getValue(widgetPrefix .. "detect_target") or 1]
			if not target then return end
			if getMechanism(target) then
				id = detection.assign(mechanismsModule, source, item, origin, target)
			end
		end
		if not id then
			showDetection(nil, "The match changed. Run detection again.")
			return
		end
		instanceUI.select(item.actor)
		paramManager:set({"_profileState", "currentEditingProfile"}, id, true)
		status.variation[id] = item.class
		showDetection(nil)
		buildPanel()
	end)
	uevrUtils.registerPreLevelChangeCallback(function() showDetection(nil) end)
	instanceUI.init(mechanismsModule, refreshUI, buildPanel)
	configui.onUpdate(widgetPrefix .. "add_here", function()
		local offered = uevrUtils.getValid(status.offered)
		if offered == nil then return end
		local handleWithID = status.handleWithIDs[configui.getValue(widgetPrefix .. "handle_with") or 1]
		local target = handleWithID and getMechanism(handleWithID) or nil
		if target ~= nil then
			local className = mechanismsModule.addVariation(target, offered)
			if className == nil then return end
			paramManager:set({"_profileState", "currentEditingProfile"}, target:getEntryID(), true)
			status.variation[target:getEntryID()] = className
		else
			local id = mechanismsModule.addEntry(offered)
			if id == nil then return end
			paramManager:set({"_profileState", "currentEditingProfile"}, id, true)
		end
		buildPanel()
	end)

	configui.onUpdate(widgetPrefix .. "select_here", function()
		local mechanism = (status.offeredMatches or {})[configui.getValue(widgetPrefix .. "matched_entry") or 1] or status.offeredMechanism
		if mechanism == nil then return end
		instanceUI.select(status.offered)
		setActive(mechanism:getEntryID(), mechanism:isDataDefined() and status.offeredClass or nil)
	end)

	configui.onUpdate(widgetPrefix .. "active_profile", function(value)
		local id = status.entryIDs[value]
		if id ~= nil then setActive(id, status.variation[id]) end
	end)


	configui.onUpdate(widgetPrefix .. "variation", function(value)
		local active = getActiveMechanism()
		if active == nil then return end
		status.variation[active:getEntryID()] = status.variationNames[value] or nil
		refreshUI()
	end)

	configui.onUpdate(widgetPrefix .. "variation_label", function(value)
		local active = getActiveMechanism()
		local variation = getActiveVariation(active)
		if variation == nil then return end
		mechanismsModule.setVariationLabel(active, variation, value)
		refreshUI()
	end)

	-- Class is shown, not edited: an edit puts the class name back.
	configui.onUpdate(widgetPrefix .. "variation_class", function()
		local variation = getActiveVariation(getActiveMechanism())
		configui.setValue(widgetPrefix .. "variation_class", variation or "", true)
	end)


	configui.onUpdate(widgetPrefix .. "variation_all", function(value)
		local active = getActiveMechanism()
		local variation = getActiveVariation(active)
		if variation == nil then return end
		mechanismsModule.setVariationAllInstances(active, variation, value == true)
		refreshUI()
	end)

	configui.onUpdate(widgetPrefix .. "remove_variation", function()
		local active = getActiveMechanism()
		local variation = getActiveVariation(active)
		if variation == nil then return end
		mechanismsModule.removeVariation(active, variation)
		status.variation[active:getEntryID()] = nil
		status.frontText = nil
		buildPanel()
	end)

	configui.onUpdate(widgetPrefix .. "rename_profile", function()
		local active = getActiveMechanism()
		if active == nil then return end
		configui.setHidden(widgetPrefix .. "rename_profile_group", false)
		configui.setValue(widgetPrefix .. "rename_profile_input", active:getLabel(), true)
	end)

	configui.onUpdate(widgetPrefix .. "rename_profile_update", function()
		local label = configui.getValue(widgetPrefix .. "rename_profile_input")
		local active = getActiveMechanism()
		if active ~= nil and type(label) == "string" and label ~= "" then paramManager:set({"_profileLabels", active:getEntryID()}, label, true) end
		configui.setHidden(widgetPrefix .. "rename_profile_group", true)
		status.frontText = nil
		refreshUI()
	end)

	configui.onUpdate(widgetPrefix .. "paused", function(value) mechanismsModule.setPaused(value == true) end)

	-- Hand Spots On: saved for the selection (a variation with settings of its own, else the Default). The socket list follows it.
	configui.onUpdate(widgetPrefix .. "spot_component", function(value)
		saveSetting("spotComponent", status.spotComponent.ids[tonumber(value) or 1] or "")
	end)

	configui.onUpdate(widgetPrefix .. "find_with", function(value)
		status.pointed, status.frontText = nil, nil
		configui.setHidden(widgetPrefix .. "nearby_group", tonumber(value) ~= FindWith.Nearby)
	end)

	-- Picking in Nearby: the pick is kept by address, so it stays on the same thing as the list changes.
	configui.onUpdate(widgetPrefix .. "nearby", function(value)
		local item = status.nearby.list[tonumber(value) or 1]
		if item and uevrUtils.getValid(item.actor) then
			local matches, className = mechanismsModule.getMechanismsForActor(item.actor)
			local active = getActiveMechanism()
			local target = matches[1]
			for _, match in ipairs(matches) do
				if match == active then target = active end
			end
			if target and target:isDataDefined() then
				status.offered = item.actor
				instanceUI.select(item.actor)
				setActive(target:getEntryID(), className)
			end
		end
		status.nearby.picked = item ~= nil and item.actor:get_address() or nil
		status.frontText = nil
	end)

	-- Changing the type makes the entry's mechanisms again; the selection stays on the entry.
	configui.onUpdate(widgetPrefix .. "type", function(value)
		local active = getActiveMechanism()
		local name = status.typeNames[value]
		if active == nil or name == nil or name == active:getType() then return end
		mechanismsModule.setType(active, name)
		status.frontText = nil
		refreshUI()
	end)

	-- Each type's own settings.
	local helpers = {saveSetting = saveSetting, refresh = function() refreshUI() end}
	for _, typeUI in pairs(typeUIs) do typeUI.registerHandlers(helpers) end
	local function saveClass(key, value)
		instanceUI.save(key, value, true)
	end
	for _, panel in pairs(classUIs) do
		panel.registerHandlers({saveSetting = saveClass, refresh = refreshUI, class = true})
	end
	configui.onUpdate(classPrefix .. "spot_component", function(value)
		saveClass("spotComponent", status.classComponent.ids[tonumber(value) or 1] or "")
	end)
	local function saveShared(key, value)
		local active = getActiveMechanism()
		if not active or not active:isDataDefined() then return end
		mechanismsModule.setSetting(active, nil, key, value)
		refreshUI()
	end
	for _, panel in pairs(sharedUIs) do
		panel.registerHandlers({saveSetting = saveShared, refresh = refreshUI, shared = true})
	end
	configui.onUpdate(sharedPrefix .. "spot_component", function(value)
		saveShared("spotComponent", status.sharedComponent.ids[tonumber(value) or 1] or "")
	end)

	-- Delete Mechanism removes one made here. One made in code can't be removed: its settings go back to the code's values.
	configui.onUpdate(widgetPrefix .. "delete_entry", function()
		local active = getActiveMechanism()
		if active == nil then return end
		if active:isDataDefined() then
			mechanismsModule.removeEntry(active:getEntryID())
			local first = mechanismsModule.getMechanisms()[1]
			paramManager:set({"_profileState", "currentEditingProfile"}, first ~= nil and first:getEntryID() or nil, true)
			buildPanel()
			return
		end
		paramManager:set({active:getEntryID(), "contactDistance"}, nil, true)
		paramManager:set({active:getEntryID(), "releaseAfter"}, nil, true)
		mechanismsModule.notifyEntriesChanged()
		refreshUI()
	end)
end

-- Builds the panel again, for mechanisms made after init.
function M.refresh()
	if mechanismsModule ~= nil then buildPanel() end
end

function M.init(m_mechanisms)
	if mechanismsModule ~= nil then return end
	mechanismsModule = m_mechanisms
	paramManager = m_mechanisms.getParamManager()
	paramManager.widgetPrefix = widgetPrefix
	loadTypePanels(typeUIs, widgetPrefix, false)
	loadTypePanels(sharedUIs, sharedPrefix, true)
	loadTypePanels(classUIs, classPrefix, false)
	registerHandlers()
	buildPanel()
	uevrUtils.setInterval(STATUS_INTERVAL, updateStatus)
	uevrUtils.registerPostEngineTickCallback(updateDebugSphere)
	uevrUtils.registerPostEngineTickCallback(updatePickLaser)
	-- The sphere's actor goes with the level; on Reset Scripts it is destroyed here.
	uevrUtils.registerPreLevelChangeCallback(forgetDebugSphere)
	uevr.params.sdk.callbacks.on_script_reset(destroyDebugSphere)
	-- The laser too (its destroy skips components already gone with the level).
	uevrUtils.registerPreLevelChangeCallback(destroyPickLaser)
	-- A new level has other objects: the variation shown is counted again.
	uevrUtils.registerLevelChangeCallback(function() status.countKey = nil end)
	uevr.params.sdk.callbacks.on_script_reset(destroyPickLaser)
end

return M
