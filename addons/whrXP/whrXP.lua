-- whrXP : 经验 / 休息加成 Buff 监控器（自研独立插件，魔兽无限服客户端）
-- 只做一件事：查「帐篷经验 / 营火 / 睡袋 / 经验食物 / 经验药剂 / 休息经验」
--   ① 有木有 ② 剩多久 ③ 缺了去哪补。三种提醒：提醒条浮窗 + 到期聊天提醒 + 登录升级出副本汇总。
-- 不依赖 !Pig / GearInsight / Deadeye / LibStub / Ace。
-- 结构照项目记忆 reference_wow-forever-xp-buff-monitor.md（GearInsight XpCheck 已验证范本）逐块实现。
--
-- 无限服铁律（范本明写，逐条实现）：
--   1) 战斗中不查不画：InCombatLockdown() 直接 return（战斗中 buff 读不出 = secret，一读全成「缺」）
--      要报的攒 pending，PLAYER_REGEN_ENABLED 脱战再 Flush
--   2) secret 判空：IsSecret / Str / Num 洗一遍再用；secret 不比较、不分支、不当表键
--   3) 「没了」连读两次（隔 MISS_CONFIRM 秒）才报：防偶尔一次读空 / 切地图误报
--   4) 背包每次刷新只扫一遍存表复用（bagMap + bagDirty），BAG_UPDATE_DELAYED 标脏
--   5) 阈值可配：XP.TH = { default, tent, food, boost, bag } + XP.ALERT 到期档位
--   6) 汇总用客户端自带图标（ReadyCheck-Ready / -Waiting / -NotReady），绝不用对勾叉号字符
--      （聊天字体没有那俩字符，会显成方框）
--   7) 绝不用 RegisterUnitEvent 注册 UNIT_AURA：按 unit 注册 aura 事件会给本插件打
--      「受审计 aura 访问者」标记，密文期自己读 aura 反被拒（同插件自 taint）
--      → 用 RegisterEvent + handler 里过滤 arg1 == "player"
--
-- 命令：/whrxp  help | check | on | off | move | reset | probe | always | win on|off
--              | warn on|off | sound on|off | th <类> <秒>

local ADDON, ns = ...
if type(ns) ~= "table" then ns = {} end

local XP = {}
ns.XP = XP
ns.ADDON = ADDON
ns.title = "|cffffd100whrXP|r"
ns.version = "1.0.0"

local type, pcall, ipairs, pairs, select = type, pcall, ipairs, pairs, select
local tonumber, tostring = tonumber, tostring
local tinsert, tremove, tconcat, tsort = table.insert, table.remove, table.concat, table.sort
local sformat, sgsub = string.format, string.gsub
local mathFloor, mathMax, mathMin, mathAbs, mathSin = math.floor, math.max, math.min, math.abs, math.sin

---------------------------------------------------------------------------
-- 0. 密文安全层：本服老全局可能已删、也可能返回 secret 值
---------------------------------------------------------------------------
local checkValue, checkTable = issecretvalue, issecrettable

local function IsSecret(value)
	if value == nil then return false end
	if type(checkValue) == "function" then
		local ok, sec = pcall(checkValue, value)
		if ok and sec then return true end
	end
	if type(checkTable) == "function" then
		local ok, sec = pcall(checkTable, value)
		if ok and sec then return true end
	end
	-- 密文值连跟 0 比较都不允许：没 issecretvalue 的客户端靠这条行为探针
	local ok = pcall(function() return value == 0 end)
	return not ok
end

-- 取字段：读不出（密文闸挡下 / 不是表）时返回 nil, true
local function Idx(t, key)
	if t == nil then return nil, true end
	local ok, v = pcall(function() return t[key] end)
	if not ok then return nil, true end
	return v, nil
end

local function Readable(value, fallback)
	if value == nil then return fallback end
	if IsSecret(value) then return fallback end
	return value
end

local function Num(value, fallback)
	local n = tonumber(Readable(value))
	if n then return n end
	return fallback
end

local function Str(value)
	if type(value) ~= "string" then return nil end
	if IsSecret(value) then return nil end
	if value == "" then return nil end
	return value
end

local function Bool(value)
	if value == nil then return false end
	if IsSecret(value) then return false end
	return value and true or false
end

local pack = table.pack or function(...) return { n = select("#", ...), ... } end
local unpack = table.unpack or unpack

-- 调可能不存在 / 可能报错的接口：出错当它没返回，绝不把插件炸掉
local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, results = pcall(function(...) return pack(fn(...)) end, ...)
	if not ok or type(results) ~= "table" then return nil end
	return unpack(results, 1, results.n)
end

-- 命名空间里的函数每次现取（本服 C_* 命名空间加载时可能还没填，快照会永久禁用功能）
local function Fn(space, name, legacy)
	if type(space) == "string" then
		local t = rawget(_G, space)
		if type(t) == "table" then
			local f = t[name]
			if type(f) == "function" then return f end
		end
	end
	local g = rawget(_G, legacy or name)
	if type(g) == "function" then return g end
	return nil
end

ns.IsSecret, ns.Num, ns.Str, ns.Bool, ns.Call = IsSecret, Num, Str, Bool, Call

---------------------------------------------------------------------------
-- 1. 认类数据：ID 表 / 名字表 / 阈值 / 物品 ID / 「去哪补」文案
--    ID 全部来自项目记忆范本（同客户端 GearInsight 已在跑的已知 ID）—— 待实机确认
---------------------------------------------------------------------------
XP.IDS = {
	lockout = { [1229451] = true },                     -- 强化休息：1 小时内蹭不到帐篷经验（是冷却不是缺）
	fire = { [1229739] = true, [1283391] = true },      -- 温馨营火 / 营火在附近
	tent = { [1229741] = true },                        -- 露营增益（帐篷经验）
	bag = { [429959] = true },                          -- 精神饱满（睡袋，每层 +1%，2 小时）
	food = {},                                          -- 经验食物：按名字 / 鼠标提示认，认到过的记进 db
	passive = { [1243969] = true, [1225478] = true },    -- 食物带经验的条件光环 / 传承：不算一项加成
	boost = {
		[1328127] = true,                               -- 无尽经验药剂 +200%
		[1292997] = true, [1293736] = true,             -- 大法师的智慧 / 感知：杀亡灵 +10%
		[335924] = true, [436412] = true, [430496] = true, -- 智慧烈风 / 探索之悦 / 启迪烈风 +50%
		[362859] = true,                                -- 冒险等待着你（任务经验 +100%）
	},
}

-- 名字匹配：简体 / 繁体 / 英文都吃
XP.NAMES = {
	lockout = { "强化休息", "強化休息" },
	fire = { "营火", "營火", "[Cc]ampfire" },
	tent = { "奖励经验", "獎勵經驗", "露营", "露營", "[Tt]ent", "[Cc]amping" },
	bag = { "精神饱满", "精神飽滿", "[Ww]ell [Rr]ested" },
	food = { "进食充分", "進食充分", "[Ww]ell [Ff]ed" },
}

