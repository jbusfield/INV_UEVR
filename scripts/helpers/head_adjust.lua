-- Head adjust: per-interaction offset of the rendered eye (and with it the helmet, which
-- helpers/helmet places at the eye) while the pawn is in a specific interaction.
--
-- Config UI flow: Begin captures the interaction the pawn is in now and shows the offset
-- editor, which moves the eye live; Finish saves the offset to data\head_adjust.json and
-- hides the editor again. Saved offsets apply automatically whenever that interaction is active.
--
-- An interaction is the pawn's CurrentInteractionTrigger while ActiveInteraction is set, keyed by
-- the trigger's object path (unique per map). In a rail section each camera node has its own
-- camera animation and body pose (lying down, sitting up), so the node name is part of the key and
-- a node with no offset of its own gets none.
--
-- The offset is (forward, right, up) in game units: forward and right turn with the interaction's
-- base view yaw (the game view's yaw without the player's look offset), so turning the head does
-- not swing it; up is world up. It is added to the game camera position in the early stereo view,
-- before UEVR adds the headset pose.
--
local uevrUtils = require("libs/uevr_utils")
local configui = require("libs/configui")

local M = {}

local SAVE_FILE = "head_adjust.json"
-- How quickly the offset eases in and out on interaction or node changes; higher is faster
-- (about 0.5 s to settle at 8).
local EASE_SPEED = 8
-- Longest time step (seconds) the easing takes, after a pause.
local MAX_EASE_STEP = 0.1

local configWidgets = spliceableInlineArray{
	{
		widgetType = "button",
		id = "head_adjust_begin",
		label = "Begin",
		size = {80, 22}
	},
	{
		widgetType = "text",
		id = "head_adjust_target",
		label = "",
		isHidden = true
	},
	{
		widgetType = "drag_float3",
		id = "head_adjust_offset",
		label = "Offset (Forward, Right, Up)",
		speed = 0.1,
		range = {-100, 100},
		initialValue = {0, 0, 0},
		isHidden = true
	},
	{
		widgetType = "button",
		id = "head_adjust_finish",
		label = "Finish",
		size = {80, 22},
		isHidden = true
	},
}

function M.getConfigurationWidgets(options)
	return configui.applyOptionsToConfigWidgets(configWidgets, options)
end

-- Saved offsets: trigger path -> { default = {x, y, z}, nodes = { node name -> {x, y, z} } }.
-- default is the offset of an interaction without rail nodes; a rail uses only nodes.
local saved = {}

local function loadSaved()
	local loaded = json.load_file(SAVE_FILE)
	saved = type(loaded) == "table" and loaded or {}
end

local function writeSaved()
	json.dump_file(SAVE_FILE, saved, 4)
end

local function isZero(offset)
	return offset == nil or (offset.x == 0 and offset.y == 0 and offset.z == 0)
end

-- The interaction the pawn is in: its trigger and, in a rail section, the current camera node.
-- Plain property reads (no getValid list, no allocation): both are referenced by live objects.
local function getInteraction()
	local player = pawn
	if player == nil or player.ActiveInteraction ~= true then
		return nil, nil
	end
	local trigger = player.CurrentInteractionTrigger
	if trigger == nil then
		return nil, nil
	end
	local node = trigger.Rails == true and trigger.CurrentCameraNode or nil
	return trigger, node
end

-- "Class /Game/Map/...Trigger" -> "/Game/Map/...Trigger"
local function getTriggerPath(trigger)
	local fullName = trigger:get_full_name()
	return fullName:match("^%S+%s+(.+)$") or fullName
end

local function getNodeName(node)
	return node ~= nil and node:get_fname():to_string() or nil
end

-- Saved offset for a trigger path and node name (a rail node's own; no node: the interaction's), or nil.
local function lookup(path, nodeName)
	local entry = saved[path]
	if entry == nil then
		return nil
	end
	if nodeName ~= nil then
		return entry.nodes ~= nil and entry.nodes[nodeName] or nil
	end
	return entry.default
