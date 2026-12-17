local uevrUtils = require("libs/uevr_utils")
local montage = require('libs/montage')
local ui = require('libs/ui')
local pawnModule = require('libs/pawn')
local helmet = require('helpers/helmet')
local input = require('libs/input')
local locomotion = require('helpers/locomotion')
local poiMarkers = require('helpers/poi_markers')
local telemeter = require('helpers/telemeter')
-- Per-interaction head (eye and helmet) offsets, set in the Head Adjust group
local headAdjust = require('helpers/head_adjust')
local configui = require('libs/configui')
local hands = require('libs/hands')
local ik = require('libs/ik')
local attachments = require('libs/attachments')
local controllers = require('libs/controllers')
local gestures = require('libs/gestures')
local reticule = require('libs/reticule')
local plugin = require('libs/core/plugin')
local mechanisms = require('libs/mechanisms')
local grip = require('libs/grip')
-- Physical driving in the rover (a libs/mechanisms mechanism)
local vehicle = require('helpers/vehicle')
-- Physical ladders (grip a rung and pull to climb)
local interaction = require('helpers/interaction')

local tutorial = require('libs/tutorial')
local t = tutorial.new({ openKey = "F4" })
t:forceInteractionAtStartup(true)
t:showOnce()

-- uevrUtils.setLogLevel(LogLevel.Debug)

-- uevrUtils.setDeveloperMode(true)
-- hands.enableConfigurationTool()
-- uevrUtils.profiler:toggle(true)
-- register_key_bind("F1", function()
--     uevrUtils.profiler:report("alpha")
-- end)

ui.init()
ui.setIsHeadLocked(true)
ui.setRequireWidgetVisibility(true)
montage.init()
input.init()
pawnModule.init()
attachments.init()
gestures.init()
reticule.init()
ik.init()

hands.setAutoCreateHands(false)
ik.setAutoCreateArms(false)

-- Startup VR settings (match the working 'clean' profile)
uevrUtils.setUEVRParam("VR_AimMethod", "0")
uevrUtils.setUEVRParam("VR_MovementOrientation", "0")
--uevrUtils.setUEVRParam("VR_DecoupledPitch", "false")
uevrUtils.setUEVRParam("VR_DecoupledPitchUIAdjust", "true")

-- near the top of main.lua
local function devOnly(widgets)
	return { __expand = true, values = uevrUtils.getDeveloperMode() and spliceableInlineArray(widgets) or {} }
end

local steadyWalkingCamera = true
local versionTxt = "v1.0.0"
local title = "The Invincible First Person Mod " .. versionTxt
local configDefinition = {
	{
		panelLabel = "The Invincible Config",
		saveFile = "the_invincible_config",
		layout = spliceableInlineArray
		{
			{ widgetType = "text", id = "title", label = title },
			{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "General" }, { widgetType = "begin_rect", },
                {
                    widgetType = "combo",
                    id = "hands_type",
                    label = "Hands Type",
                    selections = {"Hands Only", "IK Arms"},
                    initialValue = 1,
					width = 150
                },
				{
					widgetType = "checkbox",
					id = "head_adjust_steady_walk",
					label = "Steady Camera While Walking",
					initialValue = true
				},
			{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },

			{ widgetType = "new_line" },

			{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "Helmet" }, { widgetType = "begin_rect", },
				{
					widgetType = "drag_float3",
					id = "helmet_view_offset",
					label = "View Offset (Forward, Right, Up)",
					speed = 0.1,
					range = {-30, 30},
					initialValue = {0, 0, 0}
				},
				{
					widgetType = "drag_float3",
					id = "helmet_microphone_offset",
					label = "Microphone Offset (Forward, Right, Up)",
					speed = 0.05,
					range = {-10, 10},
					initialValue = {0, 0, 0}
				},
				{
					widgetType = "slider_int",
					id = "helmet_max_yaw_lag",
					label = "Max Turn Lag (degrees, 0 = off)",
					range = {0, 45},
					initialValue = 15
				},
			{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },

			{ widgetType = "new_line" },

			devOnly({
				{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "Head Adjust" }, { widgetType = "begin_rect", },
					expandArray(headAdjust.getConfigurationWidgets),
				{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },
				{ widgetType = "new_line" },
			}),

			{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "UI" }, { widgetType = "begin_rect", },
				expandArray(ui.getConfigurationWidgets, {{id="uevr_ui_reduceMotionSickness",isHidden=true}, {id="uevr_ui_headLockedUI",isHidden=true}}),
			{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },

			{ widgetType = "new_line" },

			{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "Input" }, { widgetType = "begin_rect", },
				expandArray(input.getConfigurationWidgets), --, {{id = "uevr_input_config_maxAngularDeviation", isHidden = true}}),
			{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },
			{ widgetType = "new_line" },
            
			devOnly({
			{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "Locomotion" }, { widgetType = "begin_rect", },
				expandArray(locomotion.getConfigurationWidgets),
			{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },
			{ widgetType = "new_line" },
			}),

			{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "Vehicle" }, { widgetType = "begin_rect", },
				expandArray(vehicle.getConfigurationWidgets),
			{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },

			{ widgetType = "new_line" },

			{ widgetType = "indent", width = 20 }, { widgetType = "text", label = "Interaction" }, { widgetType = "begin_rect", },
				expandArray(interaction.getConfigurationWidgets),
			{ widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },

			{ widgetType = "new_line" },

			-- { widgetType = "indent", width = 20 }, { widgetType = "text", label = "UI" }, { widgetType = "begin_rect", },
			-- 	expandArray(ui.getConfigurationWidgets),
			-- { widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },
			-- { widgetType = "new_line" },
			-- { widgetType = "indent", width = 20 }, { widgetType = "text", label = "Input" }, { widgetType = "begin_rect", },
			-- 	expandArray(input.getConfigurationWidgets,{{id="uevr_input_config_pawnRotationMode", isHidden=true},}),
			-- { widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },
			-- { widgetType = "new_line" },
			-- { widgetType = "indent", width = 20 }, { widgetType = "text", label = "Reticule" }, { widgetType = "begin_rect", },
			-- 	expandArray(reticule.getConfigurationWidgets,{{id="uevr_reticule_update_distance", initialValue=200},}),
			-- { widgetType = "end_rect", additionalSize = 12, rounding = 5 }, { widgetType = "unindent", width = 20 },
			-- { widgetType = "new_line" },
			-- { widgetType = "tree_node", id = "advanced_tree", label = "Advanced" },
			-- 	{ widgetType = "checkbox", id = "frame_compatibility", label = "Frame Compatibility", initialValue = false },
			-- 	{ widgetType = "checkbox", id = "disable_spell_icons", label = "Disable Spell Icons", initialValue = false },
			-- 	{
			-- 		widgetType = "checkbox",
			-- 		id = "use_auto_targeting",
			-- 		label = "Use Auto Targeting (this should normally be checked)",
			-- 		initialValue = true
			-- 	},
			-- { widgetType = "tree_pop" },
		}
	}
}

