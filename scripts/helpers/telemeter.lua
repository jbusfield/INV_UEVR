-- The Invincible: the telemeter, carried in the right hand and used by holding it to the eyes.
--
-- The pawn always holds the telemeter's actor in EquipmentTelemeter (EquipmentTelemeter_BP_C), equipped or not. Its
-- SkeletalMesh component (Eq_Telemeter_Rig) is the visible mesh; the pawn's Telemeter_01_A_SM is only a hidden shadow mesh.
--
-- Carrying: telemeter.toggleCarry() (main.lua's right shoulder grab) puts it in the right hand while nothing else is
-- equipped. telemeter.init(attachOptions) registers a grip update above main.lua's that puts it there, on the hand mesh
-- and socket main.lua's grip update returns.
--
-- Using: telemeter.updateAtEyes() reports when the hand carrying it reaches the eyes or leaves them, and main.lua then
-- taps DPad up, the game's telemeter button. While the game has it in use (IsTelemeterInUse) the zoom is on, UEVR's UI
-- moves to the eyepiece, and the telemeter's mesh, the hands and the reticule are hidden.

local uevrUtils = require("libs/uevr_utils")
local ui = require("libs/ui")
local reticule = require("libs/reticule")
local hands = require("libs/hands")
local controllers = require("libs/controllers")
local attachments = require("libs/attachments")
local configui = require("libs/configui")

local M = {}

-- The telemeter zooms by narrowing the game camera's field of view, which UEVR ignores unless its Match Game FOV
-- setting is on. That setting is on only while the telemeter is in use; afterwards the profile's own value returns.
local MATCH_GAME_FOV_SETTING = "VR_MatchGameFOV"
local profileMatchGameFov = uevrUtils.getUEVRParam_bool(MATCH_GAME_FOV_SETTING)

-- Eye box in cm from the headset along its forward, side and up axes, from the defaults of gestures.lua's eye zone
-- (face.eyeZone and the eye band between face.mouthEyesBoundary and face.eyesHeadBoundary). That zone only reports
-- while grip or trigger is pressed, and the carried telemeter needs neither.
local EYE_ZONE = {minForward = 0.0, maxForward = 15.0, maxSide = 14.0, minUp = -11.0, maxUp = 7.0}
-- The box grows by this much (cm) while the hand is in it, so a hand at its edge doesn't flicker in and out.
local EYE_ZONE_EXIT_SLACK = 4.0

-- true while toggleCarry has put the telemeter in the right hand.
local carried = false
-- true while the grip update has made the carried telemeter visible; the game hides it when it isn't in use.
local shown = false
-- true while the telemeter is in use (held up to the eyes): its mesh and the hands are hidden, and the zoom is on.
local zoomActive = false
-- true while the hand carrying the telemeter is at the eyes.
local atEyes = false

-- After use the game hides the telemeter when its EndAnim (the arms putting it away, PlayerTelemeterHide_Anim1) ends,
-- and the grip update could only show it again a moment later: a visible blink. With EndAnim set to None the game
-- skips that hide (tested live 2026-11-29), so it is cleared while the telemeter is carried and put back when it isn't.
-- The telemeter actor whose EndAnim is cleared, and its original EndAnim.
local endAnimTelemeter = nil
local savedEndAnim = nil

local function log(message)
	uevrUtils.print("[Telemeter] " .. message)
end

local function getTelemeter()
	return uevrUtils.getValid(pawn, {"EquipmentTelemeter"})
end

local function getTelemeterMesh()
	return uevrUtils.getValid(pawn, {"EquipmentTelemeter", "SkeletalMesh"})
end

local function isInUse()
	local telemeter = getTelemeter()
	return telemeter ~= nil and telemeter.IsTelemeterInUse == true
end

local function updateEndAnim(clear)
	local telemeter = getTelemeter()
	if endAnimTelemeter ~= nil and (not clear or telemeter == nil or telemeter:get_address() ~= endAnimTelemeter:get_address()) then
		if uevrUtils.getValid(endAnimTelemeter) ~= nil then
			endAnimTelemeter.EndAnim = savedEndAnim
		end
		endAnimTelemeter, savedEndAnim = nil, nil
	end
	if clear and endAnimTelemeter == nil and telemeter ~= nil and telemeter.EndAnim ~= nil then
		endAnimTelemeter, savedEndAnim = telemeter, telemeter.EndAnim
		telemeter.EndAnim = nil
	end
end

local function updateUI(active)
	if active then
		uevrUtils.setUEVRParam("UI_Distance", 0.559)
		uevrUtils.setUEVRParam("UI_Size", 1.169)
		uevrUtils.setUEVRParam("UI_X_Offset", 0.0)
		uevrUtils.setUEVRParam("UI_Y_Offset", -0.173)
		return
	end
	local pos = configui.getValue("uevr_ui_headLockedUIPosition")
	uevrUtils.setUEVRParam("UI_Distance", pos ~= nil and (pos.Z or pos.z) or 2.0)
	uevrUtils.setUEVRParam("UI_Size", configui.getValue("uevr_ui_headLockedUISize") or 2.0)
	uevrUtils.setUEVRParam("UI_X_Offset", pos ~= nil and (pos.X or pos.x) or 0.0)
	uevrUtils.setUEVRParam("UI_Y_Offset", pos ~= nil and (pos.Y or pos.y) or -0.3)
end

local function setZoom(value)
	if zoomActive == value then
		return
	end
	updateUI(value)
	zoomActive = value
	reticule.setHidden(value)
	uevrUtils.setUEVRParam(MATCH_GAME_FOV_SETTING, (value or profileMatchGameFov) and "true" or "false")
	-- Hide the mesh at once (the grip update keeps it so); after use, show it again only if it is the one carried in the hand.
	local telemeterMesh = getTelemeterMesh()
	if telemeterMesh ~= nil and (value or shown) then
		telemeterMesh:SetVisibility(not value)
	end
	log("zoom " .. (value and "on" or "off"))
end

local function dot(a, b)
	return a.X * b.X + a.Y * b.Y + a.Z * b.Z
end

local function isRightHandAtEyes(slack)
	local head = controllers.getControllerLocation(2)
	local hand = controllers.getControllerLocation(Handed.Right)
	local headForward = controllers.getControllerDirection(2)
	local headRight = controllers.getControllerRightVector(2)
	local headUp = controllers.getControllerUpVector(2)
	if head == nil or hand == nil or headForward == nil or headRight == nil or headUp == nil then
		return false
	end
	local offset = {X = hand.X - head.X, Y = hand.Y - head.Y, Z = hand.Z - head.Z}
	local forward = dot(offset, headForward)
	local side = math.abs(dot(offset, headRight))
	local up = dot(offset, headUp)
	return forward >= EYE_ZONE.minForward - slack and forward <= EYE_ZONE.maxForward + slack
		and side <= EYE_ZONE.maxSide + slack
		and up >= EYE_ZONE.minUp - slack and up <= EYE_ZONE.maxUp + slack
end

-- The telemeter is in the right hand while it is carried and nothing else is equipped (or it is the equipped item).
local function isInHand()
	if not carried then
		return false
	end
	local telemeter = getTelemeter()
	local equipped = uevrUtils.getValid(pawn, {"Current Equipment"})
	return telemeter ~= nil and (equipped == nil or equipped:get_address() == telemeter:get_address())
end

function M.setCarried(value)
	if carried == value then
		return
	end
	carried = value
	log(carried and "carried" or "put away")
end

function M.toggleCarry()
	M.setCarried(not carried)
end

-- Registers the grip update that puts the carried telemeter in the right hand, with the given attach options (main.lua's,
-- so it attaches the same way as the other equipment). Its priority is above main.lua's grip update, which then decides
-- the right hand only while the telemeter isn't in it; it returns no mesh, so it uses the hand mesh and socket main.lua's
-- returns. It also keeps the telemeter's EndAnim cleared while it is carried, shows it while it is in the hand (hidden
-- while in use), and hides it again once it isn't.
function M.init(attachOptions)
	attachments.registerOnGripUpdateCallback(function()
		updateEndAnim(carried)
		local telemeterMesh = getTelemeterMesh()
		local inHand = telemeterMesh ~= nil and isInHand()
		if shown and not inHand and telemeterMesh ~= nil then
			telemeterMesh:SetVisibility(false)
		end
		shown = inHand
		if not inHand or telemeterMesh == nil then
			return nil
		end
		telemeterMesh:SetVisibility(not zoomActive)
		return telemeterMesh, nil, nil, nil, nil, nil, attachOptions
	end, 10)
