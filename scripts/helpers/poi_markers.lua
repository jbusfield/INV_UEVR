-- The Invincible: eye markers locked to their places in the world.
--
-- The game marks points of interest with an eye on the HUD: an InteractionHint_Universal_WidgetBP_C
-- in the InteractionHintManager's InteractionPointHints panel whose OwnerInteractionComponent is an
-- interaction point (a subclass of InteractionPoint_SceneComponent: Lookat, Trigger, RailProp and others).
-- With UEVR's UI Follows View on, the whole HUD follows the head, so the eyes slide off the things they
-- mark. The player's own interaction point is left on the HUD.
--
-- This draws each eye in a world space WidgetComponent at its point instead. The component shows the
-- hint's own RetainerBox_6 (the part of the hint holding the icons and the description text) through
-- the same Slate widget the HUD used, so the game still drives every state, animation, hover change
-- and text exactly as before; only where it is drawn changes. While a hint is shown this way its root
-- canvas on the HUD is made fully transparent, and RetainerBox_6 stops caching its content in a texture,
-- so each place draws the widget at its own layout (see createEntry).
--
-- Placement mirrors the HUD:
--   * The hint's anchor on the HUD is the center of RetainerBox_6, so that is the component's pivot.
--   * The eye keeps its HUD size: UEVR's UI quad is UI_Size meters tall at UI_Distance meters, so one
--     HUD unit at distance d is d * UI_Size / (UI_Distance * viewport height in HUD units).
--   * It faces the head and rolls with it, as the HUD did.
--   * It shows only while the hint and every widget above it are visible on the HUD, with their
--     combined opacity, so the game's own fades and hides still apply.
--
-- Hover follows the head. Each interaction point decides whether it is visible, looked at or ready to
-- interact (the eye changing to its name, for example) from the view stored in the
-- InteractionPointManager_Component (ViewLocation / ViewRotation), which it copies into its own
-- SourceLocation / SourceRotation. The points tick in TG_DuringPhysics and read the view the manager
-- stored in its own tick (TG_PostUpdateWork) of the previous frame. Writing the head pose there before
-- the world ticks makes every point judge from where the player looks, while the game camera and the
-- body stay where they are. The manager then stores the camera view again for its own HUD work.
-- Verified live: the written rotation reached the point's SourceRotation and changed its look at angle.
--
-- The map's circles are the same hints, owned by EqMapInteractionPoint_SceneComponent_C points attached to the map's
-- mesh, which is held in the hand. They are drawn just in front of the map instead of pulled toward the head by
-- SURFACE_MARGIN.
--
-- Every component is attached to its point, so it moves with the point in the same frame (setting a world position
-- each tick would trail a moving point, such as the map in the hand, by a frame).

local uevrUtils = require("libs/uevr_utils")
local widgetComponent = require("libs/widgetcomponent")

local M = {}

local HINT_MANAGER_CLASS = "WidgetBlueprintGeneratedClass /Game/Blueprints/UI_Manager/Widgets/InteractionHintManager_WidgetBP.InteractionHintManager_WidgetBP_C"
local POINT_MANAGER_CLASS = "BlueprintGeneratedClass /Game/Blueprints/UI_Manager/Blueprints/InteractionPointManager_Component.InteractionPointManager_Component_C"
-- Size of the hint's RetainerBox_6 on the HUD
local DRAW_SIZE = {1024, 128}
-- Farthest an eye is drawn from the head, in world units. Farther points are drawn at this distance
-- along the same direction, at the same apparent size, which keeps the stereo depth comfortable
local MAX_DISTANCE = 2000
-- How far in front of its point an eye is drawn, so the surface it marks does not cut through it. Near points get
-- at most this fraction of their distance instead: a fixed pull drew a point 42 units away (a rail point) 12 units
-- from the eyes, too close to fuse, so it was off to the side in one eye and swam with every head movement
local SURFACE_MARGIN = 30
local NEAR_MARGIN_FRACTION = 0.1
local MIN_DISTANCE = 10
-- How far in front of its point on the held map a circle is drawn
local MAP_SURFACE_MARGIN = 1.5
local MAP_MIN_DISTANCE = 1
-- EAttachLocation::KeepWorldPosition
local ATTACH_KEEP_WORLD = 1
local BLEND_MODE_TRANSPARENT = 2
local VISIBILITY_COLLAPSED = 1
local VISIBILITY_HIDDEN = 2

