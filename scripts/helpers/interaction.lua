-- Physical interactions for The Invincible.
--
-- Usage (main.lua): local interaction = require('helpers/interaction') before mechanisms.init(); expandArray(
-- interaction.getConfigurationWidgets) in the config.

local uevrUtils = require('libs/uevr_utils')
local configui = require('libs/configui')
local mechanisms = require('libs/mechanisms')
local hands = require('libs/hands')
local ik = require('libs/ik')
local plugin = require('libs/core/plugin')
local mathLib = require('libs/core/math_lib')
local ui = require('libs/ui')
local presets = require('libs/mechanisms/presets')
local vehicle = require('helpers/vehicle')

local M = {}

------------------- Physical ladder -------------------
-- The ladders are libs/mechanisms' Ladder type, as in Hogwarts Legacy and Silent Hill f: a mechanism of type Ladder made in the
-- Mechanisms Dev Config (stand at a ladder showing its interaction icon and press Add Mechanism Here; Button: Right Trigger, the
-- game's interact), with hand spots placed on a rung in the accessory editor. Getting on: while the game shows the ladder's icon,
-- a hand reaching its hand spot (or gripping there, with Engage With Grip) presses the right trigger for the player. Climbing: on the
-- ladder a grip on the rungs takes hold (the hand is put on its hand spot, moved by whole rungs to the rung it took), and pulling
-- down climbs (pushing up, on a ladder going down). This module is the game adapter: which ladder the game offers or the player is
-- on, and the ladder facts the library needs. Getting off stays with the game, and the stick still climbs.
--
-- How the game's ladders work (measured live on RailLadderCommand_Trigger / RailLadderDownCommand_Trigger in the command
-- transporter, 2026-12-01):
-- - The game offers a ladder while its interaction icon shows: then its interaction point (TriggerInteractionPoint_SceneComponent)
--   is in InteractionPointState 2 (revealed, IsRevealed? on); every other rail trigger around, the one at the top too, was at 0.
-- - A ladder is a rail interaction (Trigger_RailAnimProto_BP_C, the class of every rail section): getting on makes it the pawn's
--   CurrentInteractionTrigger with ActiveInteraction on. Its InteractionAnim is in /Characters/Player/Animations/Interactions/
--   Controlled/Ladder/ (PlayerLadder_B_Up_Start_Anim for a ladder going up, PlayerLadder_B_Down_Start_Anim for one going down),
--   which tells a ladder from the other rails.
-- - The climb is a chain of rail camera nodes, each step a canned animation 170 to 230 cm long (PlayerLadder_B_Up_170_Fwd,
--   _Up_230_Fwd, _Up_230_Exit), started by holding the stick up for 1 s (InputCondition 8, InputConditionMinHoldTime 1.0). The game
--   rests at a node between steps (the trigger's CurrentCameraNode, once its Blending Timer reaches Blending Time).
-- - The pawn's actor does not move during the climb (1170 cm high until the game puts it at the top at the end): the steps are
--   animation and camera only. So the range the game rests in is the pawn's height alone, and every pull goes past its ends: the
--   library's climb then pushes the stick that way until the game starts its step (isDismounting), as it does to get off a ladder.
-- - The trigger stands on the ladder's floor (up) or the floor above (down), facing the ladder. HandDir_IKTarget is 37 cm in front
--   of either trigger, on the same plane, so that is the rung plane (it is 4 cm to the trigger's left, but the ladder is centred on
--   the trigger: hands holding the rails were at 31 cm left and 37 to 40 cm right of HandDir_IKTarget); Exit is 230 cm above the up
--   trigger and below the down one, the floor-to-floor height of the ladder.
-- - The rungs are part of the shaft's mesh (Transporter_Lift_02_A) and have no collision, so their spacing could not be measured.
--   RUNG_PITCH is a typical ladder's: if a hand put on its hand spot lands between rungs, this is the value to correct.
local LADDER_ANIM_PATH = "/Interactions/Controlled/Ladder/"
local LADDER_HEIGHT = 230 -- cm, floor to floor (the triggers' Exit)
-- cm the ladder goes on above the upper floor: near the top rest the hands held its rails 265 to 299 cm above its foot (2026-12-01),
-- and the library takes hold only up to 40 cm over the top rung.
local LADDER_ABOVE_FLOOR = 90
local RUNG_PITCH = 30 -- cm, not measured (see above)
-- Above the steering wheel's claim (helpers/vehicle, 100): the two never claim at the same time, but a ladder grip must not go to
-- the game.
local GRIP_PRIORITY = 200
local SCENE_COMPONENT_CLASS = "Class /Script/Engine.SceneComponent"

local ladderEnabled = true
-- Trigger address -> 1 for a ladder going up, -1 for one going down, false for any other rail (worked out once per trigger).
local ladderDirections = {}
-- Trigger address -> its ladder frame (getLadderFrame).
local ladderFrames = {}

-- 1 or -1 for a ladder's rail trigger, nil for any other.
local function getLadderDirection(trigger)
	local address = trigger:get_address()
	local direction = ladderDirections[address]
	if direction == nil then
		direction = false
		local anim = uevrUtils.getValid(trigger, {"InteractionAnim"})
		local name = anim ~= nil and anim:get_full_name() or nil
		if name ~= nil and string.find(name, LADDER_ANIM_PATH, 1, true) ~= nil then
			direction = string.find(name, "_Down_", 1, true) ~= nil and -1 or 1
		end
		ladderDirections[address] = direction
	end
	return direction or nil
end

-- The ladder the player is on, or nil (and nil while Physical Ladders is off).
local function getCurrentLadder()
	if not ladderEnabled then return nil end
	local player = uevrUtils.getValid(pawn)
	if player == nil or player.ActiveInteraction ~= true then return nil end
	local trigger = uevrUtils.getValid(player, {"CurrentInteractionTrigger"})
	if trigger == nil or trigger.Rails ~= true or getLadderDirection(trigger) == nil then return nil end
	return trigger
end

-- The interaction point state while the game shows the icon (see above).
local INTERACTION_POINT_OFFERED = 2

-- The game offers this ladder: its icon shows and the player isn't on a ladder or any other interaction.
local function isLadderOffered(actor)
	if not ladderEnabled or actor == nil or getLadderDirection(actor) == nil then return false end
	local player = uevrUtils.getValid(pawn)
	if player == nil or player.ActiveInteraction == true then return false end
	local point = uevrUtils.getValid(actor, {"TriggerInteractionPoint_SceneComponent"})
	return point ~= nil and point.InteractionPointState == INTERACTION_POINT_OFFERED
end

local function isClimbing(actor)
	local ladder = getCurrentLadder()
	return ladder ~= nil and actor ~= nil and ladder:get_address() == actor:get_address()
end

------------------- Offered and busy -------------------
-- What the game is doing with a thing, for libs/mechanisms (its adapter's isOffered and isBusy), for anything with a trigger
-- interaction point: an interaction trigger (e.g. the rover's door button, Trigger_RoverLeft_01_A_BP_C) or another actor with one
-- (the rover itself, Device_Rover_01_A_BP_C). As for a ladder (see above), the game offers it while its point's icon shows
-- (InteractionPointState 2) and the player is in no interaction, and is working it while it is the pawn's CurrentInteractionTrigger.
-- Rail triggers share a class. A non-ladder rail can use a different saved mechanism,
-- but must never activate the class-wide Ladder stages.
local function readRails(actor)
	return actor.Rails
end

-- A rail section. An actor that isn't an interaction trigger (the rover) has no Rails: read safely.
local function isRailSection(actor)
	local ok, rails = pcall(readRails, actor)
	return ok and rails == true
end

local function isTriggerOffered(actor)
	local player = uevrUtils.getValid(pawn)
	if player == nil or player.ActiveInteraction == true then return false end
	local point = uevrUtils.getValid(actor, {"TriggerInteractionPoint_SceneComponent"})
	return point ~= nil and point.InteractionPointState == INTERACTION_POINT_OFFERED
end

-- The game is working it while it is the pawn's interaction (the game's interaction system: ladders, levers, rail props). Not
-- everything uses that system: getting into the rover (its door button, Trigger_RoverLeft_01_A_BP_C) is the rover's own animation,
-- on its own body mesh and animation blueprint, with the pawn's ActiveInteraction off throughout and nothing game-wide marking its
-- end (measured 2026-12-02). A mechanism for such a thing never sees it busy, so it lets go with Release: After a set time.
-- The interaction is the thing's own (isOwnInteraction): a trigger attached to it, or held by one of its own trigger properties (as
-- the command transporter's levers hold theirs). Set below, with the start triggers.
local isOwnInteraction = nil

local function isTriggerBusy(actor)
	local player = uevrUtils.getValid(pawn)
	if player == nil or player.ActiveInteraction ~= true then return false end
	local trigger = uevrUtils.getValid(player, {"CurrentInteractionTrigger"})
	if trigger == nil then return false end
	if trigger:get_address() == actor:get_address() then return true end
	return isOwnInteraction ~= nil and isOwnInteraction(actor, trigger)
end

local function usesLadderMechanism(actor)
	local mechanism = mechanisms.getMechanismForActor(actor)
	return mechanism ~= nil and mechanism:getType() == "ladder"
end

local function isActorOffered(actor)
	if actor == nil then return false end
	if not isRailSection(actor) then return isTriggerOffered(actor) end
	if getLadderDirection(actor) ~= nil then return isLadderOffered(actor) end
	return isTriggerOffered(actor) and not usesLadderMechanism(actor)
end

local railPropPull = nil

local function isActorBusy(actor)
	if actor == nil then return false end
	if railPropPull ~= nil and railPropPull.actorAddress == actor:get_address() then return true end
	if not isRailSection(actor) then return isTriggerBusy(actor) end
	if getLadderDirection(actor) ~= nil then return isClimbing(actor) end
	return isTriggerBusy(actor) and not usesLadderMechanism(actor)
end

-- The adapter's startInteraction (a mechanism with System Toggle Start Interaction), called once as a hand engages, wherever the
-- player looks.
-- It starts the thing's interaction trigger with OnInteractionInputFromInterPoint, the event its interaction point raises on the
-- player's interact (it starts it without the icon showing: the quest lever, 2026-12-01, and the rover's door button, 2026-12-02).
-- That event comes after the game's own checks, so the ones it would make are made here: nothing while the player is in an
-- interaction or while its trigger isn't active. The trigger is the thing itself when it is one, else an active trigger attached
-- to it, else an active trigger held by one of its own properties (getOwnTrigger).
local TRIGGER_CLASS = "BlueprintGeneratedClass /Game/Blueprints/Interactions/TriggerInteraction_BP.TriggerInteraction_BP_C"

-- A thing's own trigger properties, learned by its class: the names of its object properties seen holding a trigger. The command
-- transporter's Switch_05 levers keep their down and up interactions (TriggerInteraction_AnimActor_BP_C, a TriggerInteraction_BP_C)
-- in SwitchDownInteraction and SwitchUpInteraction, attached not to the lever but to another actor (PowerShieldSwitch_1; read live
-- 2026-12-05); one active at a time, and both emptied once a one-time lever is pulled. So a class none of whose things has held a
-- trigger yet (a pulled lever's) is looked at again the next time; one that has keeps its names until a level change (a class's
-- address can be reused). Only asked when no trigger is attached to the thing.
local ownTriggerNames = {}
local function getOwnTrigger(actor, triggerClass)
	local class = actor:get_class()
	local key = class:get_address()
	local names = ownTriggerNames[key]
	if names == nil then
		names = {}
		local current = class
		while current ~= nil do
			local property = current:get_child_properties()
			while property ~= nil do
				if property:get_class():get_name() == "ObjectProperty" then
					local name = property:get_fname():to_string()
					local ok, value = pcall(function() return actor[name] end)
					if ok and uevrUtils.getValid(value) ~= nil and value:is_a(triggerClass) then names[#names + 1] = name end
				end
				property = property:get_next()
			end
			current = current:get_super_struct()
		end
		if #names > 0 then ownTriggerNames[key] = names end
	end
	for _, name in ipairs(names) do
		local trigger = uevrUtils.getValid(actor, {name})
		if trigger ~= nil and not trigger.bActorIsBeingDestroyed and trigger.IsActive == true then return trigger end
	end
	return nil
end
uevrUtils.registerLevelChangeCallback(function() ownTriggerNames = {} end)

-- A trigger attached to another actor standing at the thing's own pivot is the thing's too: a quest can pin a thing's interaction to
-- a plain actor placed at it. The Condor's shield lever (Switch_AnimActor_1, a Switch_05_AnimActor_BP_C, CShipEscapePreps_Quest) has
-- empty SwitchDownInteraction and SwitchUpInteraction; its trigger Interact_Shieldleaver_BP_UP is attached to pivot_switch_shield, an
-- Actor at exactly the lever's location (read live 2026-12-16). A pulled lever's leftover triggers nearby don't stand on its pivot.
local PIVOT_MATCH_DISTANCE = 5 -- cm
local function isAtPivot(other, actor)
	local a, b = other:K2_GetActorLocation(), actor:K2_GetActorLocation()
	local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
	return dx * dx + dy * dy + dz * dz <= PIVOT_MATCH_DISTANCE * PIVOT_MATCH_DISTANCE
end

-- The trigger is attached to the thing or to an actor at its pivot, or held by one of its own trigger properties already learned
-- (getOwnTrigger learns them as Start Interaction looks for its trigger; nothing is searched here, as this is asked on every tick
-- while a mechanism waits for the game to finish).
isOwnInteraction = function(actor, trigger)
	local parent = trigger:GetAttachParentActor()
	if parent ~= nil and (parent:get_address() == actor:get_address() or isAtPivot(parent, actor)) then return true end
	for _, name in ipairs(ownTriggerNames[actor:get_class():get_address()] or {}) do
		local held = uevrUtils.getValid(actor, {name})
		if held ~= nil and held:get_address() == trigger:get_address() then return true end
	end
	return false
end

local function getStartTrigger(actor)
	local class = uevrUtils.getClassIfLoaded(TRIGGER_CLASS)
	if class == nil then return nil end
	if actor:is_a(class) then return actor.IsActive == true and actor or nil end
	local address = actor:get_address()
	for _, trigger in ipairs(UEVR_UObjectHook.get_objects_by_class(class, false) or {}) do
		if uevrUtils.getValid(trigger) ~= nil and not trigger.bActorIsBeingDestroyed and trigger.IsActive == true then
			local parent = trigger:GetAttachParentActor()
			if parent ~= nil and (parent:get_address() == address or isAtPivot(parent, actor)) then return trigger end
		end
	end
	return getOwnTrigger(actor, class)
end

-- A thing with no trigger of its own: the active interaction trigger nearest it, whoever holds it. Quests often keep a thing's
-- trigger on the quest, placed near the thing but neither attached to it nor held by it: the Condor hold's elevator button
-- (ButtonElevator, a QuestActorBase_C whose only point is a look-at point nothing listens to; its OnInteractEvent did nothing) has
-- its panel interactions on the quest CShipHold_Quest_C (ElevatorPanelWithoutCard_InteractionTrigger and others, read live
-- 2026-12-14). So it is the active trigger whose interaction point is nearest location (where the hand pressed, else the thing),
-- within that trigger's own InteractionVisibilityDistance (400 cm there; NEARBY_TRIGGER_RANGE when it has none). Only active ones,
-- as the game offers only those; the quest sets IsActive, not where the player looks (TakeKey_Interaction was active 8 m away,
-- unseen). Started as the thing's own (OnInteractionInputFromInterPoint), so it needs no look and no icon. Never a ladder's trigger:
-- ladders are the Ladder mechanism's.
local NEARBY_TRIGGER_RANGE = 400 -- cm

local function readVisibilityDistance(trigger)
	return tonumber(trigger.InteractionVisibilityDistance)
end

local function getNearbyTrigger(actor, location)
	local class = uevrUtils.getClassIfLoaded(TRIGGER_CLASS)
	if class == nil then return nil end
	location = location or actor:K2_GetActorLocation()
	local best, bestDistance = nil, nil
	for _, trigger in ipairs(UEVR_UObjectHook.get_objects_by_class(class, false) or {}) do
		if uevrUtils.getValid(trigger) ~= nil and not trigger.bActorIsBeingDestroyed and trigger.IsActive == true and not getLadderDirection(trigger) then
			local point = uevrUtils.getValid(trigger, {"TriggerInteractionPoint_SceneComponent"})
			if point ~= nil then
				local ok, range = pcall(readVisibilityDistance, trigger)
				if not ok or range == nil or range <= 0 then range = NEARBY_TRIGGER_RANGE end
				local at = point:K2_GetComponentLocation()
				local dx, dy, dz = at.X - location.X, at.Y - location.Y, at.Z - location.Z
				local distance = dx * dx + dy * dy + dz * dz
				if distance <= range * range and (bestDistance == nil or distance < bestDistance) then best, bestDistance = trigger, distance end
			end
		end
	end
	return best
end

-- location (optional): where the hand pressed, for a thing with no trigger of its own (getNearbyTrigger).
local function startActorInteraction(actor, location)
	actor = uevrUtils.getValid(actor)
	if actor == nil or actor.bActorIsBeingDestroyed then return false end
	local player = uevrUtils.getValid(pawn)
	if player == nil or player.ActiveInteraction == true then return false end
	local trigger = getStartTrigger(actor)
	-- A trigger itself that is inactive starts nothing: never another one near it.
	if trigger == nil then
		local class = uevrUtils.getClassIfLoaded(TRIGGER_CLASS)
		if class == nil or actor:is_a(class) then return false end
		trigger = getNearbyTrigger(actor, location)
	end
	if trigger == nil then return false end
	trigger:OnInteractionInputFromInterPoint()
	return true
end

-- Start Interaction (a System Toggle choice of libs/mechanisms' Switch and PushButton, below): the thing's interaction can be started
-- now (an active trigger of its own, and the player in no interaction). Not a nearby one (getNearbyTrigger): a one-time lever already
-- pulled would count as available while any other trigger near it is active, and its throw would start that one.
local function canStartInteraction(actor)
	actor = uevrUtils.getValid(actor)
	if actor == nil or actor.bActorIsBeingDestroyed then return false end
	local player = uevrUtils.getValid(pawn)
	return player ~= nil and player.ActiveInteraction ~= true and getStartTrigger(actor) ~= nil
end
------------------- End offered and busy -------------------

-- cm from a down trigger's Exit to the up trigger of the same ladder: 7.6 on the command transporter's (2026-12-01).
local LADDER_PAIR_DISTANCE = 30
-- Down trigger address -> the up trigger of its ladder, or false when none was found (looked for once per trigger).
local ladderPairs = {}

-- The up trigger of a down trigger's ladder: the up ladder trigger standing at the down trigger's Exit, or nil.
local function getPairedUpTrigger(trigger)
	local address = trigger:get_address()
	local paired = ladderPairs[address]
	if paired == nil then
		paired = false
		local exit = uevrUtils.getValid(trigger, {"Exit"})
		if exit ~= nil then
			local at, best = exit:K2_GetComponentLocation(), LADDER_PAIR_DISTANCE * LADDER_PAIR_DISTANCE
			for _, other in ipairs(UEVR_UObjectHook.get_objects_by_class(trigger:get_class(), false) or {}) do
				if uevrUtils.getValid(other) ~= nil and getLadderDirection(other) == 1 then
					local l = other:K2_GetActorLocation()
					local d = (l.X - at.X) ^ 2 + (l.Y - at.Y) ^ 2 + (l.Z - at.Z) ^ 2
					if d < best then paired, best = other, d end
				end
			end
		end
		ladderPairs[address] = paired
	end
	return paired and uevrUtils.getValid(paired) or nil
end

-- The ladder's frame: a scene component at the foot of the rung plane, on the rungs' centre line, facing the ladder from the side
-- the player climbs on (forward into the ladder). It is the up trigger's for both triggers of a ladder: the two don't stand quite
-- in line (the command transporter's down trigger is 2.2 cm to the side and 1.2 cm nearer the player, 2026-12-01), so a frame
-- of the down trigger's own would put the hands off the hand spots placed going up. A down trigger with no up trigger found
-- falls back to its own, turned to face the ladder (its components face the other way) and LADDER_HEIGHT lower. Moved to the
-- trigger each time it is asked, in case the transporter has moved.
local function getLadderFrame(trigger)
	local direction = getLadderDirection(trigger)
	if direction == nil then return nil end
	local base = direction == -1 and getPairedUpTrigger(trigger) or nil
	if base ~= nil then direction = 1 else base = trigger end
	local plane = uevrUtils.getValid(base, {"HandDir_IKTarget"})
	if plane == nil then return nil end
	local address = trigger:get_address()
	local frame = uevrUtils.getValid(ladderFrames[address])
	if frame == nil then
		frame = uevrUtils.getValid(uevrUtils.create_component_of_class(SCENE_COMPONENT_CLASS))
		if frame == nil then return nil end
		ladderFrames[address] = frame
	end
	-- On the trigger's centre line, as far in front of it as the rung plane (see above).
	local origin, at, forward = base:K2_GetActorLocation(), plane:K2_GetComponentLocation(), base:GetActorForwardVector()
	local along = (at.X - origin.X) * forward.X + (at.Y - origin.Y) * forward.Y
	local bottom = origin.Z - (direction == 1 and 0 or LADDER_HEIGHT)
	local yaw = base:K2_GetActorRotation().Yaw + (direction == 1 and 0 or 180)
	frame:K2_SetWorldLocationAndRotation(uevrUtils.vector(origin.X + forward.X * along, origin.Y + forward.Y * along, bottom),
		uevrUtils.rotator(0, yaw, 0), false, reusable_hit_result, true)
	return frame
end

-- The game rests at a node between its steps.
local function isResting(trigger)
	if uevrUtils.getValid(trigger, {"CurrentCameraNode"}) == nil then return false end
	local timer, time = tonumber(trigger["Blending Timer"]), tonumber(trigger["Blending Time"])
	return timer ~= nil and time ~= nil and timer >= time
end

-- The game adapter's ladder table (libs/mechanisms' Ladder type).
local ladderFacts = {
	gripPriority = GRIP_PRIORITY,
	isIdle = isResting,
	-- A step has started: the stick push for it ends.
	isDismounting = function(actor) return not isResting(actor) end,
	-- The pawn doesn't move on the ladder (see above), so the range is its height alone.
	getRange = function()
		local player = uevrUtils.getValid(pawn)
		if player == nil then return nil end
		local z = player:K2_GetActorLocation().Z
		return z, z
	end,
	-- Evenly spaced from RUNG_PITCH above the floor up past the floor above (LADDER_ABOVE_FLOOR).
	getRungs = function(actor)
		local frame = getLadderFrame(actor)
		if frame == nil then return nil end
		local count = math.floor((LADDER_HEIGHT + LADDER_ABOVE_FLOOR) / RUNG_PITCH)
		return count, frame:K2_GetComponentLocation().Z + count * RUNG_PITCH, RUNG_PITCH
	end,
	-- The frame faces into the ladder, so the rungs face along its x and the player is on its - side.
	getFrame = function(actor) return getLadderFrame(actor), "x", -1 end,
}

-- Not while the hands are being rebuilt: an attach then would be lost (as in Hogwarts Legacy's adapter).
local function areHandsReady(hand)
	local handsType = configui.getValue("hands_type") or 1
	if handsType == 1 and #hands.getHandComponentsForHand(hand) == 0 then return false end
	if handsType == 2 and not ik.exists() then return false end
	return true
end

-- For the config UI's Find With: Nearby. Everything the player can interact with shows an interaction point: a component derived
-- from InteractionPoint_SceneComponent_C (trigger, look-at, rail prop, rail camera, detector and map points). Not all of their
-- actors are interaction triggers (in the rover, 2026-12-02: the rover Device_Rover_01_A_BP_C and its Trigger_RoverLeft_01_A_BP_C
-- button have trigger points; its radio, a QuestActorBase_C, and its ProbeBrain_AnimActor_C have look-at points), so they are
-- found by their points. Each actor once, at the distance of its nearest point. A point with no actor (a Blueprint's template) is
-- left out.
-- Cost (profiled in the rover, 2026-12-02): get_objects_by_class lists every point loaded, 1390 (templates and other levels'
-- included), in about 10 ms, and reading every point's location took about 31 ms more, so a search of them all took 44 ms each
-- half second. So the points that have an actor are kept between searches (with their actors, looked up once each) and each search
-- reads only those; the list is made again every POINT_LIST_REFRESH seconds while Nearby searches (for things streamed in), and on
-- a level change.
local INTERACTION_POINT_CLASS = "BlueprintGeneratedClass /Game/Blueprints/UI_Manager/Blueprints/InteractionPoint_SceneComponent.InteractionPoint_SceneComponent_C"
local POINT_LIST_REFRESH = 5 -- seconds

-- points: {point, owner} for each point with an actor; owners: point address -> its actor, or false for none (kept across lists,
-- so a point is looked up once); listedAt: os.time() of the list, nil for none yet.
local pointCache = {points = {}, owners = {}, listedAt = nil}

-- Each stage is its own function so the profiler (below) times it on its own.
local function getPointClass()
	return uevrUtils.getClassIfLoaded(INTERACTION_POINT_CLASS)
end

local function getPoints(class)
	return UEVR_UObjectHook.get_objects_by_class(class, false) or {}
end

local function getPointOwner(point)
	local owner = uevrUtils.getValid(point:GetOwner())
	if owner == nil or owner.bActorIsBeingDestroyed then return nil end
	return owner
end

-- Lists the points that have an actor again.
local function refreshPointList()
	local class = getPointClass()
	if class == nil then return end
	local points, owners = {}, {}
	for _, point in ipairs(getPoints(class)) do
		local address = point:get_address()
		local owner = pointCache.owners[address]
		if owner == nil then
			-- A point being torn down can throw when read.
			local ok, found = pcall(getPointOwner, point)
			owner = ok and found or false
		end
		owners[address] = owner
		if owner then points[#points + 1] = {point = point, owner = owner} end
	end
	pointCache.points, pointCache.owners, pointCache.listedAt = points, owners, os.time()
end

-- The squared distance from origin to a point (squared, so no square root for the points out of range).
local function getPointDistanceSquared(point, origin)
	local location = point:K2_GetComponentLocation()
	local dx, dy, dz = location.X - origin.X, location.Y - origin.Y, location.Z - origin.Z
	return dx * dx + dy * dy + dz * dz
end

-- A listed point's distance from origin, or nil when it is out of range or it or its actor is gone.
local function getPointDistanceInRange(entry, origin, radiusSquared)
	if uevrUtils.getValid(entry.point) == nil or uevrUtils.getValid(entry.owner) == nil or entry.owner.bActorIsBeingDestroyed then return nil end
	local distanceSquared = getPointDistanceSquared(entry.point, origin)
	if distanceSquared > radiusSquared then return nil end
	return math.sqrt(distanceSquared)
end

local function getNearbyInteractables(origin, radius)
	if pointCache.listedAt == nil or os.time() - pointCache.listedAt >= POINT_LIST_REFRESH then refreshPointList() end
	local list, byAddress, radiusSquared = {}, {}, radius * radius
	for _, entry in ipairs(pointCache.points) do
		-- A point being torn down can throw when read.
		local ok, distance = pcall(getPointDistanceInRange, entry, origin, radiusSquared)
		if ok and distance ~= nil then
			local address = entry.owner:get_address()
			local item = byAddress[address]
			-- The nearest point is the one shown (the config UI's laser points to it).
			if item == nil then
				item = {actor = entry.owner, distance = distance, component = entry.point}
				byAddress[address] = item
				list[#list + 1] = item
			elseif distance < item.distance then
				item.distance, item.component = distance, entry.point
			end
		end
	end
	return list
end

-- For the config UI's "In front of you" (the adapter's getOffered): the thing whose interaction icon shows, of any kind. A point's
-- icon shows while it is in INTERACTION_POINT_OFFERED, and its actor need not be an interaction trigger (the rail camera
-- Rail_Switch3_Camera3_Playing, a RailProtoCamera_BP_C with a RailProtoCameraInteractionPoint, 2026-12-03), so baseClass alone
-- missed it. The points are Nearby's list (above). The point last found is read first, so while its icon stays a call reads one
-- point; otherwise every listed point is read (the config UI asks every 500 ms). With several icons showing, the one nearest the
-- player. The player's own point is left out.
local lastOfferedPoint = nil

local function isPointOffered(point)
	return point.InteractionPointState == INTERACTION_POINT_OFFERED
end

-- An entry's point is offered and it and its actor are still there.
local function isEntryOffered(entry, playerAddress)
	if uevrUtils.getValid(entry.point) == nil or uevrUtils.getValid(entry.owner) == nil or entry.owner.bActorIsBeingDestroyed then return false end
	if playerAddress ~= nil and entry.owner:get_address() == playerAddress then return false end
	-- A point being torn down can throw when read.
	local ok, offered = pcall(isPointOffered, entry.point)
	return ok and offered == true
end

local function getOfferedInteractable()
	if pointCache.listedAt == nil or os.time() - pointCache.listedAt >= POINT_LIST_REFRESH then refreshPointList() end
	local player = uevrUtils.getValid(pawn)
	local playerAddress = player ~= nil and player:get_address() or nil
	if lastOfferedPoint ~= nil and isEntryOffered(lastOfferedPoint, playerAddress) then return lastOfferedPoint.owner end
	lastOfferedPoint = nil
	local origin = player ~= nil and player:K2_GetActorLocation() or nil
	local best, bestDistance = nil, nil
	for _, entry in ipairs(pointCache.points) do
		if isEntryOffered(entry, playerAddress) then
			local distance = 0
			if origin ~= nil then
				local ok, found = pcall(getPointDistanceSquared, entry.point, origin)
				distance = ok and found or math.huge
			end
			if best == nil or distance < bestDistance then best, bestDistance = entry, distance end
		end
	end
	lastOfferedPoint = best
	return best ~= nil and best.owner or nil
end

-- Custom activation uses the reached spot even when the game is looking at another control.
local function startInteractionAt(actor, location)
	local player = uevrUtils.getValid(pawn)
	if player == nil or player.ActiveInteraction == true or uevrUtils.getValid(actor) == nil then return false end
	local triggerClass = uevrUtils.getClassIfLoaded(TRIGGER_CLASS)
	if triggerClass and actor:is_a(triggerClass) then return startActorInteraction(actor) end
	local pointClass = uevrUtils.getClassIfLoaded("BlueprintGeneratedClass /Game/Blueprints/UI_Manager/Blueprints/TriggerInteractionPoint_SceneComponent.TriggerInteractionPoint_SceneComponent_C")
	if pointClass == nil then return false end
	if pointCache.listedAt == nil or os.time() - pointCache.listedAt >= POINT_LIST_REFRESH then refreshPointList() end
	local address = actor:get_address()
	local best, bestTrigger, nearest
	for _, entry in ipairs(pointCache.points) do
		local point, owner = uevrUtils.getValid(entry.point), uevrUtils.getValid(entry.owner)
		if point and owner and not owner.bActorIsBeingDestroyed and point:is_a(pointClass) then
			local owned = owner:get_address() == address
			local trigger = not owned and triggerClass and owner:is_a(triggerClass) and owner.IsActive == true
			local parent = trigger and owner:GetAttachParentActor()
			if owned or (parent and parent:get_address() == address) then
				local distance = getPointDistanceSquared(point, location)
				if nearest == nil or distance < nearest then
					best, bestTrigger, nearest = point, trigger and owner, distance
				end
			end
		end
	end
	if bestTrigger then bestTrigger:OnInteractionInputFromInterPoint()
	elseif best then best:OnInteractEvent(true)
	-- No trigger point of its own: a trigger held by one of its properties, else the active trigger nearest the hand.
	else return startActorInteraction(actor, location) end
	return true
end

-- A point's address can be reused in the next level.
uevrUtils.registerLevelChangeCallback(function()
	pointCache = {points = {}, owners = {}, listedAt = nil}
	lastOfferedPoint = nil
end)

-- Profiling (uevrUtils.profiler; does nothing until profiling is toggled on): Nearby's search, per stage. "point refresh" is the
-- list made again (every POINT_LIST_REFRESH seconds), with "point list" and "point owner" its parts (owner only for points not seen
-- before); "point check" is the per-point work of each search, with "point distance" its part.
getPointClass = uevrUtils.profiler:wrap("INTERACTION: nearby class lookup", getPointClass)
getPoints = uevrUtils.profiler:wrap("INTERACTION: nearby point list", getPoints)
getPointOwner = uevrUtils.profiler:wrap("INTERACTION: nearby point owner", getPointOwner)
refreshPointList = uevrUtils.profiler:wrap("INTERACTION: nearby point refresh", refreshPointList)
getPointDistanceSquared = uevrUtils.profiler:wrap("INTERACTION: nearby point distance", getPointDistanceSquared)
getPointDistanceInRange = uevrUtils.profiler:wrap("INTERACTION: nearby point check", getPointDistanceInRange)
getNearbyInteractables = uevrUtils.profiler:wrap("INTERACTION: getNearbyInteractables", getNearbyInteractables)
getOfferedInteractable = uevrUtils.profiler:wrap("INTERACTION: getOfferedInteractable", getOfferedInteractable)

-- The Dial type's game side (the adapter's dial table): filled in under Dials, below, once the rail props' functions are made.
local dialFacts = {}
-- The Switch type's game side (the adapter's switch table): filled in under Dials, below, with the same rail prop functions.
local switchFacts = {}
-- The PushButton type's game side (the adapter's pushButton table): filled in under Actions, below.
local pushButtonFacts = {}
-- Button's System Toggle choices (the adapter's button table): filled in under Actions, below.
local buttonFacts = {}

do
	-- Visible travel at animation values 0, 0.25, 0.5, 0.75 and 1.
	local curves = { Rover_LightsPower_Rig = {0, 9/90, 42/90, 76/90, 1} }
	local linear = {0, 1}

	local function convert(value, from, to)
		if value <= from[1] then return to[1] end
		for i = 2, #from do
			if value <= from[i] then
				local t = (value - from[i-1]) / (from[i] - from[i-1])
				return to[i-1] + t * (to[i] - to[i-1])
			end
		end
		return to[#to]
	end

	local function componentReader(componentID, getComponent)
		local rig
		return function(target)
			if not uevrUtils.getValid(rig) then rig = getComponent(target, componentID) end
			return rig
		end
	end

	local function resolveSequence(actor, componentID, getComponent)
		if type(componentID) ~= "string" then return end
		local component = componentReader(componentID, getComponent)
		local function sequence(target)
			local mesh = component(target)
			local data = mesh and mesh.AnimationData
			local clip = data and uevrUtils.getValid(data.AnimToPlay)
			local duration = clip and tonumber(clip.SequenceLength)
			if duration and duration > 0 then return mesh, data, clip, duration end
		end
		return {
			isAvailable = function(target) return sequence(target) ~= nil end,
			getValue = function(target)
				local mesh, data, _, duration = sequence(target)
				if not mesh then return end
				local position = data.SavedPosition
				if mesh.AnimationMode == 1 then position = mesh:GetPosition() end
				return math.max(0, math.min(1, position / duration))
			end,
			take = function(target)
				local mesh, data, clip = sequence(target)
				if not mesh then return false end
				if mesh.AnimationMode ~= 1 then
					local start = data.SavedPosition
					mesh:SetAnimationMode(1)
					mesh:SetAnimation(clip)
					mesh:SetPosition(start, false)
				end
				mesh:Stop()
				return true
			end,
			setValue = function(target, value)
				local mesh, _, _, duration = sequence(target)
				if mesh and mesh.AnimationMode == 1 then mesh:SetPosition(value * duration, false) end
			end,
		}
	end

	local function resolveRig(actor, componentID, getComponent)
		if type(componentID) ~= "string" then return end
		local name = componentID:match("^%d+:(.+)$")
		if not name then return end
		local travel = curves[name] or linear
		local values = curves[name] and {0, 0.25, 0.5, 0.75, 1} or linear
		local component = componentReader(componentID, getComponent)
		local function animation(target)
			return uevrUtils.getValid(component(target), {"AnimScriptInstance"})
		end
		local function read(target)
			local anim = animation(target)
			local value = anim and tonumber(anim.ComplexProp_StateValue)
			if value then return convert(value, values, travel) end
		end
		return {
			isAvailable = function(target) return read(target) ~= nil end,
			getValue = read,
			setValue = function(target, value)
				local anim = animation(target)
				if anim and type(anim.ComplexProp_StateValue) == "number" then
					anim.ComplexProp_StateValue = convert(value, travel, values)
				end
			end,
		}
	end

	dialFacts.turnMethods = {
		{id = "rigAnimationValue", label = "Rig Animation Value", resolve = resolveRig},
		{id = "animationSequencePosition", label = "Animation Sequence Position", resolve = resolveSequence},
	}
	-- A Switch on a rig the game doesn't offer (the rover's Rover_RadarPower_Rig, its Hand Spots On "0:Rover_RadarPower_Rig"): a throw
	-- poses the rig, by its animation instance's ComplexProp_StateValue (1.0 on, read live 2026-12-05), as a Dial's rig is turned.
	-- Start Interaction: a throw, either way, starts the thing's active interaction, as looking at its POI and pressing the trigger
	-- would, wherever the player looks (startActorInteraction). The switch keeps its own position (no game readback), so a thing with
	-- down and up interactions works as a toggle: each throw starts whichever the game has active. Tested live on the command
	-- transporter's quest lever (Switch_Down_Interaction_1 of Switch_AnimActor_1, a one-time trigger, 2026-12-01), started over the
	-- MCP while its point was not offered: the pawn went into the interaction, the player's pull played and the lever went
	-- IsPulledDown; about 9 s later the interaction was over and the trigger finished and inactive.
	-- Lever Animation: a lever with its own pull animations (Switch_05_AnimActor_BP_C's PullDownAnim and PullUpAnim, no arguments),
	-- for levers with no interaction trigger to start. On is pulled down: a throw On plays PullDownAnim, Off PullUpAnim, and where it
	-- is reads IsPulledDown, which each call sets as it starts. Tested live on Switch_AnimActor_0 of FBaseCommand_Quest (no triggers,
	-- 2026-12-05) over the MCP: each call played the lever's 3.7 s clip on its SkeletalMesh (IsPlaying true at once, false once over)
	-- and set IsPulledDown. Only the animation: such a lever drives nothing else. For Release When The Game Finishes, it is finished
	-- once the clip a throw started has played and stopped. The clip plays LEVER_ANIMATION_RATE times as fast: each pull call sets
	-- the mesh's play rate back to 1 (read live), so the rate is set after it (SetPlayRate 4 played the clip in under 1.6 s).
	local LEVER_ANIMATION_RATE = 6
	local function resolveLeverAnimation(actor)
		local class = uevrUtils.getValid(actor) ~= nil and actor:get_class() or nil
		if class == nil or class:find_function("PullDownAnim") == nil or class:find_function("PullUpAnim") == nil then return nil end
		-- Since the last throw: nil, not started; "started", called; "playing", seen playing.
		local pull = nil
		local function isPlaying(target)
			local mesh = uevrUtils.getValid(target, {"SkeletalMesh"})
			return mesh ~= nil and mesh:IsPlaying() == true
		end
		local function speedUp(target)
			local mesh = uevrUtils.getValid(target, {"SkeletalMesh"})
			if mesh ~= nil then mesh:SetPlayRate(LEVER_ANIMATION_RATE) end
		end
		return {
			-- Not while the lever has an active interaction trigger (its POI): that lever is Start Interaction's, so a profile with
			-- Lever Animation on the same class doesn't take it first (it would only play the animation). A one-time lever's triggers
			-- are emptied once pulled, and then it is this method's again.
			isAvailable = function(target) return uevrUtils.getValid(target) ~= nil and getStartTrigger(target) == nil end,
			getValue = function(target)
				local down = target.IsPulledDown
				if type(down) == "boolean" then return down and 1 or 0 end
			end,
			setValue = function(target, value)
				if value >= 0.5 then target:PullDownAnim() else target:PullUpAnim() end
				speedUp(target)
				pull = "started"
			end,
			isFinished = function(target)
				if pull == nil then return false end
				if isPlaying(target) then
					pull = "playing"
					return false
				end
				return pull == "playing"
			end,
		}
	end

	switchFacts.toggleMethods = {
		{id = "rigAnimationValue", label = "Rig Animation Value", resolve = resolveRig},
		{id = "startInteraction", label = "Start Interaction", resolve = function()
			return {
				isAvailable = canStartInteraction,
				setValue = function(target) startActorInteraction(target) end,
			}
		end},
		{id = "leverAnimation", label = "Lever Animation", resolve = resolveLeverAnimation},
	}
end

-- For the adapter's isIdleScanNeeded (defined with the rail points, below).
local isIdleScanNeeded

mechanisms.setGameAdapter({
	-- For the config UI's "In front of you": what shows its interaction icon, of any kind (see above).
	getOffered = getOfferedInteractable,
	-- With nothing offered, "In front of you" shows the interaction trigger in use: every one (a rail's too) derives from it.
	baseClass = TRIGGER_CLASS,
	-- For its Find With: Nearby, which baseClass alone would not cover (see above).
	getNearby = getNearbyInteractables,
	isBusy = isActorBusy,
	isOffered = isActorOffered,
	-- For mechanisms with System Toggle Start Interaction (see Offered and busy).
	startInteraction = startActorInteraction,
	startInteractionAt = startInteractionAt,
	isHandReady = areHandsReady,
	-- Mechanisms only a grip press starts look for their things when a press starts, except those this says (see below).
	isIdleScanNeeded = function(mechanism) return isIdleScanNeeded(mechanism) end,
	-- Hand spots are on the ladder's frame, the same for every ladder; any other rail trigger keeps its root.
	getAccessoryComponent = function(actor)
		return getLadderFrame(actor) or uevrUtils.getValid(actor, {"RootComponent"})
	end,
	ladder = ladderFacts,
	dial = dialFacts,
	switch = switchFacts,
	pushButton = pushButtonFacts,
	-- Button's own System Toggle choices (see buttonFacts).
	button = buttonFacts,
	-- The rover's steering wheel (a Steering entry): helpers/vehicle.
	steering = vehicle.getSteeringFacts(),
})

-- The frames go with the level's triggers, whose addresses can be reused; on a script reset they are destroyed.
local function destroyFrames()
	for _, frame in pairs(ladderFrames) do
		if uevrUtils.getValid(frame) ~= nil then uevrUtils.destroyComponent(frame, true) end
	end
	ladderFrames = {}
end

uevrUtils.registerLevelChangeCallback(function()
	ladderDirections, ladderFrames, ladderPairs = {}, {}, {}
end)
uevr.params.sdk.callbacks.on_script_reset(destroyFrames)
------------------- End physical ladder -------------------

------------------- Physical rail points -------------------
-- Things worked by hand, mostly in rail sections, as libs/mechanisms mechanisms: one for each row of RAIL_POINTS, each with its own
-- hand spots and settings in the Mechanisms Dev Config. Grip one with either hand at one of its hand spots; the game stays in charge
-- of it, this works its controls. The game's dials (rail props turned by hand: switches, the Pong switch, the rover's radio and
-- lights props) are not rows: they are Dial mechanisms made in the Mechanisms Dev Config, worked by libs/mechanisms' Dial type with
-- the game's side from this file's dial handlers (see Dials, below).
--
-- A rail point is described by three independent parts, each a named piece, so something not met before needs only the piece it
-- doesn't share with the others:
--   find     which actor it is, and when a hand may hold it (most only while the player is in a rail section): FINDERS
--   action   what taking hold and letting go do in the game: ACTIONS
--   motion   what the hand does while it holds on: MOTIONS
-- A row of RAIL_POINTS:
--   name, label    the mechanism's saved entry and its name in the Mechanisms Dev Config (keep name once hand spots are placed)
--   accessoryKey   where its hand spots are saved
--   spotComponent  the component of the actor its hand spots are on
--   find, action, motion   a key of FINDERS, ACTIONS and MOTIONS, with the fields that piece reads
local RAIL_POINTS = {
	-- The teleprobe rail's other point, at its second camera node: the look-at step to its fourth node (see stepToNode). Hand spots
	-- on the second node's interaction point.
	{name = "rail_drone", label = "Drone", accessoryKey = "Drone", spotComponent = "IteractionPoint",
		find = "node", node = "RailTeleprobeCommand_Camera2", action = "stepToNode", target = "RailTeleprobeCommand_Camera4",
		transitionAnim = "AnimSequence /Game/Animations/Quests/FBaseCommand/SondaNavigation/QuestFBaseCommandPlayer_002_Anim.QuestFBaseCommandPlayer_002_Anim",
		lookAngle = 10, motion = "none", hideHandsAt = {"RailTeleprobeCommand_Camera4"}},
}
local RAIL_POINT_CONTACT_DISTANCE = 20 -- cm from its hand spot a grip takes hold
local RAIL_POINT_START_TIMEOUT = 1 -- seconds for the game to take it up
local RAIL_POINT_FIND_DISTANCE = 200 -- cm from the player a prop can be grabbed (its hand spot's reach decides)
local TRIGGER_FULL = 255

local railPoints = {} -- the mechanisms (made below)

-- The rail section the player is in, or nil.
local function getRailTrigger()
	local player = uevrUtils.getValid(pawn)
	if player == nil or player.ActiveInteraction ~= true then return nil end
	local trigger = uevrUtils.getValid(player, {"CurrentInteractionTrigger"})
	if trigger == nil or trigger.Rails ~= true then return nil end
	return trigger
end

local function isInRail()
	return getRailTrigger() ~= nil
end

-- The game holds the prop (the player's right trigger on it, or OnInteractSetNewProp).
local function isPropHeld(actor)
	local held = uevrUtils.getValid(getRailTrigger(), {"CurrentRailProp"})
	return held ~= nil and held:get_address() == actor:get_address()
end

------------------- Finders -------------------
-- Each makes, for a row, {find(), findNearest(), isAllowed()}: the actor it can be grabbed on now, the nearest one found or not
-- (for testing hand spots in the Mechanisms Dev Config), and whether a hand may hold one at all (asked on every tick while a hand
-- holds on; false lets go).
--
-- "node": the rail's camera node named the row's node, while it is the rail's current node and the game rests at it (its blend in
--   is over: the step from it would otherwise cut the blend short). Its hand spots usually go on its IteractionPoint, where the game
--   shows the point. Only in a rail section.


-- The nearest actor of a class within maxDistance of the player (that accept, when given, says yes to).
local function findNearestOfClass(className, maxDistance, accept)
	local player = uevrUtils.getValid(pawn)
	local class = uevrUtils.getClassIfLoaded(className)
	if player == nil or class == nil then return nil end
	local location = player:K2_GetActorLocation()
	local best, bestDistance = nil, maxDistance
	for _, actor in ipairs(UEVR_UObjectHook.get_objects_by_class(class, false) or {}) do
		if uevrUtils.getValid(actor) ~= nil and not actor.bActorIsBeingDestroyed then
			local distance = uevrUtils.distanceBetween(location, actor:K2_GetActorLocation())
			if distance < bestDistance and (accept == nil or accept(actor)) then best, bestDistance = actor, distance end
		end
	end
	return best
end

local function makeNodeFinder(row)
	-- The rail's current node when it is the row's (its name read again only when the node changes).
	local known = {address = nil, matches = false}
	local function getNode()
		local node = uevrUtils.getValid(getRailTrigger(), {"CurrentCameraNode"})
		if node == nil then return nil end
		local address = node:get_address()
		if known.address ~= address then known.address, known.matches = address, node:get_fname():to_string() == row.node end
		return known.matches and node or nil
	end
	return {
		find = function()
			local node = getNode()
			if node == nil or not isResting(getRailTrigger()) then return nil end
			return node
		end,
		findNearest = getNode,
		isAllowed = isInRail,
	}
end

local FINDERS = {node = makeNodeFinder}
------------------- End finders -------------------

------------------- Actions -------------------
-- Each makes, for a row, {onEngage(actor), onEnd(actor), isActive(actor)|nil, onInput(state, engagedFor)|nil}: what taking hold
-- does in the game, what letting go does, whether the game is working it (nil: it never counts as refused), and what it presses on
-- each input frame while held.
--
-- "pressInteract": the player's interact (the right trigger), pressed for the row's pressSeconds (default
-- PRESS_INTERACT_SECONDS) from the grab, whether the hand still holds on or not, so the game does what the player's own interact
-- does there, with its own conditions (a rail node's connection asks for it held for its InputConditionMinHoldTime, 1 s for the
-- Drone's, and for the player to look its way). Not longer, so a long grip doesn't run on into what the game offers next. Letting go
-- does nothing.
local PRESS_INTERACT_SECONDS = 1.2
--
-- "stepToNode": the rail's look-at step to another of its camera nodes (the row's target), which the player takes by looking at
-- that node's interaction point and pressing interact, taken on the grab wherever the player looks (tested live in the teleprobe
-- rail, 2026-12-01: the right trigger stepped from RailTeleprobeCommand_Camera2 to _Camera4 only while looking at the point):
-- - It is no connection of the node the player is at: while the player looks at the point (within its 10 degrees), the rail builds
--   the step itself in its _FoundLookat (empty otherwise) and the interact takes it. After it, the rail's PrevNode held it:
--   NextCameraNode the target, TransitionAnim QuestFBaseCommandPlayer_002_Anim, Condition 1, ConditionLookAtAngle 10, the rest as
--   _FoundLookat's defaults. Widening the point's InteractionLookatAngle didn't make the rail build it.
-- - So the grab builds the same step (the rail's _FoundLookat as template, with the row's target, transitionAnim and lookAngle) and
--   takes it with the rail trigger's ChangeRailNode(step, target's View params), the call main.lua's automatic rail steps make.
-- The step is a struct (with nested structs) that native UEVR Lua cannot build and pass as a function parameter, so it is read and
-- passed through the plugin bridge (libs/core/plugin), as main.lua's rail steps pass theirs; everything else is native.


local function makePressInteractAction(row)
	local seconds = tonumber(row.pressSeconds) or PRESS_INTERACT_SECONDS
	return {
		onEngage = function(_) end,
		onEnd = function(_) end,
		onInput = function(state, engagedFor)
			if (tonumber(engagedFor) or 0) < seconds then state.Gamepad.bRightTrigger = TRIGGER_FULL end
		end,
	}
end

-- A camera node of the same rail by name (a node of the same class as the rail's current node), or nil.
local function findRailNode(trigger, name)
	local current = uevrUtils.getValid(trigger, {"CurrentCameraNode"})
	if current == nil then return nil end
	if current:get_fname():to_string() == name then return current end
	for _, node in ipairs(UEVR_UObjectHook.get_objects_by_class(current:get_class(), false) or {}) do
		if uevrUtils.getValid(node) ~= nil and node:get_fname():to_string() == name then return node end
	end
	return nil
end

-- The full field names of a struct value read natively ("NextCameraNode" -> "NextCameraNode_19_F62A..."): a Blueprint struct's
-- fields carry a generated suffix. Taken from the struct's definition, because the plugin bridge leaves out the fields that are
-- empty (a null object reads back as nil), so its table can't be searched for them.
local function getStructFieldNames(structValue)
	local names = {}
	local struct = structValue ~= nil and structValue.get_struct ~= nil and structValue:get_struct() or nil
	local field = struct ~= nil and struct:get_child_properties() or nil
	while field ~= nil do
		local full = field:get_fname():to_string()
		names[full:match("^(.-)_%d+_%x+$") or full] = full
		field = field:get_next()
	end
	return names
end

-- The rail's look-at step to its node named target (see "stepToNode"), asked of the rail: true when it was, false (with a warning)
-- when the node or the rail's step template wasn't there.
local function stepToRailNode(trigger, target, transitionAnim, lookAngle, warn)
	local node = findRailNode(trigger, target)
	if node == nil then warn("no rail node " .. tostring(target)); return false end
	local step = plugin.getProperty(trigger, "_FoundLookat")
	local names = getStructFieldNames(trigger._FoundLookat)
	if type(step) ~= "table" or names.NextCameraNode == nil then warn("could not read the rail's _FoundLookat"); return false end
	step[names.NextCameraNode] = node
	if transitionAnim ~= nil and names.TransitionAnim ~= nil then
		local anim = uevrUtils.getLoadedAsset(transitionAnim, false)
		if anim == nil then warn("transition animation not loaded: " .. transitionAnim) end
		step[names.TransitionAnim] = anim
	end
	if names.Condition ~= nil then step[names.Condition] = 1 end
	if names.ConditionLookAtAngle ~= nil then step[names.ConditionLookAtAngle] = tonumber(lookAngle) or 10 end
	plugin.executeFunction(trigger, "ChangeRailNode", step, node["View params"])
	return true
end

local function makeStepToNodeAction(row)
	local function warn(text) uevrUtils.print("[interaction] " .. tostring(row.name) .. ": " .. text, LogLevel.Warning) end
	return {
		onEngage = function(_)
			local trigger = getRailTrigger()
			if trigger ~= nil then stepToRailNode(trigger, row.target, row.transitionAnim, row.lookAngle, warn) end
		end,
		onEnd = function(_) end,
	}
end


-- The rover's interior lights, shown. The rover's SwitchLights() sets every light's visibility to its LightsOn, the interior ones too
-- (with the exterior lights off they were hidden at full brightness, 2026-12-03), while its TurnInteriorLightsOn only fades their
-- brightness, so in the game the exterior lights' switch is every light's. Shown again over the MCP with the exterior lights off,
-- they lit and stayed. The interior button shows them when switched on.
local INTERIOR_LIGHTS = {"Light_Interior", "Light_Interior1"}
local function showInteriorLights(rover)
	for _, name in ipairs(INTERIOR_LIGHTS) do
		local light = uevrUtils.getValid(rover, {name})
		if light ~= nil then light:SetVisibility(true, false) end
	end
end

dialFacts.actions = {{
	id = "roverExteriorLights", label = "Rover Exterior Lights",
	perform = function(rover, position)
		if not uevrUtils.isInstanceOfClassName(rover, "BlueprintGeneratedClass /Game/Blueprints/Devices/Rover/Device_Rover_01_A_BP.Device_Rover_01_A_BP_C") then return end
		rover.LightsOn = position > 0
		rover:SwitchLights()
		if rover.TurnInteriorLightsOn == true then showInteriorLights(rover) end
	end,
}}

-- PushButtons (libs/mechanisms' PushButton type, made in the Mechanisms Dev Config). The rover's interior light button
-- (Rover_LightsInner_Rig, over the driver's head) has no interaction in the game: it is a PushButton for the rover
-- (Device_Rover_01_A_BP_C) with System Toggle None and Perform Action Rover Interior Light, its hand spots on Rover_LightsInner_Rig
-- (Hand Spots On), socket RoverLightsInner_body. The button itself doesn't move (its rig has no animation).
--
-- "roverInteriorLight": turns the rover's interior lights (Light_Interior, Light_Interior1) on if they are off and off if they are
-- on, by its TurnInteriorLightsOn, which the rover fades them in and out by on its own (in about 1 s; set over the MCP both ways
-- while seated, 2026-12-03). Turning them on shows them too (see showInteriorLights); turning them off leaves them shown, so they
-- fade out. Its ToggleInteriorLight(On) only shows or hides Light_Interior, so it is left alone.
-- The fade goes to the rover's InteriorLightIntensity1 and InteriorLightIntensity2 (Light_Interior's and Light_Interior1's). Both
-- are 0 on the rovers in the Base level (read live 2026-12-14), so they lit to nothing there; set to 10 over the MCP, Light_Interior
-- faded up to 10 within a second. Turning them on gives a target that is 0 INTERIOR_LIGHT_INTENSITY; a rover's own is kept.
local ROVER_CLASS = "BlueprintGeneratedClass /Game/Blueprints/Devices/Rover/Device_Rover_01_A_BP.Device_Rover_01_A_BP_C"
local INTERIOR_LIGHT_INTENSITY = 10
local INTERIOR_LIGHT_TARGETS = {"InteriorLightIntensity1", "InteriorLightIntensity2"}
pushButtonFacts.actions = {{
	id = "roverInteriorLight", label = "Rover Interior Light",
	perform = function(rover)
		if not uevrUtils.isInstanceOfClassName(rover, ROVER_CLASS) then return end
		local on = rover.TurnInteriorLightsOn ~= true
		if on then
			for _, name in ipairs(INTERIOR_LIGHT_TARGETS) do
				if (tonumber(rover[name]) or 0) <= 0 then rover[name] = INTERIOR_LIGHT_INTENSITY end
			end
		end
		rover.TurnInteriorLightsOn = on
		if on then showInteriorLights(rover) end
	end,
}}

-- Start Interaction (as Switch's, above): a press starts the thing's active interaction, at the interaction point nearest where the
-- hand pressed it when it has several (startInteractionAt), else its own (startActorInteraction). A rail prop (the rover's interior
-- light button, Rover_LightsInner_PropBP_C) has no interaction trigger to start, and in a rail section the player is already in an
-- interaction: it is pressed on its own instead (pressRailProp, set under Dials), wherever the player looks.
local pressRailProp = nil
pushButtonFacts.systemToggles = {{
	id = "startInteraction", label = "Start Interaction",
	perform = function(actor, location)
		if pressRailProp ~= nil and pressRailProp(actor) then return end
		if location ~= nil and startInteractionAt(actor, location) then return end
		startActorInteraction(actor)
	end,
}}

-- A rover's buttons are pressed only by the player sitting in it (its PlayerInRover), and not in its third person view. Anything
-- else can always be pressed.
function pushButtonFacts.isAvailable(actor)
	if not uevrUtils.isInstanceOfClassName(actor, ROVER_CLASS) then return true end
	return actor.PlayerInRover == true and actor["TPP Camera Active?"] ~= true
end

-- Button's System Toggle (libs/mechanisms' Button type, made in the Mechanisms Dev Config; the adapter's button table).
-- "railStep": a rail camera node's own step (RailProtoCamera_BP_C), what the player's interact at the node does, taken as a hand
-- engages, wherever the player looks. The rail's current node lists its steps in its Connections, each with its NextCameraNode, its
-- TransitionAnim and the conditions the player's interact would have to meet (looking at the next node's point, holding interact);
-- the step is taken with the rail trigger's ChangeRailNode(step, next node's View params), as main.lua's automatic rail steps take
-- theirs. The step to the node the hand reached is taken when the current node has one, else its first: nodes of a rail can stand
-- in the same place, so the one found may not be the current node. Nothing while the rail is still moving into the node (a step
-- would cut its blend short); outside a rail it boards the rail at the hand first (performRailStep, below). Read live at the convoy transporter's door handle (2026-12-12): its current node
-- Cargo2_RailProtoCamera_BP has one connection, to Cargo3_RailProtoCamera_BP, a look-at step (Condition 1, 10 degrees) with interact
-- held 1 s, playing QuestConvoyNecroTransporterPlayer_003_Anim.
-- Connections is a TArray of structs, which native Lua cannot read, and its element goes back in as ChangeRailNode's step, so both
-- go through the plugin bridge (libs/core/plugin), one element at a time as main.lua reads them.
local RAIL_STEP_MAX_CONNECTIONS = 8

-- A connection's next node, or nil.
local function getConnectionNode(connection)
	for key, value in pairs(connection) do
		if type(key) == "string" and key:find("^NextCameraNode") then return uevrUtils.getValid(value) end
	end
	return nil
end

local function takeRailStep(actor)
	local trigger = getRailTrigger()
	if trigger == nil or not isResting(trigger) then return end
	local node = uevrUtils.getValid(trigger, {"CurrentCameraNode"})
	if node == nil then return end
	local target = uevrUtils.getValid(actor) ~= nil and actor:get_address() or nil
	local step, nextNode = nil, nil
	for i = 0, RAIL_STEP_MAX_CONNECTIONS - 1 do
		local connection = plugin.getProperty(node, "Connections[" .. i .. "]")
		if type(connection) ~= "table" then break end
		local found = getConnectionNode(connection)
		if found ~= nil then
			local isTarget = found:get_address() == target
			if step == nil or isTarget then step, nextNode = connection, found end
			if isTarget then break end
		end
	end
	if step == nil or nextNode == nil then
		uevrUtils.print("[interaction] Rail Step: no step from " .. node:get_fname():to_string(), LogLevel.Warning)
		return
	end
	plugin.executeFunction(trigger, "ChangeRailNode", step, nextNode["View params"])
end

-- Off a rail, Rail Step first boards the rail whose interaction point is at the hand's spot, as the player's interact there would,
-- then takes the step once that rail rests at its first node. For a handle the rail's own step moves that is no rail prop (so Rail
-- Prop can't take it) and isn't attached to its trigger: the convoy's cargo ramp (Transporter_Ramp_Base_BP_2, a QuestAnimatedActor),
-- whose RailCargoRamp_Trigger point is 13 cm from the handle's CargoRamp_Locker bone (read live 2026-12-14). Ladders are left out
-- (their own mechanism). On a rail it steps as before.
local RAIL_STEP_BOARD_REACH = 40 -- cm from the hand's spot to the trigger's interaction point
local RAIL_STEP_BOARD_TIMEOUT = 8 -- seconds for the rail to be boarded and come to rest
local railStepBoarding = nil

-- The trigger's squared distance from location when it is an active, non-ladder rail with its point, else nil.
local function getRailStepTriggerDistance(trigger, class, location)
	if trigger.bActorIsBeingDestroyed or not trigger:is_a(class) or trigger.Rails ~= true or trigger.IsActive ~= true then return nil end
	if getLadderDirection(trigger) ~= nil then return nil end
	local point = uevrUtils.getValid(trigger, {"TriggerInteractionPoint_SceneComponent"})
	return point ~= nil and getPointDistanceSquared(point, location) or nil
end

-- The active rail trigger whose interaction point is nearest location, within RAIL_STEP_BOARD_REACH, or nil.
local function findRailStepTrigger(location)
	if location == nil then return nil end
	local class = uevrUtils.getClassIfLoaded(TRIGGER_CLASS)
	if class == nil then return nil end
	if pointCache.listedAt == nil or os.time() - pointCache.listedAt >= POINT_LIST_REFRESH then refreshPointList() end
	local best, nearest = nil, RAIL_STEP_BOARD_REACH * RAIL_STEP_BOARD_REACH
	for _, entry in ipairs(pointCache.points) do
		local trigger = uevrUtils.getValid(entry.owner)
		if trigger ~= nil then
			-- A trigger being torn down can throw when read.
			local ok, distance = pcall(getRailStepTriggerDistance, trigger, class, location)
			if ok and distance ~= nil and distance <= nearest then best, nearest = trigger, distance end
		end
	end
	return best
end

local function performRailStep(actor, location)
	if getRailTrigger() ~= nil then
		takeRailStep(actor)
		return
	end
	if railStepBoarding ~= nil or uevrUtils.getValid(actor) == nil then return end
	local trigger = findRailStepTrigger(location)
	if trigger == nil then return end
	local triggerAddress = trigger:get_address()
	if not startActorInteraction(trigger) then return end
	railStepBoarding = {actor = actor, triggerAddress = triggerAddress, elapsed = 0}
end

uevrUtils.registerPreEngineTickCallback(function(_, delta)
	local boarding = railStepBoarding
	if boarding == nil then return end
	boarding.elapsed = boarding.elapsed + (tonumber(delta) or 0)
	local trigger = getRailTrigger()
	local onRail = trigger ~= nil and trigger:get_address() == boarding.triggerAddress
	if onRail and isResting(trigger) then
		railStepBoarding = nil
		takeRailStep(boarding.actor)
	elseif boarding.elapsed >= RAIL_STEP_BOARD_TIMEOUT or (trigger ~= nil and not onRail) then
		railStepBoarding = nil
		uevrUtils.print("[interaction] Rail Step: the rail at the hand was not boarded", LogLevel.Warning)
	end
end)

uevrUtils.registerLevelChangeCallback(function() railStepBoarding = nil end)

buttonFacts.systemToggles = {
	{id = "railStep", label = "Rail Step", perform = function(actor, location) performRailStep(actor, location) end},
}
-- PushButton's too: each press takes the step, at the spot the hand pressed.
pushButtonFacts.systemToggles[#pushButtonFacts.systemToggles + 1] =
	{id = "railStep", label = "Rail Step", perform = function(actor, location) performRailStep(actor, location) end}

local ACTIONS = {pressInteract = makePressInteractAction, stepToNode = makeStepToNodeAction}
------------------- End actions -------------------

------------------- Motions -------------------
-- Each makes, for a row, {reset(), onTick(actor, mechanism), onInput(state)}: onTick reads the game and the hands on the engine tick,
-- onInput writes the input frame. Optionally also onEnd(actor), when the last hand lets go, and onIdle(actor), while it is found and
-- no hand holds it (neither with Disable Mechanisms on). (A dial is turned by libs/mechanisms' dialDriver instead: see Dials.)
--
-- "none": the hand only takes hold.
local function makeNoMotion()
	return {reset = function() end, onTick = function(_, _) end, onInput = function(_) end}
end

local MOTIONS = {none = makeNoMotion}
------------------- End motions -------------------

------------------- Dials -------------------
-- All ordinary rail dials use the configured stick axis. Pong extends the same rail lifecycle.
-- Taking up a rail prop (watched live on the switch, Switch_03_B_PropBP_2 in the command transporter, 2026-12-01):
-- - A prop is offered while its icon shows: its RailProp_InteractionPoint is in InteractionPointState 2, as the ladder's is.
-- - Holding the right trigger takes hold of it (it is the rail trigger's CurrentRailProp until the trigger is let go).
-- - The rail trigger's OnInteractSetNewProp(prop, true) takes hold of it too, without its icon showing and with no trigger held
--   (called over the MCP: CurrentRailProp was the switch and stayed, and the player's stick turned it). Its Pressed false doesn't
--   let go; the trigger's ReleaseProp() does, leaving the rail as the player letting go of the trigger does.
-- So taking hold of the prop takes it up (OnInteractSetNewProp) wherever the player looks, and letting go releases it (ReleaseProp).
-- It can be grabbed within RAIL_POINT_FIND_DISTANCE of the player, whether the game shows its icon or not.
--
-- A retake (the Pong switch, Switch_03_A_PropBP2; measured live over the MCP, 2026-12-03): a rail prop let go stays the rail
-- trigger's CurrentRailPropToFinishState (it did for 8 s and more, until the prop is turned to its trigger value), and while it is
-- OnInteractSetNewProp doesn't take it again. A prop fired (CurrentActiveState on: turned to its StateControlValueTrigger) is
-- dropped by the rail by itself about 1.3 s after each take. With both cleared it was taken and held as the first time. So "pong"
-- clears them before taking it up, so it can be held again and again (its limit keeps it short of firing).
--
-- "railPropStepped": a prop with positions, turned by the game a position at a time with a stick, which libs/mechanisms pushes: set
-- the Dial's Input to the stick the game turns that prop with (measured live on the 5 position switch, Switch_03_B_PropBP_2,
-- 2026-12-01):
-- - While held, the left stick turns it a position: the game sets _DiscreteTargetValue to the next position as soon as it takes a
--   step (0, 1 / (positions - 1) ... 1) and turns to it in about 0.4 s; _CurrentDiscreteState is the position it is at.
--   _DiscreteStateMin and _DiscreteStateMax are the bounds of the band it is in (0.5 and 0.75 at the middle of the switch, 0.75 and 1
--   one up), not its step, so the number of positions is the dial's Positions setting.
-- - So its value for libs/mechanisms is _DiscreteTargetValue, where the game is turning it, and the stick is pushed until that is
--   where the hand turned it.
-- - Not every prop takes the same stick: that switch, Left Stick Left/Right; the rover's radio (Rover_RadioPower_PropBP), the right
--   stick, as the player's own grab works it (2026-12-04).
-- "railPropValue": a prop with no steps, its value 0 to 1 (measured live over the MCP on the Pong switch, 2026-12-03):
-- - Its value is its StateControlValue. Written on its own it changes nothing else; the prop's PropUpdate() copies it to its
--   animation instance's ComplexProp_StateValue, which poses the dial: the game's own path while it holds the prop.
-- - Held, it doesn't move by itself. The stick turns it through its UpdateControlValue, so the stick is cleared while a hand turns it.
-- - Turned to its StateControlValueTrigger it fires (CurrentActiveState) and the rail drops it, as when the player turns it there.
-- "pong": the Pong easter egg's switch at the digging site (Switch_03_A_PropBP2, below PongComputer_3), a railPropValue prop that moves
--   the game's left paddle, clockwise up:
-- - Its top stops PONG_TRIGGER_MARGIN short of its StateControlValueTrigger: fired, the rail drops it, which a dial turned for its
--   value never should. It is taken up with a retake (above).
-- - Grabbing it while no game runs starts one first, by the rail's look-at step to its PONG_START_NODE node (as "stepToNode"), as the
--   game's own icon there does. Tested live over the MCP (2026-12-03): the step started a game at once (the widget's paused off), the
--   rail was back at Rail_Switch3_Camera1_Hub after 2.2 s with the game still running, and the switch, taken up then (with its
--   retake), was held while the game ran. The point's own OnInteractEvent(true) did nothing while its icon didn't show, so the step
--   is taken instead. The rail comes back from that node by itself, and the prop is taken up once it rests again: a step drops the
--   prop the rail holds (take says "pending" until then).
-- - The paddle: the computer (PongComputer_C) shows the game in its "Pong Game" widget (PongGame_C), whose Tick puts its
--   PlayerPalette at its PlayerPosition (0 the bottom, 1 the top: Y = 241 - 585 * PlayerPosition). Nothing in the game writes
--   PlayerPosition during a game: it copies the switch's value into it only as a game starts (measured live, 2026-12-03:
--   PlayerPosition written over the MCP during a game moved the paddle at once; the switch's value alone moved it only at the next
--   start). So the value is written to it while a game runs (paused is the widget's game over). The computer is the nearest one to
--   the player (findPongWidget), looked for once per grab.
local PONG_COMPUTER_CLASS = "BlueprintGeneratedClass /Game/Quests/Base/QuestActors/PongEasterEgg/PongComputer.PongComputer_C"
local PONG_FIND_DISTANCE = 500 -- cm from the player
local PONG_START_NODE = "Rail_Switch3_Camera3_Playing"
local PONG_TRIGGER_MARGIN = 0.01 -- how far short of its trigger value the Pong switch stops
-- The Interaction group's Physical Rail Points (see Config): off, no dial is found or held.
local railDialsEnabled = true

local function getRailPropPlayerInReach(actor)
	local player = uevrUtils.getValid(pawn)
	if player == nil then return nil end
	local distance = uevrUtils.distanceBetween(player:K2_GetActorLocation(), actor:K2_GetActorLocation())
	return distance <= RAIL_POINT_FIND_DISTANCE and player or nil
end

local function isRailPropAvailable(actor)
	return railDialsEnabled and isInRail() and getRailPropPlayerInReach(actor) ~= nil
end

-- Takes the prop up (see above): with retake, first clearing what keeps the rail from taking it again. false without a rail.
local function takeRailProp(actor, retake)
	local trigger = getRailTrigger()
	if trigger == nil or uevrUtils.getValid(trigger, {"CurrentRailProp"}) ~= nil then return false end
	if retake then
		local waiting = uevrUtils.getValid(trigger, {"CurrentRailPropToFinishState"})
		if waiting ~= nil and waiting:get_address() == actor:get_address() then trigger.CurrentRailPropToFinishState = nil end
		if actor.CurrentActiveState == true then actor.CurrentActiveState = false end
	end
	trigger:OnInteractSetNewProp(actor, true)
	return true
end

-- Lets go of it, if the game still holds it.
local function releaseRailProp(actor)
	local trigger = getRailTrigger()
	if trigger ~= nil and isPropHeld(actor) then trigger:ReleaseProp() end
end

-- The value of a railPropValue prop, written (and the prop posed) only when it changes.
local function setRailPropValue(actor, value)
	if math.abs((tonumber(actor.StateControlValue) or 0) - value) > 0.0005 then
		actor.StateControlValue = value
		actor:PropUpdate()
	end
end

-- While a hand turns it, the stick is cleared: it would turn it too.
local function clearStickWhileTurning(_, state, turning)
	if turning then state.Gamepad.sThumbLX, state.Gamepad.sThumbLY = 0, 0 end
end

-- The Pong widget (PongGame_C) of the computer nearest the player, or nil.
local function findPongWidget()
	local computer = findNearestOfClass(PONG_COMPUTER_CLASS, PONG_FIND_DISTANCE)
	return computer ~= nil and uevrUtils.getValid(computer, {"Pong Game"}) or nil
end

-- "pong" for each grab: the widget (looked for once) and, while the start step is under way, whether the rail reached its node yet.
local pong = {widget = nil, searched = false, pending = nil}
local function warnPong(text) uevrUtils.print("[interaction] pong: " .. text, LogLevel.Warning) end

-- Knobs the game never turns. The radio's band knobs on the Condor's bridge (CShipConnBandUp_PropBP_2 and CShipConnBandDown_PropBP_2,
-- read live 2026-12-14) work the radio as their value changes (the lights follow), but their SkeletalMesh (ConnectionSwitchUp_Rig,
-- ConnectionSwitchDown_Rig) has no animation class, instance or clip: nothing in the game poses it, so the knob stays at rest (at its
-- first position) and the hand spots on it stay with it. Such a knob is posed here from the prop's value (StateControlValue, which the
-- game eases from position to position): its mesh is turned about the knob's bone (bone 1, ConnectionSwitchUp_body, 1.2 m from the
-- mesh's own origin, so turning the mesh about its origin swung the knob away), about that bone's Y axis (its length, the knob's
-- shaft: turned about it live, the knob spun in place; about its X it tipped over). Clockwise as the player sees it as the value goes
-- up (counter-clockwise with the Dial's Reverse), by the Dial's Turn Range from one end to the other, so the knob turns as far as the
-- wrist does (the band knobs' marks span 140 degrees). Posed only when the angle changes, and put back at rest on a script reset.
-- The mesh's parent is taken as unscaled.
local KNOB_BONE_INDEX = 1 -- the knob's bone; bone 0 is the rig's root
-- Prop address -> its knob (getUnanimatedKnob), or false for a prop whose mesh the game poses itself or that has no knob bone.
local unanimatedKnobs = {}

-- The Dial settings the prop is turned with: those of the Dial whose thing it is, for its variation and instance; nil while no Dial
-- has it.
local function getKnobDialSettings(actor)
	local address = actor:get_address()
	for _, mechanism in ipairs(mechanisms.getMechanisms()) do
		if mechanism:getType() == "dial" then
			local found = mechanism:getActor()
			if found ~= nil and found:get_address() == address then
				return mechanism:getSettings(actor:get_class():get_full_name(), presets.path(actor))
			end
		end
	end
	return nil
end

-- A prop's knob, measured the first time it is seen (at rest): its mesh, the mesh's rest relative location and rotation (a
-- quaternion), and in the mesh's own frame the offset of the knob's bone (the pivot) and the knob's shaft pointing out toward the
-- player, so a positive turn about it looks clockwise to the player. nil for a prop with no such knob.
local function getUnanimatedKnob(actor)
	local address = actor:get_address()
	local knob = unanimatedKnobs[address]
	if knob == false then return nil end
	if knob ~= nil and uevrUtils.getValid(knob.mesh) ~= nil then return knob end
	local mesh = uevrUtils.getValid(actor, {"SkeletalMesh"})
	local animation = mesh ~= nil and mesh.AnimationData or nil
	if mesh == nil or mesh.AnimScriptInstance ~= nil or mesh.AnimClass ~= nil or (animation ~= nil and animation.AnimToPlay ~= nil)
		or (tonumber(mesh:GetNumBones()) or 0) <= KNOB_BONE_INDEX then
		unanimatedKnobs[address] = false
		return nil
	end
	-- Which way is out: the side the player is on (asked again next time while there is no view).
	local view = mechanisms.getDetectionOrigin()
	if view == nil then return nil end
	local bone = mesh:GetBoneName(KNOB_BONE_INDEX)
	local location, rotation = mesh:K2_GetComponentLocation(), mesh:K2_GetComponentRotation()
	local pivot, boneRotation = mesh:GetSocketLocation(bone), mesh:GetSocketRotation(bone)
	local bqx, bqy, bqz, bqw = mathLib.quatFromRotator_Components(boneRotation.Pitch, boneRotation.Yaw, boneRotation.Roll)
	local ax, ay, az = mathLib.vectorRotate_Components(bqx, bqy, bqz, bqw, 0, 1, 0)
	if (view.X - pivot.X) * ax + (view.Y - pivot.Y) * ay + (view.Z - pivot.Z) * az < 0 then ax, ay, az = -ax, -ay, -az end
	-- Into the mesh's own frame: the inverse of its world rotation.
	local cqx, cqy, cqz, cqw = mathLib.quatFromRotator_Components(rotation.Pitch, rotation.Yaw, rotation.Roll)
	local px, py, pz = mathLib.vectorRotate_Components(-cqx, -cqy, -cqz, cqw, pivot.X - location.X, pivot.Y - location.Y, pivot.Z - location.Z)
	ax, ay, az = mathLib.vectorRotate_Components(-cqx, -cqy, -cqz, cqw, ax, ay, az)
	local restLocation, restRotation = mesh.RelativeLocation, mesh.RelativeRotation
	local rqx, rqy, rqz, rqw = mathLib.quatFromRotator_Components(restRotation.Pitch, restRotation.Yaw, restRotation.Roll)
	knob = {mesh = mesh, pivot = {px, py, pz}, axis = {ax, ay, az}, restLocation = {restLocation.X, restLocation.Y, restLocation.Z},
		restRotation = {rqx, rqy, rqz, rqw}, angle = 0}
	unanimatedKnobs[address] = knob
	return knob
end

-- Turns the knob's mesh by angle degrees (clockwise as the player sees it) about the knob's bone, from its rest pose.
local function setKnobAngle(knob, angle)
	local a, p, r, l = knob.axis, knob.pivot, knob.restRotation, knob.restLocation
	local kx, ky, kz, kw = mathLib.quatFromAxisAngle_Components(a[1], a[2], a[3], angle)
	-- The pivot stays where it is: the mesh moves by the pivot less the turned pivot, in its parent's frame.
	local tx, ty, tz = mathLib.vectorRotate_Components(kx, ky, kz, kw, p[1], p[2], p[3])
	local ox, oy, oz = mathLib.vectorRotate_Components(r[1], r[2], r[3], r[4], p[1] - tx, p[2] - ty, p[3] - tz)
	local pitch, yaw, roll = mathLib.eulerFromQuat_Components(mathLib.quatMultiply_Components(r[1], r[2], r[3], r[4], kx, ky, kz, kw))
	knob.mesh:K2_SetRelativeLocationAndRotation(uevrUtils.vector(l[1] + ox, l[2] + oy, l[3] + oz), uevrUtils.rotator(pitch, yaw, roll),
		false, reusable_hit_result, true)
	knob.angle = angle
end

-- Poses a prop's knob the game never turns (see above) at its value, while a Dial has it.
local function poseUnanimatedKnob(actor)
	local knob = getUnanimatedKnob(actor)
	if knob == nil then return end
	local settings = getKnobDialSettings(actor)
	if settings == nil then return end
	local value = math.max(0, math.min(1, tonumber(actor.StateControlValue) or 0))
	local angle = value * math.abs(tonumber(settings.dialTurnRange) or 90) * (settings.dialReverse == true and -1 or 1)
	if math.abs(angle - knob.angle) >= 0.05 then setKnobAngle(knob, angle) end
end
poseUnanimatedKnob = uevrUtils.profiler:wrap("INTERACTION: poseUnanimatedKnob", poseUnanimatedKnob)

-- The knobs go back to rest on a script reset (the next scripts measure them at rest); a prop's address can be reused in the next
-- level, its knob going with it.
uevr.params.sdk.callbacks.on_script_reset(function()
	for _, knob in pairs(unanimatedKnobs) do
		if knob and uevrUtils.getValid(knob.mesh) ~= nil then setKnobAngle(knob, 0) end
	end
	unanimatedKnobs = {}
end)
uevrUtils.registerLevelChangeCallback(function() unanimatedKnobs = {} end)

local railDial = {
	isAvailable = isRailPropAvailable,
	take = function(actor) return takeRailProp(actor, false) end,
	release = releaseRailProp,
	isHeld = function(actor) return railDialsEnabled and isPropHeld(actor) end,
	getValue = function(actor)
		if actor.InputControlDiscrete then return tonumber(actor._DiscreteTargetValue) end
		return tonumber(actor.StateControlValue)
	end,
	-- Held and while found, a knob the game never turns follows its value.
	onTick = poseUnanimatedKnob,
	whileIdle = poseUnanimatedKnob,
}

-- A rail may name the prop it takes up in the starting camera's Auto Prop struct.
-- Index that relationship when the interaction point list changes, including props with no attachment to the trigger.
local dialRailIndex = {points = nil, triggersByProp = {}}

local function getStartingRailProp(trigger)
	local nextField = getStructFieldNames(trigger.StartNode).NextCameraNode
	local node = nextField and uevrUtils.getValid(trigger, {"StartNode", nextField})
	local propField = node and getStructFieldNames(node["Auto Prop"]).Prop
	return propField and uevrUtils.getValid(node, {"Auto Prop", propField})
end

local function findDialEntryRail(actor)
	if pointCache.listedAt == nil or os.time() - pointCache.listedAt >= POINT_LIST_REFRESH then refreshPointList() end
	if dialRailIndex.points ~= pointCache.points then
		local class = uevrUtils.getClassIfLoaded(TRIGGER_CLASS)
		if class == nil then return nil end
		local seen, triggersByProp = {}, {}
		for _, entry in ipairs(pointCache.points) do
			local trigger = uevrUtils.getValid(entry.owner)
			if trigger ~= nil and not trigger.bActorIsBeingDestroyed and trigger:is_a(class) and trigger.Rails == true then
				local address = trigger:get_address()
				if not seen[address] then
					seen[address] = true
					local ok, prop = pcall(getStartingRailProp, trigger)
					if ok and prop ~= nil then
						local propAddress = prop:get_address()
						local triggers = triggersByProp[propAddress] or {}
						triggers[#triggers + 1] = trigger
						triggersByProp[propAddress] = triggers
					end
				end
			end
		end
		dialRailIndex = {points = pointCache.points, triggersByProp = triggersByProp}
	end
	local active, ambiguous, offered
	for _, candidate in ipairs(dialRailIndex.triggersByProp[actor:get_address()] or {}) do
		local trigger = uevrUtils.getValid(candidate)
		if trigger ~= nil and not trigger.bActorIsBeingDestroyed and trigger.IsActive == true then
			if isTriggerOffered(trigger) then
				if offered ~= nil then return nil end
				offered = trigger
			end
			ambiguous = active ~= nil
			active = trigger
		end
	end
	return offered or (not ambiguous and active or nil)
end

local pendingDialEntry = nil
local boardingDial = setmetatable({
	isAvailable = function(actor)
		if not railDialsEnabled then return false end
		local player = getRailPropPlayerInReach(actor)
		if player == nil then return false end
		if player.ActiveInteraction == true then return isInRail() end
		return findDialEntryRail(actor) ~= nil
	end,
	take = function(actor)
		if getRailTrigger() ~= nil then
			return isPropHeld(actor) or takeRailProp(actor, false)
		end
		if pendingDialEntry ~= nil then return false end
		local trigger = findDialEntryRail(actor)
		if trigger == nil then return false end
		local triggerAddress = trigger:get_address()
		if not startActorInteraction(trigger) then return false end
		pendingDialEntry = {actorAddress = actor:get_address(), triggerAddress = triggerAddress}
		return "pending"
	end,
	isHeld = function(actor)
		if pendingDialEntry ~= nil and pendingDialEntry.actorAddress == actor:get_address() then return false end
		return railDial.isHeld(actor)
	end,
	onTick = function(actor)
		poseUnanimatedKnob(actor)
		if pendingDialEntry == nil or pendingDialEntry.actorAddress ~= actor:get_address() or not railDialsEnabled then return end
		local trigger = getRailTrigger()
		if trigger == nil or trigger:get_address() ~= pendingDialEntry.triggerAddress or not isResting(trigger) then return end
		if isPropHeld(actor) then
			pendingDialEntry = nil
		elseif not pendingDialEntry.requested then
			pendingDialEntry.requested = takeRailProp(actor, false)
		end
	end,
	release = function(actor)
		if pendingDialEntry ~= nil and pendingDialEntry.actorAddress == actor:get_address() then pendingDialEntry = nil end
		releaseRailProp(actor)
	end,
}, {__index = railDial})


local pongDial = setmetatable({
	-- A game is started first when none runs (see above); the switch is taken up once the rail is back (onTick).
	take = function(actor)
		pong.widget, pong.searched, pong.pending = nil, false, nil
		local trigger = getRailTrigger()
		if trigger == nil then return false end
		if uevrUtils.getValid(trigger, {"CurrentRailProp"}) then return false end
		local widget = findPongWidget()
		if widget ~= nil and widget.paused == true and stepToRailNode(trigger, PONG_START_NODE, nil, nil, warnPong) then
			pong.pending = {reached = false}
			return "pending"
		end
		return takeRailProp(actor, true)
	end,
	onTick = function(actor)
		poseUnanimatedKnob(actor)
		if pong.pending == nil or not railDialsEnabled then return end
		local trigger = getRailTrigger()
		if trigger == nil then pong.pending = nil; return end
		local node = uevrUtils.getValid(trigger, {"CurrentCameraNode"})
		if node ~= nil and node:get_fname():to_string() == PONG_START_NODE then
			pong.pending.reached = true
		elseif pong.pending.reached and isResting(trigger) then
			pong.pending = nil
			takeRailProp(actor, true)
		end
	end,
	release = function(actor)
		pong.pending = nil
		releaseRailProp(actor)
	end,
	-- Short of its trigger value, so it never fires.
	getLimits = function(actor)
		local top = 1
		local fire = tonumber(actor.StateControlValueTrigger)
		if fire ~= nil and fire > 0 then top = math.min(top, fire - PONG_TRIGGER_MARGIN) end
		return 0, top
	end,
	setValue = function(actor, value)
		setRailPropValue(actor, value)
		if uevrUtils.getValid(pong.widget) == nil then
			if pong.searched then return end
			pong.searched = true
			pong.widget = findPongWidget()
			if pong.widget == nil then return end
		end
		if pong.widget.paused ~= true then pong.widget.PlayerPosition = value end
	end,
	onInput = clearStickWhileTurning,
}, {__index = railDial})

local railBase = "BlueprintGeneratedClass /Game/Blueprints/Interactions/RailProto/RailProto_PropBase_BP.RailProto_PropBase_BP_C"

-- Start Interaction on a rail prop (pushButtonFacts.systemToggles, above): the prop is pressed on its own, with no rail. Measured
-- live on the convoy rover's interior light button (Rover_LightsInner_PropBP_2, in ConvoyRover_RailTrigger_Right, 2026-12-12):
-- - Its StateControlValue written to its StateControlValueTrigger (1) fires it on its own next tick: the interior lights
--   (Light_Interior, Light_Interior1) toggled each time, by their bHiddenInGame, once however long the value stayed there. The value
--   stays until it is written again or PropUpdate() puts it back to 0 (StateControlBackToZero) without firing again; in the same
--   tick as the write, PropUpdate() reset it before the prop's tick saw it, and nothing fired.
-- - The button's pose follows the value: its animation instance (Rover_LightsInner_AnimBP_C) copies it to RailsProp_StateValue every
--   update (written directly, that was overwritten at once). 0 to 1 is a whole press, down and back up (0.5 held it fully down), so
--   a value taken back down from 1 to 0 pressed it a second time. The rail's own press goes 0 to 1 and then back to 0 at once. So a
--   press takes the value to half its trigger value (the button fully down) over RAIL_PROP_PRESS_DOWN, on to the trigger value (the
--   button back up) over RAIL_PROP_PRESS_UP, holds it there RAIL_PROP_PRESS_HOLD (it fires), then sets it to 0 and calls
--   PropUpdate() to reset it. The way down is short so the button is down as the hand reaches it, with the PushButton's engage pulse.
-- - Taken up by the rail instead (OnInteractSetNewProp, then ReleaseProp) it was pressed too, but while the rail held it the game
--   played its own arm reaching up to it and turned the view onto the prop's AutoLookatTarget.
-- - The prop's OnGrab/OnRelease, and its _StateControlAutoActive set on, did nothing on their own.
local RAIL_PROP_PRESS_DOWN = 0.05 -- seconds
local RAIL_PROP_PRESS_UP = 0.45
local RAIL_PROP_PRESS_HOLD = 0.1
-- Presses under way: prop address -> {actor, trigger (its trigger value), elapsed (seconds)}.
local railPropPresses = {}

-- A press already under way goes on as it is.
pressRailProp = function(actor)
	if not uevrUtils.isInstanceOfClassName(actor, railBase) then return false end
	local address = actor:get_address()
	if railPropPresses[address] == nil then
		local trigger = tonumber(actor.StateControlValueTrigger)
		railPropPresses[address] = {actor = actor, trigger = (trigger ~= nil and trigger > 0) and trigger or 1, elapsed = 0}
	end
	return true
end

-- A press's value at its elapsed time: to half its trigger value (down), on to its trigger value (up), then held there; nil once it
-- is over.
local function getRailPropPressValue(press)
	local t = press.elapsed
	local half = press.trigger * 0.5
	if t < RAIL_PROP_PRESS_DOWN then return half * t / RAIL_PROP_PRESS_DOWN end
	t = t - RAIL_PROP_PRESS_DOWN
	if t < RAIL_PROP_PRESS_UP then return half + half * t / RAIL_PROP_PRESS_UP end
	if t < RAIL_PROP_PRESS_UP + RAIL_PROP_PRESS_HOLD then return press.trigger end
	return nil
end

uevrUtils.registerPreEngineTickCallback(function(_, delta)
	if next(railPropPresses) == nil then return end
	for address, press in pairs(railPropPresses) do
		local actor = uevrUtils.getValid(press.actor)
		press.elapsed = press.elapsed + (tonumber(delta) or 0)
		local value = actor ~= nil and getRailPropPressValue(press) or nil
		if value ~= nil then
			actor.StateControlValue = value
		else
			railPropPresses[address] = nil
			if actor ~= nil then
				actor.StateControlValue = 0
				actor:PropUpdate()
			end
		end
	end
end)

-- A prop's address can be reused in the next level.
uevrUtils.registerLevelChangeCallback(function() railPropPresses = {} end)

-- Rail Prop boards the prop's rail if needed, takes the prop and drives it through the game's stick input.
-- For stepped props, the target value shows whether a stick push worked. Only the actual value can show
-- that the prop reached its firing point. Keep the hand engaged until the game drops the prop or exits
-- a one-time rail, with a timeout for each stage.
local RAIL_PROP_BOARD_TIMEOUT = 8
local RAIL_PROP_PULL_TIMEOUT = 5
local RAIL_PROP_FINISH_TIMEOUT = 8
local RAIL_PROP_PUSH_SECONDS = 0.4
local RAIL_PROP_INPUT_PRIORITY = -100 -- after the other input callbacks
local STICK_FULL = 32767
local RAIL_PROP_PUSHES = {
	{"sThumbLY", -1}, {"sThumbLY", 1}, {"sThumbLX", -1}, {"sThumbLX", 1},
	{"sThumbRY", -1}, {"sThumbRY", 1}, {"sThumbRX", -1}, {"sThumbRX", 1},
}

local function warnRailProp(text) uevrUtils.print("[interaction] Rail Prop: " .. text, LogLevel.Warning) end

-- The active rail trigger attached to the same actor as the prop, or nil.
local function findPropRailTrigger(prop)
	local parent = prop:GetAttachParentActor()
	local class = uevrUtils.getClassIfLoaded(TRIGGER_CLASS)
	if parent == nil or class == nil then return nil end
	local address = parent:get_address()
	for _, trigger in ipairs(UEVR_UObjectHook.get_objects_by_class(class, false) or {}) do
		if uevrUtils.getValid(trigger) ~= nil and not trigger.bActorIsBeingDestroyed and trigger.Rails == true and trigger.IsActive == true then
			local triggerParent = trigger:GetAttachParentActor()
			if triggerParent ~= nil and triggerParent:get_address() == address then return trigger end
		end
	end
	return nil
end

local function getRailPropPushValue(actor)
	if actor.InputControlDiscrete == true then return tonumber(actor._DiscreteTargetValue) or 0 end
	return tonumber(actor.StateControlValue) or 0
end

local function reachedRailPropTrigger(actor, value)
	local threshold = tonumber(actor.StateControlValueTrigger)
	return threshold ~= nil and threshold > 0 and value ~= nil and value >= threshold - 0.001
end

local function startRailPropPull(actor)
	if railPropPull ~= nil or uevrUtils.getValid(actor) == nil or not uevrUtils.isInstanceOfClassName(actor, railBase) then return end
	local trigger = getRailTrigger()
	if trigger == nil then
		trigger = findPropRailTrigger(actor)
		if trigger == nil then warnRailProp("no active rail trigger beside " .. actor:get_fname():to_string()); return end
		if not startActorInteraction(trigger) then return end
	end
	railPropPull = {actor = actor, actorAddress = actor:get_address(), triggerAddress = trigger:get_address(),
		waitForExit = trigger.OneTime == true, elapsed = 0, push = 1, pushElapsed = 0}
end

local function stopRailPropPull(actor, reason)
	railPropPull = nil
	releaseRailProp(actor)
	warnRailProp(reason .. ": " .. actor:get_fname():to_string())
end

uevrUtils.registerPreEngineTickCallback(function(_, delta)
	local pull = railPropPull
	if pull == nil then return end
	local step = tonumber(delta) or 0
	pull.elapsed = pull.elapsed + step
	local actor = uevrUtils.getValid(pull.actor)
	if actor == nil or actor.bActorIsBeingDestroyed then railPropPull = nil; return end

	local trigger = getRailTrigger()
	local onRail = trigger ~= nil and trigger:get_address() == pull.triggerAddress
	if not pull.taken then
		if pull.elapsed >= RAIL_PROP_BOARD_TIMEOUT then
			railPropPull = nil
			warnRailProp("timed out taking hold of " .. actor:get_fname():to_string())
			return
		end
		if not onRail or not isResting(trigger) then return end
		if not isPropHeld(actor) and not takeRailProp(actor, false) then return end
		pull.taken, pull.elapsed, pull.pushStart = true, 0, getRailPropPushValue(actor)
		return
	end

	if not onRail then railPropPull = nil; return end
	local held = isPropHeld(actor)
	if not pull.reachedTrigger and reachedRailPropTrigger(actor, tonumber(actor.StateControlValue)) then
		pull.reachedTrigger, pull.elapsed = true, 0
	end
	if pull.reachedTrigger then
		if not pull.waitForExit and not held then
			railPropPull = nil
		elseif pull.elapsed >= RAIL_PROP_FINISH_TIMEOUT then
			stopRailPropPull(actor, "rail interaction did not finish")
		end
		return
	end

	if not held then railPropPull = nil; return end
	if pull.elapsed >= RAIL_PROP_PULL_TIMEOUT or RAIL_PROP_PUSHES[pull.push] == nil then
		stopRailPropPull(actor, "prop did not reach its trigger value")
		return
	end

	local pushValue = getRailPropPushValue(actor)
	-- A stepped prop can keep moving after it has accepted the last step. Give its animation time to catch up.
	pull.waitingForStep = actor.InputControlDiscrete == true and reachedRailPropTrigger(actor, pushValue)
	if pull.waitingForStep then return end
	pull.pushElapsed = pull.pushElapsed + step
	if pushValue > pull.pushStart + 0.001 then
		pull.pushStart, pull.pushElapsed = pushValue, 0
	elseif pull.pushElapsed >= RAIL_PROP_PUSH_SECONDS then
		pull.push, pull.pushElapsed, pull.pushStart = pull.push + 1, 0, pushValue
	end
end)

uevrUtils.registerOnPostInputGetStateCallback(function(_, userIndex, state)
	local pull = railPropPull
	if pull == nil or not pull.taken or pull.waitingForStep or pull.reachedTrigger then return end
	if userIndex ~= 0 or state == nil or state.Gamepad == nil then return end
	local push = RAIL_PROP_PUSHES[pull.push]
	if push ~= nil then state.Gamepad[push[1]] = push[2] * STICK_FULL end
end, RAIL_PROP_INPUT_PRIORITY)


uevrUtils.registerLevelChangeCallback(function() railPropPull = nil end)

buttonFacts.systemToggles[#buttonFacts.systemToggles + 1] =
	{id = "railProp", label = "Rail Prop", perform = function(actor) startRailPropPull(actor) end}

local directRailDial = setmetatable({setValue = setRailPropValue, onInput = clearStickWhileTurning}, {__index = railDial})
local directBoardingDial = setmetatable({setValue = setRailPropValue, onInput = clearStickWhileTurning}, {__index = boardingDial})
-- Pong starts on grip and follows continuous wrist motion.
dialFacts.actions[#dialFacts.actions + 1] = {id = "playPong", label = "Play Pong"}
function dialFacts.resolve(actor, _, input, actionID)
	if not uevrUtils.isInstanceOfClassName(actor, railBase) then return nil end
	if actionID == "playPong" then return pongDial end
	if input == mechanisms.DIAL_CUSTOM_INPUT and not actor.InputControlDiscrete then
		return directBoardingDial
	end
	return boardingDial
end
dialFacts.gripPriority = GRIP_PRIORITY

-- Switches (libs/mechanisms' Switch type) are two-position rail props, taken up, let go of and read as the dials are (railDial). The
-- radar power switch (Rover_RadarPower_PropBP_2, read live 2026-12-05) is a stepped one (InputControlDiscrete, positions 0 and 1),
-- turned by the game with a stick: set the Switch's Toggle With to that stick. A prop with no steps can be set directly (Custom).
function switchFacts.resolve(actor, _, input)
	if not uevrUtils.isInstanceOfClassName(actor, railBase) then return nil end
	if input == mechanisms.DIAL_CUSTOM_INPUT and not actor.InputControlDiscrete then return directRailDial end
	return railDial
end
switchFacts.gripPriority = GRIP_PRIORITY

-- Convert the former code row in place. Its accessory key carries the hand spots over.
local function migrateLightsDial()
	local params = mechanisms.getParamManager()
	local entry = params:get("rover_lights_dial")
	if type(entry) ~= "table" or entry.code ~= true then return end
	entry.code = nil
	entry.type = "dial"
	entry.class = "BlueprintGeneratedClass /Game/Vehicle/Interactive/Rover/Rover_LightsPower/Rover_LightsPower_PropBP.Rover_LightsPower_PropBP_C"
	entry.spotComponent = "0:SkeletalMesh"
	entry.accessoryKey = "RoverLightsDial"
	entry.dialInput = "rightX"
	params:set("rover_lights_dial", entry, true)
end
migrateLightsDial()

-- An actor's address can be reused in the next level.
uevrUtils.registerLevelChangeCallback(function()
	pong.widget, pong.searched, pong.pending = nil, false, nil
	dialRailIndex = {points = nil, triggersByProp = {}}
	pendingDialEntry = nil
end)
------------------- End dials -------------------

-- A row's driver combines its action and motion. Also what runs while it is found and not held,
-- and what forgets its state on a level change. nil for an unknown piece.
local function makeRowDriver(row)
	local makeAction, makeMotion = ACTIONS[row.action], MOTIONS[row.motion]
	if makeAction == nil or makeMotion == nil then return nil end
	local action, motion = makeAction(row), makeMotion(row)
	local driver = {
		onEngage = function(actor)
			motion.reset()
			-- Not with Disable Mechanisms on (mechanisms.isPaused): the library still calls onEngage then (it pauses only
			-- onTick and onInput), and an action here acts on the game itself, so a grab only tests the hand spots.
			if actor ~= nil and not mechanisms.isPaused() then action.onEngage(actor) end
		end,
		onEnd = function(actor)
			if actor ~= nil and motion.onEnd ~= nil and not mechanisms.isPaused() then motion.onEnd(actor) end
			motion.reset()
			if actor ~= nil then action.onEnd(actor) end
		end,
		isActive = action.isActive,
		onTick = function(actor, _, _, mechanism)
			if actor ~= nil and action.onTick ~= nil then action.onTick(actor) end
			motion.onTick(actor, mechanism)
		end,
		onInput = function(_, state, engagedFor)
			if action.onInput ~= nil then action.onInput(state, engagedFor) end
			motion.onInput(state)
		end,
	}
	return driver, motion.onIdle, motion.reset
end

-- One mechanism for each row.
for _, row in ipairs(RAIL_POINTS) do
	local makeFinder = FINDERS[row.find]
	local driver, whileIdle, resetDriver = makeRowDriver(row)
	if makeFinder == nil or driver == nil then
		uevrUtils.print("[interaction] rail point " .. tostring(row.name) .. " has an unknown find, action, motion or dial handler", LogLevel.Warning)
	else
		local finder = makeFinder(row)
		local railPoint = nil
		railPoint = mechanisms.new({
			name = row.name,
			label = row.label,
			kind = "contact",
			find = function()
				local actor = finder.find()
				if actor ~= nil and whileIdle ~= nil and railPoint ~= nil and not railPoint:isEngaged() and not mechanisms.isPaused() then
					whileIdle(actor)
				end
				return actor
			end,
			findNearest = finder.findNearest,
			isAllowed = finder.isAllowed,
			accessoryKey = row.accessoryKey,
			getAccessoryComponent = function(actor) return uevrUtils.getValid(actor, {row.spotComponent}) end,
			contactDistance = RAIL_POINT_CONTACT_DISTANCE,
			grip = {priority = GRIP_PRIORITY},
			hands = 1,
			keepHands = 1,
			-- Letting go with the last hand ends it at once (the action's onEnd).
			releaseGrace = 0,
			startTimeout = tonumber(row.startTimeout) or RAIL_POINT_START_TIMEOUT,
			driver = driver,
		})
		railPoints[#railPoints + 1] = railPoint
		-- An actor's address can be reused in the next level.
		if resetDriver ~= nil then uevrUtils.registerLevelChangeCallback(resetDriver) end
	end
end

-- Calls fn(mechanism) for each Dial or Switch made in the Mechanisms Dev Config (the game's rail props: see Dials) until it returns
-- true.
local function anyDial(fn)
	for _, mechanism in ipairs(mechanisms.getMechanisms()) do
		local typeName = mechanism:getType()
		if (typeName == "dial" or typeName == "switch") and fn(mechanism) then return true end
	end
	return false
end

-- A hand of the mod's holds a rail point or a Dial.
local function isRailPointEngaged()
	for _, mechanism in ipairs(railPoints) do
		if mechanism:isEngaged() then return true end
	end
	return anyDial(function(mechanism) return mechanism:isEngaged() end)
end

-- A rail point or a Dial is near (found, so the hands have to reach it) or held.
local function hasRailPoint()
	for _, mechanism in ipairs(railPoints) do
		if mechanism:isEnabled() and mechanism:getActor() ~= nil then return true end
	end
	return anyDial(function(mechanism) return mechanism:isEnabled() and mechanism:getActor() ~= nil end)
end

-- In a rail section a rail point, Dial or Switch keeps looking for its thing while idle: the mod's hands are shown while one is found
-- (hasRailPoint), and an unanimated knob follows its value while found (poseUnanimatedKnob). Their things are only worked in a rail.
isIdleScanNeeded = function(mechanism)
	local typeName = mechanism:getType()
	local railThing = typeName == "dial" or typeName == "switch"
	if not railThing then
		for _, railPoint in ipairs(railPoints) do
			if railPoint == mechanism then
				railThing = true
				break
			end
		end
	end
	return railThing and isInRail()
end

-- The camera nodes where the mod's hands are hidden (the rows' hideHandsAt), and the rail's current node checked against them
-- (its name read again only when the node changes).
local handsHiddenNodes = {}
for _, row in ipairs(RAIL_POINTS) do
	for _, nodeName in ipairs(row.hideHandsAt or {}) do handsHiddenNodes[nodeName] = true end
end
local hiddenNodeCheck = {address = nil, hidden = false}
local function isAtHandsHiddenNode(trigger)
	local node = uevrUtils.getValid(trigger, {"CurrentCameraNode"})
	if node == nil then return false end
	local address = node:get_address()
	if hiddenNodeCheck.address ~= address then
		hiddenNodeCheck.address, hiddenNodeCheck.hidden = address, handsHiddenNodes[node:get_fname():to_string()] == true
	end
	return hiddenNodeCheck.hidden
end
------------------- End physical rail points -------------------

------------------- Hands on a mechanism -------------------
-- On a ladder, at a rail point, and in the rails chosen for it, the mod's hands (or IK arms) do the work, so they are shown and the
-- game's arms are hidden.
-- - Hands rails: rail sections where the mod's hands show from the start, chosen in game with the Interaction group's "Show Mod
--   Hands In This Rail" checkbox (shown while the player is in a rail section) and saved in HANDS_RAILS_FILE, by the rail trigger's
--   object path (unique per map, as helpers/head_adjust keys its rails). Every rail section is the same class, so its own name is
--   what tells one from another.
-- - While the game holds a prop for the player with its own arms (the trigger's CurrentRailProp, after the player's own right
--   trigger on it, with no hand of the mod's on it), the mod's hands go and the game's arms come back until it is let go, in a
--   hands rail and at a rail point alike.
-- - At a camera node a rail point's row names in hideHandsAt (its cameras showing their pictures), the mod's hands are hidden, in a
--   hands rail and with a rail point near alike, unless a hand of the mod's holds a rail point.
-- - The hands: main.lua makes every interaction a cutscene for libs/ui, whose Cutscene state hides them (priority 0); these show
--   them over that. hands.lua and ik.lua poll this every 200 ms.
-- - The game's arms: during an interaction the pawn's own meshes are all hidden in game, and the player's body is the pawn's
--   PlayerInteractionActor (PlayerInteraction_BP_C), FullBody_Interactions (Ch_Player_01_D, watched on the ladder 2026-12-01). Its
--   arms are hidden from the upper arms (LeftArm, RightArm) down, as helpers/vehicle does on the same skeleton in the rover; the
--   rest of the body stays.
local LADDER_HANDS_PRIORITY = 10
local ARM_BONES = {"LeftArm", "RightArm"}
local HANDS_RAILS_FILE = "hands_rails.json"
local HANDS_RAIL_WIDGET = "interaction_hands_in_rail"
local HANDS_RAIL_LABEL = "Show Mod Hands In This Rail"
-- Roomscale rails: rail sections where UEVR's roomscale movement is off, chosen with the "Turn Off Roomscale In This Rail"
-- checkbox and saved in ROOMSCALE_RAILS_FILE by trigger path, as the hands rails are. Leaving the rail hands roomscale back to the
-- ui settings (libs/ui puts back the value it had before), as helpers/vehicle does for the rover's seat.
local ROOMSCALE_RAILS_FILE = "roomscale_rails.json"
local ROOMSCALE_RAIL_WIDGET = "interaction_roomscale_off_in_rail"
local ROOMSCALE_RAIL_LABEL = "Turn Off Roomscale In This Rail"
local ROOMSCALE_PRIORITY = 10 -- over the widget and game state settings for roomscale (as helpers/vehicle's)
local armBoneNames = nil
local hiddenArmsMesh = nil
local handsWorking = false

-- Hands rails and roomscale rails: trigger object path -> true.
local function loadRails(file)
	local loaded = json.load_file(file)
	return type(loaded) == "table" and loaded or {}
end
local handsRails = loadRails(HANDS_RAILS_FILE)
local roomscaleRails = loadRails(ROOMSCALE_RAILS_FILE)

-- The rail section the player is in (by address, so its path is built only when it changes), and the checkboxes kept in step with it.
local currentRail = {address = nil, path = nil}
local function updateRailCheckbox(widget, label, rails)
	configui.setHidden(widget, currentRail.path == nil)
	if currentRail.path ~= nil then
		configui.setLabel(widget, label .. " (" .. (string.match(currentRail.path, "[^%.]+$") or currentRail.path) .. ")")
		configui.setValue(widget, rails[currentRail.path] == true, true)
	end
end

local function updateCurrentRail(trigger)
	local address = trigger ~= nil and trigger:get_address() or nil
	if address == currentRail.address then return end
	currentRail.address = address
	currentRail.path = nil
	if trigger ~= nil then
		local fullName = trigger:get_full_name()
		currentRail.path = fullName:match("^%S+%s+(.+)$") or fullName
	end
	updateRailCheckbox(HANDS_RAIL_WIDGET, HANDS_RAIL_LABEL, handsRails)
	updateRailCheckbox(ROOMSCALE_RAIL_WIDGET, ROOMSCALE_RAIL_LABEL, roomscaleRails)
end

-- Roomscale off while the player is in a roomscale rail; set in libs/ui only when that changes.
local roomscaleOff = false
local function updateRoomscale(off)
	if off == roomscaleOff then return end
	roomscaleOff = off
	if off then
		ui.setCustomState("roomscaleEnabled", false, ROOMSCALE_PRIORITY)
	else
		ui.setCustomState("roomscaleEnabled", nil)
	end
	ui.forceUpdate()
end

local function isHandsRail(trigger)
	return trigger ~= nil and currentRail.path ~= nil and handsRails[currentRail.path] == true
end

-- The game works a prop with its own arms: it holds one (the player's right trigger) that no hand of the mod's holds.
local function isGameWorkingProp(trigger)
	if uevrUtils.getValid(trigger, {"CurrentRailProp"}) == nil then return false end
	return not isRailPointEngaged()
end

hands.registerIsHiddenCallback(function()
	if handsWorking then return false, LADDER_HANDS_PRIORITY end
	return nil
end)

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

uevrUtils.registerPreEngineTickCallback(function()
	local railTrigger = getRailTrigger()
	updateCurrentRail(railTrigger)
	updateRoomscale(currentRail.path ~= nil and roomscaleRails[currentRail.path] == true)
	-- On a ladder; or at a rail point (the hands have to reach it) or in a hands rail, unless the game is working a prop with its own
	-- arms or the rail is at a node where the hands are hidden (and no hand of the mod's holds a rail point).
	local hiddenHere = isAtHandsHiddenNode(railTrigger) and not isRailPointEngaged()
	handsWorking = getCurrentLadder() ~= nil
		or (not hiddenHere and not isGameWorkingProp(railTrigger) and (hasRailPoint() or isHandsRail(railTrigger)))
	if not handsWorking then
		if hiddenArmsMesh ~= nil then restoreArms() end
		return
	end
	local mesh = uevrUtils.getValid(pawn, {"PlayerInteractionActor", "FullBody_Interactions"})
	local hidden = uevrUtils.getValid(hiddenArmsMesh)
	if hiddenArmsMesh ~= nil and (hidden == nil or mesh == nil or hidden:get_address() ~= mesh:get_address()) then restoreArms() end
	if mesh ~= nil and hiddenArmsMesh == nil then
		setArmsHidden(mesh, true)
		hiddenArmsMesh = mesh
	end
end)

-- The arms and roomscale come back before the scripts reload (the reloaded script doesn't know it changed them, and libs/ui would
-- take roomscale off as the player's own setting).
uevr.params.sdk.callbacks.on_script_reset(function()
	restoreArms()
	updateRoomscale(false)
end)

-- The hands config's "Get Hand From Custom Mesh" source during an interaction: the game's interaction body (FullBody_Interactions,
-- shown only while the game plays an interaction, such as gripping a switch on the rover's dashboard, seen 2026-12-05), so its grip
-- can be taken from there. Nothing otherwise; helpers/vehicle gives the rover's own body while driving.
uevrUtils.registerUEVRCallback("hands_config_custom_capture_mesh", function()
	local mesh = uevrUtils.getValid(pawn, {"PlayerInteractionActor", "FullBody_Interactions"})
	if mesh == nil or mesh:IsVisible() ~= true then return nil end
	return mesh
end)
------------------- End hands on a mechanism -------------------

------------------- Config -------------------
local configWidgets = spliceableInlineArray{
	{
		widgetType = "checkbox",
		id = "physical_ladders",
		label = "Physical Ladders (grip a rung and pull to climb)",
		initialValue = true
	},
	{
		widgetType = "checkbox",
		id = "physical_switches",
		label = "Physical Interactions (grip a switch, lever or point and work it by hand)",
		initialValue = true
	},
	-- Shown while the player is in a rail section; its label names the rail (see Hands on a mechanism).
	{
		widgetType = "checkbox",
		id = HANDS_RAIL_WIDGET,
		label = HANDS_RAIL_LABEL,
		initialValue = false,
		isHidden = true
	},
	-- Shown while the player is in a rail section; its label names the rail (see Hands on a mechanism).
	{
		widgetType = "checkbox",
		id = ROOMSCALE_RAIL_WIDGET,
		label = ROOMSCALE_RAIL_LABEL,
		initialValue = false,
		isHidden = true
	},
}

function M.getConfigurationWidgets(options)
	return configui.applyOptionsToConfigWidgets(configWidgets, options)
end

-- Off, the player is never climbing a ladder for libs/mechanisms, so it lets go, and the hands and arms are the game's.
configui.onCreateOrUpdate("physical_ladders", function(value)
	ladderEnabled = value == true
end)

-- New mechanisms start disabled; off, they let go and the rail points are the game's. The Dials and Switches (made in the Mechanisms
-- Dev Config) find nothing and let go too (railDial, shared by dialFacts and switchFacts).
configui.onCreateOrUpdate("physical_switches", function(value)
	for _, mechanism in ipairs(railPoints) do mechanism:setEnabled(value == true) end
	railDialsEnabled = value == true
end)

-- Adds the rail the player is in to the hands rails, or takes it off, and saves them.
configui.onUpdate(HANDS_RAIL_WIDGET, function(value)
	if currentRail.path == nil then return end
	handsRails[currentRail.path] = value == true or nil
	json.dump_file(HANDS_RAILS_FILE, handsRails, 4)
end)

-- Adds the rail the player is in to the roomscale rails, or takes it off, and saves them (roomscale follows on the next tick).
configui.onUpdate(ROOMSCALE_RAIL_WIDGET, function(value)
	if currentRail.path == nil then return end
	roomscaleRails[currentRail.path] = value == true or nil
	json.dump_file(ROOMSCALE_RAILS_FILE, roomscaleRails, 4)
end)

return M
