-- Physical driving in the Rover (Device_Rover_01_A_BP_C): the rover's steering wheel is a libs/mechanisms Steering entry, set up in
-- the Mechanisms Dev Config ("Rover Steering Wheel", class Device_Rover_01_A_BP_C, type Steering). This is the game's side of it, the
-- libs/mechanisms game adapter's steering table (M.getSteeringFacts, put on the adapter by helpers/interaction), and the rest of driving
-- by hand: the triggers, the game's arms and roomscale in the seat. The game stays in charge of the driving; this only works its
-- controls.
--
-- How the rover is driven (measured 2026-11-30):
-- - The player stays the pawn while seated; the rover reports PlayerInRover, and ControlActive / EnableControl while it can be driven.
-- - RB is RoverThrottle and LB RoverBreak (brake, then reverse); the left stick's X turns. RT is the game's Interaction and LT its
--   radio.
-- - The stick only gives a direction: below about 0.3 it does nothing, and from there on the game's wheel (VehicleWheelYaw, -1 to 1,
--   negative to the right) eases to full lock (time constant about 0.35 s) and back to the middle once the stick is let go. So the
--   steering below holds the stick in the hands' direction, turns the game's easing down to next to none while a hand holds the wheel
--   and sets the game's wheel to the hands' angle each tick (setGameSteer). Pushing and letting go of the stick to hold an angle made
--   the wheel saw back and forth.
-- - The steering wheel is the RoverHub_steeringWheel bone of the rover's Mesh (Rover_Hub_Rig, DeviceRover_Hub_AnimBP). It turns about
--   its own Y axis, which points along the column away from the driver, and turns 52 degrees either way at full lock. So a hand twist
--   of 52 degrees is full lock, and hands put on hand spots on that bone turn with the wheel as the hands do.
--
-- Its entry's settings: Hand Spots On the Mesh (0:Mesh), saved under the accessory key RoverSteeringWheel, on the
-- RoverHub_steeringWheel socket so the hands turn with the wheel; Turn Moves Custom (steering.setSteer below), full lock 52 degrees,
-- deadzone 0 (CENTER_BAND below lets go of the stick near the middle); Pitch Moves None; Column Direction Socket Y Axis on
-- RoverHub_steeringWheel.
-- - Grip with a hand within reach of a hand spot to take hold; the hand holds on while its grip is held. One hand is enough, and the
--   other can join.
-- - The grips are the game's RB and LB, so with Physical Driving on they never drive while driving the rover, held on the wheel or
--   not. While a hand holds the wheel the triggers drive instead: right trigger throttle (RB), left trigger brake and reverse (LB).
--   The game's own RT and LT actions are not available meanwhile.
-- - Letting go lets the game's wheel come back to the middle, as the game does when the stick is let go.
--
-- Usage (main.lua): require it before helpers/interaction, whose game adapter takes M.getSteeringFacts();
-- expandArray(vehicle.getConfigurationWidgets) in the config.

local uevrUtils = require("libs/uevr_utils")
local configui = require("libs/configui")
local ui = require("libs/ui")

local M = {}