local enabled = true
local manager = nil
local nextManagerSearch = 0
-- Hint address -> { wc, component, hint, kind, ownerAddress, canvas, canvasVisibility, visible, opacity }
local entries = {}
-- Owner class address -> "map" (a point on the held map), "world" (any other interaction point) or false (not drawn here)
local ownerKindByClass = {}
-- Hint addresses whose component could not be created, so the failure is logged once
local failedHints = {}
-- The live InteractionPointManager_Component (see the top of the file)
local pointManager = nil
local nextPointManagerSearch = 0
-- Rendered eye positions by view index and the last rendered view rotation
local eyePositions = {}
local viewPitch = nil
local viewYaw = nil
local viewRoll = 0
-- World units per HUD unit at a distance of one world unit
local hudUnitScale = nil
local nextScaleRefresh = 0

local function log(message)
	uevr.params.functions.log_info("[POIMarkers] " .. message)
end

-- A cached object can be destroyed by a level load and its memory reused by an object of another class, which still
-- passes getValid; a property write on it then throws on every tick. So the class is checked as well
local function isStillA(object, classAddress)
	return uevrUtils.getValid(object) ~= nil and classAddress ~= nil and object:get_class():get_address() == classAddress
end

local managerClassAddress = nil
local function getManager()
	if isStillA(manager, managerClassAddress) then
		return manager
	end
	manager = nil
	local now = os.clock()
	if now < nextManagerSearch then
		return nil
	end
	nextManagerSearch = now + 1
	local managerClass = uevrUtils.getClassIfLoaded(HINT_MANAGER_CLASS)
	manager = managerClass ~= nil and managerClass:get_first_object_matching(false) or nil
	managerClassAddress = managerClass ~= nil and managerClass:get_address() or nil
	return manager
end

-- The class also lists its Blueprint template, which has no owner, so the live instance is the one with an owner
local pointManagerClassAddress = nil
local function getPointManager()
	if isStillA(pointManager, pointManagerClassAddress) then
		return pointManager
	end
	pointManager = nil
	local now = os.clock()
	if now < nextPointManagerSearch then
		return nil
	end
	nextPointManagerSearch = now + 1
	local managerClass = uevrUtils.getClassIfLoaded(POINT_MANAGER_CLASS)
	pointManagerClassAddress = managerClass ~= nil and managerClass:get_address() or nil
	for _, component in ipairs(managerClass ~= nil and managerClass:get_objects_matching(false) or {}) do
		if component:GetOwner() ~= nil then
			pointManager = component
			break
		end
	end
	return pointManager
end

local function getOwnerKind(owner)
	local class = owner:get_class()
	local key = class:get_address()
	local kind = ownerKindByClass[key]
	if kind == nil then
		local name = class:get_fname():to_string()
		if string.find(name, "EqMapInteractionPoint", 1, true) ~= nil then
			kind = "map"
		elseif string.find(name, "InteractionPoint", 1, true) ~= nil then
			kind = "world"
		else
			kind = false
		end
		ownerKindByClass[key] = kind
	end
	return kind
end

local function readModValue(name)
	local value = uevr.params.vr:get_mod_value(name)
	return value ~= nil and tonumber((value:gsub("%z", ""))) or nil
end

