-- whrRange v1.0.0 -- 独立「目标距离 + 可射击区间」显示（猎人卡 20 / 35 码用）
-- 目标客户端: 魔兽无限服 WOW_PROJECT_CAMELOT, Interface 16001。
-- 不依赖 Deadeye / !Pig / Ace / LibStub。Deadeye\Modules\Range.lua 只作只读标尺参考, 没抄它的代码。
--
-- 距离到底从哪个 API 来（对 Wow.exe 里注册的 Lua API 名做过字符串取证）:
--   本服有: UnitDistanceSquared(unit)                 -> local distance, checkedDistance = ...
--           UnitPosition(unit)                        -> local x, y, z, mapID = ...
--           C_Item.IsItemInRange(itemInfo, unitToken) -> result
--           C_Spell.IsSpellInRange(spellId, unitToken)-> result
--           CheckInteractDistance(unit, distIndex)
--           issecretvalue                             -> 密文探针在
--   本服没有(字符串 0 命中, 所以本插件一律不调):
--           C_Map.GetDistanceBetweenWorldPositions / ComputeDistanceSquared
--           老 GetPlayerMapPosition 只剩 C_Map.GetPlayerMapPosition(归一化 0-1 坐标, 换算不出码数)
--   结论: 取距离走 UnitDistanceSquared; 但它给的是「平方还是线性」「码还是米」,
--         二进制里没有写明, 不许硬猜 —— 用 C_Item.IsItemInRange 的物品阶梯当标尺自动标定,
--         标定结果写进存档(whrRangeDB.geoMode / geoFactor), 也可以 /whrrange mode sq|lin 手定。
--         物品阶梯标定不出来时, 直接显示区间(例如 "20-25 yd"), 不假装是精确数。
--
-- 无限服铁律(本插件全部照做):
--   1) 老全局 GetSpellInfo / GetItemInfo 不裸调; 用到的 API 先判 nil 再 pcall, 失败当读不到
--   2) 可能返密文(secret)的 API 一律 pcall + Readable 守卫; 密文不比较、不分支、不当表键
--   3) 不用 RegisterUnitEvent, 只 RegisterEvent + 自己在 OnEvent 里过滤 arg1
--   4) 战斗中不改鼠标 / 可拖动等 protected 属性: InCombatLockdown() 守卫, 改不了就报错给用户
--   5) OnUpdate 只做一次绝对时间比较, 默认 0.1 秒算一次, 不每帧算(累计 elapsed 会漂移)

local ADDON = ...

local ns = {}
ns.ADDON = ADDON
ns.title = "|cffffd100whrRange|r"
ns.version = "1.0.0"

---------------------------------------------------------------------------
-- 0. 密文安全层（判据用「能不能参与运算」的行为探针, 不单独信 issecretvalue）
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
	-- 密文值连跟 0 比较都不允许, 用这个探针兜住
	local ok = pcall(function() return value == 0 end)
	return not ok
end

local function Readable(value, fallback)
	if value == nil then return fallback end
	if IsSecret(value) then return fallback end
	return value
end

local function Num(value, fallback)
	local n = tonumber(Readable(value))
	if n and n == n and n < math.huge then return n end
	return fallback
end

local function Bool(value)
	value = Readable(value)
	if value == true or value == 1 or value == 1.0 then return true end
	if value == false or value == 0 or value == 0.0 then return false end
	return nil
end