XP.TH = {                                             -- 剩多少秒浮出（show）/ 高亮闪（hi）
	default = { show = 900, hi = 300 },
	tent = { show = 600, hi = 300 },
	bag = { show = 600, hi = 120 },
	food = { show = 180, hi = 60 },
	boost = { show = 180, hi = 60 },
}
XP.ALERT = {                                          -- 聊天框到期档位：剩 10 分钟 / 2 分钟各一次
	default = { 600, 120 },
}

XP.MISS_CONFIRM = 4        -- 「没了」要连着两次读到缺、且隔够 4 秒才报
XP.AURA_MAX = 40           -- 一次最多扫多少个增益
XP.UNIT_THROTTLE = 1       -- UNIT_AURA 节流秒数
XP.SUMMARY_DELAY = 3       -- 进世界 / 升级 / 出副本后几秒汇总
XP.QUIET = { tent = true, fire = true, rest = true }  -- 离开范围就没的：不报「没了」（否则刷屏）

XP.KEYS = { "tent", "fire", "bag", "food", "boost", "rest" }
XP.TITLE = {
	tent = "帐篷经验", fire = "营火", bag = "睡袋", food = "经验食物",
	boost = "经验药剂/活动", rest = "休息经验", lockout = "强化休息", passive = "被动光环",
}
XP.ICON = {
	tent = "Interface\\Icons\\Spell_Nature_Tranquility",
	fire = "Interface\\Icons\\Spell_Fire_Fire",
	bag = "Interface\\Icons\\Spell_Nature_Sleep",
	food = "Interface\\Icons\\INV_Misc_Food_15",
	boost = "Interface\\Icons\\INV_Potion_30",
	rest = "Interface\\Icons\\Spell_Nature_Sleep",
}

-- 缺了「去哪补」：物品 ID 来自范本（同客户端 DB2 核对过）—— 待实机确认
XP.ITEMS = {
	bag = 211527,                       -- 舒适的睡袋
	wood = 4470,                        -- 普通木柴
	flint = 4471,                       -- 燧石和火绒
	kits = { 279981, 279961, 279974 },  -- 基础 / 中级 / 高级营火工具包
	tents = { 279978, 288185 },         -- 营地帐篷（制皮）/ 冒险者帐篷
	potion = 289334,                    -- 无尽经验药剂
}
XP.BAG_STACKS = 3
XP.FOOD_PCT = 5     -- 进食充分经验值加成：打怪 +5%（待实机确认）
XP.BAG_PCT = 1      -- 精神饱满：每层 +1%
XP.BOOST = {
	[1328127] = { name = "无尽经验药剂", pct = 200 },
	[1292997] = { name = "大法师的智慧", pct = 10 },
	[1293736] = { name = "大法师的感知", pct = 10 },
	[335924] = { name = "智慧烈风", pct = 50 },
	[436412] = { name = "探索之悦", pct = 50 },
	[430496] = { name = "启迪烈风", pct = 50 },
	[362859] = { name = "冒险等待着你", pct = 100 },
}
XP.HOW = {
	tent = {
		"在营火边放帐篷再坐下（按 X）满 60 秒：制皮做「营地帐篷」，或拍卖行搜「帐篷」",
		"附近有人放帐篷：鼠标指一下帐篷，进队后过去坐下蹭",
		"刚躺过睡袋带「强化休息」：1 小时内蹭不到帐篷经验，等冷却完再去",
	},
	fire = {
		"找队友的营火；或自己生火：营火工具包 + 普通木柴 + 燧石和火绒（杂货商有卖）",
	},
	bagReady = {
		"包里有睡袋：先下坐骑，像猎人陷阱一样放下去（读条 15 秒），躺 3 分钟叠满 3 层",
	},
	bagNone = {
		"没有睡袋：做睡袋任务线拿「舒适的睡袋」；躺满 3 分钟经验 +3%，持续 2 小时",
	},
	food = {
		"吃带经验加成的食物：拍卖行搜练级食物 / 问队友要 / 学烹饪在营火边自己做",
		"认不准是哪条：/whrxp probe 把身上每条增益和分类结果打出来",
	},
	boost = {
		"拍卖行搜「无尽经验药剂」；打怪前喝一瓶（战斗中不能喝）",
	},
	rest = {
		"下线前在旅店 / 主城 / 睡袋里下线：每 8 小时 +5%，最多攒到 150%",
		"野外下线只有 1/4 速度",
	},
}

---------------------------------------------------------------------------
-- 2. 存档
---------------------------------------------------------------------------
local db
local DEFAULTS = {
	on = true,        -- 总开关
	win = true,       -- 提醒条
	always = false,   -- 一直半透明显示（默认只在快没了 / 缺的时候出）
	warn = true,      -- 聊天框到期提醒
	sound = false,
}

function XP.Init()
	if type(_G.whrXPDB) ~= "table" then _G.whrXPDB = {} end
	db = _G.whrXPDB
	ns.db = db
	for k, v in pairs(DEFAULTS) do
		if db[k] == nil then db[k] = v end
	end
	if type(db.xpAura) ~= "table" then db.xpAura = {} end   -- 认到过的带经验法术（防提示偶尔读空误报）
	if type(db.seen) ~= "table" then db.seen = {} end       -- probe 样本
	return db
end
XP.Init()

function XP.S() return db end
function XP.Enabled() return Bool(db.on) end

---------------------------------------------------------------------------
-- 3. 小工具
---------------------------------------------------------------------------
local function Now()
	return Num(Call(Fn(nil, "GetTime")), 0) or 0
end
XP.Now = Now

local function Locked()
	return Bool(Call(Fn(nil, "InCombatLockdown")))
end
XP.Locked = Locked

local function Level()
	return Num(Call(Fn(nil, "UnitLevel"), "player"), 1) or 1
end

local function MaxLevel()
	return Num(Call(Fn(nil, "GetMaxPlayerLevel")), 60) or 60
end

local function InInstance()
	return Bool(Call(Fn(nil, "IsInInstance")))
end

local function Resting()
	return Bool(Call(Fn(nil, "IsResting")))
end
XP.Level, XP.MaxLevel, XP.InInstance, XP.Resting = Level, MaxLevel, InInstance, Resting

local function Th(k)
	return XP.TH[k] or XP.TH.default
end
XP.Th = Th

local function AlertLevels(k)
	return XP.ALERT[k] or XP.ALERT.default or { 600, 120 }
end
XP.AlertLevels = AlertLevels

local function Title(k)
	return XP.TITLE[k] or tostring(k)
end
XP.Title = Title

local function anyMatch(s, pats)
	if type(s) ~= "string" or type(pats) ~= "table" then return false end
	for _, p in ipairs(pats) do
		if s:find(p) then return true end
	end
	return false
end
XP.AnyMatch = anyMatch

-- 剩几秒：exp 读不到 / 不限时 = nil
local function LeftOf(exp)
	if not exp or exp <= 0 then return nil end
	return mathMax(0, exp - Now())
end
XP.LeftOf = LeftOf