local status = {}
local HandsType = {
	Forearms = 1,
	IKArms = 2,
}

reticule.registerCustomTargetCallback(function()
	return controllers.getControllerLocation(2), controllers.getControllerRotation(2)
end)

ik.registerOnMeshCreatedCallback(function(meshComponentList, ikInstance)
    for i, meshComponent in ipairs(meshComponentList or {}) do
        meshComponent:SetCastShadow(false)
    end
end)

local function regenerateHands(value)
	--detach attachments first so they dont get "lost" when hands are destroyed
	attachments.detachGripAttachments(Handed.Right)
	attachments.detachGripAttachments(Handed.Left)

    hands.setAutoCreateHands(value == HandsType.Forearms)
    ik.setAutoCreateArms(value == HandsType.IKArms)

    hands.destroyHands()
    ik.destroyAll()

	if value == HandsType.Forearms then
		hands.regenerateHands()
	else
		--ik.regenerateArms()
	end
end

local function getHandComponents()
    local rightHandComponent = nil
   	local leftHandComponent = nil
	local handsType = configui.getValue("hands_type")
    if handsType == HandsType.None then
        rightHandComponent = controllers.getController(Handed.Right)
        leftHandComponent = controllers.getController(Handed.Left)
    elseif handsType == HandsType.Forearms then
        rightHandComponent = hands.getHandComponent(Handed.Right)
        leftHandComponent = hands.getHandComponent(Handed.Left)
    elseif handsType == HandsType.IKArms then
		-- The live rig's arms mesh (nil once the rig is destroyed), so a destroyed rig's mesh is never reused.
		local ikMesh = ik.getCurrentMesh()
		if uevrUtils.getValid(ikMesh) ~= nil then
			rightHandComponent = ikMesh
			leftHandComponent = ikMesh
		end
    end

    return rightHandComponent, leftHandComponent
end