local function refreshHudUnitScale()
	local now = os.clock()
	if now < nextScaleRefresh then
		return
	end
	nextScaleRefresh = now + 1
	local uiSize = readModValue("UI_Size")
	local uiDistance = readModValue("UI_Distance")
	local world = uevrUtils.get_world()
	if uiSize == nil or uiDistance == nil or uiDistance <= 0 or world == nil or WidgetLayoutLibrary == nil then
		return
	end
	local viewportSize = WidgetLayoutLibrary:GetViewportSize(world)
	local viewportScale = WidgetLayoutLibrary:GetViewportScale(world)
	if viewportSize == nil or viewportScale == nil or viewportScale <= 0 or viewportSize.Y <= 0 then
		return
	end
	-- UEVR's UI quad is UI_Size meters tall (its width follows the aspect ratio), at UI_Distance meters
	hudUnitScale = uiSize / (uiDistance * viewportSize.Y / viewportScale)
end

-- While the telemeter is held to the eyes the hints are left on the HUD. The world is zoomed there (UEVR's Match Game
-- FOV), so a world space eye was magnified with it and blurred by the telemeter's depth of field, while the HUD is
-- drawn over the eyepiece and already lines up with the zoomed view
local wasTelemeterInUse = false
local function isTelemeterInUse()
	local pawn = uevr.api:get_local_pawn(0)
	local telemeter = pawn ~= nil and pawn.EquipmentTelemeter or nil
	return telemeter ~= nil and telemeter.IsTelemeterInUse == true
end

-- Opacity the hint has on the HUD: 0 when it or anything above it is hidden
local function getHudOpacity(hint, hintManager)
	local opacity = 1
	local widget = hint
	while widget ~= nil do
		if not widget:IsVisible() then
			return 0
		end
		opacity = opacity * widget.RenderOpacity
		widget = widget:GetParent()
	end
	if not hintManager:IsInViewport() then
		return 0
	end
	return opacity
end

-- The rail checks its connection independently of the visible point's hover check.
-- RailProto_NodeEx has 0x61 bytes of fields padded to 0x68. The bridge uses the
-- struct size for array indexing, so only index zero is independent of padding.
-- Never write later elements: a misaligned angle can overwrite an object pointer.
local plugin = require("libs/core/plugin")
local railScale = 3
local firstConnection = "Connections[0]"
local railNode, railClass, savedAngle

local function updateRailNode(node)
	if node == nil and railNode == nil then return end
	if isStillA(railNode, railClass) then
		if node ~= nil and railNode:get_address() == node:get_address() then return end
		if savedAngle ~= nil then
			local step = plugin.getProperty(railNode, firstConnection)
			local current = type(step) == "table" and step[savedAngle.key] or nil
			if type(current) == "number" and math.abs(current - savedAngle.angle * railScale) < 0.0001 then
				plugin.setProperty(railNode, firstConnection, { [savedAngle.key] = savedAngle.angle })
			end
		end
	end
	railNode = node
	railClass = node ~= nil and node:get_class():get_address() or nil
	savedAngle = nil
	if node == nil then return end
	local step = plugin.getProperty(node, firstConnection)
	if type(step) ~= "table" then return end
	for key, angle in pairs(step) do
		if type(key) == "string" and key:find("^ConditionLookAtAngle_") and type(angle) == "number" and angle > 0 then
			savedAngle = { key = key, angle = angle }
			plugin.setProperty(node, firstConnection, { [key] = angle * railScale })
			break
		end
	end
end

local function updateHover(entry, onRail)
	if entry.kind ~= "world" or (not onRail and entry.originalAngle == nil) then return end
	local point = entry.owner
	if not isStillA(point, entry.ownerClass) then return end
	if onRail then
		local angle = point.InteractionLookatAngle
		if angle ~= nil and angle > 0 and angle ~= entry.wideAngle then
			entry.originalAngle = angle
			point.InteractionLookatAngle = angle * railScale
			entry.wideAngle = point.InteractionLookatAngle
		end
	elseif entry.originalAngle ~= nil then
		if point.InteractionLookatAngle == entry.wideAngle then
			point.InteractionLookatAngle = entry.originalAngle
		end
		entry.originalAngle, entry.wideAngle = nil, nil
	end
end

local function destroyEntry(address)
	local entry = entries[address]
	entries[address] = nil
	if entry ~= nil then
		updateHover(entry, false)
		if uevrUtils.getValid(entry.canvas) ~= nil then
			entry.canvas:SetRenderOpacity(entry.canvasOpacity)
		end
		if uevrUtils.getValid(entry.retainer) ~= nil then
			entry.retainer:SetRetainRendering(entry.retainRendering)
		end
		entry.wc:destroy()
	end