end

local function store(path, nodeName, offset)
	local value = { x = offset.x, y = offset.y, z = offset.z }
	local entry = saved[path] or {}
	saved[path] = entry
	if nodeName == nil then
		entry.default = value
	else
		entry.nodes = entry.nodes or {}
		entry.nodes[nodeName] = value
		-- Rail nodes are separate; drop the rail-wide default earlier versions saved
		entry.default = nil
	end
	-- An interaction whose offsets are all zero needs no entry
	local allZero = isZero(entry.default)
	for _, nodeOffset in pairs(entry.nodes or {}) do
		allZero = allZero and isZero(nodeOffset)
	end
	if allZero then
		saved[path] = nil
	end
	writeSaved()
end

-- Editing state: nil while not editing, else { path, nodeName, offset = {x, y, z} }.
local editing = nil

-- Current interaction (cached by address, so the key strings are built only on changes).
local current = { triggerAddress = nil, nodeAddress = nil, path = nil, nodeName = nil }

-- Offset (forward, right, up) eased toward the target, and the world offset it gives this tick
-- (reused, valid while worldOffsetActive). ZERO is the target when no offset is saved.
local applied = { x = 0, y = 0, z = 0 }
local worldOffset = { x = 0, y = 0, z = 0 }
local worldOffsetActive = false
local ZERO = { x = 0, y = 0, z = 0 }

local function showEditor(value)
	configui.setHidden("head_adjust_begin", value)
	configui.setHidden("head_adjust_target", false)
	configui.setHidden("head_adjust_offset", not value)
	configui.setHidden("head_adjust_finish", not value)
end

local function describe(path, nodeName)
	local name = path:match("[^%.]+$") or path
	return nodeName ~= nil and (name .. " / " .. nodeName) or name
end

-- Status lines in the UEVR log (log.txt), so the offset in effect can be read from outside the
-- game's script state. Written only on events: script load, interaction or rail node change,
-- Begin and Finish.
local function log(message)
	uevr.params.functions.log_info("[HeadAdjust] " .. message)
end

local function reportCurrent()
	if current.path == nil then
		log("not in an interaction: no offset")
		return
	end
	local name = describe(current.path, current.nodeName)
	if editing ~= nil and editing.path == current.path and editing.nodeName == current.nodeName then
		log(name .. ": editing, live values from the config UI")
		return
	end
	local offset = lookup(current.path, current.nodeName)
	if offset == nil or isZero(offset) then
		log(name .. ": no offset")
	else
		log(string.format("%s: applying %.2f, %.2f, %.2f (forward, right, up)", name, offset.x, offset.y, offset.z))
	end
end

configui.onUpdate("head_adjust_begin", function()
	local trigger, node = getInteraction()
	if trigger == nil then
		configui.setLabel("head_adjust_target", "Not in an interaction")
		configui.setHidden("head_adjust_target", false)
		return
	end
	local path = getTriggerPath(trigger)
	local nodeName = getNodeName(node)
	-- Start from what applies here now
	local start = lookup(path, nodeName) or { x = 0, y = 0, z = 0 }
	editing = { path = path, nodeName = nodeName, offset = { x = start.x, y = start.y, z = start.z } }
	configui.setValue("head_adjust_offset", { x = start.x, y = start.y, z = start.z }, true)
	configui.setLabel("head_adjust_target", "Adjusting: " .. describe(path, nodeName))
	showEditor(true)
	log("Begin: " .. describe(path, nodeName) .. ": editing, live values from the config UI")
end)

configui.onUpdate("head_adjust_offset", function(value)
	if editing ~= nil and value ~= nil then
		editing.offset = { x = value.x, y = value.y, z = value.z }
	end
end)