-- true while the equipped item is the map (the pawn's EquipmentMap, EquipmentMap_BP_C), which goes in the left hand.
local function isMapEquipped()
	local equipped = uevrUtils.getValid(pawn, {"Current Equipment"})
	local map = uevrUtils.getValid(pawn, {"EquipmentMap"})
	return equipped ~= nil and map ~= nil and equipped:get_address() == map:get_address()
end

-- true while the map is equipped in slide mode (EquipmentMap_BP_C.IsInSlideMode). The game then shows only slides,
-- not the book: the slide on the map's Slides component (in the left hand) and the next slide in the
-- right hand (the map's BGSlide, which the game attaches to its own arms at RightHandProp).
local function isMapInSlideMode()
	return isMapEquipped() and pawn.EquipmentMap.IsInSlideMode == true
end

-- The trigger of the rail section the pawn is in (its active interaction with a rail trigger), or nil.
-- In a rail section the game holds the map and the tracker in the pawn's hands, so they stay on their
-- own actors instead of going in the mod's hands.
local function getRailTrigger()
	local trigger = uevrUtils.getValid(pawn, {"CurrentInteractionTrigger"})
	if trigger ~= nil and pawn.ActiveInteraction == true and trigger.Rails == true then
		return trigger
	end
	return nil
end

-- True while the player holds a prop in a rail section (the radio band dial, a power lever and the
-- like: the trigger's CurrentRailProp, set while Interact is held on it). The game turns the prop
-- with the view input, which the head aim injects replace outright (the controller's ViewDeltaX/Y
-- equal ViewDeltaX/Y_Inject even with the right stick pushed, measured 2026-11-30), so the injects
-- stop while a prop is held and the stick reaches it.
local function isHoldingRailProp()
	return uevrUtils.getValid(getRailTrigger(), {"CurrentRailProp"}) ~= nil
end

-- While the pawn carries a body in its arms (CarryBodyOnHands; the game draws the body and the arms
-- holding it), the mod's hands or IK arms are hidden. hands.lua and ik.lua poll this every 200 ms;
-- nil leaves the hands to the other callbacks (montage, ui, telemeter).
hands.registerIsHiddenCallback(function()
	if pawn ~= nil and pawn.CarryBodyOnHands == true then
		return true, 10
	end
	return nil
end)

-- An equipment actor's SkeletalMesh (the map's, the tracker's) belongs on that actor's root with no offset
-- (its blueprint default). A grip release can leave it with no parent at the world origin; put it back
-- (snap to target = zero offset). equipmentName: the pawn property holding the actor.
local function restoreEquipmentMeshIfDetached(equipmentName)
	local mesh = uevrUtils.getValid(pawn, {equipmentName, "SkeletalMesh"})
	local root = uevrUtils.getValid(pawn, {equipmentName, "RootComponent"})
	if mesh ~= nil and root ~= nil and mesh.AttachParent == nil then
		mesh:K2_AttachToComponent(root, uevrUtils.fname_from_string(""), 2, 2, 2, false)
	end
end

local function getRightMesh()
	-- The held tracker: the pawn's EquipmentController (Equipment_Tracker_BP_C) draws it with its
	-- SkeletalMesh component (Eq_Tracker_Rig). The pawn's Tracker_01_SM is only a hidden shadow mesh.
	-- The held detector (EquipmentDetector, EquipmentDetector_BP_C) likewise draws its SkeletalMesh.
	-- The carried telemeter goes in the hand through helpers/telemeter's own grip update.
	restoreEquipmentMeshIfDetached("EquipmentController")
	restoreEquipmentMeshIfDetached("EquipmentDetector")
	if isMapEquipped() or getRailTrigger() ~= nil then
		-- In slide mode the right hand holds the map's next slide.
		if getRailTrigger() == nil and isMapInSlideMode() then
			return uevrUtils.getValid(pawn, {"EquipmentMap", "BGSlide"})
		end
		return nil
		--return uevrUtils.getValid(pawn, {"Current Equipment", "SkeletalMesh"})
	end
	return uevrUtils.getValid(pawn, {"Current Equipment", "SkeletalMesh"})
end

-- The canteen (Bidon_BP_C, a quest prop) goes in the left hand while the pawn holds it. The game drives it as an
-- upper body event anim: the pawn's UpperEventAnim is 11 while the canteen is held, 12 while it is put away, then 0
-- (watched 2026-11-30). The canteen stays attached to the game's hands mesh (UpperBody - Hands, socket LeftHandProp)
-- the whole time, and the game hides the actor (bHidden) near the end of the put-away. UpperEventAnim alone may not
-- mean the canteen, so each grip update reads only that byte, and on entering 11 a single check looks for a canteen on
-- that socket. Only a canteen found there goes in the hand, until it is hidden or the event ends.
local CANTEEN_CLASS = "BlueprintGeneratedClass /Game/Quests/Excavation/QuestActors/Bidon_BP.Bidon_BP_C"
local CANTEEN_HELD_EVENT = 11
local CANTEEN_PUT_AWAY_EVENT = 12

-- The shown canteen whose root is on the game's hands mesh at LeftHandProp, or nil.
local function findCanteenInGameHand()
	local handsMesh = uevrUtils.getValid(pawn, {"UpperBody - Hands"})
	local canteenClass = handsMesh ~= nil and uevrUtils.getClassIfLoaded(CANTEEN_CLASS) or nil
	if canteenClass == nil then
		return nil
	end
	local handsAddress = handsMesh:get_address()
	for _, canteen in ipairs(canteenClass:get_objects_matching(false) or {}) do
		local root = uevrUtils.getValid(canteen, {"RootComponent"})
		local parent = root ~= nil and uevrUtils.getValid(root, {"AttachParent"}) or nil
		local socket = root ~= nil and root.AttachSocketName or nil
		if parent ~= nil and parent:get_address() == handsAddress and canteen.bHidden ~= true
			and socket ~= nil and socket.to_string ~= nil and socket:to_string() == "LeftHandProp" then
			return canteen
		end
	end
	return nil
end

-- The root of the canteen the pawn holds, or nil. status.canteenEvent is the last UpperEventAnim seen and
-- status.canteen the canteen found on entering CANTEEN_HELD_EVENT (kept through the put-away).
local function getHeldCanteenRoot()
	local event = pawn ~= nil and pawn.UpperEventAnim or nil
	if event ~= status.canteenEvent then
		status.canteenEvent = event
		if event == CANTEEN_HELD_EVENT then
			if uevrUtils.getValid(status.canteen) == nil then
				status.canteen = findCanteenInGameHand()
				uevrUtils.print("[Canteen] upper event " .. tostring(event) .. ": " .. (status.canteen ~= nil and "canteen in hand" or "no canteen on LeftHandProp"))
			end
		elseif event ~= CANTEEN_PUT_AWAY_EVENT then
			status.canteen = nil
		end
	end
	local canteen = uevrUtils.getValid(status.canteen)
	if canteen == nil or canteen.bHidden == true then
		return nil
	end
	return uevrUtils.getValid(canteen, {"RootComponent"})
end
------------------------------- End canteen --------------------------------

local function getLeftMesh()
	restoreEquipmentMeshIfDetached("EquipmentMap")
	local canteenRoot = getHeldCanteenRoot()
	if canteenRoot ~= nil then
		return canteenRoot
	end
	if isMapEquipped() and getRailTrigger() == nil then
		-- In slide mode the left hand holds only the shown slide: the map's Slides component (Slides > BrowsedSlide >
		-- SlideFrame), whose attachment offsets are its own, apart from the book's. The book stays on the map.
		if isMapInSlideMode() then
			return uevrUtils.getValid(pawn, {"EquipmentMap", "Slides"})
		end
		--return nil
		return uevrUtils.getValid(pawn, {"Current Equipment", "SkeletalMesh"})
	end
	return nil
end

local defaultAttachOptions = {
	detachFromOriginOnGrip = false,
	maintainWorldPositionOnDetachFromOrigin = true,
	detachFromParentOnRelease = true,
	maintainWorldPositionOnDetachFromParent = true,
	reattachToOriginOnRelease = true,
	restoreTransformToOriginOnReattach = true,
	useZeroTransformOnReattach = false,
	allowChildVisibilityHandling = false,
	allowChildHiddenInGameHandling = false,
	allowRenderInMainPassHandling = false,
	useCurrentAttachedSocketName = false,
	--allowMobiltyChange = true,
}
telemeter.init(defaultAttachOptions)
attachments.registerOnGripUpdateCallback(function()
	local rightMesh = getRightMesh()
	local leftMesh = getLeftMesh()
    local rightSocket = "RightHandProp"
    local leftSocket = "LeftHandProp"

	local rightHandComponent, leftHandComponent = getHandComponents()
    return rightHandComponent and rightMesh, rightHandComponent, rightSocket, leftHandComponent and leftMesh, leftHandComponent, leftSocket, defaultAttachOptions

end)

-- The game never shows the book in slide mode (its arm pose keeps it out of view), but without that pose it can
-- be in plain view. While in slide mode, hide the book mesh alone (not its children, so a slide still on it
-- stays) and give it back its visibility after. status.slideHiddenBook: {mesh, address, wasVisible} of the book this hid.
uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	-- The reticule shows only while the map is open (equipped, in book or slide mode).
	reticule.setHidden(not isMapEquipped())

	-- The map's VisibilityBlocker box (on the book's Map_body bone) has bHiddenInGame off, so its outline is drawn
	-- wherever the book is held. Hiding it changes only that drawing, not its collision.
	local blocker = isMapEquipped() and uevrUtils.getValid(pawn, {"EquipmentMap", "VisibilityBlocker"}) or nil
	if blocker ~= nil and blocker.bHiddenInGame == false then
		blocker:SetHiddenInGame(true, false)
	end

	local mesh = isMapInSlideMode() and uevrUtils.getValid(pawn, {"EquipmentMap", "SkeletalMesh"}) or nil
	local hidden = status.slideHiddenBook
	if hidden ~= nil and (mesh == nil or mesh:get_address() ~= hidden.address) then
		if uevrUtils.getValid(hidden.mesh) ~= nil then
			hidden.mesh:SetVisibility(hidden.wasVisible, false)
		end
		status.slideHiddenBook = nil
	end
	if mesh ~= nil then
		if status.slideHiddenBook == nil then
			status.slideHiddenBook = {mesh = mesh, address = mesh:get_address(), wasVisible = mesh.bVisible == true}
		end
		if mesh.bVisible == true then
			mesh:SetVisibility(false, false)
		end
	end

	-- The game makes the map's whole Slides tree visible with the book whenever the map is equipped, in book mode too
	-- (watched 2026-12-01). Its arm pose keeps them out of view, but with the book in the hand they show beside it,
	-- in a rail section too (the book on the game's arms in RailTrigger_Lost, watched 2026-12-17).
	-- The game also leaves them visible once the map is put away, with BGSlide still on its arms at RightHandProp
	-- after slide mode, where the tracker's arm pose brings it into view (watched 2026-12-03). So outside slide mode,
	-- hide them in game (bHiddenInGame, which the game leaves alone), and show them again for slide mode. In a rail
	-- section the map's own IsInSlideMode decides, since the game holds the map there itself. BGSlide is handled apart
	-- from Slides because slide mode moves it to the game's arms. status.slidesHidden: true while this hid them.
	local hideSlides
	if getRailTrigger() ~= nil then
		local map = uevrUtils.getValid(pawn, {"EquipmentMap"})
		hideSlides = not (map ~= nil and map.IsInSlideMode == true)
	else
		hideSlides = not isMapInSlideMode()
	end
	if hideSlides or status.slidesHidden == true then
		for _, name in ipairs({"Slides", "BGSlide"}) do
			local slide = uevrUtils.getValid(pawn, {"EquipmentMap", name})
			if slide ~= nil and slide.bHiddenInGame ~= hideSlides then
				slide:SetHiddenInGame(hideSlides, true)
			end
		end
		status.slidesHidden = hideSlides
	end
end)

local function cleanup()
    if status.pauseMenuShown ~= nil then
        ui.removeViewportWidget(status.pauseMenuShown)
    end
    status = {}
end

-- The hands attach to the motion controllers when created, and libs/controllers creates the new level's
-- controllers in its own level change callback (priority 0). The global on_level_change runs before all
-- of those, so hands created there found no controller and stayed at the world origin. Priority -10 runs
-- this after the controllers exist.
uevrUtils.registerLevelChangeCallback(function(level, levelName)
	--print("on_level_change ", level, levelName)
    cleanup()
    regenerateHands(configui.getValue("hands_type") or 1)
end, -10)
-- Fraction of the remaining aim error the game is asked to correct each frame.
local AIM_GAIN = 0.8
-- Degrees the rendered camera may differ from the player view before this script treats the
-- camera as owned by something else (cutscene, menu camera) and leaves it alone.
local CAMERA_MATCH_TOLERANCE = 1.0

-- Head aim is only wanted in the rail sections where the game shows circles the player moves
-- the dot crosshair onto before pressing interact. A rail section is the pawn's active
-- interaction with a rail trigger (CurrentInteractionTrigger.Rails). A circle is a hint in the
-- InteractionHintManager widget's InteractionPointHints panel owned by anything other than the
-- player's own interaction point. Circles hide between steps and also show while walking, so
-- head aim turns on at the first circle of a rail section and stays on until it ends.
local HINT_MANAGER_CLASS = "WidgetBlueprintGeneratedClass /Game/Blueprints/UI_Manager/Widgets/InteractionHintManager_WidgetBP.InteractionHintManager_WidgetBP_C"
-- Address of the rail trigger whose section has shown a circle, or nil.
local circleRailTrigger = nil

local function isCircleVisible(pawn)
	local hintManagerClass = uevrUtils.getClassIfLoaded(HINT_MANAGER_CLASS)
	local hintManager = hintManagerClass ~= nil and hintManagerClass:get_first_object_matching(false) or nil
	local panel = hintManager ~= nil and hintManager.InteractionPointHints or nil
	if panel == nil then
		return false
	end
	local playerPoint = pawn.PlayerInteractionPoint
	for i = 0, panel:GetChildrenCount() - 1 do
		local hint = panel:GetChildAt(i)
		local owner = hint ~= nil and hint:IsVisible() == true and hint.OwnerInteractionComponent or nil
		if owner ~= nil and (playerPoint == nil or owner:get_address() ~= playerPoint:get_address()) then
			return true
		end
	end
	return false
end

-- Rail steps the mod takes for the player: rail trigger name -> camera node names whose first
-- connection is followed as soon as the rail has arrived at the node. The landing hatch
-- (RailCam_Landing_3 -> 4) wants a look at a point at the player's feet, which the headset view
-- cannot reach.
local AUTO_RAIL_STEPS = {
	RailTrigger_Landing = { RailCam_Landing_3 = true },
}
-- Address of the current rail trigger and its AUTO_RAIL_STEPS entry (nil for every other rail,
-- which then costs one compare per tick), the current camera node's address, and whether its
-- step is still to be taken.
local autoRailTrigger = nil
local autoRailSteps = nil
local autoRailNode = nil
local autoRailPending = false

local function updateAutoRailStep(trigger)
	local triggerAddress = trigger ~= nil and trigger:get_address() or nil
	if triggerAddress ~= autoRailTrigger then
		autoRailTrigger = triggerAddress
		autoRailSteps = trigger ~= nil and AUTO_RAIL_STEPS[trigger:get_fname():to_string()] or nil
		autoRailNode = nil
		autoRailPending = false
	end
	if autoRailSteps == nil then
		return
	end
	local node = uevrUtils.getValid(trigger, {"CurrentCameraNode"})
	local address = node ~= nil and node:get_address() or nil
	if address ~= autoRailNode then
		autoRailNode = address
		autoRailPending = node ~= nil and autoRailSteps[node:get_fname():to_string()] == true
	end
	-- Wait for the blend into the node to finish; ChangeRailNode restarts the timer at 0.
	if not autoRailPending or trigger["Blending Timer"] < trigger["Blending Time"] then
		return
	end
	autoRailPending = false
	-- Connections is a TArray of structs, which native Lua cannot read, and its element goes
	-- straight back in as ChangeRailNode's Next Node, so both go through the plugin bridge.
	local connection = plugin.getProperty(node, "Connections[0]")
	local nextNode = nil
	if type(connection) == "table" then
		for key, value in pairs(connection) do
			if type(key) == "string" and key:find("^NextCameraNode") then
				nextNode = value
			end
		end
	end
	if nextNode == nil then
		uevrUtils.print("[AutoRail] no next node on " .. node:get_fname():to_string())
		return
	end
	-- The game's own node change (the Interact press's path): plays the connection's
	-- transition animation and takes the next node's view limits.
	plugin.executeFunction(trigger, "ChangeRailNode", connection, nextNode["View params"])
	uevrUtils.print("[AutoRail] " .. node:get_fname():to_string() .. " -> " .. nextNode:get_fname():to_string())
