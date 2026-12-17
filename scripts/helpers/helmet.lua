-- Helmet follow: while the game view does not follow the HMD (walking), the helmet is held to
-- the rendered eye, trailing its turns slightly.
--   Position: the helmet keeps the game's offset from the eye, turned with the helmet. Pitching
--   the head moves the eyes (they sit in front of and above the neck), and leaning moves them
--   too, so turning the helmet in place would let the eye drift toward its rim.
--   Yaw: the helmet turns toward where the head looks, up to a limit from the pawn's facing
--   (the game view yaw plus the offset main.lua sets). main.lua turns the pawn when the head
--   passes the limit.
--   Pitch: the helmet pitches with the head, in the world, so the game camera's pitch does not
--   move it.
--
-- The visible helmet is on the pawn's camera actor (pawn.PlayerCameraActor, a
-- PlayerCamera_BP_C): HelmetNew (shell, rewritten by the game every tick) and
-- Helmet_Mic_Parent_Rot (microphone, not rewritten), both attached to its PlayerCameraNew
-- camera. The pawn's own HelmetDeprecated parts are hidden. In each stereo pass, after the
-- game's tick and before drawing, each part is placed at the eye plus its game offset, turned
-- to the helmet's world facing.

local uevrUtils = require("libs/uevr_utils")
local input = require("libs/input")

local M = {}

-- Degrees the helmet may turn away from the pawn in yaw while input.lua's max angular deviation is off.
-- Otherwise the helmet uses that limit, where the pawn turns with the head.
local DEFAULT_YAW_LIMIT = 45
-- How quickly the helmet catches up with the head's turns; higher is tighter.
local FOLLOW_SPEED = 8
-- Degrees the helmet's yaw may trail the head's before it is pulled along (0 = no cap), so a
-- quick turn cannot look past the helmet's rim. Set from main.lua's Helmet settings.
local maxYawLag = 0
local PART_NAMES = { "HelmetNew", "Helmet_Mic_Parent_Rot" }

local api = uevr.api
local callbacks = uevr.params.sdk.callbacks

local function getYawLimit()
	local limit = input.getMaxAngularDeviation()
	return limit > 0 and limit or DEFAULT_YAW_LIMIT
end

local enabled = false
-- Pawn facing minus the game view yaw (degrees), set by main.lua. Nonzero while the game view's
-- yaw follows the head instead of the pawn.
local bodyYawOffset = 0
-- Game camera yaw before the head is added (degrees), set by main.lua each frame. nil until then.
local cameraYaw = nil
local targetYaw = 0
local yaw = 0
-- Helmet pitch in the world (degrees above the horizon), target and smoothed. nil until the
-- first frame after the helmet is enabled.
local targetHelmetPitch = nil
local helmetPitch = nil
-- Rendered position of each eye (views 0 and 1) before the view offset, from the stereo pass.
local eyePositions = {}
local viewForward = 0
local viewRight = 0
local viewUp = 0
-- Helmet parts of the current camera actor: component, base rotation and location (the game's,
-- relative to the camera), last written rotation and location.
local parts = nil
local partsActor = nil

local function normalizeAngle(angle)
	return (angle + 180) % 360 - 180
end

local function clamp(value, limit)
	return math.max(-limit, math.min(limit, value))
end

local function isSameRotation(a, b)
	return math.abs(a.Pitch - b.Pitch) < 0.01 and math.abs(a.Yaw - b.Yaw) < 0.01 and math.abs(a.Roll - b.Roll) < 0.01
end

local function isSameLocation(a, b)
	return math.abs(a.X - b.X) < 0.01 and math.abs(a.Y - b.Y) < 0.01 and math.abs(a.Z - b.Z) < 0.01
end

