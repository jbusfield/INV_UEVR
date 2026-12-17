-- One scan per request. The UI's target supplies a spatial reference only.
local utils = require("libs/uevr_utils")
local accessories = require("libs/accessories")
local common = require("libs/mechanisms/common")
local presets = require("libs/mechanisms/presets")
local M = {}

local function meshOf(component, cache)
	if not component then return end
	local asset = utils.getValid(component.StaticMesh or component.SkeletalMesh or component.SkeletalMeshAsset)
	if not asset then return end
	if not cache then return asset:get_full_name() end
	local address = asset:get_address()
	if not cache[address] then cache[address] = asset:get_full_name() end
	return cache[address]
end

local function anchors(actor, component)
	if utils.getValid(component) then return {component:K2_GetComponentLocation()} end
	if not utils.getValid(actor) then return {} end
	-- An interaction marker can be offset from the actor pivot. Consider its own
	-- scene components without requiring a game-specific marker class.
	local points = {actor:K2_GetActorLocation()}
	for _, key in ipairs(utils.getPropertiesOfClass(actor)) do
		local part = utils.getValid(actor[key])
		local owner = part and part.K2_GetComponentLocation and part.GetOwner and utils.getValid(part:GetOwner())
		if owner and owner:get_address() == actor:get_address() then
			points[#points + 1] = part:K2_GetComponentLocation()
		end
	end
	return points
end

local function objects(class)
	local hook = rawget(_G, "UEVR_UObjectHook")
	return class and hook and hook.get_objects_by_class(class, false) or {}
end

-- Native classes have no Blueprint registry path. Enumerate loaded class
-- objects once if a saved native class is needed.
local function loadedClass(name, native)
	if name:sub(1, 6) ~= "Class " then return utils.getClassIfLoaded(name) end
	if not native.ready then
		local controller = utils.getValid(utils.get_player_controller())
		if not controller then return end
		local meta = controller:get_class():get_class():get_class()
		for _, object in ipairs(objects(meta)) do
			if utils.getValid(object) then native[object:get_full_name()] = object end
		end
		native.ready = true
	end
	if native[name] then return native[name]:as_class() end
end

local function validActor(actor)
	return utils.getValid(actor) and not actor.bActorIsBeingDestroyed and utils.getValid(actor.RootComponent)
end

local function attachment(actor, component)
	for _, key in ipairs(utils.getPropertiesOfClass(actor)) do
		local part = utils.getValid(actor[key])
		if part and part:get_address() == component:get_address() then return "0:" .. key end
	end
end

local function better(a, b)
	if a.score ~= b.score then return a.score < b.score end
	if a.kind ~= b.kind then return a.kind < b.kind end
	if a.path ~= b.path then return a.path < b.path end
	return a.label < b.label
end

function M.scan(lib, origin, radius, target, point)
	if not origin then return {} end
	local points = anchors(target, point)
	local params = lib.getParamManager()
	local native = {}
	local actors, sources, classes, matches = {}, {}, {}, {}
	local function consider(src, actor, part, spot, kind, mesh)
		local position = part and part:K2_GetComponentLocation() or actor:K2_GetActorLocation()
		local distance = utils.distanceBetween(origin, position)
		if distance > radius then return end
		local path = presets.path(actor)
		if not path then return end
		local gap = #points == 0 and distance or math.huge
		for _, pos in ipairs(points) do gap = math.min(gap, utils.distanceBetween(pos, position)) end
		local class = actor:get_class():get_full_name()
		local owner = lib.getInstanceOwner(class, path)
		if owner and owner ~= src.id then return end
		local label = src.mechanism:getLabel()
		-- A trigger pivot alone is weak evidence when a physical handle is present.
		local score = gap + (kind == 1 and 0 or (part and 5 or 50))
		local key = src.id .. path .. (spot or "")
		local item = {id = src.id, source = src.class, class = class, path = path, actor = actor,
			part = part, spot = spot, kind = kind, mesh = mesh, score = score, label = label,
			distance = distance, gap = #points > 0 and gap or nil, radius = radius}
		local old = matches[key]
		if not old or kind < old.kind or (kind == old.kind and src.custom and not old.custom) then
			item.custom = src.custom
			matches[key] = item
		end
	end

	-- Reuse loaded examples even outside the search radius to learn the mesh
	-- attached to the saved hand locations. Never load a missing Blueprint.
	for _, mechanism in ipairs(lib.getMechanisms()) do
		if mechanism:isDataDefined() then
			local id = mechanism:getEntryID()
			local entry = params:get(id)
			for _, class in ipairs(mechanism:getVariations()) do
				local variation = entry.variations[class]
				local src = {id = id, class = class, mechanism = mechanism, entry = entry,
					custom = not presets.inherits(variation, nil, "hands")}
				local spot = mechanism:getSettings(class).spotComponent or ""
				if not actors[class] then actors[class] = objects(loadedClass(class, native)) end
				-- A variation with only its listed instances (All Instances Of This Class unticked) never supplies class or mesh
				-- suggestions, and each instance listed under it belongs to it.
				local limited = variation.instanceOnly or (entry.instanceOnly and not variation.added)
				local learned = variation.detection
				local mesh, componentClass
				for _, actor in ipairs(actors[class]) do
					if validActor(actor) and actor:get_class():get_full_name() == class then
						local path = presets.path(actor)
						local exact = variation.instances and variation.instances[path]
						local chosen = exact and mechanism:getSettings(class, path).spotComponent or spot
						local part = common.resolveSpotComponent(actor, chosen)
						local asset = meshOf(part)
						if not limited and part and asset and chosen == spot then
							mesh, componentClass = asset, part:get_class()
						end
						if not limited or exact then
							consider(src, actor, part, chosen, exact and 1 or 2, asset)
						end
					end
				end
				if not limited and not mesh and learned and learned.spot == spot then
					mesh = learned.mesh
					componentClass = classes[learned.class] or loadedClass(learned.class, native)
				end
				if mesh and componentClass then
					classes[componentClass:get_full_name()] = componentClass
					sources[mesh] = sources[mesh] or {}
					table.insert(sources[mesh], src)
				end
			end
		end
	end

	-- Mesh components need not collide, so a physics overlap would miss handles.
	local seen, meshNames = {}, {}
	for _, class in pairs(classes) do
		for _, part in ipairs(objects(class)) do
			if utils.getValid(part) and not part.bHiddenInGame and part.bVisible ~= false then
				local mesh = meshOf(part, meshNames)
				if sources[mesh] and not seen[part:get_address()] and
					utils.distanceBetween(origin, part:K2_GetComponentLocation()) <= radius then
					seen[part:get_address()] = true
					local actor = part:GetOwner()
					if validActor(actor) then
						local name = actor:get_class():get_full_name()
						local spot = attachment(actor, part)
						for _, src in ipairs(sources[mesh]) do
							if spot and not src.entry.variations[name] then
								consider(src, actor, part, spot, 3, mesh)
							end
						end
					end
				end
			end
		end
	end
	-- An exact assignment wins for this attachment only. Other handles on
	-- the same vehicle and other actors nearby remain independently selectable.
	local results, assigned = {}, {}
	for _, item in pairs(matches) do
		if item.kind == 1 then assigned[item.path .. item.spot] = true end
	end
	for _, item in pairs(matches) do
		if item.kind == 1 or not assigned[item.path .. item.spot] then
			results[#results + 1] = item
		end
	end
	table.sort(results, better)
	return results
end

local function validate(lib, mechanism, item, origin)
	if not mechanism or not item or not origin or not validActor(item.actor) then return false end
	local actor = item.actor
	if presets.path(actor) ~= item.path or actor:get_class():get_full_name() ~= item.class then return false end
	local part = common.resolveSpotComponent(actor, item.spot)
	if item.part and (not part or not utils.getValid(item.part) or part:get_address() ~= item.part:get_address()
		or meshOf(part) ~= item.mesh) then return false end
	if utils.distanceBetween(origin, part and part:K2_GetComponentLocation() or actor:K2_GetActorLocation()) > item.radius then return false end
	local params = lib.getParamManager()
	local entry = params:get(item.id)
	local variation = entry and entry.variations[item.source]
	if not variation or variation.removed then return false end
	local owner = lib.getInstanceOwner(item.class, item.path)
	if owner and owner ~= item.id then return false end
	if item.kind == 1 and not (variation.instances and variation.instances[item.path]) then return false end
	return variation, part
end

-- Only these explicit actions override class matching. Keep old settings when switching back.
function M.assign(lib, mechanism, item, origin, targetID)
	if not validate(lib, mechanism, item, origin) then return end
	local params = lib.getParamManager()
	local class, path = item.class, item.path
	local entry
	if targetID then
		entry = params:get(targetID)
		if not entry or entry.code or not entry.class then return end
	else
		targetID = utils.guid()
		entry = {class = class, instanceOnly = true, variations = {}}
		params:set({"_profileLabels", targetID}, path:match("[^.]+$") or path, true)
	end
	entry.variations = entry.variations or {}
	local variation = entry.variations[class]
	if not variation or variation.removed then
		variation = {useDefault = true, instanceOnly = true, excludedClass = variation and variation.removed}
		entry.variations[class] = variation
	end
	local previous = lib.getInstanceOwner(class, path)
	if previous and previous ~= targetID then
		params:set({previous, "variations", class, "instances", path, "exclusive"}, nil, true)
	end
	local instance = presets.scope(variation, path)
	instance.registered, instance.exclusive = true, true
	params:set(targetID, entry, true)
	lib.notifyEntriesChanged()
	return targetID
end

function M.apply(lib, mechanism, item, origin)
	local variation, part = validate(lib, mechanism, item, origin)
	if not variation then return false end
	local params = lib.getParamManager()
	local entry = params:get(item.id)
	if variation.instances and variation.instances[item.path] then return true end
	if item.kind == 3 then
		if entry.variations[item.class] or not part then return false end
		local source = variation
		local settings = mechanism:getSettings(item.source)
		variation = {added = true, useDefault = true}
		for _, key in ipairs({"physical", "game"}) do
			if not presets.inherits(source, nil, key) then
				presets.group(variation, nil, key, settings).inherit = false
			end
		end
		-- A private accessory key keeps edits or deletion from changing the original.
		if not presets.inherits(source, nil, "hands") or settings.spotComponent ~= item.spot then
			local key = "mechanism_" .. utils.guid()
			local hands = presets.group(variation, nil, "hands", settings)
			hands.inherit = false
			hands.values.spotComponent, hands.values.accessoryKey = item.spot, key
			variation.accessoryKey = key
			accessories.copyAccessories(mechanism:getAccessoryKey(item.source), key)
			local side = mechanism:getSideAccessoryKey(item.source)
			if side then accessories.copyAccessories(side, key .. common.SIDE_SPOTS_SUFFIX) end
		end
	end
	if part and item.mesh then
		variation.detection = {spot = item.spot, mesh = item.mesh, class = part:get_class():get_full_name()}
	end
	presets.scope(variation, item.path).registered = true
	params:set({item.id, "variations", item.class}, variation, true)
	lib.notifyEntriesChanged()
	return true
end

return M