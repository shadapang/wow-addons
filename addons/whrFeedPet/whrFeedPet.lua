-- whrFeedPet : 五花肉宠物喂食（魔兽无限服 · Interface 16001 · 零依赖独立插件）
--
-- 一句话：左键把「宠物现在最该吃的那一口」喂出去，不用玩家先替宠物决定吃什么。
--
-- 自动选粮算法（借鉴同客户端已验证可用的 Deadeye/Pet.lua 的思路，自己重写，不抄代码）：
--   tier  = max(0, 3 - floor(max(0, 宠物等级 - 食物等级) / 10))   -- 3 最想吃，0 基本不吃
--   排序  = tier 高者优先 -> tier 同则食物等级低者优先（把好粮留着）-> 再同则堆数小者优先（先腾格子）
--   排除  = 跳过名单 db.skip[itemID]；会让玩家「饱食」的粮（tooltip 判定，可关 db.wellfed）
--   能吃  = C_PetInfo.CanPetEatItem(itemID)（权威判据，不靠 classID 猜）
--   手动  = db.pin 指定某种则优先喂它；它吃光/被跳过 -> 自动回落到自动选粮（不再卡住显示红 0）
--
-- 铁律（本会话已实证，违反必崩）：
--   1) 全局 GetSpellInfo / GetItemInfo 在无限服已移除：一律 pcall 包 C_Spell.* / C_Item.* / C_Container.*
--   2) 可能返密文的接口一律 pcall + issecretvalue 守卫；密文值不比较、不分支、不当表键
--   3) 喂食是受保护操作：SecureActionButtonTemplate + type=spell / spell=6991 / target-bag / target-slot；
--      protected 属性只在 not InCombatLockdown() 时设，PLAYER_REGEN_ENABLED 脱战补设
--   4) 禁止 RegisterUnitEvent("UNIT_AURA")；只用 RegisterEvent + 自己过滤 arg1
--   5) 战斗中不扫背包、不读 unit 信息判断「要不要喂」；读不到不等于不需要，脱战再算
--
-- 不依赖 !Pig / Ace3 / LibStub / Deadeye。

local ADDON, ns = ...
if type(ns) ~= "table" then ns = {} end
ns.ADDON = ADDON
ns.title = "|cffffd100五花肉宠物喂食|r"
ns.version = "1.1.0"

local sformat = string.format
local sfind = string.find
local slower = string.lower
local tinsert = table.insert
local tconcat = table.concat
local type = type
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local select = select
local tostring = tostring
local tonumber = tonumber
local mathMax, mathMin = math.max, math.min
local floor = math.floor

---------------------------------------------------------------------------
-- 0. 密文安全层：本服老全局可能已删、可能返密文，所有对外调用只走这里
---------------------------------------------------------------------------
local checkValue, checkTable = issecretvalue, issecrettable

local function IsSecret(value)
	if value == nil then return false end
	if checkValue then
		local ok, secret = pcall(checkValue, value)
		if ok and secret then return true end
	end
	if checkTable then
		local ok, secret = pcall(checkTable, value)
		if ok and secret then return true end
	end
	-- 连「跟 nil 比较」都不允许的东西 = 也按密文处理
	local ok = pcall(function() return value == nil end)
	return not ok
end

local function Readable(value, fallback)
	if IsSecret(value) then return fallback end
	if value == nil then return fallback end
	return value
end

local function Num(value, fallback)
	local n = tonumber(Readable(value))
	if n then return n end
	return fallback
end

local function Str(value)
	if IsSecret(value) then return nil end
	if type(value) ~= "string" then return nil end
	return value
end

local function Bool(value)
	if IsSecret(value) then return false end
	if value == nil then return false end
	return value and true or false
end

-- 调一个可能不存在、可能报错、可能返密文的接口：失败就当它什么都没返回
local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b, c, d, e, f = pcall(fn, ...)
	if not ok then return nil end
	return a, b, c, d, e, f
end

local function Field(tbl, key)
	if IsSecret(tbl) or type(tbl) ~= "table" then return nil end
	local ok, v = pcall(function() return tbl[key] end)
	if not ok then return nil end
	return Readable(v)
end

-- 每次用时现取（本服 C_* 命名空间在加载时可能还没填满，快照会永久禁用功能）
local function API(name, sub)
	local a = _G[name]
	if sub then
		if type(a) == "table" then a = a[sub] else a = nil end
	end
	if type(a) == "function" then return a end
	return nil
end

ns.IsSecret, ns.Readable, ns.Num, ns.Str, ns.Bool = IsSecret, Readable, Num, Str, Bool
ns.Call, ns.Field, ns.API = Call, Field, API

local function Locked()
	local fn = API("InCombatLockdown")
	if not fn then return true end
	local ok, v = pcall(fn)
	if not ok then return true end
	v = Readable(v)
	if v == nil then return true end
	return v and true or false
end
ns.Locked = Locked

local function PetExists()
	return Bool(Call(API("UnitExists"), "pet"))
end
ns.PetExists = PetExists

local function PetLevel()
	return Num(Call(API("UnitLevel"), "pet"))
end
ns.PetLevel = PetLevel