configui.onUpdate("head_adjust_finish", function()
	if editing ~= nil then
		store(editing.path, editing.nodeName, editing.offset)
		configui.setLabel("head_adjust_target", "Saved: " .. describe(editing.path, editing.nodeName))
		log(string.format("Finish: %s: saved %.2f, %.2f, %.2f", describe(editing.path, editing.nodeName), editing.offset.x, editing.offset.y, editing.offset.z))
		editing = nil
		reportCurrent()
	end
	showEditor(false)
end)

local function updateCurrent(trigger, node)
	local triggerAddress = trigger ~= nil and trigger:get_address() or nil
	local nodeAddress = node ~= nil and node:get_address() or nil
	if triggerAddress ~= current.triggerAddress or nodeAddress ~= current.nodeAddress then
		current.triggerAddress = triggerAddress
		current.nodeAddress = nodeAddress
		current.path = trigger ~= nil and getTriggerPath(trigger) or nil
		current.nodeName = getNodeName(node)
		reportCurrent()
	end
end

-- Offset wanted now: the live editor value while in the interaction being edited, else the saved one.
local function getTarget()
	if current.path == nil then
		return nil
	end
	if editing ~= nil and editing.path == current.path and editing.nodeName == current.nodeName then
		return editing.offset, true
	end
	return lookup(current.path, current.nodeName), false
end

uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	local trigger, node = getInteraction()
	-- Outside interactions, once the offset has eased out and the change was reported, the tick
	-- stops here: one bool read (ActiveInteraction) and a few compares.
	if trigger == nil and current.triggerAddress == nil and not worldOffsetActive
		and applied.x == 0 and applied.y == 0 and applied.z == 0 then
		return
	end
	updateCurrent(trigger, node)
	local target, live = getTarget()
	target = target or ZERO

	if live then
		applied.x, applied.y, applied.z = target.x, target.y, target.z
	else
		local alpha = 1 - math.exp(-EASE_SPEED * math.min(delta or 0, MAX_EASE_STEP))
		applied.x = applied.x + (target.x - applied.x) * alpha
		applied.y = applied.y + (target.y - applied.y) * alpha
		applied.z = applied.z + (target.z - applied.z) * alpha
		if math.abs(applied.x) < 0.01 and math.abs(applied.y) < 0.01 and math.abs(applied.z) < 0.01 and isZero(target) then
			applied.x, applied.y, applied.z = 0, 0, 0
		end
	end

	if applied.x == 0 and applied.y == 0 and applied.z == 0 then
		worldOffsetActive = false
		return
	end
	local playerController = uevrUtils.get_player_controller()
	local viewYaw = playerController ~= nil and playerController.ViewWorldResultX or nil
	local lookYaw = playerController ~= nil and playerController.ViewLocalResultX or nil
	if type(viewYaw) ~= "number" or type(lookYaw) ~= "number" then
		worldOffsetActive = false
		return
	end
	local yaw = math.rad(viewYaw - lookYaw)
	local cy, sy = math.cos(yaw), math.sin(yaw)
	worldOffset.x = applied.x * cy - applied.y * sy
	worldOffset.y = applied.x * sy + applied.y * cy
	worldOffset.z = applied.z
	worldOffsetActive = true
end)

-- Before UEVR adds the headset pose, so the eye, the helmet placed at it and the controllers all move.
uevr.params.sdk.callbacks.on_early_calculate_stereo_view_offset(function(device, view_index, world_to_meters, position, rotation, is_double)
	if not worldOffsetActive then
		return
	end
	local offset = worldOffset
	position.x = position.x + offset.x
	position.y = position.y + offset.y
	position.z = position.z + offset.z
end)

uevrUtils.registerLevelChangeCallback(function()
	current.triggerAddress = nil
	current.nodeAddress = nil
	current.path = nil
	current.nodeName = nil
end)

loadSaved()
do
	local count = 0
	for _ in pairs(saved) do
		count = count + 1
	end
	-- Marks each script load (Reset Scripts) in the log, so older status lines can be told apart
	log("loaded, " .. count .. " saved interaction(s), rail nodes use only their own offsets")
end

return M
