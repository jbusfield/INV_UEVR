local configui = require("libs/configui")
local utils = require("libs/uevr_utils")
local presets = require("libs/mechanisms/presets")
local accessories = require("libs/accessories")
local common = require("libs/mechanisms/common")
local prefix = "uevr_mechanism_instance_"
local M = {}
local selected, paths = {}, {}
local mechanisms, refresh, rebuild

local function widget(kind, key, label)
	local item = {widgetType = kind, id = prefix .. key, label = label}
	if kind == "combo" then
		item.width, item.selections, item.initialValue = 340, {"Default"}, 1
	elseif kind == "input_text" then
		item.width, item.initialValue = 220, ""
	elseif kind == "text" then
		item.wrapped = true
	end
	return item
end

function M.checkboxes(parent)
	local widgets = {}
	for _, category in ipairs(presets.categories) do
		local item = widget("checkbox", parent .. "_" .. category.key, "Use " .. category.label .. " " .. parent .. " Settings")
		item.initialValue = true
		widgets[#widgets + 1] = item
	end
	return widgets
end

function M.widgets()
	local widgets = {widget("begin_group", "group")}
	local instance = widget("combo", "instance", "Instance")
	instance.selections, instance.isHidden = {}, true
	widgets[#widgets + 1] = widget("text", "no_instances", "Use Nearby or Pointing to select a physical instance.")
	widgets[#widgets + 1] = instance

	widgets[#widgets + 1] = {widgetType = "end_group"}
	return widgets
end

function M.settings()
	local widgets = {
		widget("text", "title", "Instance Configuration"),
		widget("begin_rect", "rect"),
		{widgetType = "indent", width = 20},
		widget("begin_group", "settings"),
	}
	-- Instance Label: the name the Instance dropdown shows (empty: the short path); only a saved instance has one, as saving an
	-- instance changes how it is matched. Full Path: shown, not edited.
	local label = widget("input_text", "instance_label", "Instance Label")
	label.width = nil
	widgets[#widgets + 1] = label
	local path = widget("input_text", "path", "Full Path")
	path.width = nil
	widgets[#widgets + 1] = path
	for _, item in ipairs(M.checkboxes("Variation")) do widgets[#widgets + 1] = item end

	widgets[#widgets + 1] = {widgetType = "end_group"}
	widgets[#widgets + 1] = {widgetType = "unindent", width = 20}
	return widgets
end

function M.footer()
	local frameEnd = widget("end_rect", "rect_end")
	frameEnd.additionalSize, frameEnd.rounding = 12, 5
	return {
		frameEnd,
		{widgetType = "unindent", width = 10},
		widget("begin_group", "delete_group"),
			{widgetType = "new_line"},
			{widgetType = "indent", width = 140},
			widget("button", "remove_instance", "Delete Instance"),
			{widgetType = "unindent", width = 140},
			{widgetType = "new_line"},
		{widgetType = "end_group"},
	}
end

local function set(key, value)
	configui.setValue(prefix .. key, value, true)
end

local function hide(key, hidden)
	configui.setHidden(prefix .. key, hidden)
end

local function commit(rebuildPanel)
	mechanisms.getParamManager():set({selected.id, "variations", selected.class}, selected.data, true)
	mechanisms.notifyEntriesChanged()
	if rebuildPanel then rebuild() else refresh() end
end

function M.selectPath(path)
	selected.path, selected.actor = path, nil
	selected.explicit = true
end

function M.select(actor)
	M.selectPath(presets.path(utils.getValid(actor)))
	selected.actor = actor
end

function M.path()
	return selected.path
end

function M.editorActor(actor)
	if not selected.path then return actor end
	if presets.path(actor) == selected.path then return actor end
	local saved = utils.getValid(selected.actor)
	if saved and presets.path(saved) == selected.path then return saved end
end

local function shortName(path)
	return path:match("([^%.]+)$") or path
end

local function listInstances(actor)
	paths = {}
	local known = {}
	for path in pairs(selected.data.instances or {}) do known[path] = true end
	local live = actor and actor:get_class():get_full_name() == selected.class and presets.path(actor)
	if live then known[live] = true end
	if selected.path then known[selected.path] = true end
	local sorted = {}
	for path in pairs(known) do sorted[#sorted + 1] = path end
	table.sort(sorted)
	selected.path = selected.path or live or sorted[1]
	local labels, index = {}, 1
	for _, path in ipairs(sorted) do
		paths[#paths + 1] = path
		local saved = selected.data.instances and selected.data.instances[path]
		local suffix = path == live and " (nearby)" or ""
		if saved and saved.exclusive then suffix = suffix .. " (class override)" end
		if not saved then suffix = path == live and " (nearby, unsaved)" or " (unsaved)" end
		local label = saved and type(saved.label) == "string" and saved.label ~= "" and saved.label or shortName(path)
		labels[#labels + 1] = label .. suffix
		if path == selected.path then
			index = #paths
			if path == live then selected.actor = actor end
		end
	end
	hide("instance", #paths == 0)
	hide("no_instances", #paths > 0)
	if #paths > 0 then
		configui.setSelections(prefix .. "instance", labels)
		set("instance", index)
	end
	hide("path", not selected.path)
	if selected.path then set("path", selected.path) end
	local instance = selected.path and selected.data.instances and selected.data.instances[selected.path]
	hide("instance_label", not instance)
	if instance then set("instance_label", type(instance.label) == "string" and instance.label or "") end
end

local function refreshChecks(parent, path)
	local inherited = {}
	for _, category in ipairs(presets.categories) do
		local value = presets.inherits(selected.data, path, category.key)
		inherited[category.key] = value
		set(parent .. "_" .. category.key, value)
	end
	return inherited
end

function M.refresh(active, className, actor)
	local id = active:getEntryID()
	local variation = className and mechanisms.getParamManager():get({id, "variations", className})
	if not selected.explicit and (id ~= selected.id or className ~= selected.class) then
		selected.path, selected.actor = nil, nil
	end
	selected.explicit = nil
	selected.id, selected.class, selected.data, selected.active = id, className, variation, active
	hide("group", not variation)
	if variation then
		listInstances(actor)
	else
		selected.path, selected.actor = nil, nil
	end
	hide("title", not selected.path)
	hide("rect", not selected.path)
	hide("settings", not selected.path)
	hide("rect_end", not selected.path)
	hide("delete_group", not (variation and variation.instances and variation.instances[selected.path]))
	if not variation then return {}, {} end
	return refreshChecks("Type"), refreshChecks("Variation", selected.path)
end

local function editGroup(category, path)
	local settings = selected.active:getSettings(selected.class, path)
	local group = presets.group(selected.data, path, category, settings)
	if category == "hands" and not group.values.accessoryKey then
		local scope = presets.scope(selected.data, path)
		local resolved = presets.resolve(selected.data, path)
		local source = (resolved and resolved.accessoryKey) or selected.active:getAccessoryKey()
		local key = scope.accessoryKey or ("mechanism_" .. utils.guid())
		if source ~= key then
			accessories.copyAccessories(source, key)
			if selected.active:getSideAccessoryKey() then
				accessories.copyAccessories(source .. common.SIDE_SPOTS_SUFFIX, key .. common.SIDE_SPOTS_SUFFIX)
			end
		end
		scope.accessoryKey = key
		group.values.accessoryKey = key
	end
	return group
end

function M.save(key, value, forClass)
	local path = selected.path
	if forClass then path = nil end
	if not selected.data or (not forClass and not path) then return end
	local category = presets.category(key)
	if category == "action" then
		if not path then return end
		local instance = presets.scope(selected.data, path)
		instance.inputs = instance.inputs or {}
		instance.inputs[key] = value
	else
		if presets.inherits(selected.data, path, category) then return end
		editGroup(category, path).values[key] = value
	end
	commit(false)
end

local function registerChecks(parent)
	for _, category in ipairs(presets.categories) do
		local key = category.key
		configui.onUpdate(prefix .. parent .. "_" .. key, function(value)
			if not selected.data then return end
			local path
			if parent == "Variation" then
				path = selected.path
				if not path then return end
			end
			if presets.inherits(selected.data, path, key) == value then return end
			local group = editGroup(key, path)
			group.inherit = value
			commit(key == "hands")
		end)
	end
end

function M.init(module, refreshUI, buildPanel)
	mechanisms, refresh, rebuild = module, refreshUI, buildPanel
	registerChecks("Type")
	registerChecks("Variation")
	configui.onUpdate(prefix .. "remove_instance", function()
		local instances = selected.data and selected.data.instances
		if not instances or not instances[selected.path] then return end
		instances[selected.path] = nil
		if not next(instances) then selected.data.instances = nil end
		selected.path, selected.actor = nil, nil
		for _, path in ipairs(paths) do
			if instances[path] then selected.path = path; break end
		end
		commit(true)
	end)
	configui.onUpdate(prefix .. "instance", function(index)
		if not selected.data or not paths[index] then return end
		selected.path, selected.actor = paths[index], nil
		refresh()
	end)
	-- Only the UI reads a label: it is saved without rebuilding the entries.
	configui.onUpdate(prefix .. "instance_label", function(value)
		local instance = selected.data and selected.path and selected.data.instances and selected.data.instances[selected.path]
		if not instance then return end
		instance.label = (type(value) == "string" and value ~= "") and value or nil
		mechanisms.getParamManager():set({selected.id, "variations", selected.class}, selected.data, true)
		refresh()
	end)
	-- Full Path is shown, not edited: an edit puts the path back.
	configui.onUpdate(prefix .. "path", function()
		set("path", selected.path or "")
	end)
end

return M