---------------------------------------------------------------------------
-- 1. 常量（与同客户端已验证可用的 Deadeye / HunterPetAtlas 对齐）
---------------------------------------------------------------------------
local FEED_PET_SPELL_ID = 6991     -- 喂养宠物
local WELL_FED_SPELL_ID = 19705    -- 「饱食」增益：用它自己的本地化名去比对 tooltip
local FOOD_LEVEL_STEP = 10         -- 食物等级每比宠物低 10 级降一档
local MAX_TIER = 3
local HAPPY = 3                    -- 快乐度三档：1 沮丧 / 2 一般 / 3 开心
local BAGS = { 0, 1, 2, 3, 4 }     -- 背包本体 + 四个背包槽
local FEED_PET_ICON = "Interface\\Icons\\Ability_Hunter_BeastTraining"
local EMPTY_ICON = "Interface\\Icons\\INV_Misc_Food_43"
local HAPPINESS_TEXT = { [1] = "沮丧", [2] = "一般", [3] = "开心" }
-- 「玩家吃了会饱食」在各版本文本里的形态；命中任意一个就当成人的口粮（待实机确认本服措辞）
local WELLFED_HINT = { "well fed", "well-fed", "sated", "饱食", "吃饱", "美味" }

ns.FEED_PET_SPELL_ID = FEED_PET_SPELL_ID
ns.WELL_FED_SPELL_ID = WELL_FED_SPELL_ID
ns.FOOD_LEVEL_STEP = FOOD_LEVEL_STEP
ns.MAX_TIER = MAX_TIER
ns.HAPPY = HAPPY

---------------------------------------------------------------------------
-- 2. 存档与默认值（脏值一律回默认，不夹到边界）
---------------------------------------------------------------------------
if type(_G.whrFeedPetDB) ~= "table" then _G.whrFeedPetDB = {} end
local db = _G.whrFeedPetDB
ns.db = db

local DEFAULTS = {
	auto = true,          -- 自动选粮（关掉就只认 db.pin）
	pin = nil,            -- 手动固定的食物 itemID
	skip = {},            -- [itemID] = 名字：不拿去喂宠的名单
	wellfed = true,       -- 保护：会让玩家饱食的粮不喂宠
	alert = true,         -- 快乐度档位变化时提示
}
ns.DEFAULTS = DEFAULTS

local function Name(value)
	if value ~= nil and IsSecret(value) then return nil end
	if type(value) == "string" then return value end
	return nil
end

function ns.ApplyDefaults()
	for key, want in pairs(DEFAULTS) do
		if Readable(db[key]) == nil then db[key] = want end
	end
	db.auto = Bool(db.auto)
	db.wellfed = Bool(db.wellfed)
	db.alert = Bool(db.alert)
	db.pin = Num(db.pin)
	if db.pin then
		db.pin = mathMax(1, mathMin(0x7fffffff, floor(db.pin)))
	end
	if type(db.skip) ~= "table" then db.skip = {} end
	-- 跳过名单里的脏键（密文 / 非数字 / 键不是物品 ID）清掉，避免密文当表键
	local clean = {}
	for id, name in pairs(db.skip) do
		local n = Num(id)
		-- 只收「整数物品 ID」这种键；1.5 / "x" / 密文键一律丢掉
		if n and n == floor(n) and not IsSecret(id) then
			clean[floor(n)] = Name(name) or true
		end
	end
	db.skip = clean
end
ns.ApplyDefaults()

function ns.Print(...)
	local parts = {}
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v ~= nil and IsSecret(v) then
			parts[i] = "<密文>"
		else
			parts[i] = tostring(v)
		end
	end
	local frame = _G.DEFAULT_CHAT_FRAME
	if type(frame) == "table" and type(frame.AddMessage) == "function" then
		pcall(frame.AddMessage, frame, ns.title .. ": " .. tconcat(parts, " "))
	end
end

---------------------------------------------------------------------------
-- 3. 食物属性：能不能吃 / 等级 / 名字 / 图标 / 是不是人的口粮
---------------------------------------------------------------------------
-- 权威判据 = C_PetInfo.CanPetEatItem；本服若真没这接口，才退化到物品类型文本
function ns.CanPetEat(itemID)
	itemID = Num(itemID)
	if not itemID then return false end
	local fn = API("C_PetInfo", "CanPetEatItem")
	if fn then
		local r = Call(fn, itemID)
		-- 拿到明确答案就照它办；调用报错 / 没答案 / 返密文 = 当它不知道，往下退化
		if r ~= nil and not IsSecret(r) then return Bool(r) end
	end
	local t = Str(Call(API("C_Item", "GetItemType"), itemID))
	if t then
		t = slower(t)
		if sfind(t, "consumable", 1, true) or sfind(t, "食物", 1, true) or sfind(t, "食品", 1, true) then
			return true
		end
	end
	return false
end

-- 食物等级 = C_Item.GetItemInfo 第 5 个返回值（现代位序；无限服待实机确认）
function ns.ItemInfo(itemID)
	local fn = API("C_Item", "GetItemInfo")
	if not fn then return nil, nil, nil, nil end
	local name, link, quality, isReagent, level = Call(fn, itemID)
	return Str(Readable(name)), Num(Readable(level)), Str(Readable(link)), Num(Readable(quality))
end

function ns.ItemName(itemID)
	return (ns.ItemInfo(itemID))
end

