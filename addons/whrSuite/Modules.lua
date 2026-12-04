-- whrSuite · 可插拔模块系统（照 GI ModStub.lua 的"占位页 + 真页顶替"）
-- 每个功能 = 一个独立模块文件（Modules/Xxx.lua），自带：功能开关、页面、设置项、命令。
-- 模块可以单独关掉（不想要就不要）；也可以一个功能由多个"来源模块"拼成（例：钓鱼 = A 家框架 + B 家提醒音效）。
local _, ns = ...

ns._Modules = ns._Modules or {}
local SPECS = ns._Modules
local failed = {}

-- 定义一个模块
--   key 唯一 · addon 独立子插件名（nil = 同包内文件，不需 LoadAddOn）· zh/en 名称
--   cat 归属大类 · order 排序 · enabled 默认开关 · files 模块包含的文件（给"来源可替换"用）
function ns.DefineModule(spec)
	if not (spec and spec.key) or SPECS[spec.key] then return nil end
	spec.pages = {}
	spec.shells = {}
	spec.enabled = spec.enabled ~= false
	SPECS[spec.key] = spec
	return spec
end

function ns.ModuleDef(key) return SPECS[key] end
function ns.ModuleList() local t = {}; for _, m in pairs(SPECS) do t[#t + 1] = m end; return t end

-- 模块开没开（读框架存档 whrSuiteDB.mod[key]，默认取 spec.enabled）
function ns.ModuleOn(key)
	local m = SPECS[key]
	if not m then return false end
	local t = ns.db.mod
	if type(t) ~= "table" then return m.enabled end
	local v = t[key]
	if v == nil then return m.enabled end
	return v and true or false
end

function ns.SetModule(key, v)
	local m = SPECS[key]
	if not m then return false end
	if type(ns.db.mod) ~= "table" then ns.db.mod = {} end
	ns.db.mod[key] = v and true or false
	return true
end

-- 加载模块：同包模块（addon=nil）直接调 init；独立子插件走 LoadAddOn
local function doLoad(m)
	if m._loaded then return true end
	if failed[m.key] then return false end
	if m.addon then
		local f = (C_AddOns and C_AddOns.GetAddOnInfo) or GetAddOnInfo
		if not f then return false end
		local ok, name, _, _, _, reason = pcall(f, m.addon)
		if not ok or not name or reason == "MISSING" then return false end
		local loaded = LoadAddOn(m.addon)
		if not loaded then failed[m.key] = true; return false end
	elseif type(m.init) == "function" then
		local ok, err = pcall(m.init)
		if not ok then ns.Print("模块加载失败 " .. m.key .. ": " .. tostring(err)); failed[m.key] = true; return false end
	end
	m._loaded = true
	return true
end

function ns.ModuleLoad(key, after)
	local m = SPECS[key]
	if not m or not ns.ModuleOn(key) then return false end
	local ok = doLoad(m)
	if ok and type(after) == "function" then pcall(after) end
	return ok
end

-- 可插拔页：登记一张占位页，点开时才加载真模块；真模块加载后用同 key 调 RegisterPage 顶替
function ns.ModulePage(m, def)
	if not m or not ns.ModuleOn(m.key) then return nil end
	local p = {}
	for k, v in pairs(def) do p[k] = v end
	p.lazy = m.key
	p.cat = def.cat or m.cat
	local mine
	mine = function(f)
		if ns.ModuleLoad(m.key, function()
			if p._body then p._body:Hide(); p._body = nil end
			if ns.CurrentPage and ns.CurrentPage() == p.key and ns.ShowPage then ns.ShowPage(p.key) end
		end) then
			if type(p.build) == "function" and p.build ~= mine then return p.build(f) end
		end
		local fs = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
		fs:SetPoint("TOPLEFT", 16, -20)
		fs:SetText(ns.L("模块「" .. (m.zh or m.key) .. "」未加载。到 设置 → 功能总开关 勾上它，或在插件列表启用。", "Module not loaded. Enable it in Settings > Feature switches."))
	end
	p.build = mine
	m.pages[#m.pages + 1] = p
	ns.RegisterPage(p)
	return p
end

-- 外壳函数：调用时才加载模块，加载完把调用转给真函数（例：ns.MountCast）
function ns.ModuleShell(m, name)
	if not m or rawget(ns, name) ~= nil then return end
	local stub
	stub = function(...)
		local args, n = { ... }, select("#", ...)
		if not ns.ModuleLoad(m.key, function()
			local f = rawget(ns, name)
			if f and f ~= stub then f(unpack(args, 1, n)) end
		end) then return nil end
		local f = rawget(ns, name)
		if f and f ~= stub then return f(...) end
		return nil
	end
	ns[name] = stub
	m.shells[name] = stub
	return stub
end