end

local function createEntry(hint, address, owner, kind)
	local retainer = uevrUtils.getValid(hint.RetainerBox_6)
	local canvas = uevrUtils.getValid(hint.CanvasPanel_0)
	if retainer == nil or canvas == nil then
		return nil
	end
	-- The blend mode picks the component's material when it registers, so registration is deferred until it is set.
	-- Transparent keeps the game's partial fades, which the default Masked mode would cut off
	local wc = widgetComponent.new({ widget = retainer, drawSize = DRAW_SIZE, twoSided = true, deferredFinish = true })
	local component = wc ~= nil and uevrUtils.getValid(wc:getComponent()) or nil
	local componentOwner = component ~= nil and component:GetOwner() or nil
	if wc == nil or component == nil or componentOwner == nil then
		if wc ~= nil then wc:destroy() end
		if not failedHints[address] then
			failedHints[address] = true
			log("could not create a component for " .. hint:get_full_name())
		end
		return nil
	end
	component.BlendMode = BLEND_MODE_TRANSPARENT
	componentOwner:FinishAddComponent(component, true, uevrUtils.get_transform())
	component:SetVisibility(false, true)
	-- Follows its point when it moves (see the top of the file). updateEntry still sets its world pose each tick
	wc:attachTo(owner, "", ATTACH_KEEP_WORLD, false)
	-- The library collapses the canvas so the HUD stops drawing the shared widget, but in this engine a widget under a
	-- collapsed parent is not painted anywhere, including the component. The canvas stays visible and is made fully
	-- transparent instead: opacity only builds up along the HUD's own paint path, so the component is unaffected
	if wc.originalParentVisibility ~= nil then
		canvas:SetVisibility(wc.originalParentVisibility)
	end
	-- A RetainerBox renders its content into a texture once per frame, in whichever paint reaches it first, and every
	-- other paint shows that texture. The transparent HUD copy and the component lay it out differently (position and
	-- DPI scale), so the component showed content laid out for the HUD, jumping between frames. Without retained
	-- rendering each paint draws the content itself. This drops the box's effect material while the hint is in the world
	local entry = {
		wc = wc,
		component = component,
		hint = hint,
		kind = kind,
		owner = owner,
		ownerClass = owner:get_class():get_address(),
		ownerAddress = owner:get_address(),
		canvas = canvas,
		canvasOpacity = canvas.RenderOpacity,
		retainer = retainer,
		retainRendering = retainer.bRetainRender,
		visible = false,
		opacity = nil,
	}
	canvas:SetRenderOpacity(0)
	retainer:SetRetainRendering(false)
	-- Match the tent journal and detector's visibility range once per marker.
	-- The detector actor's name ends in a lowercase L in the game.
	if kind == "world" then
		local actor = owner:get_full_name():match("%.([^%.]+)%.TriggerInteractionPoint_SceneComponent$")
		if actor == "TentsJournal_TriggerInteraction_AnimActor_BP" or actor == "TentsDetectorl_TriggerInteraction_AnimActor_BP" then
			owner.InteractionDistance = 200.0
		end
	end
	entries[address] = entry
	return entry
end

local function setEntryVisible(entry, visible)
	if entry.visible ~= visible then
		entry.visible = visible
		entry.component:SetVisibility(visible, true)
	end
end

local function getHeadPosition()
	local left = eyePositions[0]
	local right = eyePositions[1]
	if left == nil or right == nil then
		return left or right
	end
	return { x = (left.x + right.x) / 2, y = (left.y + right.y) / 2, z = (left.z + right.z) / 2 }
end