function ns.ItemIcon(itemID)
	local tex = Readable(Call(API("C_Item", "GetItemIconByID"), itemID))
	if tex == nil then tex = Readable(Call(API("C_Item", "GetItemIcon"), itemID)) end
	if type(tex) == "string" or type(tex) == "number" then return tex end
	return nil
end

-- 「饱食」这个增益在本服语言里叫什么（不硬编码中文）
function ns.WellFedName()
	return Str(Readable(Call(API("C_Spell", "GetSpellName"), WELL_FED_SPELL_ID)))
end

--  tooltips 里出现「饱食」字样 = 这粮人吃更值，默认不拿去喂宠
function ns.GivesBuff(itemID)
	itemID = Num(itemID)
	if not itemID then return false end
	local fn = API("C_TooltipInfo", "GetItemByID")
	if not fn then return false end
	local data = Readable(Call(fn, itemID))
	if type(data) ~= "table" or IsSecret(data) then return false end
	local wellFed = ns.WellFedName()
	if wellFed then wellFed = slower(wellFed) end
	local lines = Field(data, "lines")
	if type(lines) ~= "table" then return false end
	for i = 1, 32 do
		local line = lines[i]
		if not line then break end
		local text = Str(Field(line, "leftText")) or Str(Field(line, "text"))
		if text then
			text = slower(text)
			for _, hint in ipairs(WELLFED_HINT) do
				if sfind(text, hint, 1, true) then return true end
			end
			if wellFed and wellFed ~= "" and sfind(text, wellFed, 1, true) then return true end
		end
	end
	return false
end

---------------------------------------------------------------------------
-- 4. 选粮核心：tier 公式 + 三级排序
---------------------------------------------------------------------------
-- 3 = 最想吃；等级差每满 10 级降一档；低 30 级以上 = 0（基本不吃）
function ns.FoodTier(level, petLevel)
	local lv, pl = Num(level), Num(petLevel)
	if not (lv and pl) then
		return 1     -- 等级还不知道：值得一试，但排在已知好吃的后面
	end
	return mathMax(0, MAX_TIER - floor(mathMax(0, pl - lv) / FOOD_LEVEL_STEP))
end

-- tier 高 -> 食物等级低（省好粮）-> 堆数小（先腾格子）；全等则按 itemID 稳定兜底
function ns.BetterFood(a, b)
	if a.tier ~= b.tier then
		return a.tier > b.tier
	elseif a.level ~= b.level then
		return a.level < b.level
	elseif a.count ~= b.count then
		return a.count < b.count
	end
	return Num(a.itemID, 0) < Num(b.itemID, 0)
end

-- 扫背包：可吃食物按 itemID 汇总 + 自动最优 + 固定项状态 + 被排除名单
function ns.ScanFood()
	local petLevel = PetLevel()
	local report = {
		petLevel = petLevel,
		byID = {},        -- [itemID] = { name=, level=, tier=, total=, stacks=, blocked= }
		order = {},       -- itemID 出现顺序
		best = nil,       -- 自动模式最优（含 bag/slot/count）
		pin = nil,        -- 固定模式选中的那堆（同种多堆取最小堆）
		pinBlocked = nil, -- 固定项被排除的原因："skip" / "buff" / false=不在包里
		spared = { buff = {}, skip = {} },
		scanned = 0,
	}
	local numFn = API("C_Container", "GetContainerNumSlots")
	local infoFn = API("C_Container", "GetContainerItemInfo")
	for _, bag in ipairs(BAGS) do
		local slots = Num(Call(numFn, bag), 0) or 0
		for slot = 1, slots do
			local info = Call(infoFn, bag, slot)
			local itemID = Num(Field(info, "itemID"))
			if itemID and ns.CanPetEat(itemID) then
				report.scanned = report.scanned + 1
				local entry = report.byID[itemID]
				if not entry then
					local name, level = ns.ItemInfo(itemID)
					entry = {
						itemID = itemID,
						name = name,
						level = level,
						tier = ns.FoodTier(level, petLevel),
						total = 0,
						stacks = 0,
					}
					if db.skip[itemID] then
						entry.blocked = "skip"
						tinsert(report.spared.skip, name or tostring(itemID))
					elseif db.wellfed and ns.GivesBuff(itemID) then
						entry.blocked = "buff"
						tinsert(report.spared.buff, name or tostring(itemID))
					end
					report.byID[itemID] = entry
					tinsert(report.order, itemID)
				end
				local count = Num(Field(info, "stackCount"), 1) or 1
				entry.total = entry.total + count
				entry.stacks = entry.stacks + 1
				if not entry.blocked then
					local cand = {
						bag = bag, slot = slot, itemID = itemID, count = count,
						name = entry.name, level = entry.level or 0, tier = entry.tier,
						icon = Field(info, "iconFileID") or Field(info, "icon"),
					}
					if not report.best or ns.BetterFood(cand, report.best) then
						report.best = cand
					end
					-- 固定模式：同种多堆时先吃小的那堆（早点腾出格子）
					if db.pin and itemID == db.pin and (not report.pin or cand.count < report.pin.count) then
						report.pin = cand
					end
				end
			end
		end
	end
	if db.pin and not report.pin then
		local entry = report.byID[db.pin]
		report.pinBlocked = entry and entry.blocked or false
	end
	return report
end