local function SafeCall(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b, c, d, e = pcall(fn, ...)
	if not ok then return nil end
	return Readable(a), Readable(b), Readable(c), Readable(d), Readable(e)
end

local function InCombat()
	return Bool(InCombatLockdown and InCombatLockdown()) == true
end

---------------------------------------------------------------------------
-- 1. 常量
---------------------------------------------------------------------------
local YARDS_PER_METER = 1.0936133
local METERS_PER_YARD = 0.9144

-- Auto Shot 与其最小射程: 只在物品阶梯什么也没说时当兜底区间用
local AUTO_SHOT_SPELL_ID = 75
local AUTO_SHOT_YARDS = 35     -- 不读天赋加成, 只当「射得到」的粗上界
local AUTO_SHOT_MIN_YARDS = 8  -- 再近就是自动射击死区

-- 物品阶梯（沿用同客户端已实机验证可用的那一套 itemID, 由近到远）
local RANGE_ITEMS = {
	{ 5,   { 8149, 15826, 16308, 17117, 22259, 22432 } },
	{ 10,  { 9606, 9618, 9619, 9620, 9621, 10699, 17626, 17689 } },
	{ 15,  { 4559 } },
	{ 20,  { 1191, 4388, 10645, 13892, 17757, 18209, 22048 } },
	{ 25,  { 13289 } },
	{ 30,  { 835, 1404, 1434, 2091, 3434, 4479, 4480, 4481, 4941, 5079, 17202, 20084 } },
	{ 35,  { 1399, 1402, 18904 } },
	{ 40,  { 4945, 8348 } },
	{ 45,  { 221316 } },
	{ 100, { 5418, 17162, 23715, 23718 } },
}
local SCAN_SECONDS = 1 -- 还没答话的物品, 1 秒再试一次
local DEFAULT_INTERVAL = 0.1
local SAMPLE_YARDS = 20 -- 解锁拖动 / 预览时显示的样例行

---------------------------------------------------------------------------
-- 2. 存档
---------------------------------------------------------------------------
local DEFAULTS = {
	enabled = true,
	interval = DEFAULT_INTERVAL,
	unit = "target",     -- target | focus | mouse
	measure = "yd",      -- yd | m (只改显示数字, 区间阈值一律按码存)
	fontSize = 20,
	scale = 1,
	locked = true,
	point = "BOTTOM",
	x = 0,
	y = -180,
	bands = { tooClose = 5, near = 8, good = 20, edge = 35 },
	colors = {
		tooClose = { 1.00, 0.25, 0.25 }, -- 过近(贴脸 / 自动射击死区)
		near     = { 1.00, 0.85, 0.00 }, -- 近战区
		good     = { 0.30, 0.95, 0.35 }, -- 可自由射击
		edge     = { 1.00, 0.55, 0.10 }, -- 20-35 边缘
		out      = { 0.62, 0.62, 0.62 }, -- 超出 Auto Shot
		unknown  = { 0.80, 0.80, 0.80 }, -- 客户端不给数
	},
	softHostile = true,  -- UnitCanAttack 被密起来时, 退一级用自动射击射程的答话当敌对代理
	geo = true,          -- 允许用 UnitDistanceSquared
	geoMode = "auto",    -- auto | sq(平方) | lin(线性)
	geoFactor = 1,       -- 标定出来的 码/读数 系数
}

local db

local function FillDefaults(dest, src)
	for key, value in pairs(src) do
		if type(value) == "table" then
			if type(dest[key]) ~= "table" then dest[key] = {} end
			FillDefaults(dest[key], value)
		elseif dest[key] == nil then
			dest[key] = value
		end
	end
end

local function WipeCustom(dest, src)
	for key, value in pairs(dest) do
		if src[key] == nil then dest[key] = nil end
	end
end

local function ClampNumbers()
	if type(db.bands) ~= "table" then db.bands = {} end
	if type(db.colors) ~= "table" then db.colors = {} end
	FillDefaults(db, DEFAULTS)
	db.interval = math.min(1, math.max(0.05, Num(db.interval, DEFAULT_INTERVAL)))
	db.fontSize = math.min(64, math.max(8, Num(db.fontSize, 20)))
	db.scale = math.min(3, math.max(0.5, Num(db.scale, 1)))
	db.geoFactor = math.min(100, math.max(0.01, Num(db.geoFactor, 1)))
	db.x, db.y = Num(db.x, 0), Num(db.y, 0)
	if db.point == nil then db.point = DEFAULTS.point end
	for _, key in ipairs({ "tooClose", "near", "good", "edge" }) do
		db.bands[key] = math.min(300, math.max(0, Num(db.bands[key], DEFAULTS.bands[key])))
	end
	if db.measure ~= "m" then db.measure = "yd" end
	if db.unit ~= "focus" and db.unit ~= "mouse" then db.unit = "target" end
	if db.geoMode ~= "sq" and db.geoMode ~= "lin" then db.geoMode = "auto" end
	db.geo = db.geo and true or false
	db.softHostile = db.softHostile ~= false
end

local function InitDB()
	if type(_G.whrRangeDB) ~= "table" then _G.whrRangeDB = {} end
	db = _G.whrRangeDB
	FillDefaults(db, DEFAULTS)
	ClampNumbers()
end

ns.GetDB = function() return db end

---------------------------------------------------------------------------
-- 3. 输出
---------------------------------------------------------------------------
local function Print(msg)
	if type(DEFAULT_CHAT_FRAME) ~= "table" then return end
	local add = DEFAULT_CHAT_FRAME.AddMessage
	if type(add) == "function" then
		pcall(add, DEFAULT_CHAT_FRAME, msg)
	end
end
ns.Print = Print

---------------------------------------------------------------------------
-- 4. 目标选择与敌对判定
---------------------------------------------------------------------------
-- 当前该量谁: "target" / "focus" / "mouseover"; 不可攻击或不存在 -> nil
local function CurrentUnit()
	local token = db.unit == "focus" and "focus" or db.unit == "mouse" and "mouseover" or "target"
	if Bool(SafeCall(UnitExists, token)) ~= true then
		return nil
	end
	if Bool(SafeCall(UnitIsDeadOrGhost, token)) == true then
		return nil
	end
	-- 只给「能打的东西」显示: 友方 / 中立一律隐藏
	local attackable = Bool(SafeCall(UnitCanAttack, "player", token))
	if attackable == true then
		return token
	end
	if attackable == nil then
		-- 战斗中本服可能把这个判定密起来: 读不出不等于友方, 别整块功能凭空消失。
		-- 退一级用「自动射击射程问得答话」当敌对代理(问的是伤害技能, 友方答不上来)。
		if db.softHostile and Bool(SafeCall(C_Spell and C_Spell.IsSpellInRange, AUTO_SHOT_SPELL_ID, token)) ~= nil then
			return token
		end
	end
	return nil
end
ns.CurrentUnit = CurrentUnit

---------------------------------------------------------------------------
-- 5. 物品阶梯（C_Item.IsItemInRange 的 yes/no 夹出区间）
---------------------------------------------------------------------------
local picked = {}   -- [yards] = 这个客户端会答话的 itemID
local nextScan = 0

local function ItemWithin(yards, entry, unit, now)
	local chosen = picked[yards]
	if chosen then
		return Bool(SafeCall(C_Item and C_Item.IsItemInRange, chosen, unit))
	end
	if now < nextScan then
		return nil -- 还没答话的档位，一秒再试一次，不每次刷新都扫
	end
	for _, candidate in ipairs(entry[2]) do
		local answer = Bool(SafeCall(C_Item and C_Item.IsItemInRange, candidate, unit))
		if answer ~= nil then
			picked[yards] = candidate -- 物品数据是异步加载的, 认了就记下来
			return answer
		end
	end
	return nil
end

local function Midpoint(lo, hi)
	if lo and hi then return (lo + hi) / 2 end
	if hi then return hi / 2 end -- 只有上界: 当成 0 到 hi 的中间, 不吹成贴着 hi
	return lo
end

-- 返回 lo, hi(可能 nil): 「至少 lo 码, 至多 hi 码」, 什么都夹不出来就返回 nil
local function LadderBand(unit, now)
	local lo, hi
	local scanning = now >= nextScan
	for _, entry in ipairs(RANGE_ITEMS) do
		local within = ItemWithin(entry[1], entry, unit, now)
		if within == true then
			if not hi or entry[1] < hi then hi = entry[1] end
		elseif within == false then
			if not lo or entry[1] > lo then lo = entry[1] end
		end
	end
	if scanning then
		nextScan = now + SCAN_SECONDS
	end
	if lo and hi and lo >= hi then
		-- 阶梯自相矛盾(某个物品乱答), 丢掉不可信的上界
		hi = nil
	end
	return lo, hi
end
ns.LadderBand = LadderBand

-- Auto Shot 的 in/out 只当最后一根杠杆: 能射 = 8-35 码之间。
-- 顺带把「能不能射」这个猎人真正要的答案带出来(区间中值上色会把 8-35 染成橙色, 那是误导)
local function AutoShotClue(unit, lo, hi)
	local inRange = Bool(SafeCall(C_Spell and C_Spell.IsSpellInRange, AUTO_SHOT_SPELL_ID, unit))
	if inRange == true then
		if not lo or lo < AUTO_SHOT_YARDS then lo = math.max(lo or 0, AUTO_SHOT_MIN_YARDS) end
		if not hi or hi > AUTO_SHOT_YARDS then hi = AUTO_SHOT_YARDS end
		return lo, hi, "good"
	elseif inRange == false then
		if not lo or lo < AUTO_SHOT_YARDS then lo = math.max(lo or 0, AUTO_SHOT_YARDS) end
		return lo, hi, "out"
	end
	return lo, hi, nil
end

---------------------------------------------------------------------------
-- 6. UnitDistanceSquared 的标定（平方/线性、码/米, 用物品阶梯夹出来的区间对答案）
---------------------------------------------------------------------------
-- 候选假设, 按可能性排序: 平方码 / 线性码 / 平方米 / 线性米
local HYPOTHESES = {
	{ mode = "sq",  factor = 1 },
	{ mode = "lin", factor = 1 },
	{ mode = "sq",  factor = YARDS_PER_METER },
	{ mode = "lin", factor = YARDS_PER_METER },
}

local function ApplyModel(raw, mode, factor)
	if raw == nil then return nil end
	local value = mode == "sq" and math.sqrt(math.max(0, raw)) or raw
	return value * (factor or 1)
end

-- 阶梯给出 lo..hi, 哪个假设落在里面就是它; 都对不上就不改(留 auto/sq 默认)
local function Calibrate(raw, lo, hi)
	if not raw or not lo or not hi or hi <= lo then return nil end
	local fits = {}
	for index, h in ipairs(HYPOTHESES) do
		local yards = ApplyModel(raw, h.mode, h.factor)
		if yards and yards >= lo - 0.5 and yards <= hi + 0.5 then
			fits[#fits + 1] = index
		end
	end
	if #fits == 0 then return nil end
	local want = fits[1] or 1
	for _, index in ipairs(fits) do
		if db.geoMode == HYPOTHESES[index].mode and math.abs(HYPOTHESES[index].factor - Num(db.geoFactor, 1)) < 0.001 then
			want = index
			break
		end
	end
	db.geoMode = HYPOTHESES[want].mode == "sq" and "sq" or "lin"
	db.geoFactor = HYPOTHESES[want].factor
	return ApplyModel(raw, HYPOTHESES[want].mode, HYPOTHESES[want].factor)
end
ns.Calibrate = Calibrate

---------------------------------------------------------------------------
-- 7. 一次评估 -> 显示什么
-- 返回 state = { show, yards, lo, hi, source, zone, secret }
---------------------------------------------------------------------------
local function ZoneOf(yards)
	if yards == nil then return "unknown" end
	local b = type(db) == "table" and db.bands or {}
	local tooClose = Num(b.tooClose, DEFAULTS.bands.tooClose)
	local nearB = Num(b.near, DEFAULTS.bands.near)
	local good = Num(b.good, DEFAULTS.bands.good)
	local edge = Num(b.edge, DEFAULTS.bands.edge)
	if yards < tooClose then return "tooClose" end
	if yards < nearB then return "near" end
	if yards <= good then return "good" end
	if yards <= edge then return "edge" end
	return "out"
end
ns.ZoneOf = ZoneOf

function ns.Evaluate(unit, now)
	local state = { show = false, source = "none", zone = "unknown" }
	unit = unit or CurrentUnit()
	if not unit then
		return state
	end
	state.unit = unit

	-- 物品阶梯只在真正需要的时候扫一轮（标定、或精确数读不出来时）
	local haveBand, lo, hi = false, nil, nil
	local function Band()
		if not haveBand then
			haveBand = true
			lo, hi = LadderBand(unit, now)
		end
		return lo, hi
	end

	if db.geo then
		local raw = Num(SafeCall(UnitDistanceSquared, unit))
		if raw then
			state.raw = raw
			if db.geoMode == "auto" then
				local bLo, bHi = Band()
				state.yards = Calibrate(raw, bLo, bHi) or ApplyModel(raw, "sq", db.geoFactor)
			else
				state.yards = ApplyModel(raw, db.geoMode, db.geoFactor)
			end
			if state.yards then state.source = "geo" end
		else
			state.secret = true
		end
	end

	if not state.yards then
		local bLo, bHi = Band()
		if bLo or bHi then
			state.lo, state.hi, state.source = bLo, bHi, "band"
			state.yards = Midpoint(bLo, bHi)
		else
			local aLo, aHi, aZone = AutoShotClue(unit, bLo, bHi)
			if aLo or aHi then
				state.lo, state.hi, state.source = aLo, aHi, "spell"
				state.yards = Midpoint(aLo, aHi)
				state.zone = aZone or ZoneOf(state.yards)
				state.show = true
				return state
			end
		end
	end
	if not state.lo then state.lo = lo end
	if not state.hi then state.hi = hi end

	state.zone = ZoneOf(state.yards)
	state.show = true
	return state
end

---------------------------------------------------------------------------
-- 8. 文本与颜色
---------------------------------------------------------------------------
local function ToDisplay(yards)
	if yards == nil then return nil end
	if db.measure == "m" then return yards * METERS_PER_YARD end
	return yards
end
ns.ToDisplay = ToDisplay

-- 只给 report 用：不管显示量纲, 把读数折成码
local function ToDisplayYards(raw)
	if raw == nil then return nil end
	return ApplyModel(raw, db.geoMode == "lin" and "lin" or "sq", db.geoFactor)
end

local function UnitLabel()
	return db.measure == "m" and "m" or "yd"
end

local function FormatText(state)
	if not state.show then return "" end
	if state.source == "geo" and state.yards then
		return string.format("%d %s", math.floor(ToDisplay(state.yards) + 0.5), UnitLabel())
	end
	local mid = Midpoint(state.lo, state.hi)
	if mid == nil then
		return string.format("?? %s", UnitLabel())
	end
	if state.lo and state.hi then
		if state.hi - state.lo <= 10 then
			return string.format("~%d %s", math.floor(ToDisplay(mid)), UnitLabel())
		end
		return string.format("%d-%d %s", math.floor(ToDisplay(state.lo) + 0.5), math.ceil(ToDisplay(state.hi)), UnitLabel())
	end
	if state.lo then
		return string.format(">=%d %s", math.floor(ToDisplay(state.lo) + 0.5), UnitLabel())
	end
	return string.format("<%d %s", math.ceil(ToDisplay(state.hi)), UnitLabel())
end
ns.FormatText = FormatText

local function ColorOf(zone)
	local colors = type(db) == "table" and type(db.colors) == "table" and db.colors or {}
	local c = colors[zone]
	if type(c) ~= "table" then c = colors.unknown end
	if type(c) ~= "table" then c = DEFAULTS.colors.unknown end
	return Num(c[1], 0.8), Num(c[2], 0.8), Num(c[3], 0.8)
end
ns.ColorOf = ColorOf

---------------------------------------------------------------------------
-- 9. 界面
---------------------------------------------------------------------------
local frame, driver

local function BuildFrame()
	frame = CreateFrame("Button", "whrRangeMain", UIParent)
	ns.frame = frame
	frame:SetSize(150, 34)
	frame:SetFrameStrata("MEDIUM")
	frame:SetClampedToScreen(true)
	frame:SetMovable(true)
	frame:EnableMouse(false)
	frame:RegisterForDrag("LeftButton")
	frame:SetScale(Num(db.scale, 1))

	frame.text = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
	frame.text:SetPoint("CENTER", frame, "CENTER", 0, 0)
	frame.text:SetJustifyH("CENTER")

	frame:SetPoint(db.point or "BOTTOM", UIParent, db.point or "BOTTOM", Num(db.x, 0), Num(db.y, 0))
	frame:Hide()

	frame:SetScript("OnDragStart", function(self)
		if db.locked then return end
		if InCombat() then return end
		self:StartMoving()
	end)
	frame:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		ns.SavePosition()
	end)
	frame:SetScript("OnEnter", function(self)
		if type(GameTooltip) ~= "table" then return end
		pcall(GameTooltip.SetOwner, GameTooltip, self, "ANCHOR_TOP")
		pcall(GameTooltip.SetText, GameTooltip, "whrRange 目标距离", 1, 1, 1)
		pcall(GameTooltip.AddLine, GameTooltip,
			string.format("过近 < %d · 近战 %d-%d · 可射 < %d · 边缘 %d-%d · 超出 > %d (码)",
				db.bands.tooClose, db.bands.tooClose, db.bands.near, db.bands.good,
				db.bands.good, db.bands.edge, db.bands.edge), 0.8, 0.8, 0.8, 1)
		pcall(GameTooltip.AddLine, GameTooltip, "移动位置: /whrrange unlock  锁回: /whrrange lock", 0.6, 0.6, 0.6, 1)
		pcall(GameTooltip.Show, GameTooltip)
	end)
	frame:SetScript("OnLeave", function()
		if type(GameTooltip) == "table" then pcall(GameTooltip.Hide, GameTooltip) end
	end)
end

local function ShowSample()
	frame.text:SetText(FormatText({ show = true, source = "geo", yards = SAMPLE_YARDS }))
	local r, g, b = ColorOf(ZoneOf(SAMPLE_YARDS))
	frame.text:SetTextColor(r, g, b)
	frame:Show()
end

function ns.Apply(state)
	if not frame then return end
	if not db.enabled then
		frame:Hide()
		return
	end
	if state.show then
		frame.text:SetText(FormatText(state))
		local r, g, b = ColorOf(state.zone)
		frame.text:SetTextColor(r, g, b)
		frame:Show()
		return
	end
	if not db.locked then
		ShowSample() -- 拖位置的时候给个样张, 不然看不见在挪什么
		return
	end
	frame:Hide()
end

local POS_LIMIT = 20000 -- 拖出天边的兜底: 存档里的偏移量不许是无意义的巨值

function ns.SavePosition()
	if not frame then return end
	local _, _, point, x, y = frame:GetPoint()
	if point and x and y then
		db.point = point
		db.x = math.min(POS_LIMIT, math.max(-POS_LIMIT, Num(x, db.x)))
		db.y = math.min(POS_LIMIT, math.max(-POS_LIMIT, Num(y, db.y)))
	end
end

function ns.GetInterval()
	return math.min(1, math.max(0.05, Num(db and db.interval, DEFAULT_INTERVAL)))
end

function ns.ApplyPosition()
	if not frame then return end
	-- 用之前先体检一遍：存档被手改坏 / 别的插件写脏了也不至于画到屏外
	db.scale = math.min(3, math.max(0.5, Num(db.scale, 1)))
	db.x, db.y = Num(db.x, 0), Num(db.y, 0)
	frame:SetScale(db.scale)
	frame:ClearAllPoints()
	frame:SetPoint(db.point or "BOTTOM", UIParent, db.point or "BOTTOM", db.x, db.y)
end

function ns.ApplyFont()
	if not frame or not frame.text then return end
	local font = frame.text:GetFont()
	if font then
		pcall(frame.text.SetFont, frame.text, font, math.min(64, math.max(8, Num(db.fontSize, 20))), "OUTLINE")
	end
end

---------------------------------------------------------------------------
-- 10. 刷新（唯一干活的入口, 由节流后的 OnUpdate 调）
---------------------------------------------------------------------------
local refreshCount = 0

function ns.Refresh()
	if not db then InitDB() end -- 存档没到就先兜住, 不许在 nil 上取字段
	refreshCount = refreshCount + 1
	ClampNumbers() -- 每次刷新先体检存档: 被别的插件 / 手改写脏了也不至于一直坏着
	if not db.enabled then
		ns.EvaluateLast = { show = false, source = "none", zone = "unknown" }
		ns.Apply(ns.EvaluateLast)
		return ns.EvaluateLast
	end
	ns.EvaluateLast = ns.Evaluate(nil, GetTime())
	ns.Apply(ns.EvaluateLast)
	return ns.EvaluateLast
end

function ns.Counts()
	return refreshCount
end

function ns.ResetCounts()
	refreshCount = 0
end

local function BuildDriver()
	driver = CreateFrame("Frame", "whrRangeDriver", UIParent)
	ns.driver = driver
	for _, event in ipairs({
		"PLAYER_ENTERING_WORLD", "UNIT_TARGET", "UPDATE_MOUSEOVER_UNIT",
		"PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "PLAYER_LOGOUT",
	}) do
		pcall(driver.RegisterEvent, driver, event)
	end
	driver:SetScript("OnEvent", function(self, event, arg1)
		if event == "PLAYER_LOGOUT" then
			ns.SavePosition()
			return
		end
		if event == "UNIT_TARGET" and arg1 ~= nil and arg1 ~= "player" then
			return -- 别人换目标不算
		end
		ns.Refresh()
	end)
	-- 节流按绝对时间算(不累加 elapsed): 帧率怎么摇都是每 0.1 秒一次, 卡了也不补算
	driver:SetScript("OnUpdate", function(self)
		local now, interval = GetTime(), ns.GetInterval()
		local due = Num(self.nextAt, now)
		if now < due then return end
		-- 下次时间用 due+interval(不是 now+interval): 否则每次都被帧对齐吃掉一帧, 0.1 秒会漂成 0.117 秒
		local nxt = due + interval
		self.nextAt = nxt > now + interval and (now + interval) or nxt
		ns.Refresh()
	end)
end

---------------------------------------------------------------------------
-- 11. 指令
---------------------------------------------------------------------------
local function SetLocked(locked)
	if InCombat() then
		Print("|cffffd100whrRange|r 战斗中不改锁定 / 鼠标状态, 脱战再来。")
		return false
	end
	db.locked = locked and true or false
	if frame then
		frame:EnableMouse(not db.locked)
		if db.locked then
			ns.SavePosition()
			ns.ApplyPosition()
		end
		ns.Apply(ns.EvaluateLast or { show = false })
	end
	Print(locked and "|cffffd100whrRange|r 已锁定(挪不动了)。" or "|cffffd100whrRange|r 已解锁, 直接用鼠标拖。")
	return true
end

local HELP = {
	"/whrrange on|off            开 / 关显示",
	"/whrrange move|unlock       解锁拖动; /whrrange lock 锁回",
	"/whrrange unit target|focus|mouse   量谁(当前目标 / 焦点 / 鼠标指向)",
	"/whrrange meters|yds        显示米 / 码(区间阈值始终按码算)",
	"/whrrange band <5> <8> <20> <35>    四个分界点(码)",
	"/whrrange size <20>         字号; /whrrange scale <1>  整体缩放",
	"/whrrange mode auto|sq|lin  距离取数标定(默认 auto: 拿物品阶梯自己校对)",
	"/whrrange factor <1.0936>   手定换算系数(码 / 读数); /whrrange mode auto 会重新标定",
	"/whrrange geo on|off        用不用 UnitDistanceSquared(关掉就只显示区间)",
	"/whrrange soft on|off       敌对判定被密文时, 用自动射击射程当代理(默认 on)",
	"/whrrange dbg               打印客户端真实读数",
	"/whrrange report            实机体检：把「只能实机确认的点」一次打全, 整段发给插件专员",
	"/whrrange reset             恢复默认(含位置)",
}

function ns.OnSlash(input)
	if not db then InitDB() end -- 存档还没到就先兜一份, 不许在 nil 上写字段
	if not frame then BuildFrame() end
	local parts = {}
	for word in string.gmatch(type(input) == "string" and string.lower(input) or "", "%S+") do
		parts[#parts + 1] = word
	end
	local cmd, a1, a2, a3, a4 = parts[1] or "", parts[2] or "", parts[3] or "", parts[4] or "", parts[5] or ""

	if cmd == "" or cmd == "help" or cmd == "?" then
		Print("|cffffd100whrRange|r " .. ns.version)
		for _, line in ipairs(HELP) do Print("  " .. line) end
		return
	elseif cmd == "on" then
		db.enabled = true
	elseif cmd == "off" then
		db.enabled = false
	elseif cmd == "move" or cmd == "unlock" then
		SetLocked(false)
		return
	elseif cmd == "lock" then
		SetLocked(true)
		return
	elseif cmd == "meters" or cmd == "meter" or cmd == "m" then
		db.measure = "m"
	elseif cmd == "yds" or cmd == "yd" or cmd == "yards" then
		db.measure = "yd"
	elseif cmd == "unit" then
		local want = ({ t = "target", targe = "target", target = "target",
			f = "focus", focu = "focus", focus = "focus",
			m = "mouse", mou = "mouse", mouse = "mouse", mouseover = "mouse" })[a1]
		if not want then
			Print("|cffffd100whrRange|r unit 要 target / focus / mouse")
			return
		end
		db.unit = want
	elseif cmd == "band" then
		local tooClose, near, good, edge = Num(a1), Num(a2), Num(a3), Num(a4)
		if not (tooClose and near and good and edge) then
			Print("|cffffd100whrRange|r 用法: /whrrange band 5 8 20 35 (码, 由小到大)")
			return
		end
		if not (tooClose <= near and near <= good and good <= edge) then
			Print("|cffffd100whrRange|r 四个数要由小到大")
			return
		end
		if tooClose < 1 or edge > 200 then
			Print("|cffffd100whrRange|r 分界点要在 1 到 200 码之间")
			return
		end
		db.bands.tooClose, db.bands.near, db.bands.good, db.bands.edge = tooClose, near, good, edge
	elseif cmd == "size" then
		db.fontSize = math.min(64, math.max(8, Num(a1, 20)))
		ns.ApplyFont()
	elseif cmd == "scale" then
		db.scale = math.min(3, math.max(0.5, Num(a1, 1)))
		if frame then frame:SetScale(db.scale) end
	elseif cmd == "mode" then
		if a1 ~= "auto" and a1 ~= "sq" and a1 ~= "lin" then
			Print("|cffffd100whrRange|r mode 要 auto / sq(平方) / lin(线性)")
			return
		end
		db.geoMode = a1
		if a1 == "auto" then db.geoFactor = 1 end -- 重新标定, 别拿旧系数凑
	elseif cmd == "factor" then
		local f = Num(a1)
		if not f or f < 0.01 or f > 100 then
			Print("|cffffd100whrRange|r 用法: /whrrange factor 1.0936 (码 / 读数, 0.01 到 100)")
			return
		end
		db.geoFactor = f
	elseif cmd == "report" then
		local build = { SafeCall(GetBuildInfo) }
		local unit = CurrentUnit()
		local raw = unit and Num(SafeCall(UnitDistanceSquared, unit))
		local inRange = unit and Bool(SafeCall(C_Spell and C_Spell.IsSpellInRange, AUTO_SHOT_SPELL_ID, unit))
		local canAttack = unit and Bool(SafeCall(UnitCanAttack, "player", unit))
		local answered = 0
		for yards in pairs(picked) do
			if yards then answered = answered + 1 end
		end
		Print(string.format("|cffffd100whrRange|r 实机体检 report（把这几行整段发给插件专员）"))
		Print(string.format("  客户端=%s (%s) 项目=%s", tostring(Readable(build[1])), tostring(Readable(build[4])), tostring(Readable(build[3]))))
		Print(string.format("  UnitDistanceSquared 存在=%s 读数=%s -> 码=%s (mode=%s factor=%.5f)",
			tostring(type(UnitDistanceSquared) == "function"), tostring(raw),
			raw and string.format("%.1f", Num(ToDisplayYards(raw), 0)) or "读不出(多半是密文)",
			tostring(db.geoMode), Num(db.geoFactor, 1)))
		Print(string.format("  物品阶梯答话档数=%d / %d   自动射击射程答话=%s   UnitCanAttack 答话=%s",
			answered, #RANGE_ITEMS, tostring(inRange), tostring(canAttack)))
		local last = ns.EvaluateLast or { show = false, zone = "unknown", source = "none" }
		Print(string.format("  当前显示=[%s] 区间=%s 取数=%s 战斗=%s 距离被密文=%s",
			tostring(FormatText(last)), tostring(last.zone), tostring(last.source),
			tostring(InCombat()), tostring(last.secret)))
		Print(string.format("  有 issecretvalue=%s 设置: unit=%s measure=%s geo=%s soft=%s bands=%s/%s/%s/%s",
			tostring(type(issecretvalue) == "function"), tostring(db.unit), tostring(db.measure),
			tostring(db.geo), tostring(db.softHostile), tostring(db.bands.tooClose), tostring(db.bands.near),
			tostring(db.bands.good), tostring(db.bands.edge)))
		return
	elseif cmd == "soft" then
		if a1 == "on" then
			db.softHostile = true
		elseif a1 == "off" then
			db.softHostile = false
		else
			Print("|cffffd100whrRange|r soft 要 on 或 off")
			return
		end
	elseif cmd == "geo" then
		if a1 == "on" then
			db.geo = true
		elseif a1 == "off" then
			db.geo = false
		else
			Print("|cffffd100whrRange|r geo 要 on 或 off")
			return
		end
	elseif cmd == "reset" then
		WipeCustom(db, DEFAULTS)
		for key, value in pairs(DEFAULTS) do
			if type(value) == "table" then
				db[key] = {}
				FillDefaults(db[key], value)
			else
				db[key] = value
			end
		end
		ns.ApplyPosition()
		Print("|cffffd100whrRange|r 已恢复默认。")
		ns.Refresh()
		return
	elseif cmd == "dbg" then
		local unit = CurrentUnit()
		local raw, lo, hi, yards, source
		if unit then
			raw = Num(SafeCall(UnitDistanceSquared, unit))
			lo, hi = LadderBand(unit, GetTime())
			local st = ns.Evaluate(unit, GetTime())
			yards, source = st.yards, st.source
		end
		Print(string.format("|cffffd100whrRange|r unit=%s geo=%s mode=%s factor=%.5f raw=%s",
			tostring(unit), tostring(db.geo), tostring(db.geoMode), Num(db.geoFactor, 1), tostring(raw)))
		Print(string.format("  阶梯=%s-%s 取数=%s 码数=%s 区间=%s 战斗=%s 刷新=%d 间隔=%.2f",
			tostring(lo), tostring(hi), tostring(source),
			yards and string.format("%.1f", yards) or "nil", tostring(ZoneOf(yards)),
			tostring(InCombat()), refreshCount, ns.GetInterval()))
		return
	else
		Print("|cffffd100whrRange|r 不认识 " .. tostring(cmd) .. "（打 /whrrange 看用法）")
		return
	end
	ns.Refresh()
end

---------------------------------------------------------------------------
-- 12. 启动
---------------------------------------------------------------------------
function ns.Init()
	if not db then InitDB() end
	if not frame then BuildFrame() end
	if not driver then BuildDriver() end
	ns.ApplyFont()
	ns.ApplyPosition()
	frame:EnableMouse(not db.locked)
	ns.Refresh()
end

function ns.Boot()
	ns.Init()
	Print("|cffffd100whrRange|r 已加载: 打 /whrrange 看用法, 挪位置 /whrrange unlock")
end

SLASH_WHRRANGE1 = "/whrrange"
_G.SLASH_WHRRANGE9 = "/射程"
SLASH_WHRRANGE2 = "/wrng"
if type(SlashCmdList) == "table" then
	SlashCmdList.WHRRANGE = ns.OnSlash
end

if type(CreateFrame) == "function" then
	local ok, boot = pcall(CreateFrame, "Frame")
	if ok and type(boot) == "table" then
		pcall(boot.RegisterEvent, boot, "ADDON_LOADED")
		boot:SetScript("OnEvent", function(_, event, name)
			if name ~= ADDON then return end
			ns.Boot()
			pcall(boot.UnregisterEvent, boot, "ADDON_LOADED")
		end)
	end
end

return ns
