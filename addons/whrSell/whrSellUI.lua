-- whrSell UI: merchant button bar + list / settings window + list pickers.
-- Loaded after whrSell.lua; everything is reached through the shared ns table.

local ADDON, ns = ...
-- whrSell.lua may rebuild db / db.settings (an old save with no settings table
-- gets one from DEFAULTS in ns.Init), so the UI must never keep a reference to
-- them: read through these each time, or a change lands in an orphan table and
-- silently never persists.
local function DB()
	if type(ns.db) ~= "table" then ns.Init() end
	return ns.db
end
local function S()
	local d = DB()
	if type(d.settings) ~= "table" then d.settings = {} end
	return d.settings
end
local Num = ns.Num
local Str = ns.Str
local Readable = ns.Readable

local BTP = BackdropTemplateMixin and "BackdropTemplate" or nil

---------------------------------------------------------------------------
-- widgets (kept off Blizzard templates we cannot verify on this client)
---------------------------------------------------------------------------
local function Font(parent, style, text)
	local t = parent:CreateFontString(nil, "OVERLAY", style or "GameFontHighlightSmall")
	t:SetJustifyH("LEFT")
	if t.SetWordWrap then t:SetWordWrap(false) end
	if text then t:SetText(text) end
	return t
end

local function Button(parent, text, w, h, onclick)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(w or 60, h or 20)
	if text then b:SetText(text) end
	b:SetScript("OnClick", function(self, mouse)
		if onclick then pcall(onclick, self, mouse) end
	end)
	return b
end

-- our own checkbox: no template dependency, the tick is a stock texture
local function Check(parent, label, tip, get, set)
	local cb = CreateFrame("Button", nil, parent)
	cb:SetSize(18, 18)
	cb.box = cb:CreateTexture(nil, "ARTWORK")
	cb.box:SetAllPoints()
	cb.box:SetColorTexture(0.1, 0.1, 0.12, 0.9)
	cb.edge = cb:CreateTexture(nil, "OVERLAY")
	cb.edge:SetPoint("TOPLEFT", cb, "TOPLEFT", 1, -1)
	cb.edge:SetPoint("BOTTOMRIGHT", cb, "BOTTOMRIGHT", -1, 1)
	cb.edge:SetColorTexture(0.5, 0.45, 0.25, 1)
	cb.mark = cb:CreateTexture(nil, "OVERLAY")
	cb.mark:SetAllPoints()
	cb.mark:SetTexture("Interface\\Buttons\\UI-CheckBox-Check")
	cb.label = Font(parent, "GameFontHighlightSmall", label)
	cb.label:SetPoint("LEFT", cb, "RIGHT", 3, 0)
	cb.SetValue = function(self, v)
		self.value = v and true or false
		self.mark:SetShown(self.value)
	end
	cb:SetValue(get and get() or false)
	cb:RegisterForClicks("LeftButtonUp")
	cb:SetScript("OnClick", function(self)
		local v = not self.value
		self:SetValue(v)
		if set then pcall(set, v) end
		ns.PlayTick()
	end)
	if tip then
		cb:SetScript("OnEnter", function(self) ns.Tip(self, label, tip) end)
		cb:SetScript("OnLeave", ns.HideTip)
	end
	return cb
end

function ns.PlayTick()
	if SOUNDKIT and PlaySound then pcall(PlaySound, SOUNDKIT.IG_MAINMENU_OPTION_CHECKBOX_ON) end
end

function ns.Tip(owner, title, body)
	if not GameTooltip then return end
	GameTooltip:SetOwner(owner, "ANCHOR_TOP")
	GameTooltip:SetText(title, 1, 0.82, 0, 1)
	if body then GameTooltip:AddLine(body, 1, 1, 1, true) end
	GameTooltip:Show()
end

function ns.HideTip()
	if GameTooltip then GameTooltip:Hide() end
end

function ns.TipItem(owner, id)
	if not (GameTooltip and id) then return end
	GameTooltip:SetOwner(owner, "ANCHOR_LEFT")
	local info = ns.Info(id)
	local link = info and info.link
	local done = false
	if link then done = pcall(GameTooltip.SetHyperlink, GameTooltip, link) end
	if not done and GameTooltip.SetItemByID then done = pcall(GameTooltip.SetItemByID, GameTooltip, id) end
	if not done then GameTooltip:SetText(ns.ItemName(id), 1, 1, 1) end
	GameTooltip:Show()
end

local function Backdrop(f, border)
	if f.SetBackdrop then
		pcall(f.SetBackdrop, f, {
			bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background-Dark",
			edgeFile = border and "Interface\\Tooltips\\UI-Tooltip-Border" or nil,
			edgeSize = 12, tile = true, tileSize = 16,
			insets = { left = 4, right = 4, top = 4, bottom = 4 },
		})
		if border and f.SetBackdropBorderColor then f:SetBackdropBorderColor(0.62, 0.5, 0.2, 1) end
	end
end