-- 决定「这一口喂什么」：pin 优先；pin 吃光/被排除则回落自动选粮
function ns.Resolve(report)
	report = report or ns.ScanFood()
	if db.pin and report.pin then
		return { food = report.pin, mode = "pin", report = report }
	end
	local mode = "auto"
	if db.pin then
		if report.pinBlocked == "skip" then
			mode = "pin-skipped"
		elseif report.pinBlocked == "buff" then
			mode = "pin-wellfed"
		else
			mode = "pin-gone"
		end
		if not db.auto then
			-- 关了自动又不吃固定项 = 真没得喂
			return { food = nil, mode = mode, report = report }
		end
	elseif not db.auto then
		return { food = nil, mode = "off", report = report }
	end
	return { food = report.best, mode = mode, report = report }
end

---------------------------------------------------------------------------
-- 5. 安全按钮：左键 = 施「喂养宠物」并吃掉 target-bag / target-slot 那堆
---------------------------------------------------------------------------
local state = { food = nil, mode = "auto", report = nil, pending = false }
ns.state = state

local btn, icon, countText, picker, cells, titleText
local GRID = 5
ns.btn = function() return btn end
ns.picker = function() return picker end
ns.cells = function() return cells end
ns.iconOf = function() return icon end
ns.countOf = function() return countText end

local function SetText(obj, text)
	if obj and type(obj.SetText) == "function" then
		pcall(obj.SetText, obj, text)
	end
end

local function IsShown(frame)
	if not frame or type(frame.IsShown) ~= "function" then return false end
	local ok, r = pcall(frame.IsShown, frame)
	return ok and Bool(r) and true or false
end
ns.PickerShown = function() return IsShown(picker) end

-- protected 属性只在脱战时设；战斗中记一次 pending，脱战补设
function ns.ApplyAttributes()
	if not btn then return false end
	if Locked() then
		state.pending = true
		return false
	end
	state.pending = false
	local f = state.food
	pcall(btn.SetAttribute, btn, "type", "spell")
	pcall(btn.SetAttribute, btn, "spell", FEED_PET_SPELL_ID)
	pcall(btn.SetAttribute, btn, "target-bag", f and f.bag or nil)
	pcall(btn.SetAttribute, btn, "target-slot", f and f.slot or nil)
	return true
end

function ns.UpdateButton()
	-- 战斗中不改按钮（扫背包要读等级；属性也改不动），攒到 PLAYER_REGEN_ENABLED
	if Locked() then
		state.pending = true
		return state.food
	end
	local res = ns.Resolve()
	state.food, state.mode, state.report = res.food, res.mode, res.report
	local f = state.food
	if icon then
		if f then
			local tex = ns.ItemIcon(f.itemID)
			if tex then pcall(icon.SetTexture, icon, tex) end
			pcall(icon.SetVertexColor, icon, 1, 1, 1)
			pcall(icon.SetDesaturated, icon, false)
		else
			pcall(icon.SetTexture, icon, EMPTY_ICON)
			pcall(icon.SetVertexColor, icon, 0.5, 0.5, 0.5)
		end
	end
	if countText then
		local total = 0
		local entry = (f and state.report) and state.report.byID[f.itemID]
		if entry then
			total = entry.total
		elseif f then
			total = f.count or 0
		end
		if f and total > 0 then
			SetText(countText, sformat("|cffffffff%d|r", total))
		else
			SetText(countText, "|cffff40400|r")
		end
	end
	ns.ApplyAttributes()
	return state.food
end

-- 兼容旧调用点：脱战/背包变化后刷新
function ns.Scan(force)
	if Locked() and not force then
		state.pending = true     -- 记一笔待办：脱战必须补上
		return state.food
	end
	return ns.UpdateButton()
end

function ns.BuildButton()
	if btn or type(_G.CreateFrame) ~= "function" then return end
	if Locked() then return end     -- 安全框只能在脱战时造；reload 撞上战斗就等 PLAYER_REGEN_ENABLED
	local parent = _G.PetFrame or _G.UIParent
	local ok, f = pcall(_G.CreateFrame, "Button", "whrFeedPetButton", parent, "SecureActionButtonTemplate")
	if not ok or type(f) ~= "table" then return end
	btn = f
	ns.btnObject = f
	pcall(f.SetSize, f, 36, 36)
	pcall(f.SetFrameStrata, f, "MEDIUM")
	pcall(f.RegisterForClicks, f, "LeftButtonUp", "RightButtonUp")
	pcall(f.SetHighlightTexture, f, "Interface\\Buttons\\ButtonHilight-SquareQuickSlot", "ADD")
	if _G.PetFrame then
		pcall(f.SetPoint, f, "LEFT", _G.PetFrame, "RIGHT", 6, 0)
	else
		pcall(f.SetPoint, f, "CENTER", _G.UIParent, "CENTER", 200, -120)
	end
	pcall(f.SetAttribute, f, "type", "spell")
	pcall(f.SetAttribute, f, "spell", FEED_PET_SPELL_ID)

	local okI, t = pcall(f.CreateTexture, f, nil, "ARTWORK")
	if okI and type(t) == "table" then
		icon = t
		pcall(icon.SetAllPoints, icon)
		pcall(icon.SetTexture, icon, FEED_PET_ICON)
	end
	local okC, c = pcall(f.CreateFontString, f, nil, "OVERLAY", "NumberFontNormalSmall")
	if okC and type(c) == "table" then
		countText = c
		pcall(countText.SetPoint, countText, "BOTTOMRIGHT", f, "BOTTOMRIGHT", -2, 2)
	end
	local okD, d = pcall(_G.CreateFrame, "Cooldown", nil, f, "CooldownFrameTemplate")
	if okD and type(d) == "table" then
		pcall(d.SetAllPoints, d)
	end

	f:SetScript("OnEvent", function(_, event, arg1) ns.OnEvent(nil, event, arg1) end)
	for _, e in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_ENABLED", "BAG_UPDATE_DELAYED",
		"UNIT_PET", "UNIT_HAPPINESS", "PET_UI_UPDATE", "GET_ITEM_INFO_RECEIVED", "UNIT_LEVEL" }) do
		pcall(f.RegisterEvent, f, e)      -- 只用 RegisterEvent，绝不 RegisterUnitEvent
	end
	f:SetScript("OnClick", function(self, button) ns.OnClick(self, button) end)
	f:SetScript("OnEnter", function(self) ns.OnEnter(self) end)
	f:SetScript("OnLeave", function() ns.OnLeave() end)