end

uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	local trigger = getRailTrigger()
	updateAutoRailStep(trigger)
	-- if status.trigger ~= trigger then
	-- 	status.trigger = trigger
	-- 	uevrUtils.setIsInCutsceneOverride(trigger ~= nil)
	-- end
	if status.isInteracting ~= pawn.ActiveInteraction then --and getRailTrigger() == nil then
		status.isInteracting = pawn.ActiveInteraction
		uevrUtils.setIsInCutsceneOverride(pawn.ActiveInteraction)
	end
	if trigger == nil then
		circleRailTrigger = nil
		return
	end
	local address = trigger:get_address()
	if circleRailTrigger ~= address then
		circleRailTrigger = isCircleVisible(pawn) and address or nil
	end
end)

-- F3 flips head aim from whatever state it is in now. nil = automatic (circle gate) until the
-- first F3 press; after that true = forced on, false = forced off.
local headAimOverride = nil

local active = false
local injecting = false
-- true while the rendered camera is the player view (set by the stereo pass below).
local playerView = false
-- true while walking (player view, head aim off): the view renders from level pitch and the
-- game view's pitch is steered to the head pitch, so the game's aim and hover follow the head
-- up and down. The stick's up/down is blocked, so nothing else pitches the game view.
local pitchFollow = false
-- Final rendered view rotation (world) from the last stereo pass, while active or pitchFollow.
local gazePitch = nil
local gazeYaw = nil