local ROVER_CLASS = "BlueprintGeneratedClass /Game/Blueprints/Devices/Rover/Device_Rover_01_A_BP.Device_Rover_01_A_BP_C"
local CENTER_BAND = 0.04 -- the hands this near the middle (1 is full lock) let go of the stick
local MAX_EASE_STEP = 0.9 -- the most of the way the game's wheel is taken to ease in one tick (a long frame)
local STICK_FULL = 32767
local GRIP_PRIORITY = 100 -- the wheel's grip claim in libs/grip (below helpers/interaction's 200)
-- The triggers become RB and LB after libs/grip hides the wheel's grips (grip.POST_INPUT_PRIORITY, -150), or it would clear them.
local THROTTLE_INPUT_PRIORITY = -200
local TRIGGER_THRESHOLD = 30 -- XInput's trigger threshold
local ROOMSCALE_PRIORITY = 10 -- over the widget and game state settings for roomscale (same level as main.lua's loading fade)

-- The config's Physical Driving, and the rover the player sits in while it is on (refreshed by updateArms below).
local physicalDriving = false
local seatedRover = nil

------------------- The rover -------------------
local function getRovers()
	local class = uevrUtils.getClassIfLoaded(ROVER_CLASS)
	if class == nil then return nil end
	return UEVR_UObjectHook.get_objects_by_class(class, false)
end

-- Seated in it and driving: not watching the map, not in the third person view.
local function isDriving(rover)
	return rover.PlayerInRover == true and rover.ControlActive == true and rover.EnableControl == true
		and rover.InspectingMap ~= true and rover["TPP Camera Active?"] ~= true
end

local function findDrivenRover()
	for _, rover in ipairs(getRovers() or {}) do
		if uevrUtils.getValid(rover) ~= nil and not rover.bActorIsBeingDestroyed and isDriving(rover) then return rover end
	end
	return nil
end

-- The rover the player sits in, driving or not (getting in and out, the map).
local function findSeatedRover()
	for _, rover in ipairs(getRovers() or {}) do
		if uevrUtils.getValid(rover) ~= nil and not rover.bActorIsBeingDestroyed and rover.PlayerInRover == true then return rover end
	end
	return nil
end

-- The hands config's "Get Hand From Custom Mesh" source: while driving, the game hides the pawn's hands and poses the rover's own
-- player body (PlayerControlSkeletalMesh, PlayerInRover_AnimBP) on the wheel, so its grip can be taken from there. Nothing otherwise.
uevrUtils.registerUEVRCallback("hands_config_custom_capture_mesh", function()
	local rover = findDrivenRover()
	if rover == nil then return nil end
	return uevrUtils.getValid(rover, {"PlayerControlSkeletalMesh"})
end)

------------------- Steering -------------------
-- The game's wheel, positive to the right (as Steering's turn).
local function getGameSteer(rover)
	return -(tonumber(rover.VehicleWheelYaw) or 0)
end

-- The stick's direction for the hands' steering (1 right, -1 left), or 0 (let go) near the middle.
local function getSteerDirection(steer)
	if steer > CENTER_BAND then return 1 end
	if steer < -CENTER_BAND then return -1 end
	return 0
end

-- The game's wheel easing (WheelYawRotationInertia) while a hand holds the wheel: next to none. Not 0: Unreal's interpolation goes
-- straight to its target at a speed of 0, which would turn the wheel to the stick's full lock.
local HELD_WHEEL_INERTIA = 0.0001
-- The game's own wheel easing (measured 2026-11-30), given back when the rover still has the held one (scripts reset while a hand held
-- the wheel).
local GAME_WHEEL_INERTIA = 2.5