local function MakeDraggable(f, handle, save)
	handle:RegisterForDrag("LeftButton")
	handle:SetScript("OnDragStart", function() f:StartMoving() end)
	handle:SetScript("OnDragStop", function()
		f:StopMovingOrSizing()
		if save then pcall(save) end
	end)
end

---------------------------------------------------------------------------
-- Merchant button bar
-- ⛔ the default anchor is OUTSIDE the merchant window (above its top edge):
--    !Pig anchors inside at TOPLEFT y = -30 and lands on the goods grid.
---------------------------------------------------------------------------
local ANCHORS = {
	top = { point = "BOTTOMLEFT", rel = "TOPLEFT", x = 12, y = 6 },
	right = { point = "TOPLEFT", rel = "TOPRIGHT", x = 10, y = 0 },
	left = { point = "TOPRIGHT", rel = "TOPLEFT", x = -10, y = 0 },
	below = { point = "TOPLEFT", rel = "BOTTOMLEFT", x = 12, y = -12 },
}

local bar, barGrip, barButtons

local function PlaceBar()
	if not bar then return end
	bar:ClearAllPoints()
	local saved = DB().bar
	local parent = bar:GetParent()
	if type(saved) == "table" and tonumber(saved.x) and tonumber(saved.y) and saved.point and saved.rel then
		bar:SetPoint(saved.point, parent, saved.rel, saved.x, saved.y)
		return
	end
	if parent and parent ~= UIParent then
		local preset = ANCHORS[S().anchor] or ANCHORS.top
		bar:SetPoint(preset.point, parent, preset.rel, preset.x, preset.y)
	else
		local mf = _G.MerchantFrame
		if mf then
			local preset = ANCHORS[S().anchor] or ANCHORS.top
			bar:SetPoint(preset.point, mf, preset.rel, preset.x, preset.y)
		else
			bar:SetPoint("CENTER", UIParent, "CENTER", 0, 200)
		end
	end
end

local function SaveBar()
	if not bar then return end
	local p, _, rp, x, y = bar:GetPoint()
	if not (p and rp) then return end
	DB().bar = { point = p, rel = rp, x = math.floor(x + 0.5), y = math.floor(y + 0.5) }
end

function ns.BuildBar()
	if bar then return bar end
	barButtons = {}
	-- parent to the merchant window so it opens / closes with it (Deadeye does
	-- the same on this client); UIParent only as a fallback
	bar = CreateFrame("Frame", "whrSellBar", _G.MerchantFrame or UIParent, BTP)
	bar:SetSize(330, 28)
	bar:SetFrameStrata("HIGH")
	bar:SetMovable(true)
	bar:SetClampedToScreen(true)
	Backdrop(bar, true)
	bar:Hide()

	local title = Font(bar, "GameFontNormal", "whrSell")
	title:SetPoint("LEFT", bar, "LEFT", 8, 0)

	barGrip = CreateFrame("Button", nil, bar)
	barGrip:SetPoint("LEFT", title, "RIGHT", 6, 0)
	barGrip:SetSize(14, 18)
	barGrip.dot = barGrip:CreateTexture(nil, "ARTWORK")
	barGrip.dot:SetAllPoints()
	barGrip.dot:SetColorTexture(0.45, 0.4, 0.16, 1)
	barGrip:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	barGrip:SetScript("OnEnter", function(self) ns.Tip(self, "移动按钮条", "按住这个小块可以拖动整条工具条；右键任何按钮打开清单设置") end)
	barGrip:SetScript("OnLeave", ns.HideTip)
	MakeDraggable(bar, barGrip, SaveBar)

	local defs = {
		{ "卖出", "卖掉背包里的灰白物品和卖出清单里的物品", function() ns.StartSell({}) end },
		{ "买入", "把买入清单里的东西补到设定库存", function() ns.StartBuy({}) end },
		{ "丢弃", "丢弃清单里的灰白物品（删了找不回，点两下确认）", function() ns.DoDrop() end },
		{ "清单", "打开清单与设置窗口", function() ns.OpenConfig() end },
	}
	local prev = barGrip
	for i, def in ipairs(defs) do
		local b = CreateFrame("Button", "whrSellBarButton" .. i, bar, "UIPanelButtonTemplate")
		b:SetSize(56, 22)
		b:SetText(def[1])
		b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		b:SetPoint("LEFT", prev, "RIGHT", (i == 1) and 8 or 4, 0)
		b:SetScript("OnClick", function(self, mouse)
			if mouse == "RightButton" then
				ns.OpenConfig()
				return
			end
			if InCombatLockdown and InCombatLockdown() then
				ns.Print("战斗中不买卖 / 丢弃（安全动作要求），脱战再点。")
				return
			end
			pcall(def[3])
		end)
		b:SetScript("OnEnter", function(self) ns.Tip(self, def[1], def[2]) end)
		b:SetScript("OnLeave", ns.HideTip)
		barButtons[i] = b
		prev = b
	end
	PlaceBar()
	bar:Show()
	return bar
end

function ns.Bar() return bar end

function ns.ShowBar(show)
	local b = show and ns.BuildBar() or bar
	if b then b:SetShown(show and true or false) end
	if not show then ns.dropArmed = nil end
