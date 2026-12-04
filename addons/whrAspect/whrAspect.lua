-- whrAspect : 猎人守护(Aspect)缺失 / 将到期提醒（自研独立插件，面向魔兽无限服客户端）
--
-- 为什么必须三态：无限服（Midnight 12.x 规则）战斗中会把这些守护光环遮蔽成密文。
--   读不到 != 没有守护。判定只有三种结果：确认有 / 确认无 / 不知道。
--   只有“确认无”才允许说“没有守护”，“不知道”一律静默 —— Deadeye 的误报就出在这里。
--
-- 铁律（本会话已实证，勿改）：
--   1) 全局 GetSpellInfo 已被无限服移除；取法术名只 pcall 包 C_Spell.*
--   2) 任何可能返密文的 API 一律 pcall + 密文守卫（见 IsSecret / Readable / Field）
--   3) 战斗锁定期只改文字，不改 protected 属性（图标 / 锚点 / 显隐）
--   4) aura 事件只用 RegisterEvent + 自己过滤 arg1 == "player"；
--      RegisterUnitEvent 会打成“受审计 aura 访问者”，密文期自己污染自己
--   5) 密文值不比较、不分支、不当表键
--
-- 不依赖 !Pig / Ace / LibStub / Deadeye。

local ADDON, ns = ...
if type(ns) ~= "table" then ns = {} end
ns.ADDON = ADDON
ns.title = "|cffffd100whrAspect|r"
ns.version = "1.1.0"

local sformat = string.format
local tconcat = table.concat
local tinsert = table.insert
local type = type
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local select = select
local tostring = tostring
local tonumber = tonumber
local mathMax, mathMin, mathFloor = math.max, math.min, math.floor
local unpack = table.unpack or unpack
local pack = table.pack or function(...) return { n = select("#", ...), ... } end

---------------------------------------------------------------------------
-- 0. 密文安全层
---------------------------------------------------------------------------
local checkValue, checkTable = issecretvalue, issecrettable

-- 是不是密文值。先问引擎，再用“能不能参与比较”的行为探针兜底
-- （无限服的 issecretvalue 有假阴性；真密的值连跟 nil 比较都会抛错）
local function IsSecret(value)
	if checkValue then
		local ok, secret = pcall(checkValue, value)
		if ok and secret then return true end
	end
	if checkTable then
		local ok, secret = pcall(checkTable, value)
		if ok and secret then return true end
	end
	local ok = pcall(function() return value == nil end)
	return not ok
end

-- 先判密文再判 nil：跟密文比 nil 本身就是不安全动作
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
	local ok, boxed = pcall(function(...) local r = pack(fn(...)) return r end, ...)
	if not ok or type(boxed) ~= "table" then return nil end
	return unpack(boxed, 1, boxed.n)
end

-- 读表字段：表本身或字段是密文都算读不到
local function Field(tbl, key)
	if IsSecret(tbl) or type(tbl) ~= "table" then return nil end
	local ok, v = pcall(function() return tbl[key] end)
	if not ok then return nil end
	return Readable(v)
end

-- 每次用时现取（本服 C_* 命名空间在加载时可能还没填满，快照会永久禁用功能）
local function Global(name, sub, meth)
	local a = _G[name]
	if sub then a = (type(a) == "table") and a[sub] or nil end
	if meth then a = (type(a) == "table") and a[meth] or nil end
	if type(a) == "function" then return a end
	return nil
end

ns.IsSecret, ns.Readable, ns.Num, ns.Str, ns.Bool = IsSecret, Readable, Num, Str, Bool
ns.Call, ns.Field, ns.Global = Call, Field, Global

local function GetTimeSafe()
	return Num(Call(Global("GetTime")), 0)
end
ns.GetTimeSafe = GetTimeSafe

---------------------------------------------------------------------------
-- 1. 战斗锁定：问不出来就当在战斗中（宁可少报，绝不误报）
---------------------------------------------------------------------------
local function Locked()
	local fn = Global("InCombatLockdown")
	if not fn then return true end
	local ok, v = pcall(fn)
	if not ok then return true end
	v = Readable(v)
	if v == nil then return true end
	return v and true or false
end
ns.Locked = Locked

---------------------------------------------------------------------------
-- 2. 守护表（rank 1 的 spellID；本服按名字找光环，任何等级都算同一条）
---------------------------------------------------------------------------
local BUFF_FILTER = "HELPFUL|PLAYER"
local CAST_WINDOW = 1.5   -- 自己施放后多久内还认不出光环 = 跟丢了（当不知道）

local ASPECTS = {
	{ id = 13165, key = "hawk" },                  -- Aspect of the Hawk
	{ id = 13163, key = "monkey" },                -- Aspect of the Monkey
	{ id = 5118,  key = "cheetah", dazes = true }, -- Cheetah：被近战打会眩晕
	{ id = 13159, key = "pack",    dazes = true }, -- Pack：同上
	{ id = 13161, key = "beast" },                 -- Aspect of the Beast
	{ id = 20043, key = "wild" },                  -- Aspect of the Wild
}
ns.ASPECTS = ASPECTS