end

---------------------------------------------------------------------------
-- 6. 右键菜单：左键固定喂某种，右键标记「不喂它」
---------------------------------------------------------------------------
local function CellSort(a, b)
	if (a.blocked == nil) ~= (b.blocked == nil) then return a.blocked == nil end
	if a.tier ~= b.tier then return a.tier > b.tier end
	if a.level ~= b.level then return a.level < b.level end
	return Num(a.itemID, 0) < Num(b.itemID, 0)
end

function ns.BuildPicker()
	if picker or type(_G.CreateFrame) ~= "function" then return end
	local ok, f = pcall(_G.CreateFrame, "Frame", "whrFeedPetPicker", _G.UIParent, "BackdropTemplate")
	if not ok or type(f) ~= "table" then return end
	picker = f
	cells = {}
	pcall(f.SetSize, f, 320, 300)
	pcall(f.SetFrameStrata, f, "HIGH")
	pcall(f.EnableMouse, f, true)
	pcall(f.SetBackdrop, f, {
		bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
		edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
		edgeSize = 12,
		insets = { left = 4, right = 4, top = 4, bottom = 4 },
	})
	local okT, t = pcall(f.CreateFontString, f, nil, "OVERLAY", "GameFontNormal")
	if okT and type(t) == "table" then
		titleText = t
		pcall(t.SetPoint, t, "TOP", f, "TOP", 0, -10)
		SetText(t, "左键：固定喂这种（再点取消）  右键：不喂它")
	end
	local okX, x = pcall(_G.CreateFrame, "Button", nil, f, "UIPanelCloseButton")
	if okX and type(x) == "table" then
		pcall(x.SetPoint, x, "TOPRIGHT", f, "TOPRIGHT", 2, 2)
		x:SetScript("OnClick", function() pcall(f.Hide, f) end)
	end
	for i = 1, 20 do
		local okC, c = pcall(_G.CreateFrame, "Button", nil, f)
		if okC and type(c) == "table" then
			local row, col = floor((i - 1) / GRID), (i - 1) % GRID
			pcall(c.SetSize, c, 44, 44)
			pcall(c.RegisterForClicks, c, "LeftButtonUp", "RightButtonUp")
			pcall(c.SetHighlightTexture, c, "Interface\\Buttons\\ButtonHilight-Square", "ADD")
			pcall(c.SetPoint, c, "TOPLEFT", f, "TOPLEFT", 12 + col * 52, -32 - row * 52)
			local okI, ic = pcall(c.CreateTexture, c, nil, "ARTWORK")
			if okI and type(ic) == "table" then
				c.iconTex = ic
				pcall(ic.SetAllPoints, ic)
			end
			local okN, n = pcall(c.CreateFontString, c, nil, "OVERLAY", "NumberFontNormalSmall")
			if okN and type(n) == "table" then
				c.numTex = n
				pcall(n.SetPoint, n, "BOTTOMRIGHT", c, "BOTTOMRIGHT", -2, 2)
			end
			c:SetScript("OnClick", function(self, button) ns.PickerClick(self, button) end)
			c:SetScript("OnEnter", function(self) ns.PickerEnter(self) end)
			c:SetScript("OnLeave", function() ns.OnLeave() end)
			tinsert(cells, c)
		end
	end
	pcall(f.Hide, f)
end

function ns.PickerOpen()
	if not picker then ns.BuildPicker() end
	if not picker or not cells then return 0 end
	local report = ns.ScanFood()
	local list = {}
	for _, id in ipairs(report.order) do
		tinsert(list, report.byID[id])
	end
	table.sort(list, CellSort)
	for i, c in ipairs(cells) do
		local e = list[i]
		if e then
			c.itemID = e.itemID
			c.blocked = e.blocked
			pcall(c.Show, c)
			if c.iconTex then
				local tex = ns.ItemIcon(e.itemID)
				pcall(c.iconTex.SetTexture, c.iconTex, tex or EMPTY_ICON)
				local shade = e.blocked and 0.4 or 1
				pcall(c.iconTex.SetVertexColor, c.iconTex, shade, shade, shade)
			end
			if c.numTex then SetText(c.numTex, tostring(e.total)) end
		else
			c.itemID = nil
			pcall(c.Hide, c)
		end
	end
	if titleText then
		if #list == 0 then
			SetText(titleText, "背包里没有宠物能吃的食物")
		else
			SetText(titleText, sformat("宠物等级 %s｜左键固定喂、右键不喂", tostring(report.petLevel or "?")))
		end
	end
	pcall(picker.Show, picker)
	return #list
