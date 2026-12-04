-- whrMount_Options.lua —— 五花肉自动上坐骑（无限服）的设置面板
-- 只负责「把已有配置挂到游戏设置界面」，不改自动上马主逻辑。
-- 主文件 whrMount.lua 必须先加载（.toc 里排在本文件前面）。

local ADDON, ns = ...
if type(ns) ~= "table" then return end

local db = ns.db
if type(db) ~= "table" then return end

local DEFAULTS = ns.DEFAULTS or {}
local PANEL_TITLE = "五花肉自动上坐骑（无限服）"

local function P(...)
	if type(ns.Print) == "function" then ns.Print(...) end
end

local panel
local refreshes = {}

local function Refresh()
	for i = 1, #refreshes do
		pcall(refreshes[i])
	end
end

---------------------------------------------------------------------------
-- 控件工厂（只用无限服上已被其它插件实证可用的模板）
---------------------------------------------------------------------------

local function Label(text, x, y, font)
	local f = panel:CreateFontString(nil, "OVERLAY", font or "GameFontNormal")
	f:SetPoint("TOPLEFT", x, y)
	f:SetText(text)
	return f
end

local function Check(key, text, y, after)
	local cb = CreateFrame("CheckButton", nil, panel, "UICheckButtonTemplate")
	cb:SetSize(24, 24)
	cb:SetPoint("TOPLEFT", 22, y)
	if cb.Text then
		cb.Text:SetText(text)
		if cb.Text.SetFontObject then cb.Text:SetFontObject(GameFontNormal) end
	end
	cb:SetScript("OnClick", function(self)
		db[key] = self:GetChecked() and true or false
		if after then after(self) end
	end)
	refreshes[#refreshes + 1] = function()
		cb:SetChecked(db[key] and true or false)
	end
	return cb
end

local function Stepper(key, text, lo, hi, step, y, suffix)
	Label(text, 22, y + 4)
	local minus = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	minus:SetSize(24, 22)
	minus:SetPoint("TOPLEFT", 205, y)
	minus:SetText("-")
	local value = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	value:SetPoint("TOPLEFT", 238, y + 5)
	value:SetWidth(70)
	local plus = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	plus:SetSize(24, 22)
	plus:SetPoint("TOPLEFT", 310, y)
	plus:SetText("+")

	local function Apply(delta)
		local n = tonumber(db[key]) or tonumber(DEFAULTS[key]) or lo
		n = n + delta * step
		n = math.max(lo, math.min(hi, n))
		if step < 1 then n = math.floor(n * 10 + 0.5) / 10 end
		db[key] = n
		value:SetText(tostring(n) .. (suffix or ""))
	end

	minus:SetScript("OnClick", function() Apply(-1) end)
	plus:SetScript("OnClick", function() Apply(1) end)
	refreshes[#refreshes + 1] = function()
		value:SetText(tostring(db[key] or DEFAULTS[key] or lo) .. (suffix or ""))
	end
end

local function Button(text, x, y, width, onClick)
	local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	b:SetSize(width, 26)
	b:SetPoint("TOPLEFT", x, y)
	b:SetText(text)
	b:SetScript("OnClick", onClick)
	return b
end

---------------------------------------------------------------------------
-- 面板
---------------------------------------------------------------------------

local function BuildPanel()
	panel = CreateFrame("Frame", "whrMountOptionsPanel", UIParent)
	panel:SetSize(470, 660)
	panel:SetPoint("CENTER")
	panel:SetFrameStrata("DIALOG")
	panel:EnableMouse(true)
	if panel.SetBackdrop then
		panel:SetBackdrop({
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 24, edgeSize = 20,
			insets = { left = 5, right = 5, top = 5, bottom = 5 },
		})
		panel:SetBackdropColor(0.08, 0.08, 0.08, 0.95)
	end
	panel:SetMovable(true)
	panel:RegisterForDrag("LeftButton")
	panel:SetScript("OnDragStart", function(self) self:StartMoving() end)
	panel:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
	panel:SetScript("OnShow", Refresh)
	panel:Hide()

	Label(PANEL_TITLE, 22, -18, "GameFontNormalLarge")
	Label("脱战满设定秒数自动上马；所有设置也可用 /whrmount 命令改。", 22, -42, "GameFontHighlightSmall")

	Check("enabled", "启用自动上坐骑", -72, function(self)
		if type(ns.Handler) == "function" then
			ns.Handler(self:GetChecked() and "on" or "off")
		end
	end)

	Stepper("delay", "脱战等待（秒）", 0, 120, 1, -108)
	Stepper("cooldown", "施法冷却窗口（秒）", 0, 120, 1, -140)
	Stepper("maxFails", "连续失败上限（次）", 1, 50, 1, -172)
	Stepper("assumeSecs", "施法后判定失败（秒）", 1, 30, 1, -204)

	Check("indoorsBlock", "室内阻止上马", -238)
	Check("movingBlock", "移动中阻止上马", -266)
	Check("castbarBlock", "施法条显示时阻止上马", -294)
	Check("sitBlock", "坐下时阻止上马（推断）", -322)
	Check("swimBlock", "游泳时阻止上马", -350)
	Check("restBlock", "休息区阻止上马", -378)
	Check("eatBlock", "进食/饮水中阻止上马（防打断恢复）", -406)
	Check("soundOnFail", "失败暂停时提示音", -434)
	Check("debug", "后台诊断输出（被挡时刷屏）", -462)

	Label("一键暂停/恢复按键（ALT-Z 或 ALT+Z；off=禁用；战斗中改键脱战后生效）", 22, -498, "GameFontHighlightSmall")
	local hotkey = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
	hotkey:SetSize(150, 24)
	hotkey:SetPoint("TOPLEFT", 300, -494)
	hotkey:SetAutoFocus(false)
	hotkey:SetFontObject(GameFontHighlight)
	hotkey:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	hotkey:SetScript("OnEditFocusLost", function(self)
		local s = tostring(self:GetText() or ""):match("^%s*(.-)%s*$") or ""
		s = s:upper()
		if s == "" then s = "ALT-Z" end
		local combo = type(ns.ParseCombo) == "function" and ns.ParseCombo(s) or nil
		if not combo and s ~= "OFF" and s ~= "NONE" then
			P("按键格式不对，已还原为 " .. tostring(db.hotkey or "ALT-Z"))
		else
			if s == "OFF" or s == "NONE" then
				db.hotkey = "OFF"
				if type(ns.ToggleHotkey) == "function" then ns.ToggleHotkey(false) end
			else
				-- 走 FormatCombo 规范化：ALT+Z / alt-z 都存成 ALT-Z，避免原样存串导致匹配不上
				db.hotkey = type(ns.FormatCombo) == "function" and ns.FormatCombo(combo) or s
			end
			-- 立即把新组合键重绑到安全按钮；战斗中会排队到脱战后自动应用
			if type(ns.ApplyHotkeyBinding) == "function" then ns.ApplyHotkeyBinding() end
		end
		Refresh()
	end)
	refreshes[#refreshes + 1] = function()
		hotkey:SetText(tostring(db.hotkey or DEFAULTS.hotkey or "ALT-Z"))
	end

	Label("指定坐骑法术（留空=自动探测；可填 ID 或法术名）", 22, -534, "GameFontHighlightSmall")
	local spell = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
	spell:SetSize(190, 24)
	spell:SetPoint("TOPLEFT", 210, -530)
	spell:SetAutoFocus(false)
	spell:SetFontObject(GameFontHighlight)
	spell:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
	spell:SetScript("OnEditFocusLost", function(self)
		local s = tostring(self:GetText() or ""):match("^%s*(.-)%s*$") or ""
		if s == "" then
			db.spellID, db.spellName = nil, nil
		elseif tonumber(s) then
			db.spellID, db.spellName = tonumber(s), nil
		else
			db.spellID, db.spellName = nil, s
		end
		Refresh()
	end)
	refreshes[#refreshes + 1] = function()
		spell:SetText(tostring(db.spellID or db.spellName or ""))
	end

	Button("恢复默认", 22, -570, 110, function()
		if type(ns.Handler) == "function" then ns.Handler("reset") end
		Refresh()
	end)
	Button("探测坐骑", 142, -570, 130, function()
		if type(ns.CmdList) == "function" then ns.CmdList()
		elseif type(ns.Handler) == "function" then ns.Handler("list") end
	end)
	Button("帮助", 282, -570, 80, function()
		if type(ns.Handler) == "function" then ns.Handler("help") end
	end)
	Button("关闭", 22, -608, 100, function() panel:Hide() end)
	Button("查看诊断", 132, -608, 110, function()
		if type(ns.Handler) == "function" then ns.Handler("dbg") end
	end)
	Button("暂停/恢复", 252, -608, 105, function()
		if type(ns.ToggleHotkey) == "function" then ns.ToggleHotkey() end
		Refresh()
	end)

	Refresh()
end

---------------------------------------------------------------------------
-- 注册到「设置 → 插件」，老客户端退回旧版界面选项
---------------------------------------------------------------------------

local function OpenPanel()
	local cat = ns.settingsCategory
	if cat and type(Settings) == "table" and type(Settings.OpenToCategory) == "function" then
		local ok = pcall(Settings.OpenToCategory, cat.ID or cat)
		if ok then return end
	end
	if type(InterfaceOptionsFrame_OpenToCategory) == "function" then
		pcall(InterfaceOptionsFrame_OpenToCategory, panel)
		return
	end
	panel:Show()
end

local function RegisterPanel()
	if ns.settingsCategory then return true end
	if type(Settings) == "table" and type(Settings.RegisterCanvasLayoutCategory) == "function" then
		local ok, cat = pcall(Settings.RegisterCanvasLayoutCategory, panel, PANEL_TITLE)
		if ok and cat then
			pcall(Settings.RegisterAddOnCategory, cat)
			ns.settingsCategory = cat
			-- 挂进设置窗口后不能再拖，否则会把内容拖出设置页
			panel:SetMovable(false)
			panel:RegisterForDrag()
			panel:SetScript("OnDragStart", nil)
			panel:SetScript("OnDragStop", nil)
			return true
		end
	end
	if type(InterfaceOptions_AddCategory) == "function" then
		panel.name = PANEL_TITLE
		InterfaceOptions_AddCategory(panel)
		return true
	end
	return false
end

if type(_G.CreateFrame) == "function" then
	BuildPanel()
	if not RegisterPanel() then
		P("设置面板注册失败；仍可用 /whrmount 管理全部选项。")
	end

	-- 让 /whrmount options（或 /whrmount 设置）直接打开面板
	local rawHandler = ns.Handler
	if type(rawHandler) == "function" then
		ns.Handler = function(line)
			local s = tostring(line or "")
			local cmd = s:match("^(%S+)")
			if cmd == "options" or cmd == "ui" or cmd == "设置" then
				OpenPanel()
				return
			end
			local result = rawHandler(line)
			if panel and panel:IsShown() then Refresh() end
			return result
		end
		if type(_G.SlashCmdList) == "table" then
			_G.SlashCmdList.WHRMOUNT = ns.Handler
		end
	end
end