local function getParts()
	local pawn = api:get_local_pawn(0)
	local actor = pawn ~= nil and pawn.PlayerCameraActor or nil
	if actor == nil then
		return nil
	end
	local address = actor:get_address()
	if partsActor ~= address then
		partsActor = address
		parts = {}
		for _, name in ipairs(PART_NAMES) do
			local component = actor[name]
			if component ~= nil then
				parts[#parts + 1] = { component = component, stripLag = name == "HelmetNew" }
			end
		end
	end
	return parts
end

local function restore()
	if parts == nil then
		return
	end
	for _, part in ipairs(parts) do
		if part.base ~= nil and part.baseLocation ~= nil and UEVR_UObjectHook.exists(part.component) then
			local location = uevrUtils.vector(part.baseLocation.X, part.baseLocation.Y, part.baseLocation.Z)
			part.component:K2_SetRelativeLocationAndRotation(location, part.base, false, reusable_hit_result, false)
		end
		part.base = nil
		part.baseLocation = nil
		part.written = nil
		part.writtenLocation = nil
	end
end

-- worldPitch: helmet pitch in the world (degrees above the horizon). eye: rendered eye center.
-- The helmet's facing is built in world space: the parent camera's yaw plus the head yaw, about
-- the vertical, then worldPitch. Composing it in the camera's own frame instead turns the
-- helmet about the camera's up axis, which is tilted whenever the game camera is pitched.
local function apply(worldPitch, eye)
	local helmetParts = getParts()
	if helmetParts == nil or kismet_math_library == nil then
		return
	end
	-- The pawn's ComputeHelmetView writes HelmetNew each tick as (0, -90 + HelmetLocalResultX,
	-- HelmetLocalResultY) plus head bob and animation: ResultX/Y are the game's yaw/pitch lag of the
	-- helmet behind the view (pitch lands in roll because the mesh faces -90 in yaw). That lag is
	-- removed from the base, or it tilts the helmet against the head-driven pitch.
	local pawn = api:get_local_pawn(0)
	local lagYaw = pawn ~= nil and tonumber(pawn.HelmetLocalResultX) or 0
	local lagRoll = pawn ~= nil and tonumber(pawn.HelmetLocalResultY) or 0
	for _, part in ipairs(helmetParts) do
		local parent = UEVR_UObjectHook.exists(part.component) and part.component:GetAttachParent() or nil
		if parent ~= nil then
			-- The game's rotation and location for this frame, unless the game left the last ones
			-- this module wrote. Checked separately: the game may rewrite one and not the other.
			local current = part.component.RelativeRotation
			if part.base == nil or part.written == nil or not isSameRotation(current, part.written) then
				if part.stripLag then
					part.base = uevrUtils.rotator(current.Pitch, current.Yaw - lagYaw, current.Roll - lagRoll)
				else
					part.base = uevrUtils.rotator(current.Pitch, current.Yaw, current.Roll)
				end
			end
			local currentLocation = part.component.RelativeLocation
			if part.baseLocation == nil or part.writtenLocation == nil or not isSameLocation(currentLocation, part.writtenLocation) then
				part.baseLocation = { X = currentLocation.X, Y = currentLocation.Y, Z = currentLocation.Z }
			end

			local parentRotation = parent:K2_GetComponentRotation()
			local facing = uevrUtils.rotator(worldPitch, parentRotation.Yaw + bodyYawOffset + yaw, parentRotation.Roll, true)
			local offset = kismet_math_library:GreaterGreater_VectorRotator(uevrUtils.vector(part.baseLocation.X, part.baseLocation.Y, part.baseLocation.Z), facing)
			local location = uevrUtils.vector(eye.x + offset.X, eye.y + offset.Y, eye.z + offset.Z)
			part.component:K2_SetWorldLocationAndRotation(location, kismet_math_library:ComposeRotators(part.base, facing), false, reusable_hit_result, false)

			local written = part.component.RelativeRotation
			part.written = { Pitch = written.Pitch, Yaw = written.Yaw, Roll = written.Roll }
			local writtenLocation = part.component.RelativeLocation
			part.writtenLocation = { X = writtenLocation.X, Y = writtenLocation.Y, Z = writtenLocation.Z }
		end
	end
end

-- Called by the head aim code: true while the game renders through the pawn's own camera (also
-- while it blends that camera away from the player view) and head aim is not steering it.
function M.setEnabled(value)
	if enabled == value then
		return
	end
	enabled = value
	yaw = 0
	targetYaw = 0
	bodyYawOffset = 0
	helmetPitch = nil
	targetHelmetPitch = nil
	if not value then
		restore()
	end
end

function M.setMaxYawLag(value)
	maxYawLag = math.max(0, tonumber(value) or 0)
end

-- Called by main.lua each tick while walking: the pawn's facing minus the game view yaw.
function M.setBodyYawOffset(value)
	bodyYawOffset = value
end

-- Called by main.lua in every early stereo view with the game camera's yaw, before the head is
-- added. The helmet's yaw is measured from it: the helmet is attached to that camera, which
-- matches the game view yaw except while the game blends it (start of a climb down).
function M.setCameraYaw(value)
	cameraYaw = value
end

-- Called by main.lua when the pawn turned toward the head by delta degrees to align with it. The
-- helmet's yaw is smoothed relative to the pawn, so without this it would first turn with the
-- pawn, past where the head looks, and then ease back. Its yaw from the pawn shrinks by the same
-- amount instead, so it keeps facing where the head looks.
function M.onPawnAligned(delta)
	if enabled and delta ~= 0 then
		yaw = clamp(yaw - delta, getYawLimit())
	end
end

