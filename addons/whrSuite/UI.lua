-- whrSuite · 页签框架与面板窗口（照 GI UI.lua 的两级导航）
-- 功能文件只写 ns.RegisterPage{ key, title, order, cat, build, refresh }；
-- 导航按 cat 分大类：一级大类按钮 + 二级成员页（缩进小按钮），页 key 不变、/whr <key> 照旧直达。
local _, ns = ...

local W, H = 800, 560
local BIG_W, BIG_H = 108, 34     -- 一级大类按钮
local SUB_W, SUB_H = 92, 24      -- 二级成员页按钮
local pages, frame, body, current = {}, nil, nil, nil
local bigButtons, subButtons = {}, {}
local navEntries = {}

-- 大类：order 决定左栏顺序；members 由页的 cat 自动归集（不用手填，加页即归位）
local GROUPS = {
	{ key = "general", order = 1, title = ns.L("通用", "General"),   icon = "Interface\\Icons\\INV_Misc_Gear_01" },
	{ key = "class",   order = 2, title = ns.L("职业", "Class"),     icon = "Interface\\Icons\\INV_Misc_Book_11" },
	{ key = "monitor", order = 3, title = ns.L("监控", "Monitor"),   icon = "Interface\\Icons\\Ability_Hunter_SniperShot" },
	{ key = "prof",    order = 4, title = ns.L("专业", "Professions"), icon = "Interface\\Icons\\Trade_Hatchet" },
	{ key = "set",     order = 5, title = ns.L("设置", "Settings"),  icon = "Interface\\Icons\\INV_Misc_QuestionMark" },
}
local GROUPBY = {}
for _, g in ipairs(GROUPS) do GROUPBY[g.key] = g end
ns._NavGroups = GROUPS