end

function ns.PickerClose()
	if picker then pcall(picker.Hide, picker) end
end

function ns.PickerClick(self, button)
	local id = self and self.itemID
	if not id then return end
	if button == "RightButton" then
		ns.Skip(id)
		ns.PickerOpen()      -- 重画：把刚标的那格变灰
		return
	end
	if db.pin == id then
		db.pin = nil
		ns.Print("已取消固定，回到自动选粮。")
	else
		db.pin = id
		db.skip[id] = nil
		local e = (state.report and state.report.byID) and state.report.byID[id] or nil
		ns.Print("已固定喂 " .. tostring((e and e.name) or ("物品" .. id)) .. "；吃光会自动回落到自动选粮。")
	end
	ns.PickerClose()
	ns.UpdateButton()
end

function ns.PickerEnter(self)
	local tip = _G.GameTooltip
	if not (tip and type(tip.SetOwner) == "function") then return end
	if not self or not self.itemID then return end
	pcall(tip.SetOwner, tip, self, "ANCHOR_RIGHT")
	if type(tip.SetItemByID) == "function" then
		pcall(tip.SetItemByID, tip, self.itemID)
	end
	if self.blocked then
		pcall(tip.AddLine, tip, self.blocked == "skip" and "已标记：不喂它" or "人吃更值（饱食粮）", 1, 0.5, 0.5, true)
	end
	pcall(tip.Show, tip)
end

function ns.OnLeave()
	local tip = _G.GameTooltip
	if tip and type(tip.Hide) == "function" then pcall(tip.Hide, tip) end
end

---------------------------------------------------------------------------
-- 7. 按钮点击与提示
---------------------------------------------------------------------------
function ns.OnClick(self, button)
	if button == "RightButton" then
		if ns.PickerShown() then
			ns.PickerClose()
		else
			ns.PickerOpen()
		end
		return
	end
	ns.UpdateButton()
end

function ns.OnEnter(self)
	local tip = _G.GameTooltip
	if not (tip and type(tip.SetOwner) == "function") then return end
	pcall(tip.SetOwner, tip, self, "ANCHOR_LEFT")
	local f, r = state.food, state.report
	pcall(tip.SetText, tip, "喂养宠物")
	if f then
		local entry = r and r.byID[f.itemID]
		local total = (entry and entry.total) or f.count or 0
		pcall(tip.AddLine, tip, sformat("%s（背包 %d 个）", tostring(f.name or "食物"), total), 1, 1, 1)
		if state.mode == "pin" then
			pcall(tip.AddLine, tip, "模式：手动固定", 0.6, 0.8, 1, true)
		end
		if f.tier == 0 then
			pcall(tip.AddLine, tip, "等级比宠物低太多，可能不吃。", 1, 0.4, 0.4, true)
		elseif f.tier < MAX_TIER then
			pcall(tip.AddLine, tip, "低于宠物等级，加的快乐度较少。", 1, 0.82, 0, true)
		end
	elseif db.pin then
		if state.mode == "pin-skipped" then
			pcall(tip.AddLine, tip, "固定的食物在跳过名单里，已改用自动选粮。", 1, 0.82, 0, true)
		elseif state.mode == "pin-wellfed" then
			pcall(tip.AddLine, tip, "固定的食物是饱食粮（人吃更值），已改用自动选粮。", 1, 0.82, 0, true)
		else
			pcall(tip.AddLine, tip, "固定的食物吃光了，已回落到自动选粮。", 1, 0.82, 0, true)
		end
	else
		pcall(tip.AddLine, tip, "背包里没有宠物能吃的食物。", 1, 0.4, 0.4, true)
		local diet = ns.Diet()
		if diet then pcall(tip.AddLine, tip, "吃：" .. diet, 1, 1, 1, true) end
	end
	if r then
		if #r.spared.buff > 0 then
			pcall(tip.AddLine, tip, "留着人吃（饱食）：" .. tconcat(r.spared.buff, "、"), 0.6, 0.6, 0.6, true)
		end
		if #r.spared.skip > 0 then
			pcall(tip.AddLine, tip, "已跳过：" .. tconcat(r.spared.skip, "、") .. "（/feedpet unskip 恢复）", 0.6, 0.6, 0.6, true)
		end
	end
	pcall(tip.AddLine, tip, "右键：挑食物 / 标记不喂", 0.6, 0.6, 0.6)
	pcall(tip.Show, tip)
end

function ns.Diet()
	local fn = API("C_PetInfo", "GetPetFoodTypes")
	if not fn then return nil end
	local list = Readable(Call(fn))
	if type(list) ~= "table" then return nil end
	local parts = {}
	for _, v in ipairs(list) do
		local s = Str(Readable(v))
		if s then tinsert(parts, s) end
	end
	if #parts == 0 then return nil end
	return tconcat(parts, "、")
end

---------------------------------------------------------------------------
-- 8. 快乐度：只有档位（1/2/3）变了才提示；战斗中不读
---------------------------------------------------------------------------
local lastHappy
ns.GetLastHappiness = function() return lastHappy end
ns.SetLastHappiness = function(v) lastHappy = Num(v) end