end

-- the drop needs a real click: arm on the first press, fire on the second
function ns.DoDrop()
	local armed = ns.dropArmed
	if armed and tonumber(armed.t) and ((GetTime and GetTime()) or 0) - armed.t < 3 then
		ns.DropAll({ sure = true })
	else
		ns.DropAll({})
	end
end

---------------------------------------------------------------------------
-- List / settings window
---------------------------------------------------------------------------
local W, H = 392, 486
local ROWS, ROWH = 8, 22
local win, tabs = nil, {}

local DEFAULT_SEED = {
	autoSell = false, autoBuy = false, sellGray = true, sellWhite = false,
	listQuality = 1, buyKeep = 0, batch = 12, gap = 0.35, buyGap = 0.6,
	dropQuality = 0, dropGrayAll = false, dropList = true, buyQty = 20, anchor = "top",
}

local function RefreshList() end

function ns.UIRefresh()
	if win and win:IsShown() then RefreshList() end
end

local function AddFoot(text, w, onclick, tip)
	local b = Button(win, text, w, 20, onclick)
	b:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", win.footX, 14)
	win.footX = win.footX + w + 4
	if tip then
		b:SetScript("OnEnter", function(self) ns.Tip(self, text, tip) end)
		b:SetScript("OnLeave", ns.HideTip)
	end
	table.insert(win.footBtns, b)
	return b
end