-- Microphone position adjustment (game units, forward/right/up). Every tick the game places the
-- camera actor's Helmet_Microphone at the pawn's MicrophoneX/Y/ZOffset (plus a small sway), so
-- the adjustment is added to those three fields.
local micForward = 0
local micRight = 0
local micUp = 0
local mic = nil
local micDirty = true

function M.setMicrophoneOffset(forward, right, up)
	micForward = forward
	micRight = right
	micUp = up
	micDirty = true
end

---@param state { pawn: any, x: number, y: number, z: number }
local function setMicrophoneLocation(state, forward, right, up)
	-- The microphone's frame is turned -90 degrees in yaw from the camera: its Y axis points
	-- forward and its -X axis points right.
	state.pawn.MicrophoneXOffset = state.x - right
	state.pawn.MicrophoneYOffset = state.y + forward
	state.pawn.MicrophoneZOffset = state.z + up
end

local function updateMicrophone()
	local pawn = api:get_local_pawn(0)
	if pawn == nil or pawn.MicrophoneXOffset == nil then
		return
	end
	local address = pawn:get_address()
	if mic == nil or mic.address ~= address then
		mic = { address = address, pawn = pawn, x = pawn.MicrophoneXOffset, y = pawn.MicrophoneYOffset, z = pawn.MicrophoneZOffset }
		micDirty = true
	end
	if micDirty then
		micDirty = false
		setMicrophoneLocation(mic, micForward, micRight, micUp)
	end
end

callbacks.on_pre_engine_tick(function(engine, delta)
	updateMicrophone()
	if enabled then
		local alpha = 1 - math.exp(-FOLLOW_SPEED * delta)
		yaw = yaw + (targetYaw - yaw) * alpha
		if helmetPitch ~= nil and targetHelmetPitch ~= nil then
			helmetPitch = helmetPitch + (targetHelmetPitch - helmetPitch) * alpha
		end
	end
end)

-- Moves the eye point relative to the HMD (game units, forward/right/up), to place the view
-- inside the helmet.
function M.setViewOffset(forward, right, up)
	viewForward = forward
	viewRight = right
	viewUp = up
end

local function applyViewOffset(position, rotation)
	if viewForward == 0 and viewRight == 0 and viewUp == 0 then
		return
	end
	local pitch = math.rad(rotation.x)
	local yaw = math.rad(rotation.y)
	local cp, sp, cy, sy = math.cos(pitch), math.sin(pitch), math.cos(yaw), math.sin(yaw)
	position.x = position.x + viewForward * cp * cy - viewRight * sy - viewUp * sp * cy
	position.y = position.y + viewForward * cp * sy + viewRight * cy - viewUp * sp * sy
	position.z = position.z + viewForward * sp + viewUp * cp
end

-- Runs after the game's tick has placed the helmet and before the frame is drawn.
callbacks.on_post_calculate_stereo_view_offset(function(device, view_index, world_to_meters, position, rotation, is_double)
	-- The eye before the view offset: the helmet holds its place relative to the HMD, and the
	-- view offset then moves the view inside it.
	eyePositions[view_index % 2] = { x = position.x, y = position.y, z = position.z }
	applyViewOffset(position, rotation)
	if not enabled then
		return
	end
	local playerController = api:get_player_controller(0)
	if playerController == nil or playerController.ViewWorldResultX == nil then
		return
	end
	local referenceYaw = cameraYaw or playerController.ViewWorldResultX
	targetYaw = clamp(normalizeAngle(rotation.y - referenceYaw - bodyYawOffset), getYawLimit())
	-- Cap the smoothing's lag here, against this frame's head yaw, so it holds within the frame.
	if maxYawLag > 0 then
		yaw = targetYaw + clamp(yaw - targetYaw, maxYawLag)
	end
	-- rotation.x is the rendered eye pitch in the world.
	targetHelmetPitch = normalizeAngle(rotation.x)
	if helmetPitch == nil then
		helmetPitch = targetHelmetPitch
	end
	-- Eye center: the average of both eyes cancels their separation. This runs for each eye, so
	-- the second pass of a frame places the helmet with both of this frame's eyes.
	local left, right = eyePositions[0], eyePositions[1]
	local eye = left
	if left ~= nil and right ~= nil then
		eye = { x = (left.x + right.x) * 0.5, y = (left.y + right.y) * 0.5, z = (left.z + right.z) * 0.5 }
	end
	if eye ~= nil then
		apply(helmetPitch, eye)
	end
end)

callbacks.on_script_reset(function()
	restore()
	if mic ~= nil and UEVR_UObjectHook.exists(mic.pawn) then
		setMicrophoneLocation(mic, 0, 0, 0)
	end
end)

return M