function ns.Happiness()
	local fn = API("C_PetInfo", "GetPetHappiness") or API("GetPetHappiness")
	if not fn then return nil end
	local h = Num(Readable((Call(fn))))
	if h and h >= 1 and h <= 3 then return floor(h) end
	return nil
end

function ns.CheckHappiness()
	if Locked() then return nil end
	local h = ns.Happiness()
	ns.lastHappiness = h
	if not db.alert then return h end
	if h and lastHappy and h ~= lastHappy then
		if h < HAPPY then
			ns.Print(sformat("宠物快乐度变了：%s，该喂了。", HAPPINESS_TEXT[h] or tostring(h)))
		else
			ns.Print("宠物快乐度变了：开心。")
		end
	end
	-- 只在读到有效档位时刷新基线：密文期读一次失败不该把上次知道的丢掉，
	-- 否则下一次恢复时会被误判成"档位变了"。
	if h then lastHappy = h end
	return h
end

---------------------------------------------------------------------------
-- 9. 事件（只用 RegisterEvent + 自己过滤 arg1）
---------------------------------------------------------------------------
function ns.OnEvent(_, event, arg1)
	if event == "PLAYER_REGEN_ENABLED" then
		-- 脱战：补扫 + 补设 protected 属性
		ns.CheckHappiness()
		ns.UpdateButton()
	elseif event == "PLAYER_REGEN_DISABLED" then
		return                        -- 战斗中不做任何判断
	elseif event == "UNIT_HAPPINESS" then
		if arg1 == nil or arg1 == "pet" then
			ns.CheckHappiness()
			ns.Scan()
		end
	elseif event == "UNIT_PET" then
		if arg1 == nil or arg1 == "player" then
			lastHappy = nil
			ns.CheckHappiness()
			ns.Scan(true)             -- 换了宠物，能吃的粮也可能换一套
		end
	elseif event == "UNIT_LEVEL" then
		if arg1 == nil or arg1 == "pet" then ns.Scan() end
	elseif event == "BAG_UPDATE_DELAYED" or event == "GET_ITEM_INFO_RECEIVED"
		or event == "PET_UI_UPDATE" or event == "PLAYER_ENTERING_WORLD" then
		ns.Scan()
	end
end