-- Sets the game's wheel to the hands' steering. Measured 2026-11-30: each tick the game eases VehicleWheelYaw toward the stick's
-- direction (-1 for the stick right, 1 for left, 0 let go) by delta * WheelYawRotationInertia of the way (2.5 at about 88 fps: 2.9 %),
-- and carries on from a value written to it (0.5 written, stick let go: 0.486, 0.471, 0.459, ...; the wheel's bone turned with it).
-- While a hand holds the wheel that easing is next to none (HELD_WHEEL_INERTIA), and the value written is the one its step takes to
-- the hands' angle. With the game's own easing that value is about a degree off the hands' angle, and the rover's animation (updated on
-- its own thread) sometimes read it before the game's step: a one-frame jerk of the wheel (measured 2026-12-12).
local function setGameSteer(rover, steer, direction, delta)
	local inertia = tonumber(rover.WheelYawRotationInertia) or 0
	local step = math.max(0, math.min(MAX_EASE_STEP, (tonumber(delta) or 0) * inertia))
	local target, toward = -steer, -direction
	rover.VehicleWheelYaw = (target - step * toward) / (1 - step)
end

-- The rover whose wheel easing is turned down, and its own easing to give back.
---@type any
local easedRover = nil
local easedInertia = nil

local function restoreWheelInertia()
	if easedInertia ~= nil and uevrUtils.getValid(easedRover) ~= nil then easedRover.WheelYawRotationInertia = easedInertia end
	easedRover, easedInertia = nil, nil
end

local function holdWheelInertia(rover)
	if easedRover == rover then return end
	restoreWheelInertia()
	local inertia = tonumber(rover.WheelYawRotationInertia)
	if inertia == nil or inertia <= HELD_WHEEL_INERTIA then inertia = GAME_WHEEL_INERTIA end
	easedRover, easedInertia = rover, inertia
	rover.WheelYawRotationInertia = HELD_WHEEL_INERTIA
end

-- Set by steering.onInput each input frame a hand holds the wheel, for the triggers below (later in the same frame).
local wheelHeld = false

-- The rover Steering entry's game side (libs/mechanisms adapter.steering). The rover's own state (isDriving) is asked of each rover
-- near the camera and again while a hand holds the wheel.
local steering = {
	-- Seated in it and driving, with Physical Driving on.
	isAvailable = function(rover)
		return physicalDriving and uevrUtils.getValid(rover) ~= nil and not rover.bActorIsBeingDestroyed and isDriving(rover)
	end,
	-- No wheel in cutscenes or while paused.
	isAllowed = function()
		return physicalDriving and not uevrUtils.isInCutscene() and not uevrUtils.isGamePaused()
	end,
	gripPriority = GRIP_PRIORITY,
	-- A wheel no hand held starts from the game's (which may still be coming back to the middle).
	getSteer = getGameSteer,
	-- Every tick a hand holds it: turn is the hands' steering (the Custom input), -1 full left to 1 full right.
	setSteer = function(rover, turn, _, delta)
		if turn == nil then return end
		holdWheelInertia(rover)
		setGameSteer(rover, turn, getSteerDirection(turn), delta)
	end,
	-- Every input frame a hand holds it: the stick holds the hands' direction, so the player's own left stick doesn't steer meanwhile.
	onInput = function(_, state, turn)
		wheelHeld = true
		if turn ~= nil then state.Gamepad.sThumbLX = getSteerDirection(turn) * STICK_FULL end
	end,
}

function M.getSteeringFacts()
	return steering
end

-- With Physical Driving on, the grips (RB, LB) don't drive the rover; while a hand holds the wheel, the triggers drive (see the top of
-- this file). Once no hand holds it, the game gets its wheel easing back.
uevrUtils.registerOnPostInputGetStateCallback(function(retval, userIndex, state)
	if userIndex ~= 0 or state == nil or state.Gamepad == nil then return end
	local held = wheelHeld
	wheelHeld = false
	local rover = physicalDriving and not uevrUtils.isGamePaused() and uevrUtils.getValid(seatedRover) or nil
	if rover ~= nil and isDriving(rover) then
		uevrUtils.unpressButton(state, XINPUT_GAMEPAD_RIGHT_SHOULDER | XINPUT_GAMEPAD_LEFT_SHOULDER)
	end
	if not held then
		restoreWheelInertia()
		return
	end
	local gamepad = state.Gamepad
	local throttle = gamepad.bRightTrigger > TRIGGER_THRESHOLD
	local brake = gamepad.bLeftTrigger > TRIGGER_THRESHOLD
	gamepad.bRightTrigger, gamepad.bLeftTrigger = 0, 0
	if throttle then uevrUtils.pressButton(state, XINPUT_GAMEPAD_RIGHT_SHOULDER) end
	if brake then uevrUtils.pressButton(state, XINPUT_GAMEPAD_LEFT_SHOULDER) end
end, THROTTLE_INPUT_PRIORITY)

------------------- The game's arms in the rover -------------------
-- Seated in the rover, the player's body is the rover's PlayerControlSkeletalMesh (Ch_Player_01_D, PlayerInRover_AnimBP), whose arms
-- hold the wheel. With Physical Driving on the VR hands drive it, so those arms are hidden from the upper arms (LeftArm, RightArm) down:
-- the shoulders and the rest of the body stay. The whole time in the seat, so they don't come and go as the hands take hold and let go;
-- not in the third person view, where the whole body is seen. Checked on an interval, as the rover is got into and out of.
local ARM_BONES = {"LeftArm", "RightArm"}
local ARMS_CHECK_INTERVAL = 250 -- ms
local armBoneNames = nil
local hiddenArmsMesh = nil

