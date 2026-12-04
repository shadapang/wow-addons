---------------------------------------------------------------------------
-- whrBankFix 设置面板（新版 Settings API + 旧版 InterfaceOptions 回退）
---------------------------------------------------------------------------
local ns = _G.whrBankFix
if not ns then return end

local panel = CreateFrame("Frame", "whrBankFixPanel", UIParent)
panel.name = "whrBankFix 银行布局修复"

local function Label(text, x, y, font)
	local f = panel:CreateFontString(nil, "OVERLAY", font or "GameFontNormal")
	f:SetPoint("TOPLEFT", x, y)
	f:SetText(text)
	return f
end

local function Button(text, x, y, w, fn)
	local b = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate")
	b:SetSize(w, 24)
	b:SetPoint("TOPLEFT", x, y)
	b:SetText(text)
	b:SetScript("OnClick", fn)
	return b
end

local function Check(key, label, y, afterFn)
	local cb = CreateFrame("CheckButton", "whrBankFixCB_" .. key, panel, "UICheckButtonTemplate")
	cb:SetPoint("TOPLEFT", 22, y)
	_G[cb:GetName() .. "Text"]:SetText(label)
	cb:SetChecked(ns.db and ns.db[key] or false)
	cb:SetScript("OnClick", function(self)
		if ns.db then ns.db[key] = self:GetChecked() and true or false end
		if type(afterFn) == "function" then afterFn(self:GetChecked() and true or false) end
	end)
	return cb
end

local statusText
local function Refresh()
	if not statusText then return end
	local S = ns.State
	local state = S.applied and "|cff00ff00已重排|r" or "|cffff9900未重排|r"
	local mf = ns.GetMoneyFrame and ns.GetMoneyFrame() or nil
	statusText:SetText(
		"自动重排：" .. (ns.db and ns.db.enabled and "|cff00ff00开|r" or "|cffff0000关|r")
		.. "    金币框：" .. (mf and "存在" or "未出现(打开银行)")
		.. "\n状态：" .. state .. "    累计重排 " .. (S.applyCount or 0) .. " 次"
		.. "\n左下角偏移：(" .. (ns.db and ns.db.offsetX or 8) .. ", " .. (ns.db and ns.db.offsetY or 4) .. ")"
	)
end

local function EditNum(label, key, x, y)
	Label(label, x, y + 5, "GameFontHighlightSmall")
	local eb = CreateFrame("EditBox", "whrBankFixEB_" .. key, panel, "InputBoxTemplate")
	eb:SetSize(70, 22)
	eb:SetPoint("TOPLEFT", x + 150, y)
	eb:SetAutoFocus(false)
	eb:SetNumeric(true)
	eb:SetText(tostring(ns.db and ns.db[key] or 0))
	eb:SetScript("OnEnterPressed", function(self)
		local v = tonumber(self:GetText())
		if v and ns.db then ns.db[key] = v; ns.ApplyLayout() end
		self:ClearFocus()
	end)
	eb:SetScript("OnEditFocusLost", function(self)
		local v = tonumber(self:GetText())
		if v and ns.db then ns.db[key] = v end
	end)
	return eb
end

---------------------------------------------------------------------------
-- 布局
---------------------------------------------------------------------------
panel:SetSize(470, 330)

Label("whrBankFix · 银行布局修复", 22, -18, "GameFontNormalLarge")
Label("独立于 !Pig 运行，不修改它的任何文件；!Pig 升级后依然有效。", 22, -44, "GameFontHighlightSmall")
Label("作用：银行打开时把金币框挪到左下角，右下角让给 !Pig 的快捷存储按钮排。", 22, -62, "GameFontHighlightSmall")

statusText = Label("", 22, -92, "GameFontHighlight")

Check("enabled", "启用自动重排（关闭则停止干预，可手动还原）", -150, function()
	Refresh()
end)
Check("verbose", "诊断输出", -176)

EditNum("左下角 X 偏移", "offsetX", 22, -208)
EditNum("左下角 Y 偏移", "offsetY", 22, -238)

Button("立即重排", 22, -278, 100, function() ns.ApplyLayout(); Refresh() end)
Button("还原位置", 132, -278, 100, function() ns.Restore(); Refresh() end)
Button("诊断 probe", 242, -278, 110, function() ns.Probe() end)

Button("帮助", 22, -308, 100, function() ns.Handler("help") end)
Button("刷新状态", 132, -308, 100, Refresh)

Label("命令：/whrbankfix on|off|apply|restore|probe|status|x <n>|y <n>", 22, -340, "GameFontHighlightSmall")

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