---------------------------------------------------------------------------
-- 10. 跳过名单 / 名字查物
---------------------------------------------------------------------------
-- 输入：itemID 数字，或物品名（先精确后最短包含，只在「宠物能吃」的东西里找）
function ns.LookupFood(arg)
	arg = Str(arg)
	if arg == nil then return nil end
	arg = arg:gsub("^%s+", ""):gsub("%s+$", "")
	if arg == "" then return nil end
	local n = tonumber(arg)
	if n then
		local id = floor(n)
		return id, ns.ItemName(id) or arg
	end
	local low = slower(arg)
	local hit, hitName, hitLen
	local report = ns.ScanFood()
	for _, id in ipairs(report.order) do
		local e = report.byID[id]
		local nm = e and Name(e.name)
		if nm then
			local nl = slower(nm)
			if nl == low then return id, nm end
			local s = sfind(nl, low, 1, true)
			if s and (not hit or #nm < hitLen) then
				hit, hitName, hitLen = id, nm, #nm
			end
		end
	end
	if hit then return hit, hitName end
	return nil
end

function ns.Skip(arg)
	local id, name
	if type(arg) == "number" then
		id = floor(arg)
	else
		id, name = ns.LookupFood(arg)
	end
	if not id then
		ns.Print("没找到这种食物：/feedpet skip <物品名或ID>")
		return nil
	end
	if type(db.skip) ~= "table" then db.skip = {} end
	db.skip[id] = name or ns.ItemName(id) or true
	if db.pin == id then db.pin = nil end
	ns.Print("已标记不喂：" .. tostring(name or ns.ItemName(id) or ("物品" .. id)))
	ns.UpdateButton()
	return id
end

function ns.Unskip(arg)
	if arg == nil or arg == "" then
		local n = 0
		for _ in pairs(db.skip) do n = n + 1 end
		db.skip = {}
		ns.Print(n > 0 and sformat("已解除全部跳过（%d 种）。", n) or "本来没跳过任何食物。")
		ns.UpdateButton()
		return n
	end
	local id, name = ns.LookupFood(arg)
	if id and db.skip[id] then
		db.skip[id] = nil
		ns.Print("已恢复可用：" .. tostring(name or ("物品" .. id)))
	elseif id then
		ns.Print("这种食物没在跳过名单里。")
	else
		ns.Print("没找到这种食物：/feedpet unskip <物品名或ID>")
	end
	ns.UpdateButton()
	return id
end

---------------------------------------------------------------------------
-- 11. 诊断
---------------------------------------------------------------------------
function ns.Debug()
	local report = ns.ScanFood()
	ns.Print(sformat("扫描 %d 格；宠物等级 %s；可吃食物 %d 种。",
		report.scanned, tostring(report.petLevel or "?"), #report.order))
	for _, id in ipairs(report.order) do
		local e = report.byID[id]
		local why = e.blocked == "skip" and "跳过名单" or (e.blocked == "buff" and "饱食粮(人吃)" or nil)
		ns.Print(sformat("  [%d] %s 等级%s tier%s 共%d件/%d堆 %s",
			e.itemID, tostring(e.name or "?"), tostring(e.level or "?"), tostring(e.tier),
			e.total, e.stacks, why and ("-> 不喂：" .. why) or "-> 候选"))
	end
	local f = state.food
	if f then
		ns.Print(sformat("当前会喂：%s（背包%d 格%d，tier %s，模式 %s）",
			tostring(f.name or "?"), f.bag, f.slot, tostring(f.tier), tostring(state.mode)))
	else
		ns.Print("当前没有可喂的食物。模式 " .. tostring(state.mode))
	end
	return report
end

---------------------------------------------------------------------------
-- 12. 斜杠命令（/whrfeedpet、/feedpet、/喂宠 都指向这里）
---------------------------------------------------------------------------
local USAGE = {
	"/feedpet auto on|off       自动选粮开关（默认开）",
	"/feedpet pin <物品名|ID>   固定喂某一种；吃光自动回落到自动选粮",
	"/feedpet unpin             取消固定",
	"/feedpet skip <物品名|ID>  标记「不喂它」（存 SavedVariables）",
	"/feedpet unskip [物品]     解除跳过；不带参数 = 全清",
	"/feedpet wellfed on|off    饱食粮保护（默认开：人吃更值的粮不喂宠）",
	"/feedpet alert on|off      快乐度档位变化提示",
	"/feedpet dbg               打印每种可吃食物的 tier / 等级 / 堆数 / 排除原因",
	"左键按钮 = 喂当前选中的食物；右键按钮 = 挑食物（左键固定、右键不喂）",
}
ns.USAGE = USAGE

local function OnFlag(rest)
	return (rest == "on" or rest == "1" or rest == "true" or rest == "开")
end

function ns.Handler(line)
	local msg = Str(line) or ""
	local cmd, rest = msg:match("^(%S+)%s*(.*)$")
	cmd = slower(cmd or "")
	rest = Str(rest) or ""
	if cmd == "" or cmd == "help" or cmd == "?" then
		ns.Print("用法：")
		for _, u in ipairs(USAGE) do ns.Print("  " .. u) end
	elseif cmd == "auto" then
		if rest ~= "" then db.auto = OnFlag(rest) end
		ns.Print("自动选粮 = " .. tostring(db.auto))
		ns.UpdateButton()
	elseif cmd == "pin" then
		local id, name = ns.LookupFood(rest)
		if not id then
			ns.Print("没找到这种食物（/feedpet dbg 看背包里能吃的）。")
		else
			db.pin = id
			db.skip[id] = nil
			ns.Print("已固定喂 " .. tostring(name or ns.ItemName(id) or ("物品" .. id)) .. "。")
			ns.UpdateButton()
		end
	elseif cmd == "unpin" then
		db.pin = nil
		ns.Print("已取消固定，回到自动选粮。")
		ns.UpdateButton()
	elseif cmd == "skip" then
		ns.Skip(rest)
	elseif cmd == "unskip" then
		ns.Unskip(rest)
	elseif cmd == "wellfed" then
		db.wellfed = OnFlag(rest)
		ns.Print("饱食粮保护 = " .. tostring(db.wellfed))
		ns.UpdateButton()
	elseif cmd == "alert" then
		db.alert = OnFlag(rest)
		ns.Print("快乐度提示 = " .. tostring(db.alert))
	elseif cmd == "dbg" or cmd == "debug" then
		ns.Debug()
	elseif cmd == "feed" then
		local f = ns.UpdateButton()
		ns.Print("当前会喂 " .. tostring((f and f.name) or "（无）"))
	elseif cmd == "reset" then
		_G.whrFeedPetDB = {}
		db = _G.whrFeedPetDB
		ns.db = db
		ns.ApplyDefaults()
		ns.Print("设置已重置为默认。")
		ns.UpdateButton()
	else
		ns.Print("不认识子命令：" .. cmd .. "；/feedpet help 看用法。")
	end
end

---------------------------------------------------------------------------
-- 13. 启动
---------------------------------------------------------------------------
function ns.Init()
	ns.ApplyDefaults()
	ns.BuildButton()
	ns.BuildPicker()
	ns.UpdateButton()
	ns.CheckHappiness()
end

function ns.Start()
	if type(_G.SlashCmdList) == "table" then
		_G.SLASH_WHRFEEDPET1 = "/whrfeedpet"
		_G.SLASH_WHRFEEDPET2 = "/feedpet"
		_G.SLASH_WHRFEEDPET3 = "/喂宠"
		_G.SlashCmdList.WHRFEEDPET = ns.Handler
	end
	ns.Print(sformat("已加载 v%s。自动选粮%s。/feedpet help 看用法。",
		ns.version, db.auto and "已开" or "已关"))
end

if type(_G.CreateFrame) == "function" then
	local ok, boot = pcall(_G.CreateFrame, "Frame")
	if ok and type(boot) == "table" then
		pcall(boot.RegisterEvent, boot, "ADDON_LOADED")
		boot:SetScript("OnEvent", function(_, event, name)
			if name ~= ADDON then return end
			ns.Init()
			ns.Start()
			pcall(boot.UnregisterEvent, boot, "ADDON_LOADED")
		end)
	end
end

return ns
