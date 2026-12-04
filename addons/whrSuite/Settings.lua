-- whrSuite · 设置描述表 + 统一渲染器（抄 GI Settings.lua 的"描述驱动"思路，做精简版）
-- ⛔ 功能文件只写 ns.RegisterSettings{...}，不自己 CreateFrame 控件；画框体是这里的事。
-- item.type: check · step · edit · button · note · head
--   check: { text, get, set, after }        get 返回 boolean，set(v)
--   step:  { text, lo, hi, step, suffix, get, set }   数字步进器（不用滑块，无限服稳）
--   edit:  { text, get, set }               get 返回字符串，set(str)
--   button:{ text, width, onClick }
--   note:  { text }                         灰色小字说明
--   head:  { text }                         组内小标题
local _, ns = ...

local GROUPS, BYKEY = {}, {}
ns._SettingsGroups = GROUPS

function ns.RegisterSettings(g)
	if not (g and g.key) or BYKEY[g.key] then return end
	BYKEY[g.key] = g
	for i, it in ipairs(g.items or {}) do
		it.group = g
		it.id = it.id or (g.key .. "." .. i)
	end
	GROUPS[#GROUPS + 1] = g
	table.sort(GROUPS, function(a, b) return (a.order or 99) < (b.order or 99) end)
end

function ns.SettingsGroup(key) return BYKEY[key] end
function ns.SettingsList() return GROUPS end

-- 画出来的控件记一份（弱表）：任何一处改了值，Refresh 时全同步
local LIVE = setmetatable({}, { __mode = "k" })

local function txt(v)
	if type(v) == "function" then
		local ok, s = pcall(v)
		return ok and tostring(s or "") or ""
	end
	return tostring(v or "")
end

local function addRefresh(obj, fn)
	LIVE[obj] = fn
end

function ns.RefreshSettings(groupKey)
	for obj, fn in pairs(LIVE) do
		local g = obj._group
		if not groupKey or (g and g.key == groupKey) then pcall(fn, obj) end
	end
end

-- 单个控件构造器（只用无限服实证可用的模板）
local BUILDERS = {}

BUILDERS.check = function(it, parent, y, x)
	local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	cb:SetSize(24, 24)
	cb:SetPoint("TOPLEFT", x, y)
	cb._group = it.group
	if cb.Text then
		cb.Text:SetText(txt(it.text))
		if cb.Text.SetFontObject then pcall(cb.Text.SetFontObject, cb.Text, GameFontNormal) end
	end
	cb:SetScript("OnClick", function(self)
		local v = self:GetChecked() and true or false
		if type(it.set) == "function" then pcall(it.set, v) end
		if type(it.after) == "function" then pcall(it.after, v) end
		ns.RefreshSettings(it.group and it.group.key)
	end)
	addRefresh(cb, function(self)
		local on = false
		if type(it.get) == "function" then local ok, v = pcall(it.get); on = ok and v and true or false end
		self:SetChecked(on)
	end)
	return 28
end

BUILDERS.step = function(it, parent, y, x)
	local lo, hi, st = tonumber(it.lo) or 0, tonumber(it.hi) or 100, tonumber(it.step) or 1
	local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	label:SetPoint("TOPLEFT", x, y + 4)
	label:SetText(txt(it.text))
	local minus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	minus:SetSize(24, 22); minus:SetPoint("TOPLEFT", x + 190, y); minus:SetText("-")
	local value = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	value:SetPoint("TOPLEFT", x + 222, y + 5); value:SetWidth(64)
	local plus = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	plus:SetSize(24, 22); plus:SetPoint("TOPLEFT", x + 292, y); plus:SetText("+")
	value._group = it.group
	local function apply(delta)
		local cur = 0
		if type(it.get) == "function" then local ok, v = pcall(it.get); cur = ok and tonumber(v) or 0 end
		cur = (tonumber(cur) or 0) + delta * st
		cur = math.max(lo, math.min(hi, cur))
		if st < 1 then cur = math.floor(cur * 10 + 0.5) / 10 else cur = math.floor(cur + 0.5) end
		if type(it.set) == "function" then pcall(it.set, cur) end
		value:SetText(tostring(cur) .. (it.suffix or ""))
	end
	minus:SetScript("OnClick", function() apply(-1) end)
	plus:SetScript("OnClick", function() apply(1) end)
	addRefresh(value, function(self)
		local v = 0
		if type(it.get) == "function" then local ok, n = pcall(it.get); v = ok and tonumber(n) or 0 end
		self:SetText(tostring(v or 0) .. (it.suffix or ""))
	end)
	return 28
end

BUILDERS.edit = function(it, parent, y, x)
	local label = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	label:SetPoint("TOPLEFT", x, y + 5)
	label:SetText(txt(it.text))
	local eb = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	eb:SetSize(210, 22)
	eb:SetPoint("TOPLEFT", x + 190, y)
	eb:SetAutoFocus(false)
	eb._group = it.group
	eb:SetScript("OnEditFocusLost", function(self)
		if type(it.set) == "function" then pcall(it.set, self:GetText() or "") end
	end)
	eb:SetScript("OnEnterPressed", function(self)
		self:ClearFocus()
		if type(it.set) == "function" then pcall(it.set, self:GetText() or "") end
	end)
	addRefresh(eb, function(self)
		local s = ""
		if type(it.get) == "function" then local ok, v = pcall(it.get); s = ok and tostring(v or "") or "" end
		self:SetText(s)
	end)
	return 28
end

BUILDERS.button = function(it, parent, y, x)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(tonumber(it.width) or 130, 26)
	b:SetPoint("TOPLEFT", x, y)
	b:SetText(txt(it.text))
	b:SetScript("OnClick", function() if type(it.onClick) == "function" then pcall(it.onClick) end end)
	return 32
end

BUILDERS.note = function(it, parent, y, x)
	local f = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	f:SetPoint("TOPLEFT", x, y + 4)
	f:SetText(txt(it.text))
	return 22
end

BUILDERS.head = function(it, parent, y, x)
	local f = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	f:SetPoint("TOPLEFT", x, y)
	f:SetText(txt(it.text))
	return 30
end

-- 渲染一个设置组到 parent，从 (x, y) 开始往下排；返回排完后的 y（继续往下画用）
function ns.SettingsBlock(parent, groupKey, x, y)
	local g = BYKEY[groupKey]
	if not g then return y end
	x, y = x or 22, y or -20
	local startX = x
	for _, it in ipairs(g.items or {}) do
		local build = BUILDERS[it.type]
		if build then
			if it.inline and it.x then
				-- 行内项：不改 y，只挪 x（调用方保证前一项同高）
				local savedX = x
				x = startX + it.x
				build(it, parent, y + 26, x)
				x = savedX
				y = y + (it.row or 28)
			else
				y = y - build(it, parent, y, x)
			end
		end
	end
	return y
end

-- 全部设置索引（给"设置"总页用）：把每组标题 + 项平铺出来
function ns.SettingsAll(parent, x, y)
	local curY = y
	for _, g in ipairs(GROUPS) do
		local h = parent:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		h:SetPoint("TOPLEFT", x, curY)
		h:SetText(txt(g.title) .. (g.page and ("  [" .. tostring(g.page) .. "]") or ""))
		curY = curY - 28
		for _, it in ipairs(g.items or {}) do
			if it.type ~= "head" then
				local f = parent:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
				f:SetPoint("TOPLEFT", x + 16, curY)
				f:SetText("· " .. txt(it.text))
				curY = curY - 18
			end
		end
		curY = curY - 8
	end
	return curY
end