local function setArmsHidden(mesh, hidden)
	if armBoneNames == nil then
		armBoneNames = {}
		for i, bone in ipairs(ARM_BONES) do armBoneNames[i] = uevrUtils.fname_from_string(bone) end
	end
	for _, name in ipairs(armBoneNames) do
		if hidden then
			if mesh:IsBoneHiddenByName(name) ~= true then mesh:HideBoneByName(name, 0) end
		else
			mesh:UnHideBoneByName(name)
		end
	end
end

local function restoreArms()
	local mesh = uevrUtils.getValid(hiddenArmsMesh)
	if mesh ~= nil then setArmsHidden(mesh, false) end
	hiddenArmsMesh = nil
end

------------------- Roomscale in the rover -------------------
-- Seated in the rover, UEVR's roomscale movement is off: leaning in the seat must not move the player. Getting out hands it back to
-- the ui settings, and libs/ui puts back the value it had before.
local roomscaleOff = false

-- Getting in puts the view back where the player sits, as UEVR's "Set Standing Origin" (which also sets the standing height) and
-- "Recenter View" buttons do: walking about before getting in leaves the standing origin and view offset away from the seat, which
-- roomscale no longer follows once it is off.
local seatPos, seatRot = nil, nil
local function resetSeatedView()
	local vr = uevr.params.vr
	if seatPos == nil then seatPos, seatRot = Vector3f.new(0, 0, 0), Quaternionf.new(0, 0, 0, 0) end
	vr.get_pose(vr.get_hmd_index(), seatPos, seatRot)
	vr.set_standing_origin(seatPos)
	uevrUtils.executeUEVRCallbacks("recenter_view")
end

local function updateRoomscale(seated)
	if seated == roomscaleOff then return end
	roomscaleOff = seated
	if seated then
		ui.setCustomState("roomscaleEnabled", false, ROOMSCALE_PRIORITY)
		resetSeatedView()
	else
		ui.setCustomState("roomscaleEnabled", nil)
	end
	ui.forceUpdate()
end

local function updateArms()
	local seated = findSeatedRover()
	updateRoomscale(seated ~= nil)
	local rover = physicalDriving and seated or nil
	seatedRover = rover
	local mesh = nil
	if rover ~= nil and rover["TPP Camera Active?"] ~= true then mesh = uevrUtils.getValid(rover, {"PlayerControlSkeletalMesh"}) end
	local hidden = uevrUtils.getValid(hiddenArmsMesh)
	if hiddenArmsMesh ~= nil and (hidden == nil or mesh == nil or hidden:get_address() ~= mesh:get_address()) then restoreArms() end
	if mesh ~= nil then
		setArmsHidden(mesh, true)
		hiddenArmsMesh = mesh
	end
end

uevrUtils.setInterval(ARMS_CHECK_INTERVAL, updateArms)
-- The arms and roomscale come back before the scripts reload (the reloaded scripts don't know they were changed, and libs/ui would
-- take roomscale off as the player's own setting).
uevr.params.sdk.callbacks.on_script_reset(function()
	restoreArms()
	updateRoomscale(false)
end)
-- The level's rover (and its body) go with the level.
uevrUtils.registerLevelChangeCallback(function()
	hiddenArmsMesh = nil
	seatedRover = nil
end)

------------------- Config -------------------
local configWidgets = spliceableInlineArray{
	{
		widgetType = "checkbox",
		id = "physical_driving",
		label = "Physical Driving (grip the steering wheel, triggers drive)",
		initialValue = true
	},
}

function M.getConfigurationWidgets(options)
	return configui.applyOptionsToConfigWidgets(configWidgets, options)
end

configui.onCreateOrUpdate("physical_driving", function(value)
	physicalDriving = value == true
	updateArms()
end)

return M
