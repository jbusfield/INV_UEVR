-- Locomotion: this game's part of input.lua's body yaw adapter (registered in main.lua). Body
-- orientation itself (the mode, the helmet's yaw limit, snap turn) comes from input.lua's settings;
-- this file adds what only this game needs:
--   Stick turning: the game turns with its yaw inject instead of the right stick whenever the inject
--     is not 0 (measured 2026-11-24: even ~0.01 stopped stick turning), so nothing is sent while the
--     stick turns. input.lua sends the turn once the stick is released.
--   View yaw follow (optional): the game view (aim, hover, the character mesh) follows the head
--     instead of the pawn once the head is the dead zone away from it, until it is back within half
--     of it. Eased, because the character mesh and its shadow face the game view, so an instant
--     switch at the dead zone would snap them. Only the game view moves, not the rendered world.
--   Walk along pawn: with view yaw follow, the left stick is turned so walking follows the pawn's
--     facing instead of the game view.
-- The settings are saved in the game's config file. Widget IDs are kept from the earlier version of
-- this file so saved values carry over.
--
-- Usage (main.lua): expandArray(locomotion.getConfigurationWidgets); locomotion.update in the
-- adapter's turn function; locomotion.getViewOffset as the adapter's getViewOffset.

local configui = require("libs/configui")

local M = {}

-- XInput's right stick dead zone: past it the player is turning with the stick.
local STICK_TURN_DEAD_ZONE = 8689
-- Longest time step (seconds) the view follow eases over, after a pause.
local MAX_FOLLOW_STEP = 0.1

local configWidgets = spliceableInlineArray{
	{
		widgetType = "checkbox",
		id = "view_yaw_follows_head",
		label = "View Yaw Follows Head While Walking",
		initialValue = false
	},
	-- Shown only while View Yaw Follows Head is on
	{ widgetType = "indent", width = 20 },
	{
		widgetType = "checkbox",
		id = "view_follow_walk_along_pawn",
		label = "Walk Along Pawn Facing",
		initialValue = false,
		isHidden = true
	},
	{
		widgetType = "slider_int",
		id = "view_follow_dead_zone",
		label = "Dead Zone (degrees, 0 = off)",
		range = {0, 44},
		initialValue = 0,
		isHidden = true
	},
	{
		widgetType = "slider_float",
		id = "view_follow_speed",
		label = "Follow Speed (higher is tighter)",
		range = {1, 30},
		initialValue = 8,
		isHidden = true
	},
	{ widgetType = "unindent", width = 20 },
}

local settings = {
	viewYawFollow = false,
	walkAlongPawn = false,
	deadZone = 0,
	followSpeed = 8,
}

local stickTurning = false
-- True between the first turn with a known head yaw and the end of walking.
local walking = false
-- The game view's yaw minus the pawn's facing (degrees), eased toward the head or back to 0.
local viewOffset = 0
local followActive = false
local lastUpdateTime = nil

function M.getConfigurationWidgets(options)
	return configui.applyOptionsToConfigWidgets(configWidgets, options)
end

-- The game view's yaw minus the pawn's facing (degrees).
function M.isWalkingStickTurn()
	return walking and stickTurning
end

function M.getViewOffset()
	return viewOffset
end

-- Called from the adapter's turn function. headYaw: the head's yaw from the pawn after this turn, or
-- nil when not known (walking ends). Returns the yaw (degrees) the view follow adds to this tick's
-- inject, or nil while the right stick turns (nothing may be sent).
function M.update(headYaw)
	if headYaw == nil then
		walking = false
		viewOffset = 0
		followActive = false
		lastUpdateTime = nil
		return 0
	end
	walking = true
	local now = os.clock()
	local delta = lastUpdateTime ~= nil and math.min(now - lastUpdateTime, MAX_FOLLOW_STEP) or 0
	lastUpdateTime = now
	if stickTurning then
		return nil
	end
	if not settings.viewYawFollow then
		followActive = false
	elseif followActive then
		followActive = math.abs(headYaw) >= settings.deadZone * 0.5
	else
		followActive = math.abs(headYaw) > settings.deadZone
	end
	local target = followActive and headYaw or 0
	local previous = viewOffset
	viewOffset = viewOffset + (target - viewOffset) * (1 - math.exp(-settings.followSpeed * delta))
	return viewOffset - previous
end

local function toStickValue(value)
	return math.floor(math.max(-32768, math.min(32767, value)) + 0.5)
end

-- Registered after input.lua's callback (main.lua requires input first), so with snap turn on the
-- right stick's X is already 0 here.
uevr.sdk.callbacks.on_xinput_get_state(function(retval, user_index, state)
	if user_index ~= 0 then return end
	local gamepad = state.Gamepad
	stickTurning = math.abs(gamepad.sThumbRX) > STICK_TURN_DEAD_ZONE
	-- The game walks relative to its view yaw. Turning the stick by the pawn's offset from the view
	-- (positive = to the right) walks along the pawn's facing instead.
	if settings.walkAlongPawn and walking and math.abs(viewOffset) > 0.01 then
		local x = gamepad.sThumbLX
		local y = gamepad.sThumbLY
		local radians = math.rad(-viewOffset)
		local cosine, sine = math.cos(radians), math.sin(radians)
		gamepad.sThumbLX = toStickValue(x * cosine + y * sine)
		gamepad.sThumbLY = toStickValue(y * cosine - x * sine)
	end
end)

-- The other view follow settings only matter while it is on
local function updateViewFollowWidgets()
	for _, id in ipairs({"view_follow_walk_along_pawn", "view_follow_dead_zone", "view_follow_speed"}) do
		configui.hideWidget(id, not settings.viewYawFollow)
	end
end

configui.onCreateOrUpdate("view_yaw_follows_head", function(value)
	settings.viewYawFollow = value == true
	updateViewFollowWidgets()
end)
configui.onCreateOrUpdate("view_follow_walk_along_pawn", function(value)
	settings.walkAlongPawn = value == true
end)
configui.onCreateOrUpdate("view_follow_dead_zone", function(value)
	settings.deadZone = math.max(0, tonumber(value) or 0)
end)
configui.onCreateOrUpdate("view_follow_speed", function(value)
	settings.followSpeed = math.max(1, tonumber(value) or 8)
	-- Created last: the visibility is set again once all the widgets exist
	updateViewFollowWidgets()
end)

return M