local function normalizeAngle(angle)
	return (angle + 180) % 360 - 180
end

local function log(message)
	uevrUtils.print("[HeadAim] " .. message)
end

local function getPlayerController()
	local playerController = uevrUtils.get_player_controller()
	if playerController ~= nil and playerController.ViewLocalResultX ~= nil then
		return playerController
	end
	return nil
end

-- The pawn root can stay at zero yaw while the game's walking view turns.
local turnRig, solveHeadYaw, turnStep
ik.setShoulderYawProvider(function(rig)
	local pc = getPlayerController()
	if pc and pc.ViewWorldResultX ~= nil then
		local viewYaw = pc.ViewWorldResultX
		local previous = rig.invPreviousViewYaw
		rig.invPreviousViewYaw = viewYaw
		if locomotion.isWalkingStickTurn() and previous ~= nil then
			local step = normalizeAngle(viewYaw - previous)
			if math.abs(step) > 0.01 and math.abs(step) < 12 then
				local head = controllers.getControllerRotation(2)
				if head then
					turnRig, solveHeadYaw, turnStep = rig, head.Yaw, step
				end
			end
		end
		return viewYaw - locomotion.getViewOffset()
	end
end)

uevrUtils.registerPostCalculateStereoViewCallback(function()
	local rig = turnRig
	turnRig = nil
	if rig == nil or not locomotion.isWalkingStickTurn() then return end
	local head = controllers.getControllerRotation(2)
	if head == nil then return end
	-- Apply only the tracked yaw advance in the direction and extent of this stick turn.
	local advance = normalizeAngle(head.Yaw - solveHeadYaw)
	local correction = turnStep > 0 and math.max(0, math.min(advance, turnStep))
		or math.min(0, math.max(advance, turnStep))
	rig:setShoulderTurnOffset(correction)
end)

-- The game scales view input by the pawn's MaxViewSpeed, which its stamina system lowers while sprinting
-- (measured 2026-11-30: 1.0 down to about 0.25 by the end of a sprint, back to 1.0 on stopping). The head
-- has to turn the view one to one, so the injects are divided by it; stamina itself is left alone. Values
-- near 0 are clamped so a stopped view never turns an inject into a huge jump.
local MIN_VIEW_SPEED = 0.1

local function getViewSpeedCompensation()
	local player = uevrUtils.getValid(pawn)
	local speed = player ~= nil and player.MaxViewSpeed or nil
	if type(speed) ~= "number" then
		return 1
	end
	return 1 / math.max(speed, MIN_VIEW_SPEED)
end

local function setInject(playerController, yawDelta, pitchDelta)
	playerController.ViewDeltaX_Inject = yawDelta
	playerController.ViewDeltaY_Inject = pitchDelta
end

local function setActive(value, reason)
	if active ~= value then
		active = value
		log((value and "active" or "inactive") .. " (" .. reason .. ")")
	end
	if not value then
		gazePitch = nil
		gazeYaw = nil
	end
end

-- While walking, input.lua's body yaw adapter owns the yaw inject, so only the pitch is cleared.
local function stopInjecting(playerController)
	if injecting and playerController ~= nil then
		if pitchFollow then
			playerController.ViewDeltaY_Inject = 0
		else
			setInject(playerController, 0, 0)
		end
	end
	injecting = false
end

local function stopWalking()
	pitchFollow = false
end