local function updateEntry(entry, hintManager, head)
	-- The library's host widget borrows a game widget class (here MapLayersExtraDrawingBase_WidgetBP_C), and its
	-- RenderOpacity is found back at 0 after creation, which hides everything it holds
	local host = entry.wc.hostWidget
	if host ~= nil and host.RenderOpacity ~= 1 then
		host:SetRenderOpacity(1.0)
	end

	-- The game may change the canvas opacity. Its value is kept for the component and restored on destroy, and the
	-- canvas stays transparent on the HUD
	local canvas = entry.canvas
	local canvasOpacity = canvas.RenderOpacity
	if canvasOpacity ~= 0 then
		entry.canvasOpacity = canvasOpacity
		canvas:SetRenderOpacity(0)
	end
	-- Likewise if the game turns retained rendering back on
	if entry.retainer.bRetainRender then
		entry.retainRendering = true
		entry.retainer:SetRetainRendering(false)
	end

	local owner = entry.hint.OwnerInteractionComponent
	local opacity = 0
	local canvasVisibility = canvas:GetVisibility()
	if owner ~= nil and head ~= nil and hudUnitScale ~= nil
		and canvasVisibility ~= VISIBILITY_COLLAPSED and canvasVisibility ~= VISIBILITY_HIDDEN then
		opacity = getHudOpacity(entry.hint, hintManager) * entry.canvasOpacity
	end
	if opacity <= 0 then
		setEntryVisible(entry, false)
		return
	end

	local point = owner:K2_GetComponentLocation()
	local dx = point.X - head.x
	local dy = point.Y - head.y
	local dz = point.Z - head.z
	local distance = math.sqrt(dx * dx + dy * dy + dz * dz)
	if distance < 1 then
		setEntryVisible(entry, false)
		return
	end
	local drawDistance
	if entry.kind == "map" then
		drawDistance = math.max(MAP_MIN_DISTANCE, distance - MAP_SURFACE_MARGIN)
	else
		local margin = math.min(SURFACE_MARGIN, distance * NEAR_MARGIN_FRACTION)
		drawDistance = math.max(MIN_DISTANCE, math.min(distance - margin, MAX_DISTANCE))
	end
	local factor = drawDistance / distance
	-- The widget's front faces the component's +X, so +X points back at the head
	local horizontal = math.sqrt(dx * dx + dy * dy)
	local pitch = math.deg(math.atan(-dz, horizontal))
	local yaw = math.deg(math.atan(-dy, -dx))
	local component = entry.component
	component:K2_SetWorldLocationAndRotation(
		uevrUtils.vector(head.x + dx * factor, head.y + dy * factor, head.z + dz * factor),
		uevrUtils.rotator(pitch, yaw, -viewRoll),
		false, reusable_hit_result, true)
	local scale = drawDistance * hudUnitScale
	component:SetWorldScale3D(uevrUtils.vector(scale, scale, scale))

	if entry.opacity ~= opacity then
		entry.opacity = opacity
		component:SetTintColorAndOpacity(uevrUtils.color_from_rgba(1.0, 1.0, 1.0, opacity, true))
	end
	setEntryVisible(entry, true)
end

-- Gives the interaction points the head's view for this frame's checks (see the top of the file)
local function applyHeadView(head)
	local viewManager = getPointManager()
	if viewManager == nil or head == nil or viewPitch == nil or viewYaw == nil then
		return
	end
	viewManager.ViewLocation = uevrUtils.vector(head.x, head.y, head.z)
	viewManager.ViewRotation = uevrUtils.rotator(viewPitch, viewYaw, viewRoll)
end

local loading = false
local stablePawn, stableTime = nil, 0

function M.setLoading(shown)
	loading = shown
	stableTime = 0
end