end

-- Called every input frame. Returns true when the game's telemeter button (DPad up) should be tapped: the hand carrying
-- the telemeter reached the eyes while it is not in use, or left them while it is.
function M.updateAtEyes()
	local value = isInHand() and isRightHandAtEyes(atEyes and EYE_ZONE_EXIT_SLACK or 0)
	if value == atEyes then
		return false
	end
	atEyes = value
	return value ~= isInUse()
end

-- true while the hand carrying the telemeter is at the eyes (as of the last updateAtEyes).
function M.isAtEyes()
	return atEyes
end

-- The new level's pawn has its own telemeter, which the game shows or hides itself, and whose EndAnim the grip update
-- clears again while it is carried.
uevrUtils.registerLevelChangeCallback(function(level)
	shown = false
	endAnimTelemeter, savedEndAnim = nil, nil
end)

ui.registerWidgetChangeCallback("Telemeter_BPWidget_C", function(active, widget)
	updateUI(active)
end)
ui.registerWidgetChangeCallback("TelebropeControlsWidget_C", function(active, widget)
	updateUI(active)
end)


-- hands.lua and ik.lua poll this every 200 ms; nil leaves the hands to the other callbacks (montage, ui).
hands.registerIsHiddenCallback(function()
	if zoomActive then
		return true, 10
	end
	return nil
end)

uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	setZoom(isInUse())
end)

uevr.params.sdk.callbacks.on_script_reset(function()
	setZoom(false)
	updateEndAnim(false)
	-- attachments detaches everything on reset; hide the telemeter this made visible.
	local telemeterMesh = shown and getTelemeterMesh() or nil
	if telemeterMesh ~= nil then
		telemeterMesh:SetVisibility(false)
	end
end)

return M