-- input.lua's body yaw adapter calls this first in every early stereo view, with the game camera's
-- rotation. Returns WALKING while walking (input.lua then sets the yaw from the pawn and the head),
-- otherwise PASSIVE (input.lua only keeps the pawn's turn in the view).
-- true while the game renders through the pawn's own camera actor (not a cutscene or other camera).
local function isPlayerCameraView(playerController)
	local playerCamera = uevrUtils.getValid(pawn, {"PlayerCameraActor"})
	local viewTarget = playerCamera ~= nil and playerController:GetViewTarget() or nil
	return viewTarget ~= nil and viewTarget:get_address() == playerCamera:get_address()
end

local function getViewMode(rotation)
	-- Keep the authored camera unless this view qualifies for grounded walking placement.
	input.setHMDOffsetDisabled(true)
	helmet.setCameraYaw(rotation.y)
	local playerController = getPlayerController()
	if playerController == nil then
		playerView = false
		stopWalking()
		helmet.setEnabled(false)
		setActive(false, "no player controller")
		return input.BodyYawAdapterMode.PASSIVE
	end

	local yawDifference = normalizeAngle(rotation.y - playerController.ViewWorldResultX)
	local pitchDifference = normalizeAngle(rotation.x - playerController.ViewWorldResultY)
	if math.abs(yawDifference) > CAMERA_MATCH_TOLERANCE or math.abs(pitchDifference) > CAMERA_MATCH_TOLERANCE then
		playerView = false
		stopWalking()
		-- The game blends its own camera to an interaction's start view (climbing down: about 8 degrees
		-- of yaw and 15 of pitch, closing over about 0.5 s, measured 2026-11-30). The helmet stays on
		-- the head while that camera is still the pawn's; another camera (cutscene) releases it.
		helmet.setEnabled(isPlayerCameraView(playerController))
		setActive(false, "camera is not the player view")
		return input.BodyYawAdapterMode.PASSIVE
	end
	playerView = true
	-- Without head aim the game view's yaw stays with the pawn (or follows the head with
	-- viewYawFollow), and the pawn turns at the helmet's yaw limit. The game view's pitch follows
	-- the head (pitchFollow), so the view renders from level pitch.
	-- A held rail prop takes the rail view below, whose injects stop (isHoldingRailProp), instead of
	-- walking, which would also take the right stick's X for snap turn
	if not isHoldingRailProp()
		and (headAimOverride == false or (headAimOverride ~= true and circleRailTrigger == nil)) then
		helmet.setEnabled(true)
		setActive(false, headAimOverride == false and "forced off by F3" or "no circle in a rail section")
		pitchFollow = true
		if steadyWalkingCamera then
			local player = uevrUtils.getValid(pawn)
			if player ~= nil and player.ActiveInteraction ~= true and isPlayerCameraView(playerController) then
				local movement = player.CharacterMovement
				if movement ~= nil and movement.MovementMode == 1 then -- MOVE_Walking
					input.setHMDOffsetDisabled(false)
				end
			end
		end
		rotation.x = 0
		return input.BodyYawAdapterMode.WALKING
	end
	stopWalking()
	-- In a rail section the helmet follows the head too
	helmet.setEnabled(getRailTrigger() ~= nil)
	setActive(true, "camera is the player view")

	rotation.x = 0
	rotation.y = rotation.y - playerController.ViewLocalResultX
	rotation.z = 0
	return input.BodyYawAdapterMode.PASSIVE
end

uevrUtils.registerPostCalculateStereoViewCallback(function(device, view_index, world_to_meters, position, rotation, is_double)
	if active or pitchFollow then
		gazePitch = rotation.x
		gazeYaw = rotation.y
	end
end)

uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	local playerController = getPlayerController()
	if playerController == nil then
		injecting = false
		return
	end
	if (not active and not pitchFollow) or gazeYaw == nil or gazePitch == nil or isHoldingRailProp() then
		stopInjecting(playerController)
		return
	end

	local yawScale = playerController.InputYawScale
	local pitchScale = playerController.InputPitchScale
	if yawScale == nil or pitchScale == nil or yawScale == 0 or pitchScale == 0 then
		stopInjecting(playerController)
		return
	end

	-- Head aim steers the yaw to the gaze. While walking, input.lua's body yaw adapter sends the yaw
	-- (turnPawn below).
	local compensation = getViewSpeedCompensation()
	if active then
		playerController.ViewDeltaX_Inject = AIM_GAIN * normalizeAngle(gazeYaw - playerController.ViewWorldResultX) * compensation / yawScale
	end
	local pitchError = normalizeAngle(gazePitch - playerController.ViewWorldResultY)
	playerController.ViewDeltaY_Inject = AIM_GAIN * pitchError * compensation / pitchScale
	injecting = true
end)

-- input.lua's body yaw adapter calls this every pre-engine tick while walking: turns the pawn by
-- deltaYaw degrees through the game's view input, plus the view yaw follow's step. The game keeps
-- the last value it was given (measured 2026-11-24), so 0 is written too. A 30 degree inject is
-- applied in full in one tick, so snap turns go through here as well.
local function turnPawn(deltaYaw, alignYaw, headYaw)
	local playerController = getPlayerController()
	local yawScale = playerController ~= nil and playerController.InputYawScale or nil
	if yawScale == nil or yawScale == 0 then
		return false
	end
	local viewStep = locomotion.update(headYaw)
	if viewStep == nil then
		-- The right stick is turning, which needs the inject at 0; input.lua sends the turn later
		playerController.ViewDeltaX_Inject = 0
		return false
	end
	playerController.ViewDeltaX_Inject = (deltaYaw + viewStep) * getViewSpeedCompensation() / yawScale
	-- The pawn faces the game view yaw minus the view offset; the helmet measures its yaw limit from there.
	helmet.setBodyYawOffset(-locomotion.getViewOffset())
	helmet.onPawnAligned(alignYaw)
	return true
end

input.setBodyYawAdapter({
	getMode = getViewMode,
	turn = turnPawn,
	getViewOffset = locomotion.getViewOffset,
})

-- The game letterboxes rail sequences (such as the opening) and other cinematics with black bars,
-- which UEVR shows as black strips across the UI. Turn them off the same way the game's own
-- accessibility setting does, and turn them off again whenever the game re-enables them (for
-- example after a level load recreates the UI manager).
local UI_MANAGER_CLASS = "BlueprintGeneratedClass /Game/Blueprints/UI_Manager/Blueprints/UI_Manager_BP.UI_Manager_BP_C"
-- The bars themselves are the CinematicBars overlay in the InteractionHintManager widget, which
-- ToggleCinematicBlackBars shows. The game keeps turning the rails setting back on, and clearing it
-- neither hides bars already on screen nor covers cinematics outside rails, so the overlay is also
-- collapsed on every tick that it would show.
local cinematicBars = nil