local function update(delta)
	-- A load can keep the same persistent level. Wait for a usable pawn after the fade too.
	if loading then return end
	local pawn = uevrUtils.getValid(uevr.api:get_local_pawn(0))
	if pawn == nil or uevrUtils.getValid(uevrUtils.get_world(), {"PersistentLevel"}) == nil then
		stableTime = 0
		return
	end
	if stablePawn ~= pawn:get_address() then
		stablePawn, stableTime = pawn:get_address(), 0
	end
	if stableTime < 0.5 then
		stableTime = stableTime + math.min(delta, 0.05)
		return
	end
	if enabled then
		applyHeadView(getHeadPosition())
	end
	-- Through the telemeter the HUD draws the hints itself (see isTelemeterInUse)
	local telemeterInUse = isTelemeterInUse()
	if telemeterInUse ~= wasTelemeterInUse then
		wasTelemeterInUse = telemeterInUse
		-- The telemeter moves UEVR's UI while in use, so the HUD scale is read again at once
		nextScaleRefresh = 0
	end
	local hintManager = enabled and not telemeterInUse and getManager() or nil
	local panel = hintManager ~= nil and hintManager.InteractionPointHints or nil
	local trigger = enabled and pawn.ActiveInteraction and uevrUtils.getValid(pawn, {"CurrentInteractionTrigger"}) or nil
	local onRail = trigger ~= nil and trigger.Rails == true
	local ready = onRail and panel ~= nil and trigger["Blending Timer"] ~= nil
		and trigger["Blending Time"] ~= nil and trigger["Blending Timer"] >= trigger["Blending Time"]
	local node = ready and uevrUtils.getValid(trigger, {"CurrentCameraNode"}) or nil
	if not onRail or node ~= nil then updateRailNode(node) end
	local seen = {}
	if panel ~= nil then
		refreshHudUnitScale()
		local head = getHeadPosition()
		local playerPoint = pawn ~= nil and pawn.PlayerInteractionPoint or nil
		local playerPointAddress = playerPoint ~= nil and playerPoint:get_address() or nil
		for i = 0, panel:GetChildrenCount() - 1 do
			local hint = panel:GetChildAt(i)
			local owner = hint ~= nil and hint.OwnerInteractionComponent or nil
			local ownerAddress = owner ~= nil and owner:get_address() or nil
			local kind = ownerAddress ~= nil and ownerAddress ~= playerPointAddress and getOwnerKind(owner) or false
			if kind then
				local address = hint:get_address()
				local entry = entries[address]
				if entry ~= nil and (not entry.wc:isValid() or entry.ownerAddress ~= ownerAddress) then
					-- Destroyed by a level change or by the library, or the pooled hint now marks another point
					destroyEntry(address)
					entry = nil
				end
				if entry == nil then
					entry = createEntry(hint, address, owner, kind)
				end
				if entry ~= nil then
					updateHover(entry, node ~= nil)
					seen[address] = true
					updateEntry(entry, hintManager, head)
				end
			end
		end
	end
	-- Hints the game took off the HUD (they return to its pool) get their own canvas back
	for address in pairs(entries) do
		if not seen[address] then
			destroyEntry(address)
		end
	end
end

function M.setEnabled(value)
	enabled = value == true
	log(enabled and "enabled" or "disabled")
end

function M.isEnabled()
	return enabled
end

uevr.params.sdk.callbacks.on_post_calculate_stereo_view_offset(function(device, view_index, world_to_meters, position, rotation, is_double)
	eyePositions[view_index] = { x = position.x, y = position.y, z = position.z }
	viewPitch = rotation.x
	viewYaw = rotation.y
	viewRoll = rotation.z
end)

uevr.params.sdk.callbacks.on_pre_engine_tick(function(engine, delta)
	update(delta)
end)

-- The hint widgets outlive levels and script resets (the manager belongs to the game instance), so their canvases get
-- their own opacity back whenever the components go away
local function destroyAllEntries(discard)
	if discard then
		-- The level callback runs after PersistentLevel changes. Do not touch old actors.
		railNode, railClass, savedAngle = nil, nil, nil
	else
		updateRailNode(nil)
	end
	for address, entry in pairs(entries) do
		if discard then entry.originalAngle = nil end
		destroyEntry(address)
	end
	entries = {}
end

uevrUtils.registerPreLevelChangeCallback(function()
	stablePawn, stableTime = nil, 0
	destroyAllEntries(true)
	ownerKindByClass = {}
	manager = nil
	pointManager = nil
end)

uevr.params.sdk.callbacks.on_script_reset(function()
	destroyAllEntries(loading or stablePawn == nil)
end)

return M
