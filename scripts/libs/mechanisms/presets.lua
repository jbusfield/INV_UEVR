-- Resolve each category from the type, variation, then physical actor.
local utils = require("libs/uevr_utils")
local M = {}

local inputs = {
	systemToggle = true, action = true, promptText = true, promptTextCustom = true,
	dialInput = true, dialAction = true, dialStickReverse = true,
	switchInput = true, switchAction = true, switchStickReverse = true,
	pushSystemToggle = true, pushAction = true, steerInput = true, steerPitchInput = true,
}

local actions = {dialAction = true, switchAction = true, pushAction = true}
M.categories = {
	{key = "game", label = "Game Interaction"},
	{key = "physical", label = "Physical Configuration"},
	{key = "hands", label = "Hand Location"},
}

function M.category(key)
	if actions[key] then return "action" end
	if key == "spotComponent" or key == "accessoryKey" then return "hands" end
	if inputs[key] or key == "button" or key == "activate" then return "game" end
	return "physical"
end

local paths = setmetatable({}, {__mode = "k"})
local overrides = setmetatable({}, {__mode = "k"})

function M.clear()
	overrides = setmetatable({}, {__mode = "k"})
end

utils.registerPreLevelChangeCallback(function()
	paths = setmetatable({}, {__mode = "k"})
	M.clear()
end)

function M.path(actor)
	if not actor or actor.bActorIsBeingDestroyed then return nil end
	local path = paths[actor]
	if path then return path end
	local name = actor:get_full_name()
	path = name and name:match("^%S+ (.+)$")
	if path then
		paths[actor] = path
		return path
	end
end

-- Older profiles store variation settings directly and instance settings in a preset.
local function legacyPreset(variation, scope)
	local id = scope.preset
	if scope == variation then id = variation.defaultPreset end
	return variation.presets and variation.presets[id]
end

function M.inherits(variation, path, category)
	if not variation then return true end
	local scope = variation
	if path then scope = variation.instances and variation.instances[path] end
	if not scope then return true end
	local group = scope.groups and scope.groups[category]
	if group then return group.inherit == true end
	if not path and variation.useDefault == false then return false end
	local preset = legacyPreset(variation, scope)
	if category == "hands" then return not (preset and preset.ownSpots) end
	if category == "physical" then return preset == nil end
	for key in pairs(scope.inputs or {}) do
		if M.category(key) == category then return false end
	end
	return true
end

local function apply(result, variation, scope, path)
	local function merge(values, skipComponent)
		for key, value in pairs(values or {}) do
			local category = M.category(key)
			local replaced = scope.groups and scope.groups[category]
			if not replaced and type(value) ~= "table" and not (skipComponent and key == "spotComponent") then
				result[key] = value
			end
		end
	end
	if not path and scope.useDefault == false then merge(scope) end
	local preset = legacyPreset(variation, scope)
	if preset then
		merge(preset.settings, not preset.ownSpots)
		if preset.ownSpots and not (scope.groups and scope.groups.hands) then result.accessoryKey = preset.accessoryKey end
	end
	merge(scope.inputs)
	for _, group in pairs(scope.groups or {}) do
		if not group.inherit then
			for key, value in pairs(group.values or {}) do result[key] = value end
		end
	end
end

function M.resolve(variation, path)
	if not variation then return nil end
	local instance = variation.instances and variation.instances[path]
	local owner = instance or variation
	if overrides[owner] then return overrides[owner] end
	local result = {}
	apply(result, variation, variation)
	if instance then apply(result, variation, instance, path) end
	overrides[owner] = result
	return result
end

function M.anyOverride(entry, matches)
	for _, variation in pairs(entry and entry.variations or {}) do
		if type(variation) == "table" and not variation.removed then
			if matches(M.resolve(variation)) then return true end
			for path in pairs(variation.instances or {}) do
				if matches(M.resolve(variation, path)) then return true end
			end
		end
	end
	return false
end

function M.forActor(variation, actor)
	local path = variation and variation.instances and M.path(actor) or nil
	return M.resolve(variation, path)
end

function M.scope(variation, path)
	if not path then return variation end
	variation.instances = variation.instances or {}
	variation.instances[path] = variation.instances[path] or {}
	return variation.instances[path]
end

-- Snapshot just the selected category on first override. Re-enabling it restores prior edits.
function M.group(variation, path, category, settings)
	local scope = M.scope(variation, path)
	scope.groups = scope.groups or {}
	local group = scope.groups[category]
	if not group then
		group = {values = {}}
		for key, value in pairs(settings) do
			if M.category(key) == category then group.values[key] = value end
		end
		scope.groups[category] = group
	end
	return group
end

return M