local function disableRailCinematicBars()
	if uevrUtils.getValid(cinematicBars) == nil then
		local hintManagerClass = uevrUtils.getClassIfLoaded(HINT_MANAGER_CLASS)
		local hintManager = hintManagerClass ~= nil and hintManagerClass:get_first_object_matching(false) or nil
		cinematicBars = uevrUtils.getValid(hintManager, {"CinematicBars"})
	end
	local uiManagerClass = uevrUtils.getClassIfLoaded(UI_MANAGER_CLASS)
	if uiManagerClass == nil then
		return
	end
	local uiManager = uiManagerClass:get_first_object_matching(false)
	if uiManager == nil or uiManager.CinematicBarsInRailsEnabled ~= true then
		return
	end
	uiManager:SetCinematicBarsInRails(false)
	log("rail cinematic bars disabled")
end

setInterval(1000, disableRailCinematicBars)

uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	local bars = uevrUtils.getValid(cinematicBars)
	-- ESlateVisibility.Collapsed
	if bars ~= nil and bars:GetVisibility() ~= 1 then
		bars:SetVisibility(1)
	end
end)

-- The game's loading screen widget fades a full-screen black image (its loadingBackground) in and out
-- around loads: FadeInBlackScreen / FadeOutBlackScreen animate the image's RenderOpacity while the widget
-- stays in the viewport (measured 2026-11-30: 1.0 to 0.0 over about 2 s after a loading comic). In VR that
-- is a black square floating in the world, so while any of it shows the whole view fades to black through
-- the ui fadeCamera state. The widget belongs to the game instance, so it is found once and kept.
local LOADING_WIDGET_CLASS = "WidgetBlueprintGeneratedClass /Game/Hud/MainHUD/Loading_WidgetBP.Loading_WidgetBP_C"
local LOADING_BLACK_SCREEN_FADE_PRIORITY = 10
local loadingBlackScreen = nil
local loadingBlackScreenShown = false

local function findLoadingBlackScreen()
	if uevrUtils.getValid(loadingBlackScreen) ~= nil then
		return
	end
	local loadingWidgetClass = uevrUtils.getClassIfLoaded(LOADING_WIDGET_CLASS)
	local loadingWidget = loadingWidgetClass ~= nil and loadingWidgetClass:get_first_object_matching(false) or nil
	loadingBlackScreen = uevrUtils.getValid(loadingWidget, {"loadingBackground"})
end

setInterval(1000, findLoadingBlackScreen)

uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	local image = uevrUtils.getValid(loadingBlackScreen)
	local shown = image ~= nil and (image.RenderOpacity or 0) > 0
	if shown ~= loadingBlackScreenShown then
		loadingBlackScreenShown = shown
		poiMarkers.setLoading(shown)
		-- nil clears the custom state, leaving fadeCamera to the widget and game state settings
		ui.setCustomState("fadeCamera", shown or nil, LOADING_BLACK_SCREEN_FADE_PRIORITY)
		ui.forceUpdate()
	end
end)

-- The pause menu is MainHUD's CanvasInGameMenu, and MainHUD never leaves the viewport, so ui.lua cannot see
-- the menu as a screen of its own. While the canvas shows (Visibility 1 = Collapsed, 2 = Hidden) it is added
-- as a custom viewport widget, so the UI config lists it (as CanvasPanel) with its own settings.
-- status.pauseMenuCanvas is that canvas, looked up again when missing (status is cleared on level change),
-- and status.pauseMenuShown the canvas while it is added.
local MAIN_HUD_CLASS = "WidgetBlueprintGeneratedClass /Game/Hud/MainHUD/MainHUD_WidgetBP.MainHUD_WidgetBP_C"

setInterval(100, function()
	if uevrUtils.getValid(status.pauseMenuCanvas) == nil then
		local hudClass = uevrUtils.getClassIfLoaded(MAIN_HUD_CLASS)
		local hud = hudClass ~= nil and hudClass:get_first_object_matching(false) or nil
		status.pauseMenuCanvas = uevrUtils.getValid(hud, {"CanvasInGameMenu"})
	end
	local canvas = uevrUtils.getValid(status.pauseMenuCanvas)
	local visibility = canvas ~= nil and canvas.Visibility or 2
	local shown = (visibility ~= 1 and visibility ~= 2) and canvas or nil
	if shown ~= status.pauseMenuShown then
		if status.pauseMenuShown ~= nil then
			ui.removeViewportWidget(status.pauseMenuShown)
		end
		if shown ~= nil then
			ui.addViewportWidget(shown)
		end
		status.pauseMenuShown = shown
		ui.forceUpdate()
	end
end)

-- The game's head bobbing moves the camera without the head moving, which causes nausea in VR. Turn on
-- the player character's own HackForceHeadbobingDisabled switch rather than zeroing PlayerHeadBobing
-- (the menu setting) so stamina, breathing and the saved settings are left alone. Checked every tick
-- because a new player character spawns with it off; other pawns lack the property (nil) and are skipped.
uevrUtils.registerPreEngineTickCallback(function(engine, delta)
	local player = uevrUtils.getValid(pawn)
	if player ~= nil and player.HackForceHeadbobingDisabled == false then
		player.HackForceHeadbobingDisabled = true
	end
end)