-- 提示里带不带「经验」（简体 / 繁体 / 英文）
local function XpHit(tip)
	if type(tip) ~= "string" then return false end
	if tip:find("经验", 1, true) then return true end
	if tip:find("經驗", 1, true) then return true end
	if tip:lower():find("experience") then return true end
	return false
end
XP.XpHit = XpHit

-- 「经验 +N%」里的 N（读不到返回 nil）
local function PctOf(tip)
	if type(tip) ~= "string" then return nil end
	local s = tip:match("经验(.*)") or tip:match("經驗(.*)") or tip:match("[Ee]xperience(.*)")
	if not s then return nil end
	return tonumber(s:match("([0-9]+)%%")) or tonumber(s:match("^%s*+%s*([0-9]+)"))
end
XP.PctOf = PctOf

local function Fmt(sec)
	if not sec then return "" end
	sec = mathFloor(sec)
	if sec >= 3600 then return sformat("%d:%02d", mathFloor(sec / 3600), mathFloor(sec % 3600 / 60)) end
	if sec >= 60 then return sformat("%d 分钟", mathFloor(sec / 60 + 0.5)) end
	return sformat("%d 秒", sec)
end
XP.Fmt = Fmt

local function Short(sec)
	if not sec then return "" end
	sec = mathMax(0, mathFloor(sec))
	if sec >= 3600 then return sformat("%dh", mathFloor(sec / 3600 + 0.5)) end
	if sec >= 60 then return sformat("%dm", mathFloor(sec / 60 + 0.5)) end
	return sformat("%ds", sec)
end
XP.Short = Short

---------------------------------------------------------------------------
-- 4. 数据源：扫自己的增益（范本第 1 块）
--    C_UnitAuras.GetAuraDataByIndex 优先，回退老 UnitAura
---------------------------------------------------------------------------
local function FieldsOf(a)
	if a == nil then return nil, "none" end
	if IsSecret(a) then return nil, "secret" end
	local name, e1 = Idx(a, "name")
	if e1 then return nil, "secret" end
	local sid, e2 = Idx(a, "spellId")
	if e2 then return nil, "secret" end
	local exp, e3 = Idx(a, "expirationTime")
	if e3 then return nil, "secret" end
	local cnt, e4 = Idx(a, "applications")
	if e4 then return nil, "secret" end
	-- 任一字段本身是密文 = 这一刻这条读不出：宁可当「这次别动」，也不许当成「没了」
	if IsSecret(name) or IsSecret(sid) or IsSecret(exp) or IsSecret(cnt) then return nil, "secret" end
	local icon = Idx(a, "icon")
	return { name = name, sid = sid, exp = exp, cnt = cnt, icon = IsSecret(icon) and nil or icon }, nil
end

-- 老接口回退（本服可能只有 UnitAura）：name, icon, count, dispel, duration, expiration, source, ..., spellId
local function LegacyAuraAt(i)
	local legacy = Fn(nil, "UnitAura")
	if not legacy then return nil, "none" end
	local ok, name, icon, cnt, _, _, exp, _, _, _, sid = pcall(legacy, "player", i, "HELPFUL")
	if not ok then return nil, "secret" end
	if name == nil then return nil, "none" end
	if IsSecret(name) or IsSecret(sid) or IsSecret(exp) then return nil, "secret" end
	local e = {}
	e.name, e.id = Str(name), Num(sid)
	e.left = LeftOf(Num(exp))
	e.stacks = Num(cnt) or 0
	e.icon = IsSecret(icon) and nil or icon
	return e, nil
end

-- 单条增益（1 基索引）：返回 entry, err（err = "secret" 这一刻读不出 / "none" 这条没有 / "none" 没接口）
local function AuraAt(i)
	local getByIndex = Fn("C_UnitAuras", "GetAuraDataByIndex")
	if getByIndex then
		local ok, a = pcall(getByIndex, "player", i, "HELPFUL")
		if not ok then return nil, "secret" end
		if a == nil then return nil, "none" end
		local raw, err = FieldsOf(a)
		if not raw then return nil, err end
		local e = {}
		e.name, e.id = Str(raw.name), Num(raw.sid)
		e.left = LeftOf(Num(raw.exp))
		e.stacks = Num(raw.cnt) or 0
		e.icon = raw.icon
		return e, nil
	end
	return LegacyAuraAt(i)
end