local ST_HAS, ST_NONE, ST_UNKNOWN = "has", "none", "unknown"
ns.ST = { has = ST_HAS, none = ST_NONE, unknown = ST_UNKNOWN }

-- 取法术名：只用 C_Spell.*；取不到就记 false，之后不再白试
local function NameOf(entry)
	if entry.name ~= nil then return entry.name or nil end
	local nm = Str(Call(Global("C_Spell", "GetSpellName"), entry.id))
	if nm then
		entry.name = nm
		return nm
	end
	local info = Call(Global("C_Spell", "GetSpellInfo"), entry.id)
	if type(info) == "table" then
		nm = Str(Field(info, "name"))
		if nm then
			entry.name = nm
			return nm
		end
	end
	entry.name = false
	return nil
end
ns.NameOf = NameOf

-- 守护在经典旧世是**分等级**的：同一个守护的 rank1 / rank2 / rank3 是不同 spellID。
-- 只比 rank1 的 ID 会把“学了高级守护”误判成“没守护”（Deadeye 在肖哥机上的误报就是这个类型）。
-- 解法：比**去掉等级后缀的基础名**，就不依赖任何等级表。
local RANK_PATTERNS = {
	"（等级% *%d+）$", "（等级 *%d+）$", "%(Rank *%d+%)$", "%(等级 *%d+%)$",
	"%s*%-%s*Rank%s*%d+$", "%s*%-%s*等级%s*%d+$",
}
local function StripRank(s)
	local out = Str(s)
	if not out then return nil end
	for _, p in ipairs(RANK_PATTERNS) do
		local cut = out:match(p)
		if cut then out = out:sub(1, #out - #cut) end
	end
	out = out:gsub("%s+$", "")
	if out == "" then return nil end
	return out
end

-- spellID → 基础名（带缓存；名字取不到时记 false 不再重试，但**绝不拿 false 当“不匹配”**）
local baseCache = {}
local function BaseNameOfID(spellID)
	local id = Num(spellID)
	if not id then return nil end
	local hit = baseCache[id]
	if hit ~= nil then return hit or nil end
	local nm = Str(Call(Global("C_Spell", "GetSpellName"), id))
	if not nm then
		local info = Call(Global("C_Spell", "GetSpellInfo"), id)
		if type(info) == "table" then nm = Str(Field(info, "name")) end
	end
	local base = StripRank(nm)
	baseCache[id] = base or false
	return base
end
ns.StripRank, ns.BaseNameOfID = StripRank, BaseNameOfID

-- 守护条目的基础名（缓存）；取不到 = nil → 该条目只能靠 ID 精确匹配
local function BaseOf(entry)
	if entry.base ~= nil then return entry.base or nil end
	entry.base = BaseNameOfID(entry.id) or false
	return entry.base or nil
end

-- 同一条守护的任意等级 ID 都算（ID 精确 或 基础名相同）
local function SameAspect(entry, spellID)
	local id = Num(spellID)
	if not id then return false end
	if entry.id == id then return true end
	local b, eb = BaseNameOfID(id), BaseOf(entry)
	if b and eb and b == eb then return true end
	return false
end
ns.SameAspect = SameAspect

local function EntryBySpell(spellID)
	if not spellID then return nil end
	for _, e in ipairs(ASPECTS) do
		if e.id == spellID then return e end
	end
	-- 再按基础名认一次：高级守护的 spellID 不在表里也能对上
	for _, e in ipairs(ASPECTS) do
		if SameAspect(e, spellID) then return e end
	end
	return nil
end

---------------------------------------------------------------------------
-- 3. 这条 aura 此刻对不对插件公开（误报根因所在）
---------------------------------------------------------------------------
-- "public" = 可以正常读；"secret" = 被遮蔽（读不到，不代表没有）；
-- "unknown" = 连问都问不出来，跟 secret 一样只能当不知道
local function Visibility(entry)
	if not Locked() then return "public" end
	local api = Global("C_Secrets", nil, "ShouldSpellAuraBeSecret")
	if not api then return "unknown" end
	local v = Readable(Call(api, entry.id))
	if v == nil then return "unknown" end
	if v == false then return "public" end
	if v == true then return "secret" end
	return "unknown"
end
ns.Visibility = Visibility

---------------------------------------------------------------------------
-- 4. 直接读光环
---------------------------------------------------------------------------
local function Classify(data)
	if IsSecret(data) then return "secret" end
	if data == nil then return "none" end
	if type(data) ~= "table" then return "weird" end
	return "found", data
end

-- 按名字查（Deadeye 在本服验证过的通路）
local function ReadByName(entry)
	local name = NameOf(entry)
	if not name then return "noname" end
	local api = Global("C_UnitAuras", nil, "GetAuraDataBySpellName")
	if not api then return "noapi" end
	local ok, data = pcall(api, "player", name, "HELPFUL")
	if not ok then return "err" end
	return Classify(data)
end

-- 按序号扫自己的增益：不依赖法术名；spellID 对得上就算找到
local function ReadByIndex(entry)
	local api = Global("C_UnitAuras", nil, "GetAuraDataByIndex")
	if not api then return "noapi" end
	local blocked = false
	for i = 1, 40 do
		local ok, data = pcall(api, "player", i, BUFF_FILTER)
		if not ok then return "err" end
		if IsSecret(data) then
			blocked = true                      -- 这条是密文：不能当成“没有”
		elseif data == nil then
			if blocked then return "blocked" end
			return "none"
		elseif type(data) == "table" then
			local sid = Num(Field(data, "spellId"))
			if sid == nil then
				blocked = true                  -- 身份读不到 = 不知道，不能断定没有
			elseif SameAspect(entry, sid) then
				-- 用 SameAspect 而不是 sid == entry.id：学了高级守护也算“有”
				return "found", data
			end
		end
	end
	return "blocked"
end

-- 综合两条通路。返回 "has" data / "none" / "blocked" why
local function DirectRead(entry)
	local how, data = ReadByName(entry)
	if how == "found" then return "has", data end
	if how == "none" then
		-- 名字问到了却查不到：再扫一遍序号，防“名字对不上”造成假“没有”
		local h2, d2 = ReadByIndex(entry)
		if h2 == "found" then return "has", d2 end
		if h2 == "none" then return "none" end
		return "blocked", tostring(h2)
	end
	if how == "noname" or how == "noapi" then
		local h2, d2 = ReadByIndex(entry)
		if h2 == "found" then return "has", d2 end
		if h2 == "none" then return "none" end
		return "blocked", tostring(h2)
	end
	return "blocked", how
end

---------------------------------------------------------------------------
-- 5. 状态表（S）：三态判定的唯一真相源
---------------------------------------------------------------------------
local S = {
	status = ST_UNKNOWN,
	prev = ST_UNKNOWN,      -- 上一次扫描的状态（认“刚刚还在、现在没了”）
	prevEntry = nil,
	entry = nil,            -- 确认有时是哪条守护
	remaining = nil,        -- 剩余秒数（读得到才有）
	source = "boot",        -- direct / instance / cast / carry / gone / blind
	why = nil,              -- 诊断：blind 的原因
	auraID = nil,           -- 正在跟踪的 auraInstanceID
	baseline = nil,         -- 自己施法那一刻的 buff 集合
	baselineUntil = 0,
	track = nil,            -- 刚施放的守护（窗口内按“确认有”处理）
	trackUntil = 0,
	unconfirmed = nil,      -- 施放过但没认出光环 = 跟丢了，这期间不许说“没有”
	unconfirmedWhy = nil,   -- 跟丢的具体原因（诊断用）
	castAt = nil,           -- 自己施放当前守护的时刻
	lastClean = nil,        -- 上一次“全明文 + 确认无”的时刻
	cleanEpoch = nil,       -- 那次确认无时的光环变更序号
	goneEpoch = nil,        -- 那次“亲眼看它消失”的时刻对应的变更序号
	epoch = 0,              -- 光环变更序号（每次 UNIT_AURA / 施法 +1）
	seenAspect = false,     -- 这个号确实挂上过守护（没学过的号不该被喊）
	idsWork = false,        -- 战斗中亲眼在明文列表里见过跟踪的那个 ID
	lastKnown = nil,        -- 最后一次确认有的那条守护
	combatID = 0,           -- 第几场战斗（提醒去重用）
}
ns.S = S

---------------------------------------------------------------------------
-- 存档
---------------------------------------------------------------------------
if type(_G.whrAspectDB) ~= "table" then _G.whrAspectDB = {} end
local db = _G.whrAspectDB
ns.db = db

-- 位置优先按角色存（本服常见做法），没有就退回账号存档
local function PosDB()
	if type(_G.whrAspectCharDB) == "table" then return _G.whrAspectCharDB end
	return db
end
ns.PosDB = PosDB

local DEFAULTS = {
	enabled = true,
	pullAlert = true,        -- ①进战斗瞬间确认没有守护
	dazeAlert = true,        -- 豹群 / 疾奔：近战被打会眩晕
	expireAlert = true,      -- ②守护将到期
	threshold = 10,          -- 剩多少秒算将到期
	sound = "RAID_WARNING",  -- off = 不出声
	carry = 6,               -- 进战斗前多少秒内的“明文确认无”允许带进战斗
	showUnknown = false,     -- “不知道”时屏幕上写不写提示
	estimate = true,         -- 密文期用自己施法时刻 + 纸面时长估算剩余
}

function ns.ApplyDefaults()
	for k, v in pairs(DEFAULTS) do
		if Readable(db[k]) == nil then db[k] = v end
	end
	db.threshold = mathMax(1, mathMin(120, Num(db.threshold, DEFAULTS.threshold)))
	db.carry = mathMax(0, mathMin(30, Num(db.carry, DEFAULTS.carry)))
end
ns.ApplyDefaults()

---------------------------------------------------------------------------
-- 6. 光环实例 ID（密文期仍是明文数字，这是战斗中唯一能证明“真没了”的线索）
---------------------------------------------------------------------------
local function InstanceSet()
	local api = Global("C_UnitAuras", nil, "GetUnitAuraInstanceIDs")
	if not api then return nil end
	local ids = Readable(Call(api, "player", BUFF_FILTER))
	if type(ids) ~= "table" then return nil end
	local set, n = {}, 0
	for _, raw in ipairs(ids) do
		local id = Num(Readable(raw))
		if id then
			set[id] = true
			n = n + 1
		end
	end
	return set, n
end
ns.InstanceSet = InstanceSet

-- 纸面时长（战斗中时间字段被遮蔽时用来估剩余；关掉估算就不碰）
local function StaticDuration(entry)
	if not db.estimate or not entry then return nil end
	if entry.static ~= nil then return entry.static or nil end
	local dur
	local info = Call(Global("C_Spell", "GetSpellDurationInfo"), entry.id)
	if type(info) == "table" then
		dur = Num(Field(info, "duration"))
	end
	if not dur then
		dur = Num(Call(Global("C_Spell", "GetSpellDuration"), entry.id))
	end
	if dur and dur > 0 then
		entry.static = dur
		return dur
	end
	entry.static = false
	return nil
end
ns.StaticDuration = StaticDuration

-- 剩余秒数：读得到就算，读不到返回 nil（到期提醒随之自动停，绝不瞎猜）
local function RemainingOf(data)
	if type(data) ~= "table" then return nil end
	local now = GetTimeSafe()
	local exp = Num(Field(data, "expirationTime"))
	if exp then return mathMax(0, exp - now) end
	local dur = Num(Field(data, "duration"))
	local app = Num(Field(data, "applicationTime"))
	if dur and app then return mathMax(0, (app + dur) - now) end
	return nil
end

-- 用自己施法的时刻 + 纸面时长估剩余（只在明文时间读不到时兜底）
local function Estimated(entry)
	local dur = StaticDuration(entry)
	if dur and S.castAt then return mathMax(0, (S.castAt + dur) - GetTimeSafe()) end
	return nil
end

---------------------------------------------------------------------------
-- 7. 三态判定
---------------------------------------------------------------------------
-- 认出自己刚施放的那条守护（明文列表里唯一新增的 ID），并回答“它还在不在”
-- 返回 alive(true/false/nil), appeared(有没有新增的不认识的光环)
local function FollowCast()
	local set = InstanceSet()
	if not set then return nil, false end
	if S.baseline then
		if GetTimeSafe() > S.baselineUntil then
			S.baseline = nil
		else
			local newID
			for id in pairs(set) do
				if not S.baseline[id] then
					newID = (newID == nil) and id or false
				end
			end
			if newID then
				S.auraID, S.baseline, S.unconfirmed = newID, nil, nil
			end
		end
	end
	local appeared = false
	if S.prevSet then
		for id in pairs(set) do
			if not S.prevSet[id] then appeared = true end
		end
	end
	S.prevSet = set
	if S.auraID and set[S.auraID] and Locked() then
		S.idsWork = true
	end
	if not S.auraID then return nil, appeared end
	return set[S.auraID] and true or false, appeared
end

-- 重算当前守护状态，结果写进 S 并返回 status
function ns.Scan()
	local now = GetTimeSafe()
	S.prev, S.prevEntry = S.status, S.entry or S.prevEntry
	local found, foundData, blocked, why = nil, nil, 0, nil

	for _, entry in ipairs(ASPECTS) do
		local vis = Visibility(entry)
		if vis == "secret" then
			blocked = blocked + 1
			why = "secret"
		elseif vis ~= "public" then
			blocked = blocked + 1
			why = why or "nosecretsapi"
		else
			local how, data = DirectRead(entry)
			if how == "has" then
				found, foundData = entry, data
				break
			elseif how ~= "none" then
				blocked = blocked + 1
				why = why or tostring(data)
			end
		end
	end

	local alive, appeared = FollowCast()

	-- 已经证明“盯过的那条守护消失了”：只要这期间没有新的光环变动，结论就一直成立
	if S.goneEpoch and S.goneEpoch == S.epoch and not appeared and not found then
		S.status, S.entry, S.remaining = ST_NONE, nil, nil
		S.source, S.why = "gone", nil
		return S.status
	end

	if found then
		-- 明文读到 = 确认有；顺手记下 instanceID，进战斗后靠它跟进
		S.status, S.entry, S.track = ST_HAS, found, nil
		S.unconfirmed = nil
		local id = Num(Field(foundData, "auraInstanceID"))
		if id and (not S.prevSet or S.prevSet[id]) then S.auraID = id end
		S.remaining = RemainingOf(foundData)
		if not S.remaining then S.remaining = Estimated(found) end
		S.source, S.why, S.lastClean, S.cleanEpoch = "direct", nil, nil, nil
		S.goneEpoch = nil
		S.seenAspect, S.lastKnown = true, found
		return S.status
	end

	if alive == true then
		-- 一直盯着的那个 aura 还在明文列表里 = 确认有（细节是密文也无所谓）
		S.status, S.entry, S.track = ST_HAS, S.track or S.lastKnown, nil
		S.goneEpoch = nil
		S.remaining = Estimated(S.entry)
		S.source, S.why, S.lastClean, S.cleanEpoch = "instance", nil, nil, nil
		S.seenAspect = true
		return S.status
	end

	if S.track and now < S.trackUntil then
		-- 守护刚按下：自己的施法成功就是证据，按确认有处理（剩余时间估得到才估）
		S.status, S.entry = ST_HAS, S.track
		S.remaining = Estimated(S.track)
		S.source, S.why = "cast", nil
		return S.status
	end
	if S.track then
		-- 窗口过了还没认出光环 = 跟丢，这期间没有资格说“没有守护”
		S.track, S.unconfirmed, S.unconfirmedWhy = nil, true, "castnotconfirmed"
	end

	if alive == false then
		if appeared or S.unconfirmed then
			S.unconfirmedWhy = S.unconfirmedWhy or "lost"
			-- 旧 ID 没了，同时冒出读不懂的新光环：这是跟丢，不是掉了
			S.auraID, S.unconfirmed = nil, true   -- 见 unconfirmedWhy
			S.status, S.entry, S.remaining = ST_UNKNOWN, nil, nil
			S.source, S.why = "blind", "lost"
			return S.status
		end
		-- 盯过的那个 ID 从明文列表里消失，而且这期间没有来路不明的新光环
		S.status, S.entry, S.remaining = ST_NONE, nil, nil
		S.source, S.why = "gone", nil
		S.auraID, S.goneEpoch = nil, S.epoch
		return S.status
	end

	if blocked > 0 then
		if S.unconfirmed then
			S.status, S.entry, S.remaining = ST_UNKNOWN, nil, nil
			S.source, S.why = "blind", S.unconfirmedWhy or "castnotconfirmed"
		elseif appeared then
			-- 有新增光环但不认识：不知道，绝不能报没守护
			S.status, S.entry, S.remaining = ST_UNKNOWN, nil, nil
			S.source, S.why = "blind", "unknownaura"
		elseif S.lastClean and (now - S.lastClean) <= db.carry and S.cleanEpoch == S.epoch then
			-- 读不到，但进战斗前刚刚全明文确认过没有，这期间光环也没变动
			S.status, S.entry, S.remaining = ST_NONE, nil, nil
			S.source, S.why = "carry", why
		else
			S.status, S.entry, S.remaining = ST_UNKNOWN, nil, nil
			S.source, S.why = "blind", why
		end
		return S.status
	end

	-- 全部可读且都没有 = 确认无（这时候 unconfirmed 也该一笔勾销）
	S.status, S.entry, S.remaining = ST_NONE, nil, nil
	S.source, S.why = "direct", nil
	S.auraID, S.baseline, S.unconfirmed = nil, nil, nil
	S.lastClean, S.cleanEpoch = now, S.epoch
	return S.status
end

function ns.Status()
	return S.status, S.entry, S.remaining, S.source, S.why
end

local function FormatSecs(sec)
	if not sec then return "" end
	sec = mathFloor(sec + 0.5)
	if sec >= 60 then
		return sformat("%d分%02d秒", mathFloor(sec / 60), sec % 60)
	end
	return sformat("%d秒", sec)
end

ns.FormatSecs = FormatSecs

function ns.Describe()
	if S.status == ST_HAS then
		return sformat("确认有: %s 剩%s (%s)", (S.entry and NameOf(S.entry)) or "?",
			S.remaining and FormatSecs(S.remaining) or "?", tostring(S.source))
	elseif S.status == ST_NONE then
		return sformat("确认无 (%s)", tostring(S.source))
	end
	return sformat("不知道 -> 静默 (%s/%s)", tostring(S.source), tostring(S.why))
end

-- 没学过守护的号（刚建的猎人 / 别的职业）不该被喊“你没守护”
function ns.KnowsAnAspect()
	if S.seenAspect then return true end
	local known = Global("C_SpellBook", nil, "IsSpellKnown")
	if known then
		for _, entry in ipairs(ASPECTS) do
			if Bool(Call(known, entry.id)) then return true end
		end
		return false
	end
	-- 本服连 C_SpellBook 都没有：退到职业判定，宁可漏报也不误报
	local fn = Global("UnitClass")
	if fn then
		local ok, _, cls = pcall(fn, "player")
		if ok and Str(cls) == "HUNTER" then return true end
	end
	return false
end

function ns.Forget()
	S.status, S.prev, S.prevEntry = ST_UNKNOWN, ST_UNKNOWN, nil
	S.entry, S.remaining, S.source, S.why = nil, nil, "boot", nil
	S.auraID, S.baseline, S.baselineUntil = nil, nil, 0
	S.track, S.trackUntil, S.castAt = nil, 0, nil
	S.unconfirmed, S.unconfirmedWhy = nil, nil
	S.lastClean, S.cleanEpoch, S.goneEpoch, S.epoch = nil, nil, nil, S.epoch or 0
	S.seenAspect, S.idsWork, S.lastKnown, S.prevSet = false, false, nil, nil
end

---------------------------------------------------------------------------
-- 8. 报警（按“事件身份”去重：同一件事只响一次；不同事隔 2 秒兜底防风暴）
---------------------------------------------------------------------------
local stats = { pull = 0, daze = 0, expire = 0, gone = 0, silent = 0 }
ns.Stats = stats
local lastAlert = { pull = -999, daze = -999, expire = -999, gone = -999 }
local lastID = {}

-- id = 这次提醒说的那件事的身份；同一 id 再叫一律吞掉（不刷屏的关键）
function ns.Alert(kind, msg, id)
	if id ~= nil and lastID[kind] == id then return false end
	local now = GetTimeSafe()
	if now - (lastAlert[kind] or -999) < 2 then return false end
	lastAlert[kind] = now
	lastID[kind] = id
	stats[kind] = (stats[kind] or 0) + 1
	ns.Print(msg)
	ns.PlayAlertSound()
	return true
end

function ns.ResetCooldowns()
	for k in pairs(lastAlert) do lastAlert[k] = -999 end
	for k in pairs(lastID) do lastID[k] = nil end
end

function ns.Print(...)
	local parts = {}
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if IsSecret(v) then
			parts[i] = "<secret>"
		else
			parts[i] = tostring(v)
		end
	end
	local line = ns.title .. ": " .. tconcat(parts, " ")
	local frame = _G.DEFAULT_CHAT_FRAME
	if type(frame) == "table" and type(frame.AddMessage) == "function" then
		pcall(frame.AddMessage, frame, line)
	end
	local dump = Global("print")
	if dump then pcall(dump, line) end
	return line
end

function ns.PlayAlertSound()
	if not db.sound or Str(db.sound) == "off" then return false end
	local fn = Global("PlaySound")
	if not fn then return false end
	pcall(fn, db.sound, "Master")
	return true
end

---------------------------------------------------------------------------
-- 9. 显示条
---------------------------------------------------------------------------
local COLOR = {
	green = { 0.4, 1, 0.4 },
	yellow = { 1, 0.9, 0.4 },
	red = { 1, 0.35, 0.35 },
	grey = { 0.7, 0.7, 0.7 },
}

local bar, icon, label
ns.TICK = 0.25
local acc = 0

function ns.Bar()
	if bar then return bar end
	if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" then return nil end
	local f = _G.CreateFrame("Frame", "whrAspectBar", _G.UIParent)
	f:SetSize(220, 44)
	f:SetFrameStrata("MEDIUM")
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetClampedToScreen(true)

	local ic = f:CreateTexture(nil, "ARTWORK")
	ic:SetSize(36, 36)
	ic:SetPoint("LEFT", f, "LEFT", 4, 0)

	local txt = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	txt:SetPoint("LEFT", ic, "RIGHT", 6, 0)
	txt:SetJustifyH("LEFT")
	txt:SetText("whrAspect")

	bar, icon, label = f, ic, txt

	f:SetScript("OnDragStart", function(self)
		if Locked() then return end
		self:StartMoving()
	end)
	f:SetScript("OnDragStop", function(self)
		if self.StopMovingOrSize then self:StopMovingOrSize() end
		local p = PosDB()
		local point, _, _, x, y = self:GetPoint()
		point = Str(point)
		if point then p.point = point end
		if Num(x) then p.x = Num(x) end
		if Num(y) then p.y = Num(y) end
		ns.Paint()
	end)
	f:SetScript("OnEvent", function(_, event, a1, a2, a3)
		ns.OnEvent(event, a1, a2, a3)
	end)
	f:SetScript("OnUpdate", function(_, elapsed)
		acc = acc + (Num(elapsed) or 0)
		if acc < ns.TICK then return end
		acc = 0
		ns.Tick()
	end)
	return f
end

-- 战斗中只动文字；图标 / 锚点 / 显隐留到脱战
function ns.Paint()
	ns.Scan()
	local f = bar
	local locked = Locked()
	local status, entry, remaining = S.status, S.entry, S.remaining

	local text, color
	if status == ST_HAS then
		text = (entry and NameOf(entry)) or "守护"
		if remaining then
			text = sformat("%s  %s", text, FormatSecs(remaining))
		end
		color = (entry and entry.dazes and locked) and COLOR.yellow or COLOR.green
	elseif status == ST_NONE then
		text, color = "没有守护", COLOR.red
	elseif db.showUnknown then
		text, color = "守护未知", COLOR.grey
	end

	if text and label then
		pcall(label.SetText, label, text)
		if not locked and color then
			pcall(label.SetTextColor, label, color[1], color[2], color[3])
		end
	end

	if f and not locked then
		if entry and icon then
			local tex = Num(Call(Global("C_Spell", "GetSpellTexture"), entry.id))
			if not tex then tex = Num(Call(Global("C_Spell", "GetSpellIcon"), entry.id)) end
			if tex then pcall(icon.SetTexture, icon, tex) end
		end
		local p = PosDB()
		local point = Str(p.point) or "BOTTOM"
		f:ClearAllPoints()
		f:SetPoint(point, _G.UIParent, point, Num(p.x, 0), Num(p.y, 220))
		if db.enabled then
			f:Show()
		else
			f:Hide()
		end
	end
	return text
end

---------------------------------------------------------------------------
-- 10. 提醒条件
---------------------------------------------------------------------------
-- ①进战斗瞬间：只有“确认无”才报，不知道就闭嘴并记一笔静默次数
function ns.AlertPull()
	if not db.enabled then return false end
	if S.status == ST_UNKNOWN then
		stats.silent = stats.silent + 1
		return false
	end
	if S.status == ST_NONE then
		if db.pullAlert and ns.KnowsAnAspect() then
			local tag = tostring(S.source)
			return ns.Alert("pull", "进战斗了，你没有挂守护。", "pull:" .. S.combatID .. ":" .. tag)
		end
		return false
	end
	local entry = S.entry
	if entry and entry.dazes and db.dazeAlert then
		return ns.Alert("daze", sformat("你正以%s战斗，被打到会眩晕。", NameOf(entry) or "守护"),
			"daze:" .. S.combatID)
	end
	return false
end

-- ②将到期：只在“确认有 + 剩余读得到 + 进了阈值”时响一次
function ns.CheckExpire()
	if not (db.enabled and db.expireAlert) then return false end
	if S.status ~= ST_HAS or not S.remaining then return false end
	if S.remaining > db.threshold then return false end
	local id = tostring(S.entry and S.entry.id) .. ":" .. tostring(S.auraID or S.castAt)
	return ns.Alert("expire", sformat("守护只剩%s了。", FormatSecs(S.remaining)), "exp:" .. id)
end

-- 战斗中守护掉了：必须有明文证据（跟踪的 instanceID 从列表里消失），不是“读不到”
function ns.CheckGone()
	if not (db.enabled and db.expireAlert) then return false end
	if S.prev ~= ST_HAS or S.status ~= ST_NONE then return false end
	if S.source ~= "gone" then return false end
	-- epoch 每条守护光环都不同：掉了又补、补了又掉，允许再提醒一次
	return ns.Alert("gone", "守护掉了，现在身上没有守护。",
		"gone:" .. tostring(S.prevEntry and S.prevEntry.id) .. ":" .. S.epoch)
end

function ns.CheckAlerts()
	local a = ns.CheckExpire()
	local b = ns.CheckGone()
	return a or b
end

-- 定时推进：重画 + 到期 / 掉了提醒
function ns.Tick()
	ns.Paint()
	ns.CheckAlerts()
end

---------------------------------------------------------------------------
-- 11. 事件
---------------------------------------------------------------------------
function ns.OnEvent(event, arg1, arg2, arg3)
	if event == "UNIT_AURA" then
		-- 只认自己：RegisterEvent + 手动过滤，绝不用 RegisterUnitEvent
		if arg1 ~= "player" then return end
		S.epoch = S.epoch + 1
		ns.Paint()
		ns.CheckAlerts()
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
		if arg1 ~= "player" then return end
		local entry = EntryBySpell(Num(Readable(arg3)))
		if not entry then return end
		local now = GetTimeSafe()
		S.epoch = S.epoch + 1
		S.entry, S.status, S.track, S.trackUntil = entry, ST_HAS, entry, now + CAST_WINDOW
		S.castAt, S.remaining, S.auraID, S.seenAspect = now, nil, nil, true
		S.baseline, S.baselineUntil = InstanceSet(), now + CAST_WINDOW
		S.unconfirmed, S.unconfirmedWhy = nil, nil
		S.lastClean, S.cleanEpoch = nil, nil
		ns.Paint()
	elseif event == "PLAYER_REGEN_DISABLED" then
		S.combatID = S.combatID + 1
		ns.Scan()
		ns.AlertPull()
		ns.Paint()
	elseif event == "PLAYER_REGEN_ENABLED" then
		S.track, S.unconfirmed, S.auraID = nil, nil, nil
		ns.Paint()
	elseif event == "PLAYER_ENTERING_WORLD" then
		ns.Paint()
	end
end

---------------------------------------------------------------------------
-- 12. 斜杠命令
---------------------------------------------------------------------------
function ns.Help()
	ns.Print("用法 /whraspect on|off | move|lock|unlock | sound <名字|off> | test | threshold <秒> | pull|daze|expire | estimate|unknown on|off | reset | help")
end

local function Split(line)
	local input = Str(line) or ""
	local cmd = input:match("^%s*(%S*)") or ""
	local rest = input:match("^%s*%S+%s+(.*)$") or ""
	return cmd:lower(), rest:lower()
end

function ns.Handler(line)
	local cmd, rest = Split(line)

	if cmd == "" or cmd == "help" or cmd == "?" then
		ns.Help()
	elseif cmd == "on" then
		db.enabled = true
		ns.Paint()
		ns.Print("提醒已开启。")
	elseif cmd == "off" then
		db.enabled = false
		ns.Paint()
		ns.Print("提醒已关闭（显示条一起隐藏）。")
	elseif cmd == "move" then
		PosDB().locked = false
		if Locked() then
			ns.Print("战斗中不能挪显示条，先脱战。")
		else
			ns.Paint()
			ns.Print("拖动显示条摆位置，松手自动记下来。")
		end
	elseif cmd == "lock" then
		PosDB().locked = true
		ns.Print("显示条已锁定，不能再拖。")
	elseif cmd == "unlock" then
		PosDB().locked = false
		ns.Print("显示条已解锁，/whraspect move 可拖。")
	elseif cmd == "threshold" then
		local n = Num(rest)
		if n then
			db.threshold = mathMax(1, mathMin(120, n))
			ns.Print("将到期阈值 = " .. db.threshold .. " 秒")
		else
			ns.Print("当前将到期阈值 = " .. db.threshold .. " 秒；用法 /whraspect threshold 10")
		end
	elseif cmd == "sound" then
		if rest == "" then
			ns.Print("当前声音: " .. tostring(db.sound))
		else
			db.sound = rest
			ns.Print("声音 = " .. rest)
		end
	elseif cmd == "pull" or cmd == "daze" or cmd == "expire" then
		db[cmd .. "Alert"] = not db[cmd .. "Alert"]
		ns.Print(cmd .. " = " .. tostring(db[cmd .. "Alert"]))
	elseif cmd == "estimate" or cmd == "unknown" then
		local key = (cmd == "estimate") and "estimate" or "showUnknown"
		if rest == "on" then
			db[key] = true
		elseif rest == "off" then
			db[key] = false
		else
			db[key] = not db[key]
		end
		ns.Print(key .. " = " .. tostring(db[key]))
	elseif cmd == "test" then
		ns.Paint()
		ns.Print("三态判定: " .. ns.Describe())
		ns.Print("计数 进战:" .. stats.pull .. " 眩晕:" .. stats.daze
			.. " 到期:" .. stats.expire .. " 静默:" .. stats.silent)
		local parts = {}
		for _, entry in ipairs(ASPECTS) do
			tinsert(parts, tostring(entry.id) .. "=" .. tostring(Visibility(entry)))
		end
		ns.Print("可见性 " .. tconcat(parts, " "))
	elseif cmd == "reset" then
		for k in pairs(db) do db[k] = nil end
		ns.ApplyDefaults()
		ns.Forget()
		ns.ResetCooldowns()
		for _, e in ipairs(ASPECTS) do e.name, e.static = nil, nil end
		ns.Paint()
		ns.Print("已恢复默认设置。")
	else
		ns.Print("不认识这条命令: " .. cmd .. "，/whraspect help 看用法。")
	end
end

---------------------------------------------------------------------------
-- 13. 启动
---------------------------------------------------------------------------
function ns.Init()
	ns.ApplyDefaults()
	for _, entry in ipairs(ASPECTS) do NameOf(entry) end
	ns.Bar()
	ns.Paint()
end

function ns.Start()
	local f = ns.Bar()
	if f then
		for _, e in ipairs({
			"PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_ENTERING_WORLD",
			"UNIT_AURA", "UNIT_SPELLCAST_SUCCEEDED",
		}) do
			pcall(f.RegisterEvent, f, e)      -- 注意：不是 RegisterUnitEvent
		end
	end
	if type(_G.SlashCmdList) == "table" then
		_G.SLASH_WHRASPECT1 = "/whraspect"
_G.SLASH_WHRASPECT9 = "/守护"
		_G.SLASH_WHRASPECT2 = "/waspect"
		_G.SlashCmdList.WHRASPECT = ns.Handler
	end
	ns.Print(ns.version .. " 已加载。/whraspect 看用法。")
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