function ns.RegisterPage(p)
	if not (p and p.key) then return end
	for i, q in ipairs(pages) do if q.key == p.key then pages[i] = p; return end end
	pages[#pages + 1] = p
	table.sort(pages, function(a, b) return (a.order or 99) < (b.order or 99) end)
end
ns._Pages = pages

local function findPage(key) for _, p in ipairs(pages) do if p.key == key then return p end end end
local function catOf(p) return GROUPBY[p.cat] and p.cat or "general" end
local function membersOf(catKey)
	local t = {}
	for _, p in ipairs(pages) do if catOf(p) == catKey then t[#t + 1] = p end end
	return t
end

-- 左栏条目：单页的大类 = 单独一格（点了直接开）；多页的大类 = 可展开
local function buildNavEntries()
	navEntries = {}
	for _, g in ipairs(GROUPS) do
		local mem = membersOf(g.key)
		if #mem == 1 then
			navEntries[#navEntries + 1] = { order = g.order, page = mem[1], single = g }
		elseif #mem > 1 then
			navEntries[#navEntries + 1] = { order = g.order, grp = g, members = mem }
		end
	end
	-- 没有归类的页（没写 cat 又不在 GROUPS）兜底塞进通用
	for _, p in ipairs(pages) do
		local found = false
		for _, e in ipairs(navEntries) do
			if e.page == p then found = true end
			if e.grp then for _, m in ipairs(e.members) do if m == p then found = true end end end
		end
		if not found then navEntries[#navEntries + 1] = { order = p.order or 99, page = p } end
	end
	table.sort(navEntries, function(a, b) return a.order < b.order end)
end

local function groupKeyOfPage(key)
	local p = findPage(key)
	return p and catOf(p) or nil
end

local function refreshPage()
	local p = findPage(current)
	if p and type(p.refresh) == "function" then pcall(p.refresh, body) end
end

function ns.ShowPage(key)
	local p = findPage(key)
	if not p then p = pages[1] end
	if not p or not frame then return end
	current = p.key
	ns.db.ui.page = p.key
	-- 记住所在大类上次看的那页
	local gk = catOf(p)
	if GROUPBY[gk] then
		ns.db.ui.grpLast = ns.db.ui.grpLast or {}
		ns.db.ui.grpLast[gk] = p.key
	end
	if not p._body then
		p._body = CreateFrame("Frame", nil, body)
		p._body:SetAllPoints(body)
		if type(p.build) == "function" then pcall(p.build, p._body) end
	end
	for _, q in ipairs(pages) do if q._body then q._body:Hide() end end
	p._body:Show()
	pcall(refreshPage)
	if layoutNav then pcall(layoutNav) end
end

-- 选中的大类 = 当前页所在组（展开它）
local function openGroup()
	return current and groupKeyOfPage(current) or nil
end

local function layoutNav()
	local y = -46
	for _, e in ipairs(navEntries) do
		if e.grp then
			local g = e.grp
			local b = bigButtons[g.key]
			b:SetPoint("TOPLEFT", 12, y)
			y = y - BIG_H - 2
			local isOpen = openGroup() == g.key
			if isOpen then
				if b.LockHighlight then b:LockHighlight() else b:UnlockHighlight() end
				for _, m in ipairs(e.members) do
					local sb = subButtons[m.key]
					sb:ClearAllPoints(); sb:SetPoint("TOPLEFT", 26, y)
					sb:Show()
					if m.key == current then sb:LockHighlight() else sb:UnlockHighlight() end
					y = y - SUB_H - 2
				end
			else
				b:UnlockHighlight()
				for _, m in ipairs(e.members) do subButtons[m.key]:Hide() end
			end
		else
			local b = bigButtons["page:" .. e.page.key]
			b:SetPoint("TOPLEFT", 12, y)
			if e.page.key == current then b:LockHighlight() else b:UnlockHighlight() end
			y = y - BIG_H - 6
		end
	end
end

local function onBigClick(self)
	local gk, pageKey = self._grp, self._page
	if pageKey then ns.ShowPage(pageKey); return end
	-- 多页大类：跳到上次看的那页，没有就第一页
	local mem = membersOf(gk)
	local last = ns.db.ui.grpLast and ns.db.ui.grpLast[gk]
	local to = mem[1] and mem[1].key
	for _, p in ipairs(mem) do if p.key == last then to = last end end
	if to then ns.ShowPage(to) end
end

local function onSubClick(self) ns.ShowPage(self._page) end

local function buildNav()
	buildNavEntries()
	for _, b in pairs(bigButtons) do b:Hide() end
	for _, b in pairs(subButtons) do b:Hide() end
	for _, e in ipairs(navEntries) do
		if e.grp then
			local g = e.grp
			local b = bigButtons[g.key]
			if not b then
				b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
				b:SetSize(BIG_W, BIG_H)
				b:SetScript("OnClick", onBigClick)
				bigButtons[g.key] = b
			end
			b._grp = g.key
			b:SetText(g.title)
			b:Show()
			for _, m in ipairs(e.members) do
				local sb = subButtons[m.key]
				if not sb then
					sb = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
					sb:SetSize(SUB_W, SUB_H)
					sb:SetScript("OnClick", onSubClick)
					subButtons[m.key] = sb
				end
				sb._page = m.key
				sb:SetText(m.tabTitle or m.title or m.key)
			end
		else
			local key = "page:" .. e.page.key
			local b = bigButtons[key]
			if not b then
				b = CreateFrame("Button", nil, frame, "UIPanelButtonTemplate")
				b:SetSize(BIG_W, BIG_H)
				b:SetScript("OnClick", onBigClick)
				bigButtons[key] = b
			end
			b._page = e.page.key
			b:SetText(e.single and e.single.title or (e.page.tabTitle or e.page.title))
			b:Show()
		end
	end
	layoutNav()
end

local function buildFrame()
	if frame then return end
	frame = CreateFrame("Frame", "whrSuitePanel", UIParent)
	frame:SetSize(W, H)
	frame:SetPoint("CENTER")
	frame:SetFrameStrata("DIALOG")
	frame:EnableMouse(true)
	frame:SetMovable(true)
	frame:RegisterForDrag("LeftButton")
	frame:SetScript("OnDragStart", function(self) self:StartMoving() end)
	frame:SetScript("OnDragStop", function(self) self:StopMovingOrSizing() end)
	if frame.SetBackdrop then
		pcall(frame.SetBackdrop, frame, {
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
			edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
			tile = true, tileSize = 24, edgeSize = 20,
			insets = { left = 5, right = 5, top = 5, bottom = 5 },
		})
	end
	local title = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	title:SetPoint("TOPLEFT", 18, -14)
	title:SetText(ns.TITLE .. "  |cffaaaaaa v" .. ns.VERSION .. "|r")
	local close = CreateFrame("Button", nil, frame, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -6, -6)
	close:SetScript("OnClick", function() frame:Hide() end)
	local hint = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	hint:SetPoint("BOTTOMLEFT", 18, 12)
	hint:SetText("/whr " .. ns.L("打开面板 · 左侧大类展开子页 · 设置就近放在功能页", "opens panel · left groups expand sub-pages · settings live on pages"))
	body = CreateFrame("Frame", nil, frame)
	body:SetPoint("TOPLEFT", 146, -44)
	body:SetSize(W - 166, H - 84)

	frame.name = ns.TITLE
	if type(Settings) == "table" and type(Settings.RegisterCanvasLayoutCategory) == "function" then
		local ok, cat = pcall(Settings.RegisterCanvasLayoutCategory, frame, ns.TITLE)
		if ok and cat then
			pcall(Settings.RegisterAddOnCategory, cat)
			ns.settingsCategory = cat
		end
	end
	if not ns.settingsCategory and type(InterfaceOptions_AddCategory) == "function" then
		pcall(InterfaceOptions_AddCategory, frame)
	end
end

function ns.OpenPanel(key)
	buildFrame()
	buildNav()
	frame:Show()
	ns.ShowPage(key or ns.db.ui.page or (pages[1] and pages[1].key))
end

-- ---------------- 内置页：功能总开关 / 全部设置 ----------------
local function buildFeatures(p)
	local y = -14
	local h = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	h:SetPoint("TOPLEFT", 16, y); h:SetText(ns.L("功能总开关", "Feature switches"))
	y = y - 30
	local note = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	note:SetPoint("TOPLEFT", 16, y)
	note:SetText(ns.L("按大类分组；勾选即开/关，【前往】直达功能页。", "Grouped by category; toggle on/off, [Go] jumps to the page."))
	y = y - 26
	local items = {}
	for _, f in ipairs(ns.FeatureList()) do
		items[#items + 1] = {
			id = "feat." .. f.key, type = "check",
			text = (ns.FEATURE_CATBY[f.cat] and (ns.FEATURE_CATBY[f.cat].zh .. " · ") or "") .. f.zh .. "  —  " .. (f.desc or ""),
			get = function() return ns.FeatureOn(f.key) end,
			set = function(v) ns.SetFeature(f.key, v) end,
		}
		items[#items + 1] = {
			id = "feat.go." .. f.key, type = "button", inline = true, x = 540, width = 60,
			text = ns.L("前往", "Go"), onClick = function() ns.OpenPanel(f.page or f.key) end,
		}
	end
	ns.RegisterSettings({ key = "__features", title = "功能总开关", items = items })
	y = ns.SettingsBlock(p, "__features", 16, y)

	-- 可插拔模块开关（独立于功能页：一个模块可以拼多个来源）
	if ns.ModuleList and #ns.ModuleList() > 0 then
		local hd = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		hd:SetPoint("TOPLEFT", 16, y - 8)
		hd:SetText(ns.L("可插拔模块", "Pluggable modules"))
		y = y - 36
		local mitems = {}
		for _, m in ipairs(ns.ModuleList()) do
			mitems[#mitems + 1] = {
				id = "mod." .. m.key, type = "check",
				text = (ns.FEATURE_CATBY[m.cat] and (ns.FEATURE_CATBY[m.cat].zh .. " · ") or "") .. (m.zh or m.key)
					.. (m.sources and ("  (" .. #m.sources .. " 个来源)") or ""),
				get = function() return ns.ModuleOn(m.key) end,
				set = function(v) ns.SetModule(m.key, v) end,
			}
		end
		ns.RegisterSettings({ key = "__modules", title = "可插拔模块", items = mitems })
		ns.SettingsBlock(p, "__modules", 16, y)
	end
end

local function buildSettings(p)
	local h = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
	h:SetPoint("TOPLEFT", 16, -14); h:SetText(ns.L("全部设置（索引）", "All settings (index)"))
	local note = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	note:SetPoint("TOPLEFT", 16, -44)
	note:SetText(ns.L("真正能改的设置放在各功能页，这里只做总览。", "Editable settings live on each feature page; this is an overview."))
	ns.SettingsAll(p, 16, -76)
end

ns.RegisterPage({ key = "features", title = ns.L("功能总开关", "Features"), cat = "set", order = 90, build = buildFeatures })
ns.RegisterPage({ key = "settings", title = ns.L("全部设置", "Settings"), cat = "set", order = 91, build = buildSettings })

ns.AddInit(function()
	if frame and type(Settings) == "table" and type(Settings.RegisterCanvasLayoutCategory) == "function" and not ns.settingsCategory then
		local ok, cat = pcall(Settings.RegisterCanvasLayoutCategory, frame, ns.TITLE)
		if ok and cat then pcall(Settings.RegisterAddOnCategory, cat); ns.settingsCategory = cat end
	end
end)