-- 鼠标提示文本（第 3 招兜底用）；读不到返回 nil, true
function XP.Tip(i)
	if type(i) ~= "number" then return nil, true end
	local f = Fn("C_TooltipInfo", "GetUnitAura")
	if not f then return nil, true end
	local ok, d = pcall(f, "player", i, "HELPFUL")
	if not ok or d == nil then return nil, true end
	local lines, el = Idx(d, "lines")
	if el or type(lines) ~= "table" then return nil, true end
	local parts = {}
	local n = Num(Idx(lines, "n")) or #lines
	for k = 1, n do
		local ln = lines[k]
		if ln ~= nil then
			local v = Idx(ln, "leftText")
			parts[#parts + 1] = Str(v) or ""
		end
	end
	local s = tconcat(parts, " ")
	if s == "" then return nil, true end
	return s, nil
end

-- 名字 / ID 已经认出来的类别：不用读鼠标提示（读提示有开销）
local function HardClass(e)
	if not e.id then return nil end
	for _, k in ipairs({ "lockout", "passive", "boost", "fire", "bag" }) do
		if XP.IDS[k][e.id] then return k end
	end
	return nil
end

function XP.Auras()
	local out = {}
	XP.blocked = false
	for i = 1, XP.AURA_MAX do
		local e, err = AuraAt(i)
		if err == "secret" then
			XP.blocked = true
			return out, false
		elseif err == "none" then
			break
		end
		e.i = i
		local hard = HardClass(e)
		local xpish = (e.id and XP.IDS.tent[e.id]) or anyMatch(e.name, XP.NAMES.tent)
			or anyMatch(e.name, XP.NAMES.food) or (e.id and XP.IDS.food[e.id])
		if (not hard) or xpish then
			-- 认不出的看提示里带不带「经验」；帐篷也读提示（有「露营增益」却不给经验的情况）
			local tip, terr = XP.Tip(i)
			e.tip = tip
			e.tipErr = terr
			local key = tostring(e.id or e.name or "")
			local hit = XpHit(tip)
			if hit and (e.id or e.name) then db.xpAura[key] = true end
			e.xp = (hit or db.xpAura[key] == true) and true or false
			e.pct = hit and PctOf(tip) or nil
		end
		out[#out + 1] = e
	end
	return out, true
end

---------------------------------------------------------------------------
-- 5. 认类三招（范本第 2 块）：ID 表 → 名字匹配 → 提示带「经验」兜底
---------------------------------------------------------------------------
function XP.Classify(e)
	if type(e) ~= "table" then return nil end
	if e.id and XP.IDS.lockout[e.id] then return "lockout" end
	if e.id and XP.IDS.passive[e.id] then return "passive" end
	if e.id and XP.IDS.boost[e.id] then return "boost" end
	for _, k in ipairs({ "fire", "bag" }) do
		if (e.id and XP.IDS[k][e.id]) or anyMatch(e.name, XP.NAMES[k]) then return k end
	end
	local byId = e.id and XP.IDS.tent[e.id]
	if byId or anyMatch(e.name, XP.NAMES.tent) then
		-- 按 ID 认的：提示读到了却没写经验就不算；只靠名字的：得写着经验（读不到按之前认出过的算）
		if byId then
			if not (e.tip ~= nil and not e.xp) then return "tent" end
		elseif e.xp then
			return "tent"
		end
	end
	if ((e.id and XP.IDS.food[e.id]) or anyMatch(e.name, XP.NAMES.food)) and e.xp then return "food" end
	if e.xp then return "food" end   -- 提示带「经验」却认不出的：多半是食物 / 其它经验加成
	return nil
end

-- 探针样本：每条增益一行存进存档（实机定 ID 用）
local function Probe(e, k)
	if type(e) ~= "table" then return end
	local line = sformat("%s %s %s %s", tostring(k or "?"), tostring(e.id or 0), tostring(e.name or "?"),
		e.left and (mathFloor(e.left / 60 + 0.5) .. "m") or "-")
	local seen = db.seen
	for _, l in ipairs(seen) do if l == line then return end end
	local key = tostring(k) .. " " .. tostring(e.id or e.name)
	for idx, l in ipairs(seen) do
		if l:match("^[^ ]+ [^ ]+") == key then seen[idx] = line; return end
	end
	if #seen >= 60 then tremove(seen, 1) end
	tinsert(seen, line)
end

---------------------------------------------------------------------------
-- 6. 背包：每次刷新只扫一遍存表复用（范本防坑第 4 条）
---------------------------------------------------------------------------
local bagMap, bagMapT, bagDirty = {}, -1, true
XP.bagScans = 0

function XP.BagDirty()
	bagDirty = true
end

function XP.BagScan()
	local slotsFn = Fn("C_Container", "GetContainerNumSlots", "GetContainerNumSlots")
	local infoFn = Fn("C_Container", "GetContainerItemInfo", "GetContainerItemInfo")
	for k in pairs(bagMap) do bagMap[k] = nil end
	bagDirty, bagMapT = false, Now()
	XP.bagScans = XP.bagScans + 1
	if not (slotsFn and infoFn) then return bagMap end
	local n = Num(rawget(_G, "NUM_BAG_SLOTS")) or 4
	for b = 0, n do
		local cnt = Num(Call(slotsFn, b)) or 0
		for s = 1, cnt do
			local a, b2, c5, c6, c7, c8, link, c9, c10, iid = Call(infoFn, b, s)
			local sid, stack
			if type(a) == "table" and not IsSecret(a) then
				sid, stack = Num(Idx(a, "itemID")), Num(Idx(a, "stackCount"))
			else
				sid, stack = Num(iid), Num(b2)
				if not sid then
					local l = Str(link)
					if l then sid = tonumber(l:match("item:(%d+)")) end
				end
			end
			if sid then bagMap[sid] = (bagMap[sid] or 0) + (stack or 1) end
		end
	end
	return bagMap
end

-- 包里某物品多少个：逐格扫的表 + 新接口 + 老接口取大的（本服只数一种会数少）
function XP.BagCount(id)
	if type(id) ~= "number" then return 0 end
	if bagDirty or bagMapT ~= Now() then XP.BagScan() end
	local best = bagMap[id] or 0
	local f1 = Fn("C_Item", "GetItemCount", "GetItemCount")
	local n1 = Num(Call(f1, id))
	if n1 and n1 > best then best = n1 end
	return best
end

function XP.BagMap()
	if bagDirty or bagMapT ~= Now() then XP.BagScan() end
	return bagMap
end

function XP.ItemName(id)
	if type(id) ~= "number" then return "#" .. tostring(id) end
	local f = Fn("C_Item", "GetItemInfo", "GetItemInfo")
	if f then
		local ok, name = pcall(f, id)
		local n = ok and Str(name) or nil
		if n then return n end
	end
	return "#" .. tostring(id)
end

---------------------------------------------------------------------------
-- 7. 算状态（范本第 3 块）：每项 { key, st, text, how[], left, hi, icon, stacks, pct }
---------------------------------------------------------------------------
local function timed(key, e, label)
	local t = Th(key)
	local warn = (e.left ~= nil) and (e.left <= t.show)
	return {
		key = key,
		st = warn and "warn" or "ok",
		left = e.left,
		hi = (e.left and e.left <= t.hi) or nil,
		icon = e.icon,
		stacks = e.stacks,
		pct = e.pct,
		text = label .. (e.left and (sformat("  剩 %s", Fmt(e.left))) or ""),
	}
end

-- 同类多条取剩最久的那条；boost 可以多条并存
function XP.Group(auras)
	local got, boosts = {}, {}
	for _, e in ipairs(auras or {}) do
		local k = XP.Classify(e)
		e.class = k
		Probe(e, k)
		if k == "boost" then
			boosts[#boosts + 1] = e
		elseif k and k ~= "passive" then
			local g = got[k]
			if not g or (e.left or -1) > (g.left or -1) then got[k] = e end
		end
	end
	got.boosts = boosts
	return got
end

function XP.Check()
	if not XP.Enabled() then return {}, false end
	if Level() >= MaxLevel() then return {}, true end
	local list, complete = XP.Auras()
	if not complete then
		-- 密文期读不出：不重算、不改状态（第 3 个返回值告诉调用方「这次别动」）
		XP.blocked = true
		return nil, false, true
	end
	XP.blocked = false
	local got = XP.Group(list)
	local wild = not InInstance()
	local res = {}

	-- 帐篷经验
	if got.tent then
		tinsert(res, timed("tent", got.tent, "帐篷经验加成中"))
	elseif got.lockout then
		tinsert(res, {
			key = "tent", st = "info", left = got.lockout.left,
			text = "帐篷经验冷却中" .. (got.lockout.left and sformat("  还剩 %s", Fmt(got.lockout.left)) or ""),
			how = { XP.HOW.tent[3] },
		})
	elseif wild then
		local have
		for _, id in ipairs(XP.ITEMS.tents) do
			if XP.BagCount(id) > 0 then have = XP.ItemName(id); break end
		end
		local how = { XP.HOW.tent[1], XP.HOW.tent[2] }
		local text = "没有帐篷经验"
		if have then text = sformat("没有帐篷经验（包里有 %s）", have) end
		tinsert(res, { key = "tent", st = "miss", text = text, how = how })
	end

	-- 营火：坐着才有的地点效果，不在边上 ≠ 缺 → 灰着（info），不算缺几项
	if got.fire then
		tinsert(res, { key = "fire", st = "ok", left = got.fire.left,
			text = "在营火边" .. (got.fire.left and sformat("  剩 %s", Fmt(got.fire.left)) or "") })
	elseif wild then
		local w, f = XP.BagCount(XP.ITEMS.wood), XP.BagCount(XP.ITEMS.flint)
		local how
		if w > 0 and f > 0 then
			how = { "包里有木柴和燧石：在安全的地方生火坐下就有" }
		else
			local need = {}
			if w == 0 then need[#need + 1] = XP.ItemName(XP.ITEMS.wood) end
			if f == 0 then need[#need + 1] = XP.ItemName(XP.ITEMS.flint) end
			how = { "自己生火还缺：" .. tconcat(need, "、") .. "（杂货商有卖）" }
		end
		tinsert(res, { key = "fire", st = "info", text = "不在营火边", how = how })
	end

	-- 睡袋
	local bagN = XP.BagCount(XP.ITEMS.bag)
	if got.bag then
		local s = mathMax(1, got.bag.stacks or 1)
		local r = timed("bag", got.bag, sformat("精神饱满 %d/%d 层", s, XP.BAG_STACKS))
		if s < XP.BAG_STACKS then
			r.st, r.hi = "warn", true
			r.how = { "再躺几分钟叠满 3 层（每满 1 分钟 1 层）" }
		end
		r.stacks = s
		tinsert(res, r)
	elseif bagN > 0 then
		if wild then
			tinsert(res, { key = "bag", st = "miss",
				text = sformat("睡袋可以铺了（包里有 %d 个）", bagN), how = XP.HOW.bagReady })
		end
	elseif Level() >= 14 then
		tinsert(res, { key = "bag", st = "info", text = "还没有睡袋", how = XP.HOW.bagNone })
	end

	-- 经验食物
	if got.food then
		tinsert(res, timed("food", got.food, (got.food.name or "经验食物") .. " 生效中"))
	else
		tinsert(res, { key = "food", st = "miss", text = "没吃经验食物",
			how = { XP.HOW.food[1], XP.HOW.food[2] } })
	end

	-- 经验药剂 / 活动
	local boosts = got.boosts or {}
	if #boosts > 0 then
		local names, minLeft, tips, icon = {}, nil, {}, nil
		for _, a in ipairs(boosts) do
			local b = XP.BOOST[a.id] or { name = a.name or "经验加成", pct = a.pct or 0 }
			names[#names + 1] = tostring(b.name) .. (b.pct and b.pct > 0 and sformat(" +%d%%", b.pct) or "")
			tips[#tips + 1] = tostring(b.name) .. " 生效中"
			if a.left and (not minLeft or a.left < minLeft) then minLeft = a.left end
			icon = icon or a.icon
		end
		local t = Th("boost")
		tinsert(res, {
			key = "boost", st = (minLeft and minLeft <= t.show) and "warn" or "ok",
			left = minLeft, hi = (minLeft and minLeft <= t.hi) or nil,
			text = tconcat(names, "、"), how = tips, icon = icon, pct = nil,
		})
	elseif wild and XP.BagCount(XP.ITEMS.potion) > 0 then
		local n = XP.BagCount(XP.ITEMS.potion)
		tinsert(res, { key = "boost", st = "miss",
			text = sformat("包里有 %s 没喝（%d 瓶）", XP.ItemName(XP.ITEMS.potion), n), how = XP.HOW.boost })
	end

	-- 休息经验
	local ex = Num(Call(Fn(nil, "GetXPExhaustion")))
	local mx = Num(Call(Fn(nil, "UnitXPMax"), "player"))
	if mx and mx > 0 then
		local pct = mathFloor((ex or 0) / mx * 100 + 0.5)
		if pct >= 140 then
			tinsert(res, { key = "rest", st = "warn", pct = pct, left = nil,
				text = sformat("休息经验 %d%%（快满了，最多 150%%）", pct), how = XP.HOW.rest })
		elseif pct > 0 then
			tinsert(res, { key = "rest", st = "ok", pct = pct,
				text = sformat("休息经验 %d%%（最多 150%%）", pct), how = XP.HOW.rest })
		else
			tinsert(res, { key = "rest", st = Resting() and "ok" or "info", pct = 0,
				text = "没有休息经验", how = XP.HOW.rest })
		end
	end

	return res, false
end

-- 合计：生效中的百分比加成（游戏里相加还是相乘核实不了 → 按相加算，两项以上标「约」）
function XP.Total(res)
	local parts, kill, quest = {}, 0, 0
	for _, r in ipairs(res or XP.last or {}) do
		if r.st == "ok" or r.st == "warn" then
			local pct = r.pct
			if r.key == "bag" then pct = mathMax(1, r.stacks or 1) * XP.BAG_PCT end
			if r.key == "food" then pct = pct or XP.FOOD_PCT end
			if r.key == "tent" then pct = nil end
			if pct and pct > 0 then
				tinsert(parts, { name = Title(r.key), pct = pct })
				kill = kill + pct
				if r.key ~= "food" then quest = quest + pct end
			end
		end
	end
	return { parts = parts, kill = kill, quest = quest, approx = #parts >= 2 }
end

function XP.TotalText(res)
	local t = XP.Total(res)
	if #t.parts == 0 then return nil end
	local p = {}
	for _, x in ipairs(t.parts) do p[#p + 1] = x.name .. " " .. x.pct end
	return sformat("经验 %s+%d%%（%s）", t.approx and "约 " or "", mathMax(t.kill, t.quest), tconcat(p, " · "))
end

---------------------------------------------------------------------------
-- 8. 提醒二：到期聊天提醒（剩 10 分 / 2 分 / 掉了 各一次，warned[key] 防重复）
---------------------------------------------------------------------------
local warned, hadBuff, missAt, pending, gone, snooze = {}, {}, {}, {}, {}, {}
XP.warned, XP.hadBuff, XP.missAt, XP.pending, XP.gone, XP.snooze = warned, hadBuff, missAt, pending, gone, snooze

function XP.Pending() return #pending end

local function ErrMsg(msg)
	local f = rawget(_G, "UIErrorsFrame")
	if type(f) == "table" and type(f.AddMessage) == "function" then
		pcall(f.AddMessage, f, msg, 1, 0.82, 0)
	end
end

function XP.Flash(msg)
	if type(msg) ~= "string" or msg == "" then return end
	if not Bool(db.warn) then return end
	if Locked() then
		tinsert(pending, msg)      -- 战斗中不弹：攒着，脱战再报
		return
	end
	ErrMsg(msg)
	ns.Print(msg)
	if Bool(db.sound) then
		local ps = Fn(nil, "PlaySound")
		if ps then pcall(ps, 8959) end
	end
end

function XP.Flush()
	local n = #pending
	while #pending > 0 do
		local m = tremove(pending, 1)
		if m then
			ErrMsg(m)
			ns.Print(m)
		end
	end
	return n
end

function XP.Alerts(res)
	if type(res) ~= "table" then return end
	for _, r in ipairs(res) do
		local k = r.key
		local active = (r.st == "ok" or r.st == "warn")
		if r.st ~= "miss" then missAt[k] = nil end

		if active then
			if r.left then
				hadBuff[k] = true
				local lv = AlertLevels(k)
				for i = #lv, 1, -1 do
					if r.left <= lv[i] and (warned[k] or 0) < i then
						warned[k] = i
						XP.Flash(sformat("whrXP：%s 只剩 %s，记得补", Title(k), Fmt(r.left)))
						break
					end
				end
				if r.left > lv[1] then warned[k] = nil end
			else
				hadBuff[k] = true
			end
		elseif r.st == "miss" and hadBuff[k] then
			-- 「没了」要连着两次都读到缺（且隔够 MISS_CONFIRM 秒）才报：偶尔一次读空不算
			if not missAt[k] then
				missAt[k] = Now()
			elseif Now() - missAt[k] >= XP.MISS_CONFIRM then
				missAt[k], hadBuff[k], warned[k] = nil, nil, nil
				gone[k] = true
				if not XP.QUIET[k] then
					XP.Flash(sformat("whrXP：%s 没了  %s", Title(k), (r.how and r.how[1]) or ""))
				end
			end
		elseif r.st == "miss" then
			missAt[k] = nil
			warned[k] = nil
		else
			hadBuff[k] = nil
			warned[k] = nil
		end
		if r.st == "ok" then
			snooze[k] = nil
			gone[k] = nil
		end
	end
end

---------------------------------------------------------------------------
-- 9. 提醒一：提醒条（平时半透明，快没了浮出 + 金圈闪，缺的红框闪）
---------------------------------------------------------------------------
XP.IDLE_ALPHA = 0.35
local ICON_SZ, GAP = 36, 8
XP.COLOR = {
	ok = { 0.25, 0.9, 0.35 },
	warn = { 1, 0.82, 0.1 },
	miss = { 1, 0.35, 0.3 },
	info = { 0.7, 0.7, 0.7 },
}
local win
XP._win = function() return win end

function XP.Point()
	local p = db.pos
	if type(p) == "table" then return p[1] or "CENTER", Num(p[2]) or 0, Num(p[3]) or 0 end
	return "CENTER", 0, -150
end

function XP.Build()
	local cf = Fn(nil, "CreateFrame")
	if not cf then return nil end
	local f = Call(cf, "Frame", "whrXPBar", rawget(_G, "UIParent"))
	if type(f) ~= "table" then return nil end
	f:SetSize(ICON_SZ, ICON_SZ + 16)
	f:SetFrameStrata("MEDIUM")
	f:SetClampedToScreen(true)
	f:SetMovable(true)
	local a, x, y = XP.Point()
	f:ClearAllPoints()
	f:SetPoint(a, rawget(_G, "UIParent"), a, x, y)
	f.btns = {}
	local acc, tick = 0, 0
	f:SetScript("OnUpdate", function(self, el)
		el = Num(el) or 0
		acc = acc + el
		tick = tick + el
		local pulse = 0.45 + 0.55 * mathAbs(mathSin(acc * 4))
		for _, b in ipairs(self.btns or {}) do
			if b.glow and b:IsShown() and b.glow:IsShown() then b.glow:SetAlpha(pulse) end
		end
		if tick < 1 then return end
		tick = 0
		for _, b in ipairs(self.btns or {}) do
			if b:IsShown() and b.item and b.item.left and b.time then
				b.time:SetText(Short(mathMax(0, (b.item.left or 0) - (Now() - (self.at or Now())))))
			end
		end
	end)
	if f.SetScript then
		f:SetScript("OnDragStart", function() f:StartMoving() end)
		f:SetScript("OnDragStop", function()
			f:StopMovingOrSizing()
			local ok, p1, _, px, py = pcall(f.GetPoint, f)
			if ok then db.pos = { p1 or "CENTER", Num(px) or 0, Num(py) or 0 } end
		end)
	end
	win = f
	return f
end

function XP.Btn(i)
	if not win then win = XP.Build() end
	if not win then return nil end
	if win.btns[i] then return win.btns[i] end
	local cf = Fn(nil, "CreateFrame")
	local b = Call(cf, "Button", nil, win)
	if type(b) ~= "table" then return nil end
	b:SetSize(ICON_SZ, ICON_SZ)
	if b.RegisterForClicks then b:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
	if b.RegisterForDrag then b:RegisterForDrag("LeftButton") end
	b.bg = b:CreateTexture(nil, "BACKGROUND")
	b.bg:SetPoint("TOPLEFT", -2, 2)
	b.bg:SetPoint("BOTTOMRIGHT", 2, -2)
	b.bg:SetColorTexture(0, 0, 0, 0.85)
	b.ic = b:CreateTexture(nil, "ARTWORK")
	b.ic:SetAllPoints()
	b.ic:SetTexCoord(0.07, 0.93, 0.07, 0.93)
	b.glow = b:CreateTexture(nil, "OVERLAY")
	b.glow:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
	if b.glow.SetBlendMode then b.glow:SetBlendMode("ADD") end
	if b.glow.SetVertexColor then b.glow:SetVertexColor(1, 0.82, 0.1) end
	b.glow:SetSize(ICON_SZ * 1.9, ICON_SZ * 1.9)
	b.glow:SetPoint("CENTER")
	b.glow:Hide()
	b.cnt = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	b.cnt:SetPoint("BOTTOMRIGHT", -2, 2)
	b.time = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	b.time:SetPoint("TOP", b, "BOTTOM", 0, -3)
	b:SetScript("OnEnter", function(self)
		local it = self.item
		if not it then return end
		local gt = rawget(_G, "GameTooltip")
		if type(gt) ~= "table" or type(gt.SetOwner) ~= "function" then return end
		gt:SetOwner(self, "ANCHOR_TOP")
		gt:AddLine(Title(it.key), 1, 0.82, 0)
		gt:AddLine(it.text, 1, 1, 1, true)
		for _, h in ipairs(it.how or {}) do gt:AddLine("· " .. tostring(h), 0.8, 0.8, 0.8, true) end
		local tot = XP.TotalText()
		if tot then gt:AddLine(tot, 0.25, 0.9, 0.35, true) end
		gt:AddLine("右键：这次不再弹  ·  Ctrl + 右键：永久关闭提醒条", 0.5, 0.75, 1, true)
		gt:Show()
	end)
	b:SetScript("OnLeave", function()
		local gt = rawget(_G, "GameTooltip")
		if type(gt) == "table" and gt.Hide then gt:Hide() end
	end)
	b:SetScript("OnClick", function(self, mb)
		local it = self.item
		if not it then return end
		local ctrl = Fn(nil, "IsControlKeyDown")
		if mb == "RightButton" and ctrl and Call(ctrl) then
			db.win = false
			ns.Print("提醒条已关闭（聊天提醒照旧）。找回：/whrxp win on")
			XP.Update()
			return
		end
		if mb == "RightButton" then
			snooze[it.key] = true
			XP.Update()
			return
		end
		XP.Summary()
	end)
	win.btns[i] = b
	return b
end

-- 进提醒条的：快没了的（warn）+ 缺的（food / bag / boost，或报过「没了」的）；右键按掉的这次不出
function XP.BarItems(res)
	local out = {}
	if not Bool(db.win) then return out end
	local always = Bool(db.always)
	for _, r in ipairs(res or {}) do
		local ending = (r.st == "warn") and (r.left or r.key == "bag")
		local missing = (r.st == "miss") and (gone[r.key] or r.key == "food" or r.key == "bag" or r.key == "boost")
		if not snooze[r.key] then
			if ending or missing or (always and r.st ~= "info") then
				tinsert(out, r)
			end
		end
		if r.st == "ok" then
			snooze[r.key], gone[r.key] = nil, nil
		elseif r.st ~= "miss" then
			gone[r.key] = nil
		end
	end
	return out
end

function XP.Draw(res)
	local list = XP.BarItems(res)
	if #list == 0 then
		if win then
			for _, b in ipairs(win.btns or {}) do b:Hide() end
			win:Hide()
		end
		XP.bar = {}
		return 0
	end
	if not win then win = XP.Build() end
	if not win then return 0 end
	win.at = Now()
	for i, r in ipairs(list) do
		local b = XP.Btn(i)
		if b then
			b.item = r
			b:ClearAllPoints()
			b:SetPoint("TOPLEFT", win, "TOPLEFT", (i - 1) * (ICON_SZ + GAP), 0)
			b.ic:SetTexture(r.icon or XP.ICON[r.key])
			local dim = (r.st == "miss" or r.st == "info")
			if b.ic.SetDesaturated then b.ic:SetDesaturated(dim) end
			b.cnt:SetText((r.key == "bag" and (r.stacks or 0) > 0) and ((r.stacks or 0) .. "/" .. XP.BAG_STACKS) or "")
			local ending = (r.st == "warn") and (r.left or r.key == "bag")
			local miss = (r.st == "miss") and not snooze[r.key]
			b:SetAlpha((ending or miss) and 1 or XP.IDLE_ALPHA)
			b.glow:SetShown((r.hi or miss) and true or false)
			if b.glow.SetVertexColor then
				if miss then b.glow:SetVertexColor(1, 0.25, 0.2) else b.glow:SetVertexColor(1, 0.82, 0.1) end
			end
			if miss then b.bg:SetColorTexture(1, 0.2, 0.15, 0.95)
			elseif ending then b.bg:SetColorTexture(1, 0.82, 0.1, 0.9)
			else b.bg:SetColorTexture(0, 0, 0, 0.85) end
			local c = ((r.hi and not snooze[r.key]) or miss) and XP.COLOR.miss
				or (r.st == "warn" and XP.COLOR.warn) or (dim and XP.COLOR.info) or { 1, 1, 1 }
			local label = (r.left and Short(r.left)) or (r.pct and (r.pct .. "%"))
				or (r.st == "miss" and (gone[r.key] and "没了" or (r.key == "food" and "没吃" or "缺"))) or ""
			b.time:SetText(label)
			if b.time.SetTextColor then b.time:SetTextColor(c[1], c[2], c[3]) end
			b:Show()
		end
	end
	for i = #list + 1, #(win.btns or {}) do win.btns[i]:Hide() end
	win:SetWidth(#list * (ICON_SZ + GAP) - GAP)
	win:Show()
	XP.bar = list
	return #list
end

---------------------------------------------------------------------------
-- 10. 提醒三：登录 / 升级 / 出副本 汇总一行（自带图标，绝不用对勾叉号字符）
---------------------------------------------------------------------------
XP.MARK = {
	ok = "|TInterface\\RaidFrame\\ReadyCheck-Ready:14|t",
	warn = "|TInterface\\RaidFrame\\ReadyCheck-Waiting:14|t",
	miss = "|TInterface\\RaidFrame\\ReadyCheck-NotReady:14|t",
	info = "|cff999999-|r",
}

function XP.SummaryText()
	local res, done, blocked = XP.Check()
	if blocked then return nil end
	if done then return "经验加成：已满级，不用查" end
	if type(res) ~= "table" then return nil end
	XP.last = res
	local parts = {}
	for _, r in ipairs(res) do
		tinsert(parts, (XP.MARK[r.st] or "") .. " " .. r.text)
	end
	if #parts == 0 then return nil end
	local s = "经验加成：" .. tconcat(parts, "  ")
	local tot = XP.TotalText(res)
	if tot then s = s .. "  |cff40e060" .. tot .. "|r" end
	return s
end

function XP.Summary()
	local s = XP.SummaryText()
	if s then ns.Print(s) end
	return s
end

---------------------------------------------------------------------------
-- 11. 刷新（战斗中不查不画：范本防坑第 1 条）
---------------------------------------------------------------------------
function XP.Update()
	if not XP.Enabled() then
		if win then win:Hide() end
		return nil
	end
	-- 战斗中一个 buff 都不读：画面保持进战斗前的样子，提醒攒在 pending
	if Locked() then return nil end
	local ok, res, done, secret = pcall(XP.Check)
	if not ok then
		XP.err = tostring(res)
		return nil
	end
	if secret then return nil end       -- 密文期读不出：保持原样，不重画不误报
	XP.err = nil
	if done then
		if win then win:Hide() end
		XP.last = {}
		return XP.last
	end
	XP.last = res
	XP.Alerts(res)
	XP.Draw(res)
	return res
end

---------------------------------------------------------------------------
-- 12. 探针：把当前识别到的所有增益 + 分类结果打出来（实机定位 ID 神器）
---------------------------------------------------------------------------
function XP.Probe()
	local list, complete = XP.Auras()
	ns.Print("whrXP 探针（身上增益分类结果）：")
	if not complete then
		ns.Print("  这一刻读不出（密文期），过一会儿或脱战再试")
		return
	end
	if #list == 0 then ns.Print("  身上没有可读的增益") end
	for _, e in ipairs(list) do
		local k = XP.Classify(e)
		ns.Print(sformat("  %-10s id=%-9s %-22s %-8s%s", tostring(k or "未认出"),
			tostring(e.id or 0), tostring(e.name or "?"),
			e.left and ("剩" .. Short(e.left)) or "不限时",
			(e.stacks or 0) > 1 and (tostring(e.stacks) .. " 层") or ""))
	end
	local mem = {}
	for k in pairs(db.xpAura) do mem[#mem + 1] = k end
	tsort(mem)
	ns.Print("  记过的带经验法术：" .. (mem[1] and tconcat(mem, " ") or "（还没有）"))
end

---------------------------------------------------------------------------
-- 13. 移动 / 重置位置
---------------------------------------------------------------------------
function XP.SetMoving(on)
	XP.moving = on and true or false
	if not win then win = XP.Build() end
	if win then
		local a, x, y = XP.Point()
		win:ClearAllPoints()
		win:SetPoint(a, rawget(_G, "UIParent"), a, x, y)
		if XP.moving then win:Show() end
	end
	if on ~= false then db.win = true end
	if XP.last and XP.moving then XP.Draw(XP.last) end
	ns.Print(XP.moving and "提醒条已摆出来：按住图标拖到想要的位置，再打一次 /whrxp move 锁定" or "提醒条位置已锁定")
end

function XP.ResetPos()
	db.pos = nil
	if win then
		win:ClearAllPoints()
		win:SetPoint("CENTER", rawget(_G, "UIParent"), "CENTER", 0, -150)
	end
	ns.Print("提醒条位置已恢复默认（屏幕中间偏下）")
end

---------------------------------------------------------------------------
-- 14. 事件驱动 + 兜底轮询（范本第 6 块）
---------------------------------------------------------------------------
local lastAura, wasInst, queued = -(XP.UNIT_THROTTLE + 1), nil, nil   -- lastAura 初值给负数：刚登录的第一条 UNIT_AURA 不该被节流吞掉
XP.seen = {}

local function QueueSummary(delay)
	if queued then return end
	queued = true
	local function go()
		queued = nil
		XP.Summary()
	end
	local after = Fn("C_Timer", "After")
	if after then pcall(after, delay or XP.SUMMARY_DELAY, go) else go() end
end
XP.QueueSummary = QueueSummary

function XP.OnEvent(_, event, arg1)
	XP.seen[#XP.seen + 1] = tostring(event) .. ":" .. tostring(arg1 or "")
	if event == "ADDON_LOADED" then
		if arg1 == ADDON then
			QueueSummary(2)
		end
		return
	end
	if event == "BAG_UPDATE_DELAYED" then
		XP.BagDirty()
	elseif event == "UNIT_AURA" then
		-- 只认玩家自己 + 1 秒节流（RegisterEvent 不按 unit 注册，免得本插件被打 aura 审计标记）
		if arg1 ~= "player" then return end
		if Now() - lastAura < XP.UNIT_THROTTLE then return end
		lastAura = Now()
	elseif event == "PLAYER_REGEN_ENABLED" then
		XP.Flush()
		QueueSummary(1)
	elseif event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_LEVEL_UP" or event == "ZONE_CHANGED_NEW_AREA" then
		local inst = InInstance()
		local leftInst = (wasInst == true) and (not inst)
		wasInst = inst
		if event ~= "ZONE_CHANGED_NEW_AREA" or leftInst then QueueSummary() end
	end
	XP.Update()
end

function XP.Boot()
	if XP.frame then return XP.frame end
	local cf = Fn(nil, "CreateFrame")
	if not cf then return nil end
	local ev = Call(cf, "Frame", "whrXPFrame")
	if type(ev) ~= "table" then return nil end
	ev:SetScript("OnEvent", XP.OnEvent)
	for _, e in ipairs({
		"ADDON_LOADED", "PLAYER_ENTERING_WORLD", "PLAYER_LEVEL_UP", "PLAYER_REGEN_ENABLED",
		"BAG_UPDATE_DELAYED", "PLAYER_UPDATE_RESTING", "ZONE_CHANGED_NEW_AREA", "UNIT_AURA",
	}) do
		local valid = true
		local ie = Fn("C_EventUtils", "IsEventValid")
		if ie then valid = Bool(Call(ie, e)) end
		if valid then pcall(ev.RegisterEvent, ev, e) end
	end
	XP.frame = ev
	return ev
end

function XP.BootTimer()
	local nt = Fn("C_Timer", "NewTicker")
	if not nt then return nil end
	XP.ticker = Call(nt, 5, function() XP.Update() end)
	return XP.ticker
end

---------------------------------------------------------------------------
-- 15. 输出 + 斜杠命令
---------------------------------------------------------------------------
function ns.Print(...)
	local parts = {}
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v == nil then parts[i] = "nil"
		elseif IsSecret(v) then parts[i] = "?"
		else parts[i] = tostring(v) end
	end
	local line = ns.title .. " " .. tconcat(parts, " ")
	local p = rawget(_G, "print")
	if type(p) == "function" then pcall(p, line) end
	local cf = rawget(_G, "DEFAULT_CHAT_FRAME")
	if type(cf) == "table" and type(cf.AddMessage) == "function" then
		pcall(cf.AddMessage, cf, line)
	end
end

function XP.Help()
	ns.Print("用法：/whrxp 查汇总 | on | off | check | move | reset | probe | always | win on|off | warn on|off | sound on|off | th <类> <秒>")
	ns.Print("  check = 立刻查一遍并把详情打到聊天框；probe = 打身上每条增益的分类结果（定法术 ID 用）")
end

function XP.SetTh(k, show)
	local t = XP.TH[k]
	if not t or not show or show <= 0 then return false end
	t.show = show
	t.hi = mathMax(30, mathFloor(show / 2))
	return true
end

function XP.Cmd(input)
	local rest = sgsub(tostring(input or ""), "^%s+", "")
	local low = rest:lower()
	local op, a1, a2 = low:match("^(%S+)%s+(%S+)%s+(%S+)$")
	if not op then
		op, a1 = low:match("^(%S+)%s+(%S+)$")
	end
	if not op then op = low end

	if op == "" or op == "help" or op == "?" then
		XP.Help()
	elseif op == "on" then
		db.on = true
		ns.Print("经验加成检查：已开")
		XP.Update()
	elseif op == "off" then
		db.on = false
		if win then win:Hide() end
		ns.Print("经验加成检查：已关（/whrxp on 打开）")
	elseif op == "check" or op == "sum" then
		XP.Summary()
	elseif op == "move" then
		XP.SetMoving(not XP.moving)
	elseif op == "reset" then
		XP.ResetPos()
	elseif op == "probe" then
		XP.Probe()
	elseif op == "always" then
		db.always = not Bool(db.always)
		ns.Print("一直半透明显示：" .. (Bool(db.always) and "开" or "关"))
		XP.Update()
	elseif op == "win" then
		db.win = (a1 ~= "off")
		ns.Print("提醒条：" .. (Bool(db.win) and "开" or "关"))
		XP.Update()
	elseif op == "warn" then
		db.warn = (a1 ~= "off")
		ns.Print("聊天到期提醒：" .. (Bool(db.warn) and "开" or "关"))
	elseif op == "sound" then
		db.sound = (a1 ~= "off")
		ns.Print("提示音：" .. (Bool(db.sound) and "开" or "关"))
	elseif op == "th" then
		local show = tonumber(a2)
		if a1 and show and XP.SetTh(a1, show) then
			ns.Print(sformat("%s 阈值：剩 %d 秒浮出，剩 %d 秒高亮", a1, XP.TH[a1].show, XP.TH[a1].hi))
		else
			ns.Print("改阈值要写：/whrxp th <default|tent|bag|food|boost> <秒>")
		end
	else
		ns.Print("不认识这条命令，输入 /whrxp 看用法")
	end
end

---------------------------------------------------------------------------
-- 16. 加载
---------------------------------------------------------------------------
XP.Boot()
XP.BootTimer()

if type(rawget(_G, "SlashCmdList")) == "table" then
	rawset(_G, "SLASH_WHRXP1", "/whrxp")
	rawset(_G, "SLASH_WHRXP2", "/wxp")
	rawset(_G, "SLASH_WHRXP3", "/经验")
	SlashCmdList.WHRXP = function(input) XP.Cmd(input) end
end

return ns