local function BuildWindow()
	if win then return win end
	win = CreateFrame("Frame", "whrSellWindow", UIParent, BTP)
	win:SetSize(W, H)
	win:SetPoint("CENTER", UIParent, "CENTER", 0, 0)
	win:SetFrameStrata("DIALOG")
	win:SetMovable(true)
	win:SetClampedToScreen(true)
	win:EnableMouse(true)
	win:EnableMouseWheel(true)
	win:SetToplevel(true)
	Backdrop(win, true)
	if win.SetHideOnEscape then pcall(win.SetHideOnEscape, win, true) end
	if type(UISpecialFrames) == "table" then
		local seen = false
		for _, n in ipairs(UISpecialFrames) do if n == "whrSellWindow" then seen = true end end
		if not seen then table.insert(UISpecialFrames, "whrSellWindow") end
	end
	win.footBtns = {}
	win.list = "sell"
	win.offset = 0

	local head = CreateFrame("Button", nil, win)
	head:SetSize(W - 44, 26)
	head:SetPoint("TOPLEFT", win, "TOPLEFT", 4, -2)
	MakeDraggable(win, head, nil)
	local title = Font(win, "GameFontNormal", "whrSell 售卖助手")
	title:SetPoint("LEFT", head, "LEFT", 8, 0)

	local close = CreateFrame("Button", nil, win, "UIPanelCloseButton")
	close:SetSize(24, 24)
	close:SetPoint("TOPRIGHT", win, "TOPRIGHT", -2, -2)
	close:SetScript("OnClick", function() win:Hide() end)

	local order = { "sell", "buy", "exclude", "drop", "cfg" }
	for i, key in ipairs(order) do
		local label = (key == "cfg") and "设置" or (ns.ListName(key) .. "清单")
		local b = Button(win, label, 72, 22, function()
			if key == "cfg" then
				win.cfg = true
			else
				win.cfg = nil
				win.list = key
			end
			win.offset = 0
			ns.Layout()
			ns.PlayTick()
		end)
		b:SetPoint("TOPLEFT", win, "TOPLEFT", 8 + (i - 1) * 75, -30)
		b.key = key
		b.plain = label
		tabs[i] = b
	end

	win.tip = Font(win, "GameFontHighlightSmall", "")
	win.tip:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -60)
	win.tip:SetWidth(W - 24)

	win.rows = {}
	for i = 1, ROWS do
		local r = CreateFrame("Button", nil, win)
		r:SetSize(W - 24, ROWH)
		r:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		r:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -78 - (i - 1) * ROWH)
		r:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		r.icon = r:CreateTexture(nil, "ARTWORK")
		r.icon:SetSize(18, 18)
		r.icon:SetPoint("LEFT", r, "LEFT", 0, 0)
		r.name = Font(r, "GameFontHighlightSmall", "")
		r.name:SetPoint("LEFT", r.icon, "RIGHT", 6, 0)
		r.name:SetWidth(180)
		r.info = Font(r, "GameFontDisableSmall", "")
		r.info:SetPoint("RIGHT", r, "RIGHT", -6, 0)
		r:SetScript("OnClick", function(self, mouse) ns.RowClick(self, mouse) end)
		r:SetScript("OnEnter", function(self) if self.id then ns.TipItem(self, self.id) end end)
		r:SetScript("OnLeave", ns.HideTip)
		r:Hide()
		win.rows[i] = r
	end

	-- bag mirror: our own buttons, no Blizzard frame is touched
	win.gridLabel = Font(win, "GameFontNormalSmall", "背包（左键加入当前清单 · 右键移除）")
	win.grid = CreateFrame("Frame", nil, win)
	win.grid:SetSize(10 * 28, 5 * 28)
	win.grid:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 12, 46)
	win.gridLabel:SetPoint("BOTTOMLEFT", win.grid, "TOPLEFT", 0, 3)
	win.cells = {}
	for i = 1, 50 do
		local row = math.floor((i - 1) / 10)
		local col = (i - 1) % 10
		local c = CreateFrame("Button", nil, win.grid)
		c:SetSize(26, 26)
		c:SetPoint("TOPLEFT", win.grid, "TOPLEFT", col * 28, -row * 28)
		c:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		c:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		c.icon = c:CreateTexture(nil, "ARTWORK")
		c.icon:SetAllPoints()
		c.icon:Hide()
		c.count = Font(c, "GameFontNormalSmall", "")
		c.count:SetPoint("BOTTOMRIGHT", c, "BOTTOMRIGHT", -1, 1)
		c.mark = c:CreateTexture(nil, "OVERLAY")
		c.mark:SetSize(8, 8)
		c.mark:SetPoint("TOPLEFT", c, "TOPLEFT", 1, -1)
		c.mark:SetColorTexture(0.2, 1, 0.2, 0.9)
		c.mark:Hide()
		c:SetScript("OnClick", function(self, mouse) ns.CellClick(self, mouse) end)
		c:SetScript("OnEnter", function(self) if self.id then ns.TipItem(self, self.id) end end)
		c:SetScript("OnLeave", ns.HideTip)
		c:Hide()
		win.cells[i] = c
	end

	-- drag an item out of the bags and drop it on this window to list it
	win:SetScript("OnReceiveDrag", function(self)
		local id = ns.CursorItem()
		if not id then
			ns.Print("光标上没有物品：先从背包拿起一件，再放下来。")
			return
		end
		local list = self.list or "sell"
		local ok, msg = ns.Add(list, id)
		ns.Print(msg or "?")
		if ok then ns.Layout() end
	end)
	win:SetScript("OnMouseWheel", function(_, delta)
		if win.cfg then return end
		win.offset = math.max(0, (Num(win.offset, 0) or 0) - (delta or 0))
		RefreshList()
	end)

	-- bottom row
	local editLabel = Font(win, "GameFontDisableSmall", "ID")
	editLabel:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 12, 18)
	win.entry = CreateFrame("EditBox", nil, win, "InputBoxTemplate")
	win.entry:SetSize(58, 20)
	win.entry:SetPoint("BOTTOMLEFT", win, "BOTTOMLEFT", 30, 14)
	win.entry:SetAutoFocus(false)
	win.footX = 94
	AddFoot("按ID加入", 70, function()
		local list = win.list or "sell"
		local ok, msg = ns.Add(list, tonumber(win.entry:GetText() or ""))
		ns.Print(msg or "?")
		if ok then ns.Layout() end
	end, "输入物品 ID 加进当前清单；也可以把背包里的物品直接拖到这个窗口上")
	AddFoot("加刚才看的", 84, function()
		local list = win.list or "sell"
		local id = ns.lastHover
		if not id then return ns.Print("先把鼠标停在任意物品上（背包 / 商人 / 聊天链接都行），再点这个。") end
		local ok, msg = ns.Add(list, id)
		ns.Print(msg or "?")
		if ok then ns.Layout() end
	end, "把鼠标刚才悬停过的物品加进当前清单（物品 ID 从游戏提示框里拿）")
	AddFoot("加全部灰品", 80, function()
		local list = win.list or "sell"
		local n = 0
		for bag = 0, ns.NumBags() do
			for slot = 1, ns.Slots(bag) do
				local s = ns.Slot(bag, slot)
				local q = s and (s.q or ns.Quality(s.id))
				if q == 0 then
					local ok = ns.Add(list, s.id, s.link)
					if ok then n = n + 1 end
				end
			end
		end
		ns.Print("加入 " .. n .. " 件灰色物品到" .. ns.ListName(list) .. "清单")
		ns.Layout()
	end)
	AddFoot("清空本清单", 78, function()
		if win.list then
			ns.Clear(win.list)
			ns.Print("已清空" .. ns.ListName(win.list) .. "清单")
			ns.Layout()
		end
	end)
	AddFoot("关 闭", 54, function() win:Hide() end)

	-- settings page
	local cp = CreateFrame("Frame", nil, win, BTP)
	cp:SetSize(W - 24, 340)
	cp:SetPoint("TOPLEFT", win, "TOPLEFT", 12, -66)
	win.cfgPanel = cp
	win.box = {}

	local checks = {
		{ "autoSell", "开商人自动卖出", "打开商人窗口就自动卖（这条不走玩家点击，客户端可能当越权拦下：先实机确认再开）。", 4, -6 },
		{ "autoBuy", "开商人自动补货", "打开商人窗口就自动买清单材料（同上，先实机确认）。", 196, -6 },
		{ "sellGray", "卖所有灰色", "不只清单：背包里所有灰色物品都卖。", 4, -34 },
		{ "sellWhite", "卖所有白色", "背包里所有白色物品也卖（白色可能是要留的装备，慎开）。", 196, -34 },
		{ "dropList", "丢弃按卖出清单", "一键丢弃时把卖出清单里的东西一起丢。", 4, -62 },
		{ "dropGrayAll", "丢弃顺手清灰品", "一键丢弃时把所有灰色物品一起丢（清单外也丢）。", 196, -62 },
	}
	for i, c in ipairs(checks) do
		local key, label, tip, x, y = c[1], c[2], c[3], c[4], c[5]
		local cb = Check(cp, label, tip, function() return S()[key] end, function(v) S()[key] = v end)
		cb:SetPoint("TOPLEFT", cp, "TOPLEFT", x, y)
		win.box[i] = cb
	end

	win.cycle = Button(cp, "清单品质上限", 160, 22, function() 
		S().listQuality = ((Num(S().listQuality, 1) or 1) + 1) % 4
		ns.Layout()
	end)
	win.cycle:SetPoint("TOPLEFT", cp, "TOPLEFT", 4, -92)

	win.dropQ = Button(cp, "丢弃品质上限", 160, 22, function()
		S().dropQuality = ((Num(S().dropQuality, 0) or 0) + 1) % 2
		ns.Layout()
	end)
	win.dropQ:SetPoint("TOPLEFT", cp, "TOPLEFT", 4, -120)

	win.batchBtn = Button(cp, "一批件数", 160, 22, function()
		local steps = { 1, 6, 12, 24 }
		local cur = Num(S().batch, 12) or 12
		local idx = 3
		for i, v in ipairs(steps) do if v == cur then idx = i end end
		S().batch = steps[(idx % #steps) + 1]
		ns.Layout()
	end)
	win.batchBtn:SetPoint("TOPLEFT", cp, "TOPLEFT", 4, -148)

	win.buyQtyBtn = Button(cp, "新买项默认库存", 160, 22, function()
		local steps = { 5, 10, 20, 40, 100 }
		local cur = Num(S().buyQty, 20) or 20
		local idx = 3
		for i, v in ipairs(steps) do if v == cur then idx = i end end
		S().buyQty = steps[(idx % #steps) + 1]
		ns.Layout()
	end)
	win.buyQtyBtn:SetPoint("TOPLEFT", cp, "TOPLEFT", 4, -176)

	win.anchorBtn = Button(cp, "按钮条位置", 160, 22, function()
		local keys = { "top", "right", "left", "below" }
		local cur = S().anchor or "top"
		for i, k in ipairs(keys) do
			if k == cur then cur = keys[(i % #keys) + 1] break end
		end
		S().anchor = cur
		DB().bar = nil
		PlaceBar()
		ns.Print("按钮条换到商人窗口的 " .. cur .. " 侧（默认 top = 窗口上方，不压商品格）")
		ns.Layout()
	end)
	win.anchorBtn:SetPoint("TOPLEFT", cp, "TOPLEFT", 196, -120)

	local bKeep = Button(cp, "补货留钱：0", 160, 22, function()
		local steps = { 0, 10000, 100000, 1000000 }
		local cur = Num(S().buyKeep, 0) or 0
		local idx = 1
		for i, v in ipairs(steps) do if v == cur then idx = i end end
		S().buyKeep = steps[(idx % #steps) + 1]
		ns.Layout()
	end)
	bKeep:SetPoint("TOPLEFT", cp, "TOPLEFT", 196, -92)
	win.keepBtn = bKeep

	local b1 = Button(cp, "复制丢弃宏", 96, 22, function() ns.CopyMacro() end)
	b1:SetPoint("TOPLEFT", cp, "TOPLEFT", 196, -148)
	local b2 = Button(cp, "打印诊断", 96, 22, function() ns.Diag() end)
	b2:SetPoint("TOPLEFT", cp, "TOPLEFT", 296, -148)
	local b3 = Button(cp, "复位按钮条", 96, 22, function()
		DB().bar = nil
		PlaceBar()
		ns.Print("按钮条回到商人窗口上方。")
	end)
	b3:SetPoint("TOPLEFT", cp, "TOPLEFT", 4, -204)
	local b4 = Button(cp, "恢复默认设置", 110, 22, function()
		for k, v in pairs(DEFAULT_SEED) do S()[k] = v end
		ns.Print("设置已恢复默认。")
		ns.Layout()
	end)
	b4:SetPoint("TOPLEFT", cp, "TOPLEFT", 104, -204)

	local notes = {
		"卖出 = UseContainerItem（只有商人窗口开着才敢调，否则会吃掉 / 用掉物品）",
		"丢弃 = PickupContainerItem + DeleteCursorItem，只能玩家点击（按钮那一下 / 宏）",
		"买入 = BuyMerchantItem；卖错可用商人购回页撤（一批 12 件正好购回）",
		"品质判定优先用背包接口给的品质，拿不到再问 C_Item.GetItemQualityByID",
		"参数还能用 /whrsell set batch|gap|buyGap|listQuality|dropQuality|buyQty|buyKeep <数字> 改",
	}
	for i, txt in ipairs(notes) do
		local t = Font(cp, "GameFontDisableSmall", txt)
		t:SetPoint("TOPLEFT", cp, "TOPLEFT", 4, -234 - (i - 1) * 15)
	end

	return win
end

---------------------------------------------------------------------------
-- row / cell interaction
---------------------------------------------------------------------------
function ns.RowClick(self, mouse)
	if not self.id then return end
	local list = win.list
	if not list then return end
	if mouse == "RightButton" then
		ns.Remove(list, self.id)
		ns.Print("已从" .. ns.ListName(list) .. "清单移除 " .. ns.Colored(self.id))
		ns.Layout()
		return
	end
	local rec = ns.Entry(list, self.id)
	if not rec then return end
	local step = (IsShiftKeyDown and IsShiftKeyDown()) and 10 or 5
	if list == "buy" then
		rec.qty = math.max(0, (Num(rec.qty, 0) or 0) + step)
		ns.Print(ns.ItemName(self.id) .. " 目标库存 = " .. rec.qty)
		ns.Layout()
	elseif list == "sell" then
		rec.qty = math.max(0, (Num(rec.qty, 0) or 0) + step)
		ns.Print(ns.ItemName(self.id) .. " 卖出保留 " .. rec.qty .. " 个（这一格不够就不卖）")
		ns.Layout()
	end
end

function ns.CellClick(self, mouse)
	local list = win.list
	if not list then
		ns.Print("先在上方选一份清单（卖出 / 买入 / 排除 / 丢弃）。")
		return
	end
	if not self.id then
		ns.Print("这一格是空的。")
		return
	end
	if mouse == "RightButton" then
		if ns.Remove(list, self.id) then
			ns.Print("已从" .. ns.ListName(list) .. "清单移除 " .. ns.Colored(self.id))
		else
			ns.Print(ns.Colored(self.id) .. " 本来就不在这份清单里")
		end
	else
		local ok, msg = ns.Add(list, self.id)
		ns.Print(msg or (ok and "好了" or "没变化"))
	end
	ns.Layout()
end

RefreshList = function()
	if not win then return end
	local list = win.cfg and nil or win.list
	local ids = {}
	if list then
		for id in pairs(DB()[list] or {}) do ids[#ids + 1] = id end
		table.sort(ids, function(a, b)
			local na, nb = ns.ItemName(a), ns.ItemName(b)
			if na == nb then return a < b end
			return na < nb
		end)
	end
	win.offset = math.max(0, math.min(Num(win.offset, 0) or 0, math.max(0, #ids - ROWS)))
	for i = 1, ROWS do
		local r = win.rows[i]
		local id = ids[(win.offset or 0) + i]
		r.id = id
		r:SetShown(id ~= nil)
		if id then
			local info = ns.Info(id)
			r.icon:SetTexture((info and info.icon) or "Interface\\ICONS\\INV_Misc_QuestionMark")
			r.name:SetText("|cff" .. ns.QualityHex(info and info.q) .. ns.ItemName(id) .. "|r")
			local rec = ns.Entry(list, id)
			local extra = ""
			if list == "buy" then
				extra = "补到 " .. tostring(Num(rec and rec.qty, 0) or 0)
			elseif list == "sell" then
				local keep = Num(rec and rec.qty, 0) or 0
				extra = (keep > 0) and ("留" .. keep .. "个") or "全卖"
			end
			r.info:SetText(extra)
		end
	end
	local n = 0
	for bag = 0, ns.NumBags() do
		for slot = 1, ns.Slots(bag) do
			n = n + 1
			local c = win.cells[n]
			if c then
				local s = ns.Slot(bag, slot)
				c:SetShown(s ~= nil)
				c.id = s and s.id or nil
				if s then
					local info = ns.Info(s.id)
					c.icon:SetTexture((info and info.icon) or "Interface\\ICONS\\INV_Misc_QuestionMark")
					c.icon:Show()
					c.count:SetText(((s.count or 1) > 1) and tostring(s.count) or "")
					c.mark:SetShown((list and ns.Has(list, s.id)) or false)
				else
					c.icon:Hide()
					c.count:SetText("")
					c.mark:Hide()
				end
			end
		end
	end
	for i = n + 1, #win.cells do win.cells[i]:Hide() end
	if list then
		win.tip:SetText(ns.LIST_TEXT[list][2] .. " · 共 " .. #ids .. " 项（滚轮翻页 · 右键一行移除）")
	else
		win.tip:SetText("开关与参数，改完立刻生效（存进 whrSellDB）。")
	end
end

function ns.Layout()
	if not win then return end
	local cfg = win.cfg and true or false
	for i = 1, ROWS do win.rows[i]:SetShown(not cfg) end
	win.grid:SetShown(not cfg)
	win.gridLabel:SetShown(not cfg)
	win.entry:SetShown(not cfg)
	win.cfgPanel:SetShown(cfg)
	for _, b in ipairs(win.footBtns) do b:SetShown(not cfg) end
	for _, t in ipairs(tabs) do
		local on = cfg and (t.key == "cfg") or ((not cfg) and t.key == win.list)
		t:SetText(on and ("|cffffd100" .. t.plain .. "|r") or t.plain)
	end
	win.cycle:SetText("清单品质上限：" .. ns.QualityName(S().listQuality))
	win.anchorBtn:SetText("按钮条位置：" .. tostring(S().anchor or "top"))
	win.dropQ:SetText("丢弃品质上限：" .. ns.QualityName(S().dropQuality))
	win.batchBtn:SetText("一批件数：" .. tostring(Num(S().batch, 12) or 12))
	win.buyQtyBtn:SetText("新买项默认库存：" .. tostring(Num(S().buyQty, 20) or 20))
	win.keepBtn:SetText("补货留钱：" .. ns.Money(Num(S().buyKeep, 0) or 0))
	RefreshList()
end

function ns.OpenConfig(list)
	BuildWindow()
	if list and ns.LIST_TEXT[list] then
		win.list = list
		win.cfg = nil
		win.offset = 0
	end
	if not win.list and not win.cfg then win.list = "sell" end
	win:Show()
	ns.Layout()
end

function ns.ToggleConfig()
	BuildWindow()
	if win:IsShown() then
		win:Hide()
	else
		ns.OpenConfig()
	end
end

---------------------------------------------------------------------------
-- item pickers: tooltip hover capture + alt click on a bag slot
---------------------------------------------------------------------------
-- remembers the item under the mouse so the list window can add it
local function CaptureTooltip(self)
	if type(self) ~= "table" or type(self.GetTooltipItem) ~= "function" then return end
	local ok, kind, link = pcall(self.GetTooltipItem, self)
	if not ok then return end
	if Str(kind) ~= "item" then return end
	link = Str(Readable(link))
	if not link then return end
	local id = tonumber(link:match("item:(%d+)"))
	if id and id > 0 then ns.lastHover = id end
end

local function WatchTooltips()
	local tp = rawget(_G, "TooltipDataProcessor")
	local en = _G.Enum
	if type(tp) == "table" and type(tp.AddTooltipPostCall) == "function" and type(en) == "table" and type(en.TooltipDataType) == "table" then
		pcall(tp.AddTooltipPostCall, en.TooltipDataType.Item, CaptureTooltip)
	end
	for _, name in ipairs({ "GameTooltip", "ItemRefTooltip", "ShoppingTooltip1", "ShoppingTooltip2" }) do
		local f = rawget(_G, name)
		if type(f) == "table" and type(f.HookScript) == "function" then
			pcall(f.HookScript, f, "OnTooltipSetItem", function(self) CaptureTooltip(self) end)
		end
	end
end

-- Ctrl + right click a bag slot while the list window is open = list it.
-- The hook runs after FrameXML, so the normal click behaviour still happens;
-- Ctrl keeps it away from the plain left / right clicks.
local function BagClickHook(self, button)
	if not (win and win:IsShown() and win.list) then return end
	if not (IsControlKeyDown and IsControlKeyDown()) then return end
	if button ~= "RightButton" then return end
	local bag = self.GetBagID and self:GetBagID() or nil
	if not bag then
		local p = self.GetParent and self:GetParent() or nil
		bag = p and p.GetID and p:GetID() or nil
	end
	local slot = self.GetID and self:GetID() or nil
	if not bag or not slot then return end
	local s = ns.Slot(bag, slot)
	if not s then return end
	local ok, msg = ns.Add(win.list, s.id, s.link)
	ns.Print((msg or "?") .. " " .. ns.Colored(s.id))
	if ok then ns.Layout() end
end

local function WatchBagClicks()
	if type(hooksecurefunc) ~= "function" then return end
	for _, name in ipairs({ "ContainerFrameItemButton_OnClick", "ContainerFrameItemButton_OnModifiedClick" }) do
		if type(rawget(_G, name)) == "function" then
			pcall(hooksecurefunc, _G, name, BagClickHook)
		end
	end
end

---------------------------------------------------------------------------
-- macro helper (the protected drop call needs a real player click)
---------------------------------------------------------------------------
function ns.CopyMacro()
	_G.whrSell_Drop = function() ns.DoDrop() end
	local ok, box = pcall(function()
		if ChatEdit_ChooseBoxForSend then return ChatEdit_ChooseBoxForSend() end
		return nil
	end)
	if not (ok and box and box.Insert) then
		ns.Print("把这行贴进你的宏：/run whrSell_Drop()")
		return
	end
	pcall(ChatEdit_ActivateChat, box)
	box:Insert("/run whrSell_Drop()")
	if box.HighlightText then box:HighlightText() end
	ns.Print("已贴到聊天框：复制进宏即可（宏那一下算玩家点击）。全局函数 = whrSell_Drop()")
end

---------------------------------------------------------------------------
-- events: bar show / hide, optional auto run
---------------------------------------------------------------------------
function ns.OnEvent(event, arg1)
	if event == "MERCHANT_SHOW" then
		ns.ShowBar(true)
		ns.After(0.3, function()
			if S().autoSell then pcall(ns.StartSell, { auto = true, silent = true }) end
			if S().autoBuy then
				ns.After(0.5, function() pcall(ns.StartBuy, { auto = true, silent = true }) end)
			end
		end)
	elseif event == "MERCHANT_CLOSED" then
		ns.ShowBar(false)
	elseif event == "GET_ITEM_INFO_RECEIVED" then
		-- an item we asked about just finished loading: drop the stale cache row
		if arg1 then ns.Cache[Num(arg1)] = nil end
		ns.UIRefresh()
	elseif event == "BAG_UPDATE_DELAYED" then
		ns.UIRefresh()
	elseif event == "PLAYER_ENTERING_WORLD" then
		ns.Cache = {}
	elseif event == "PLAYER_REGEN_ENABLED" then
		ns.Print("脱战了，可以继续卖 / 买 / 丢。")
	end
end

---------------------------------------------------------------------------
-- slash commands
---------------------------------------------------------------------------
SLASH_WHRSELL1 = "/whrsell"
_G.SLASH_WHRSELL9 = "/买卖"
SLASH_WHRSELL2 = "/wsell"

local ALIAS = {
	sell = "sell", sale = "sell", out = "sell",
	buy = "buy", shop = "buy", ["in"] = "buy",
	exclude = "exclude", ex = "exclude", no = "exclude",
	drop = "drop", discard = "drop",
}

local NUMERIC = {
	batch = true, gap = true, buyGap = true, listQuality = true,
	dropQuality = true, buyQty = true, buyKeep = true,
}

function SlashCmdList.WHRSELL(input)
	local rest = ((((input or ""):gsub("^%s+", "")) or ""):gsub("%s+$", "") or "")
	local low = rest:lower()
	if rest == "" or low == "help" or rest == "帮助" then
		ns.Print("|cffffd100/whrsell|r 打开清单 · 卖 · 买 · 丢 · 诊断 · 复位")
		ns.Print("  add | del | clear  sell / buy / exclude / drop  [物品ID]")
		ns.Print("  auto sell|buy on|off 开商人时自动执行（先实机确认安全接口再开）")
		return
	end
	if low == "sell" or rest == "卖" or rest == "卖出" then return ns.StartSell({}) end
	if low == "buy" or rest == "买" or rest == "买入" then return ns.StartBuy({}) end
	if low == "drop" or rest == "丢" or rest == "丢弃" then return ns.DoDrop() end
	if low == "diag" or rest == "诊断" then return ns.Diag() end
	if low == "cfg" or low == "config" or rest == "清单" then return ns.OpenConfig() end
	if low == "reset" or rest == "复位" then
		DB().bar = nil
		PlaceBar()
		return ns.Print("按钮条位置已复位（默认商人窗口上方）。")
	end
	local op, arg, arg2 = rest:match("^(%S+)%s+(%S+)%s*(.*)$")
	if op == "set" then
		local key = (arg or ""):lower()
		local v = tonumber(arg2 or "")
		if not NUMERIC[key] or v == nil then
			ns.Print("set 只支持数字参数：batch / gap / buyGap / listQuality / dropQuality / buyQty / buyKeep")
			return
		end
		S()[key] = v
		ns.UIRefresh()
		return ns.Print("参数 " .. key .. " = " .. tostring(v))
	end
	if op == "auto" then
		local which = (arg or ""):lower()
		local on = (arg2 or ""):lower() ~= "off"
		if which == "sell" then
			S().autoSell = on
		elseif which == "buy" then
			S().autoBuy = on
		else
			return ns.Print("auto 后面写 sell 或 buy")
		end
		ns.UIRefresh()
		return ns.Print("开商人自动" .. ((which == "sell") and "卖出" or "补货") .. " = " .. tostring(on))
	end
	local list = ALIAS[((arg or ""):lower())]
	if op == "add" or op == "del" or op == "clear" then
		if not list then return ns.Print("清单名要用：sell / buy / exclude / drop") end
		if op == "clear" then
			ns.Clear(list)
			ns.UIRefresh()
			return ns.Print("已清空" .. ns.ListName(list) .. "清单")
		end
		if op == "add" then
			local id = tonumber(arg2 or "") or ns.lastHover or ns.CursorItem()
			local ok, msg = ns.Add(list, id)
			ns.UIRefresh()
			return ns.Print(msg or "?")
		end
		local id = tonumber(arg2 or "")
		if id and ns.Remove(list, id) then
			ns.UIRefresh()
			return ns.Print("已移除 " .. ns.Colored(id))
		end
		return ns.Print("这条清单里没有那个 ID")
	end
	ns.Print("不认识这条命令，输入 /whrsell 看用法")
end

---------------------------------------------------------------------------
-- boot
---------------------------------------------------------------------------
local boot = CreateFrame("Frame")
pcall(boot.RegisterEvent, boot, "ADDON_LOADED")
boot:SetScript("OnEvent", function(_, event, name)
	if name ~= ADDON then return end
	WatchTooltips()
	WatchBagClicks()
	ns.Print("|cffffd100whrSell|r 已加载：跟商人对话会冒出一排按钮，/whrsell 打开清单。")
	boot:UnregisterEvent("ADDON_LOADED")
end)
