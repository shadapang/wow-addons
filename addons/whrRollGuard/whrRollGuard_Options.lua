---------------------------------------------------------------------------
-- whrRollGuard 设置面板（新版 Settings API + 旧版 InterfaceOptions 回退）
---------------------------------------------------------------------------
local ns = _G.whrRollGuard
if not ns then return end

local panel = CreateFrame("Frame", "whrRollGuardPanel", UIParent)
panel.name = "whrRollGuard 掷骰守护"

local function Label(text, x, y, font)
	local f = panel:CreateFontString(nil, "OVERLAY", font or "GameFontNormal")
	f:SetPoint("TOPLEFT", x, y)
	f:SetText(text)
	return f
end

---------------------------------------------------------------------------
-- 状态显示（动态刷新）
---------------------------------------------------------------------------
local statusText
local function Refresh()
	if not statusText then return end
	local S = ns.State
	local state = S.wrapped and "|cff00ff00已启用|r" or "|cffff0000未启用|r"
	local frameState = ns.FindFrame() and "存在" or "未出现"
	statusText:SetText("保护状态：" .. state .. "    目标框 PIG_RollLsitUI：" .. frameState
		.. "\n已拦截崩溃：" .. (S.swallowed or 0) .. " 次"
		.. (S.lastError and ("\n最近错误：" .. tostring(S.lastError):gsub("\n", " ")) or ""))
end

local function Check(key, label, y)
	local cb = CreateFrame("CheckButton", "whrRollGuardCB_" .. key, panel, "UICheckButtonTemplate")
	cb:SetPoint("TOPLEFT", 22, y)
	_G[cb:GetName() .. "Text"]:SetText(label)
	cb:SetChecked(ns.db and ns.db[key] or false)
	cb:SetScript("OnClick", function(self)
		if ns.db then ns.db[key] = self:GetChecked() and true or false end
		if key == "enabled" then
			if ns.db.enabled then ns.Install() else ns.Uninstall() end
			Refresh()
		end
	end)
	return cb
end

local function Button(text, x, y, w, fn)
	local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	b:SetSize(w, 24)
	b:SetPoint("TOPLEFT", x, y)
	b:SetText(text)
	b:SetScript("OnClick", fn)
	return b
end

---------------------------------------------------------------------------
-- 布局
---------------------------------------------------------------------------
panel:SetSize(470, 320)

Label("whrRollGuard · 掷骰框崩溃守护", 22, -18, "GameFontNormalLarge")
Label("独立于 !Pig 运行，不修改它的任何文件；!Pig 升级后依然有效。", 22, -44, "GameFontHighlightSmall")
Label("作用：给 !Pig 掷骰框的 OnEvent 套保护罩，静默兜住无限服偶发的 nil 崩溃。", 22, -62, "GameFontHighlightSmall")

statusText = Label("", 22, -92, "GameFontHighlight")

Check("enabled", "启用保护（关闭则还原 !Pig 原始脚本）", -150)
Check("report", "拦截时聊天框提示", -176)

Button("立即安装", 22, -208, 100, function() ns.Install(); Refresh() end)
Button("卸载还原", 132, -208, 100, function() ns.Uninstall(); Refresh() end)
Button("自测保护罩", 242, -208, 110, function() ns.Handler("test"); Refresh() end)

Button("刷新状态", 22, -244, 100, Refresh)
Button("诊断开关", 132, -244, 100, function() ns.Handler("diag") end)
Button("帮助", 242, -244, 110, function() ns.Handler("help") end)

Label("命令：/rollguard on|off|status|report|test", 22, -284, "GameFontHighlightSmall")
Label("发生崩溃时默认完全静默；开启 report 可在聊天框看到拦截记录。", 22, -300, "GameFontHighlightSmall")

panel:SetScript("OnShow", Refresh)

---------------------------------------------------------------------------
-- 注册到暴雪设置界面
---------------------------------------------------------------------------
local registered = false
if type(Settings) == "table" then
	if type(Settings.RegisterCanvasLayoutCategory) == "function" and type(Settings.RegisterAddOnCategory) == "function" then
		local ok, cat = pcall(function()
			local c = Settings.RegisterCanvasLayoutCategory(panel, panel.name)
			Settings.RegisterAddOnCategory(c)
			return c
		end)
		if ok and cat then
			registered = true
			ns.category = cat
			ns.openPanel = function()
				if cat.ID and Settings.OpenToCategory then Settings.OpenToCategory(cat.ID) end
			end
		end
	end
end
if not registered and type(InterfaceOptions_AddCategory) == "function" then
	pcall(InterfaceOptions_AddCategory, panel)
	ns.openPanel = function() if InterfaceOptionsFrame_OpenToCategory then InterfaceOptionsFrame_OpenToCategory(panel) end end
end