-- Item gestures (libs/gestures). Each grab fires once, on the frame its grip goes down:
--   right grip over the right shoulder (the ear grab)  carries the telemeter in the right hand, or puts it away;
--     with the tracker or detector in the hand it puts that away (as the holster does) and carries the telemeter
--   right grip with the controller pointing down (holster)  puts away the tracker or detector in the hand
--     (taps its own DPad button), or takes out the tracker (DPad right) and puts away a carried telemeter
--   any other right grip while the tracker or detector is in the hand  switches to the other one, unless the
--     grip went to something else (a mechanism, an item grab: libs/grip's owner of the press)
--   left grip over the left shoulder  taps DPad down
-- While the telemeter is in the right hand, bringing that hand to the eyes taps DPad up to use it, and
-- taking it away taps DPad up again to stop (helpers/telemeter).
--   right trigger with the controller in front of the eyes (the eye zone)  taps Start (the pause menu),
--   except while the telemeter is held at the eyes
local GESTURE_TAP_SECONDS = 0.15

-- The game's button for each item the right hand switches between. Each button takes out its own item, puts it
-- away when it is already out, and switches straight to it from the other one (tested live 2026-12-12).
local HAND_ITEM_BUTTONS = {tracker = XINPUT_GAMEPAD_DPAD_RIGHT, detector = XINPUT_GAMEPAD_DPAD_LEFT}

-- Button -> os.clock() time its tap ends.
local buttonTaps = {}
-- The right grip as the last input frame saw it, so a switch happens once per press.
local rightGripWasDown = false

local function tapButton(button)
	buttonTaps[button] = os.clock() + GESTURE_TAP_SECONDS
end

-- A short pulse on the hand whose gesture took out, put away or switched an item.
local ITEM_HAPTIC = {duration = 0.05, frequency = 1000, amplitude = 0.4}

-- "tracker" or "detector" while that is the equipped item (in the right hand), else nil.
local function getEquippedHandItem()
	local equipped = uevrUtils.getValid(pawn, {"Current Equipment"})
	if equipped == nil then
		return nil
	end
	local address = equipped:get_address()
	local tracker = uevrUtils.getValid(pawn, {"EquipmentController"})
	if tracker ~= nil and tracker:get_address() == address then
		return "tracker"
	end
	local detector = uevrUtils.getValid(pawn, {"EquipmentDetector"})
	if detector ~= nil and detector:get_address() == address then
		return "detector"
	end
	return nil
end

uevrUtils.registerOnPreInputGetStateCallback(function(retval, user_index, state)
	if user_index ~= 0 then
		return
	end
	-- Called every frame for both hands, so each detector keeps its grip-down state.
	local _, _, _, rightShoulderGrab = gestures.getHeadGestures(state, Handed.Right, false)
	local _, _, _, leftShoulderGrab = gestures.getHeadGestures(state, Handed.Left, false)
	local rightHolster = gestures.detectGestureWithState(gestures.Gesture.HOLSTER, state, Handed.Right, false)
	-- The gestures above fire only on a grip's first frame, so a press that starts without one is a plain grip.
	local rightGripDown = uevrUtils.isButtonPressed(state, XINPUT_GAMEPAD_RIGHT_SHOULDER)
	local rightGripStarted = rightGripDown and not rightGripWasDown
	rightGripWasDown = rightGripDown
	local handItem = (rightShoulderGrab or rightHolster or rightGripStarted) and getEquippedHandItem() or nil

	if rightShoulderGrab then
		if handItem ~= nil then
			-- Switch to the telemeter: put the item away; the telemeter goes in the hand once nothing is equipped.
			tapButton(HAND_ITEM_BUTTONS[handItem])
			telemeter.setCarried(true)
		else
			telemeter.toggleCarry()
		end
		uevrUtils.triggerHapticVibration(Handed.Right, 0, ITEM_HAPTIC.duration, ITEM_HAPTIC.frequency, ITEM_HAPTIC.amplitude)
	elseif rightHolster then
		if handItem == nil then
			-- Taking out the tracker takes the hand from a carried telemeter.
			telemeter.setCarried(false)
		end
		tapButton(HAND_ITEM_BUTTONS[handItem] or HAND_ITEM_BUTTONS.tracker)
		uevrUtils.triggerHapticVibration(Handed.Right, 0, ITEM_HAPTIC.duration, ITEM_HAPTIC.frequency, ITEM_HAPTIC.amplitude)
	elseif rightGripStarted and handItem ~= nil and grip.getOwner(Handed.Right) == nil then
		tapButton(handItem == "tracker" and HAND_ITEM_BUTTONS.detector or HAND_ITEM_BUTTONS.tracker)
		uevrUtils.triggerHapticVibration(Handed.Right, 0, ITEM_HAPTIC.duration, ITEM_HAPTIC.frequency, ITEM_HAPTIC.amplitude)
	end
	if leftShoulderGrab then
		tapButton(XINPUT_GAMEPAD_DPAD_DOWN)
		uevrUtils.triggerHapticVibration(Handed.Left, 0, ITEM_HAPTIC.duration, ITEM_HAPTIC.frequency, ITEM_HAPTIC.amplitude)
	end
	if telemeter.updateAtEyes() then
		tapButton(XINPUT_GAMEPAD_DPAD_UP)
	end
	local rightEyeTrigger = gestures.detectGestureWithState(gestures.Gesture.EYE_ZONE_TRIGGER, state, Handed.Right, false)
	if rightEyeTrigger and not telemeter.isAtEyes() then
		tapButton(XINPUT_GAMEPAD_START)
	end

	local now = os.clock()
	for button, endTime in pairs(buttonTaps) do
		if now < endTime then
			uevrUtils.pressButton(state, button)
		else
			buttonTaps[button] = nil
		end
	end
end)

-- Registered before configui.create, which reports the saved values while it loads them.
configui.onCreateOrUpdate("head_adjust_steady_walk", function(value)
	steadyWalkingCamera = value == true
end)

configui.onCreateOrUpdate("helmet_view_offset", function(value)
	helmet.setViewOffset(value.x, value.y, value.z)
end)
configui.onCreateOrUpdate("helmet_microphone_offset", function(value)
	helmet.setMicrophoneOffset(value.x, value.y, value.z)
end)
configui.onCreateOrUpdate("helmet_max_yaw_lag", function(value)
	helmet.setMaxYawLag(value)
end)

-- The right stick's up/down does not pitch the player view: the headset does. The stick would
-- also tilt the helmet, which hangs off the game camera.
uevrUtils.registerOnInputGetStateCallback(function(retval, user_index, state)
	if playerView then
		state.Gamepad.sThumbRY = 0
	end
end)

configui.onUpdate("hands_type", function(value)
    regenerateHands(value)
end)

-- After helpers/vehicle has made its mechanism: loads the saved hand spots and, in developer mode, the Mechanisms Dev Config.
mechanisms.init()

configui.create(configDefinition)

uevr.params.sdk.callbacks.on_script_reset(function()
	-- The game keeps the last inject it was given (measured 2026-11-24), so clear both, whoever
	-- wrote them; a yaw step left behind would keep turning the pawn.
	local playerController = getPlayerController()
	if playerController ~= nil then
		setInject(playerController, 0, 0)
	end
	injecting = false
end)


