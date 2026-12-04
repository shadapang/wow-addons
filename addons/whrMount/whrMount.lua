-- whrMount : 脱战满 3 秒自动上坐骑（魔兽无限服 · 自研独立插件 · 真·全自动，不需要玩家点击）
--
-- 硬性需求（肖哥原话）：非战斗状态满 6 秒 → 自动上坐骑（默认 6 秒，可用 /whrmount delay 调整）。
--
-- 两条标尺（只读参考，不改插件库）：
--   1) 正式服自研 AutoMountLite.lua —— 照它的【抑制条件清单】与代码风格
--      （db 默认值表 / Print 前缀 / 斜杠命令），但 API 全部按下面重做。
--   2) 同客户端已实证的自动施法写法 GatherBot.lua —— pcall(CastSpellByID) /
--      pcall(CastSpellByName) 在无限服真的能自动施法，这是本插件的核心通路依据。
--
-- 铁律（本会话已实证，勿改）：
--   1) 全局 GetSpellInfo 已被无限服移除；取法术名只 pcall 包 C_Spell.*
--   2) 任何可能返密文 / 可能不存在的接口一律 pcall + 密文守卫（见 IsSecret/Readable/Call）
--   3) 二进制取证「证实没有」的接口（C_MountJournal.GetMountIDs / GetNumMounts /
--      Dismiss / GetMountedSummon / C_PetBattles.IsInBattle）只做存在性检查，绝不裸调；
--      取不到就降级，不许报错刷屏。二进制证实【有】的接口也照样 pcall + 守卫，
--      因为返回值位序各版本不同（一律「取候选数字 + 反问校验」，不猜死位序）。
--      权威判据 = C_MountJournal.GetMountFromSpell(spellID)：游戏自己说这是坐骑法术才算。
--      下马/切换不靠 Dismiss（已证实不存在），靠再召同一个 mountID 的 toggle 语义。
--   4) 战斗中不改 protected 属性；上坐骑本身被挡 → 静默重试
--   5) 密文值不比较、不分支、不当表键
--
-- 不依赖 !Pig / Ace / LibStub / AutoMountLite。

local ADDON, ns = ...
if type(ns) ~= "table" then ns = {} end
ns.ADDON = ADDON
ns.title = "|cffffd100whrMount|r"
ns.version = "1.0.0"

local sformat = string.format
local tinsert = table.insert
local tconcat = table.concat
local type = type
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local select = select
local tostring = tostring
local tonumber = tonumber
local strfind = string.find
local strlower = string.lower
local mathMax, mathMin = math.max, math.min
local unpack = table.unpack or unpack
local pack = table.pack or function(...) return { n = select("#", ...), ... } end

---------------------------------------------------------------------------
-- 0. 密文安全层（所有对外接口的唯一入口）
---------------------------------------------------------------------------
local checkValue, checkTable = issecretvalue, issecrettable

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

-- 拿全量返回值打包（返回值位序随版本变的接口，只能整包捑：name/spellID/texture 谁在第几位说不准）
local function PackRet(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, boxed = pcall(function(...) return pack(fn(...)) end, ...)
	if not ok or type(boxed) ~= "table" then return nil end
	return boxed
end

-- 只关心「调用成没成功」的场合（施法、召唤）
local function Try(fn, ...)	if type(fn) ~= "function" then return false end
	local ok = pcall(fn, ...)
	return ok and true or false
end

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
ns.Call, ns.Try, ns.Field, ns.Global = Call, Try, Field, Global

local function GetTimeSafe()
	return Num(Call(Global("GetTime")), 0)
end
ns.GetTimeSafe = GetTimeSafe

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
-- 1. 存档与默认值（风格照 AutoMountLite：默认值表 + ApplyDefaults 补洞）
---------------------------------------------------------------------------
if type(_G.whrMountDB) ~= "table" then _G.whrMountDB = {} end
local db = _G.whrMountDB
ns.db = db

local DEFAULTS = {
	enabled = true,
	delay = 6,             -- 脱战满多少秒上马（默认 6 秒）
	cooldown = 8,          -- 施法后冷却窗口：防卡帧、防 3 秒吟唱被打断后狂发
	maxFails = 5,          -- 连续失败几次就自动暂停并提示（防刷屏）
	assumeSecs = 4,        -- 发出施法后多久还看不到骑乘/吟唱 = 判一次失败
	indoorsBlock = false,  -- 室内阻止上马？默认不阻止（有些服室内能上）
	movingBlock = true,    -- 移动中阻止上马？默认阻止（站定再上马，避免边跑边喊施法失败）
	castbarBlock = true,   -- 施法条可见就不上（照 AutoMountLite）；本服若施法条常驻可见，/whrmount castbar off 关掉
	sitBlock = true,       -- 坐下时阻止上马（默认开：坐着就别硬把人拽上马）
	swimBlock = true,      -- 游泳中阻止上马（默认开：水里不能召唤地面坐骑）
	restBlock = true,      -- 休息区阻止上马（默认开：旅店/主城休息点安静待着）
	eatBlock = true,       -- 进食/饮水中阻止上马（默认开：吃喝是引导动作，上马会打断恢复）
	soundOnFail = true,    -- 连续失败暂停时哊一声（只在暂停那一刻响一次）
	hotkey = "ALT-Z",      -- 一键暂停/恢复自动上马的组合键（默认 ALT+Z；off=禁用）
	spellID = nil,         -- 玩家指定的坐骑法术 ID
	spellName = nil,       -- 玩家指定的坐骑法术名（ID 拿不到时用它）
}
ns.DEFAULTS = DEFAULTS

function ns.ApplyDefaults()
	for k, v in pairs(DEFAULTS) do
		if Readable(db[k]) == nil then db[k] = v end
	end
	db.delay = mathMax(0, mathMin(120, Num(db.delay, DEFAULTS.delay)))
	db.cooldown = mathMax(0, mathMin(120, Num(db.cooldown, DEFAULTS.cooldown)))
	-- 契约：maxFails 的脏值（非数字 / 越界 / 小数 / 负数）一律回默认，而不是夹到边界。
	-- 注意必须先拿【原始值】判定再决定：先夹取后校验是错的（-5 会被夹成 1，就永远看不出来了）。
	-- 与 delay / cooldown 对脏值“回默认”的行为保持一致。
	do
		local n = Num(db.maxFails)
		if n and n >= 1 and n <= 50 and n == math.floor(n) then
			db.maxFails = n
		else
			db.maxFails = DEFAULTS.maxFails
		end
	end
	db.assumeSecs = mathMax(1, mathMin(30, Num(db.assumeSecs, DEFAULTS.assumeSecs)))
	db.indoorsBlock = Bool(db.indoorsBlock)
	db.movingBlock = Bool(db.movingBlock)
	db.castbarBlock = Bool(db.castbarBlock)
	db.sitBlock = Bool(db.sitBlock)
	db.swimBlock = Bool(db.swimBlock)
	db.restBlock = Bool(db.restBlock)
	db.eatBlock = Bool(db.eatBlock)
	db.soundOnFail = Bool(db.soundOnFail)
	db.hotkey = Str(db.hotkey) or DEFAULTS.hotkey
	db.spellID = Num(db.spellID)
	db.spellName = Str(db.spellName)
end
ns.ApplyDefaults()

---------------------------------------------------------------------------
-- 2. 运行状态
---------------------------------------------------------------------------
local S = {
	now = 0,
	inCombat = false,
	lastCombatEnd = nil,   -- PLAYER_REGEN_ENABLED / 进世界的时刻
	retime = nil,          -- 吟唱被打断等情况下重新起算的时刻
	lastCast = -999,       -- 上次发出施法的时刻（冷却窗口用）
	castPending = false,   -- 已发出施法，正在等结果
	castAt = -999,
	castBy = nil,          -- 本次施法走的路子，dbg 用
	wasMounted = false,    -- 上一帧是否骑乘：用来识别"玩家主动下马"
	dismountAt = nil,      -- 最近一次下马时刻：宽限 delay 秒，别马上把人拽回马背
	failStreak = 0,
	-- 固定 8 槽环形日志：失败只记这里，不刷聊天框、不涨内存，/whrmount log 查看
	log = {}, logAt = 0, logCount = 0,
	paused = false,
	hotkeyPaused = false,  -- 一键开关：临时暂停/恢复（只存在内存，/reload 自动回到存档状态）
	pool = {},             -- 探到的坐骑法术候选 { { spellID=, name=, journal=, source= } }
	probed = false,
	sitting = false,       -- 坐下状态追踪（暴雪无 IsSitting API，靠 DoEmote/错误码/emoji 文本三重推断）
	sitHint = nil,         -- 最近一次坐下推断来源，dbg 用
	consuming = false,     -- 正在进食/饮水（引导动作）：靠 CHANNEL_START/STOP 事件 + UnitChannelInfo 兜底
	consumeHint = nil,     -- 进食判据来源，dbg 用
}
ns.S = S

---------------------------------------------------------------------------
-- 3. API 存在性探测（二进制取证只是参考，一律当场实测，绝不硬猜）
---------------------------------------------------------------------------
local PROBE_LIST = {
	{ key = "IsMounted", name = "IsMounted" },
	{ key = "IsPlayerMoving", name = "IsPlayerMoving" },
	{ key = "IsIndoors", name = "IsIndoors" },
	{ key = "IsSwimming", name = "IsSwimming" },
	{ key = "IsResting", name = "IsResting" },
	{ key = "DoEmote", name = "DoEmote" },
	{ key = "IsFlying", name = "IsFlying" },
	{ key = "UnitOnTaxi", name = "UnitOnTaxi" },
	{ key = "UnitInVehicle", name = "UnitInVehicle" },
	{ key = "UnitUsingVehicle", name = "UnitUsingVehicle" },
	{ key = "GetShapeshiftForm", name = "GetShapeshiftForm" },
	{ key = "IsStealthed", name = "IsStealthed" },
	{ key = "UnitAffectingCombat", name = "UnitAffectingCombat" },
	{ key = "UnitIsDeadOrGhost", name = "UnitIsDeadOrGhost" },
	{ key = "CastingInfo", name = "CastingInfo" },
	{ key = "ChannelInfo", name = "ChannelInfo" },
	{ key = "UnitCastingInfo", name = "UnitCastingInfo" },
	{ key = "UnitChannelInfo", name = "UnitChannelInfo" },
	{ key = "CastSpellByID", name = "CastSpellByID" },
	{ key = "C_Spell.CastSpellByID", name = "CastSpellByID", ns1 = "C_Spell" },
	{ key = "C_Spell.CastSpell", name = "CastSpell", ns1 = "C_Spell" },
	{ key = "CastSpellByName", name = "CastSpellByName" },
	{ key = "IsActionInRange", name = "IsActionInRange" },
	{ key = "C_MountJournal.SummonByID", name = "SummonByID", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetMountIDs", name = "GetMountIDs", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetMountInfoByID", name = "GetMountInfoByID", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetDisplayedMountInfo", name = "GetDisplayedMountInfo", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetNumMounts", name = "GetNumMounts", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.Dismiss", name = "Dismiss", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetMountedSummon", name = "GetMountedSummon", ns1 = "C_MountJournal" },
	{ key = "C_PetBattles.IsInBattle", name = "IsInBattle", ns1 = "C_PetBattles" },
	{ key = "C_Spell.GetSpellInfo", name = "GetSpellInfo", ns1 = "C_Spell" },
	{ key = "C_Spell.GetSpellName", name = "GetSpellName", ns1 = "C_Spell" },
	{ key = "C_SpellBook.GetSpellBookItemInfo", name = "GetSpellBookItemInfo", ns1 = "C_SpellBook" },
	{ key = "C_SpellBook.IsSpellInSpellBook", name = "IsSpellInSpellBook", ns1 = "C_SpellBook" },
	{ key = "GetNumSpellTabs", name = "GetNumSpellTabs" },
	-- ↓ 权威发现链（二进制证实存在的接口；名字写错的那条 GetNumSpellTabs 已改成真名）
	{ key = "GetNumSpellBookSkillLines", name = "GetNumSpellBookSkillLines" },
	{ key = "C_SpellBook.GetNumSpellBookSkillLines", name = "GetNumSpellBookSkillLines", ns1 = "C_SpellBook" },
	{ key = "C_SpellBook.GetSpellBookSkillLineInfo", name = "GetSpellBookSkillLineInfo", ns1 = "C_SpellBook" },
	{ key = "C_SpellBook.GetSpellBookItemType", name = "GetSpellBookItemType", ns1 = "C_SpellBook" },
	{ key = "C_SpellBook.IsSpellBookItemPassive", name = "IsSpellBookItemPassive", ns1 = "C_SpellBook" },
	{ key = "C_SpellBook.IsSpellBookItemUsable", name = "IsSpellBookItemUsable", ns1 = "C_SpellBook" },
	{ key = "C_SpellBook.IsSpellKnown", name = "IsSpellKnown", ns1 = "C_SpellBook" },
	{ key = "C_MountJournal.GetMountFromSpell", name = "GetMountFromSpell", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetMountUsabilityByID", name = "GetMountUsabilityByID", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetIsFavorite", name = "GetIsFavorite", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetDisplayedMountID", name = "GetDisplayedMountID", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetDisplayedMountInfoExtra", name = "GetDisplayedMountInfoExtra", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.GetMountLink", name = "GetMountLink", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.Pickup", name = "Pickup", ns1 = "C_MountJournal" },
	{ key = "C_MountJournal.ApplyMountEquipment", name = "ApplyMountEquipment", ns1 = "C_MountJournal" },
	{ key = "ERR_MOUNT_NO_FAVORITES", name = "ERR_MOUNT_NO_FAVORITES", const = true },
	{ key = "GetSpellBookItemInfo", name = "GetSpellBookItemInfo" },
	{ key = "GetNumMounts", name = "GetNumMounts" },
	{ key = "PlaySoundFile", name = "PlaySoundFile" },
	{ key = "PlaySound", name = "PlaySound" },
	{ key = "UnitClassBase", name = "UnitClassBase" },
	{ key = "C_Timer.NewTicker", name = "NewTicker", ns1 = "C_Timer" },
}

function ns.Probe(force)
	if S.probed and not force then return S.probe end
	local probe = {}
	for _, item in ipairs(PROBE_LIST) do
		local fn
		if item.const then
			-- 常量/错误串（如 ERR_MOUNT_NO_FAVORITES）：只问存在，不是函数
			probe[item.key] = (_G[item.name] ~= nil)
		else
			if item.ns1 then
				local nsTbl = _G[item.ns1]
				fn = (type(nsTbl) == "table" and type(nsTbl[item.name]) == "function") and nsTbl[item.name] or nil
			else
				fn = Global(item.name)
			end
			probe[item.key] = fn ~= nil
		end
	end
	S.probe = probe
	S.probed = true
	return probe
end

---------------------------------------------------------------------------
-- 3b. 坐下状态推断（暴雪无 IsSitting API，三重证据链）
--   ① Hook DoEmote("sit"/"stand")：/sit /stand 及插件主动站立都走这里，token 语言无关
--   ② UI_ERROR_MESSAGE 里的 NOT_STANDING 常量：坐着时施法/攻击/拾取会报，是"正在坐着"的铁证
--   ③ CHAT_MSG_EMOTE 文本兜底：别人/宏触发的坐姿，中英文都认
-- 坐姿带 12 秒保鲜期：任何站起来动作/移动/骑乘都会让标记自然过期，不会卡死。
---------------------------------------------------------------------------
local SIT_HINT_TTL = 12

local function SetSitting(on, hint)
	S.sitting = on and true or false
	S.sitHint = on and (hint or "?") or nil
	if on then S.sitAt = GetTimeSafe() end
end
ns.SetSitting = SetSitting

local function SitFresh()
	if not S.sitting then return false end
	local age = GetTimeSafe() - (S.sitAt or 0)
	if age > SIT_HINT_TTL then SetSitting(false) return false end
	return true
end
ns.SitFresh = SitFresh

-- 坐着时客户端会抛的本地化错误信息（用全局常量名，绝不 hardcode 中文串）
local NOT_STANDING_KEYS = {
	"SPELL_FAILED_NOT_STANDING", "ERR_CANTATTACK_NOTSTANDING",
	"ERR_LOOT_NOTSTANDING", "ERR_INTERACT_NOTSTANDING",
}
local NOT_STANDING_SET = {}
local function BuildNotStandingSet()
	for _, k in ipairs(NOT_STANDING_KEYS) do
		local v = _G[k]
		if type(v) == "string" and v ~= "" then NOT_STANDING_SET[v] = true end
	end
end

-- ① Hook DoEmote：只包一层，原函数照调，绝不改变返回值
local doEmoteHooked = false
local function HookDoEmote()
	if doEmoteHooked then return end
	local orig = Global("DoEmote")
	if type(orig) ~= "function" then return end
	local wrapper = function(token, ...)
		local t = Str(token) or ""
		if t:lower() == "sit" then
			SetSitting(true, "DoEmote:sit")
		elseif t:lower() == "stand" then
			SetSitting(false)
		end
		return orig(token, ...)
	end
	if pcall(function() _G.DoEmote = wrapper end) then doEmoteHooked = true end
end
ns.HookDoEmote = HookDoEmote

-- ②③ 事件入口：由 ns.OnEvent 转发
function ns.OnSitEvent(event, a1, a2)
	if event == "UI_ERROR_MESSAGE" then
		if type(next(NOT_STANDING_SET)) == "nil" then BuildNotStandingSet() end
		local msg = Str(a2) or Str(a1) or ""
		if NOT_STANDING_SET[msg] then SetSitting(true, "UIERR:" .. msg) end
	elseif event == "CHAT_MSG_EMOTE" then
		local msg = Str(a1) or ""
		-- 中英文坐姿/站姿文本兜底（只在看起来像自己/别人的坐站动作时才改）
		if msg:find("坐下") or msg:find("坐了") or msg:lower():find("sit down") then
			SetSitting(true, "EMOTE:sit")
		elseif msg:find("站起") or msg:find("站了") or msg:lower():find("stand up") then
			SetSitting(false)
		end
	elseif event == "PLAYER_REGEN_DISABLED" or event == "PLAYER_MOUNT_DISPLAY_CHANGED" then
		SetSitting(false)  -- 进战斗/上马必已站立
	end
end

---------------------------------------------------------------------------
-- 4. 法术名（绝不裸调 GetSpellInfo）
---------------------------------------------------------------------------
local function SpellName(spellID)
	if not spellID then return nil end
	local nm = Str(Call(Global("C_Spell", "GetSpellName"), spellID))
	if nm then return nm end
	local info = Call(Global("C_Spell", "GetSpellInfo"), spellID)
	if type(info) == "table" then
		return Str(Field(info, "name"))
	end
	if type(info) == "string" then return info end
	return nil
end
ns.SpellName = SpellName

---------------------------------------------------------------------------
-- 5. 坐骑法术发现（AutoMountLite 主路径不可靠，逐级降级）
---------------------------------------------------------------------------
-- 名称关键字：中文写死 + 英文兜底，只用来在法术书里筛「这大概是坐骑法术」
local MOUNT_WORDS = {
	"召唤", "骑乘", "坐骑", "战马", "陆行鸟", "迅猛龙", "科多兽", "狼", "虎", "狮", "豹",
	"summon", "mount", "ride ", "warhorse", "kodo", "raptor", "wolfride", "mecha",
}

local function LooksLikeMount(name)
	local s = Str(name)
	if not s then return false end
	local low = strlower(s)
	for _, w in ipairs(MOUNT_WORDS) do
		if strfind(low, w, 1, true) then return true end
	end
	-- 中文名直接用原串匹配
	for _, w in ipairs(MOUNT_WORDS) do
		if strfind(s, w, 1, true) then return true end
	end
	return false
end
ns.LooksLikeMount = LooksLikeMount

local function AddCandidate(spellID, name, journalID, source, extra)
	spellID = Num(spellID)
	if not spellID or spellID <= 0 then return false end
	for _, e in ipairs(S.pool) do
		if e.spellID == spellID then return false end
	end
	local entry = {
		spellID = spellID,
		name = Str(name),
		journal = Num(journalID),
		source = source,
	}
	if type(extra) == "table" then
		entry.fav = extra.fav
		entry.usable = extra.usable      -- true/false/nil（nil = 本服没这接口或返密文，不当“不可用”）
		entry.midOK = extra.midOK        -- mountID 是否经 GetMountInfoByID 反问确认过
		entry.note = Str(extra.note)
	end
	tinsert(S.pool, entry)
	return true
end

-- 从多返回值里拾坐骑法术 ID：不猜死位序，取「第一个像法术 ID 的数字」（>= 1000，避开序号）
local function PickSpellID(boxed, want)
	if not boxed then return nil end
	want = Num(want)
	if want then
		for k = 1, boxed.n do
			if Num(boxed[k]) == want then return want end
		end
	end
	for k = 1, boxed.n do
		local v = Num(boxed[k])
		if v and v >= 1000 then return v end
	end
	return nil
end

-- 路径 A：AutoMountLite 的主路径（二进制取证：本服没有 GetMountIDs，只试不崩，排最后）
local function DiscoverMountJournal()
	local getIDs = Global("C_MountJournal", "GetMountIDs")
	if not getIDs then return false, "no GetMountIDs" end
	local ok, ids = pcall(getIDs)
	if not ok or type(ids) ~= "table" then return false, "GetMountIDs 返回异常" end
	local infoFn = Global("C_MountJournal", "GetMountInfoByID")
	local n = 0
	for _, raw in ipairs(ids) do
		local mid = Num(raw)
		if mid then
			local name, spellID
			if infoFn then
				-- 文档顺序：name, spellID, ... ；位序拿不准就退回名字反查
				local boxed = PackRet(infoFn, mid)
				if boxed then
					for k = 1, boxed.n do
						if not name then name = Str(boxed[k]) end
					end
					spellID = PickSpellID(boxed, db.spellID)
				end
			end
			if not spellID then spellID = Num(db.spellID) end
			if not name and spellID then name = SpellName(spellID) end
			if name and (LooksLikeMount(name) or spellID == Num(db.spellID)) then
				if AddCandidate(spellID, name, mid, "journal") then n = n + 1 end
			end
		end
	end
	return n > 0, sformat("GetMountIDs=%d 收录%d", #ids, n)
end

-- 路径 B：GetNumMounts + GetDisplayedMountInfo(i)（二进制取证确认存在，主力）
-- 返回值顺序随版本变化，所以不写死位序：从返回里捡数字，名字捡第一个字符串。
local function DiscoverDisplayedMounts()
	local numFn = Global("C_MountJournal", "GetNumMounts") or Global("GetNumMounts")
	local infoFn = Global("C_MountJournal", "GetDisplayedMountInfo")
	if not infoFn then return false, "no GetDisplayedMountInfo" end
	local total = Num(Call(numFn), 0)
	if total <= 0 then total = 0 end
	if total > 400 then total = 400 end
	local n, tried = 0, 0
	local i = 1
	while i <= total or (total == 0 and i <= 60) do
		local boxed = PackRet(infoFn, i, true)
		tried = tried + 1
		if boxed and boxed.n and boxed.n > 0 then
			local name, nums
			for k = 1, boxed.n do
				local v = boxed[k]
				local sv, nv = Str(v), Num(v)
				if not name and sv then name = sv end
				if nv then nums = nums or {}; nums[#nums + 1] = nv end
			end
			-- 文档顺序：name, spellID, summonSpell, ... → 坐骑法术 ID 一般是第 2 个数字
			local spellID = (nums and nums[2]) or (nums and nums[1]) or PickSpellID(boxed)
			-- 图鉴里每一条本来就是坐骑，绝不再用名字过滤（名字是密文/英文/没关键字都会被误杀）。
			-- 只要拿到合法 spellID（>=1000，避开序号/标志位）就收录。
			if spellID and spellID >= 1000 then
				-- mountID 文档位序是第 12 个返回值；但本服位序存疑，所以拿 GetMountFromSpell 反问验证：
				-- 游戏亲口说这个 spellID 对应哪只坐骑才算数，绝不拿循环序号 i 冒充 mountID。
				local mid, extra = nil, { note = "displayed" }
				local fromSpell = Global("C_MountJournal", "GetMountFromSpell")
				if fromSpell then
					local fb = PackRet(fromSpell, spellID)
					local fv = fb and fb[1]
					local ask = Num(fv)
					if not ask and type(fv) == "table" then
						ask = Num(Field(fv, "mountID")) or Num(Field(fv, "journalID"))
					end
					if ask and ask >= 1 then mid = ask end
				end
				local infoFn = Global("C_MountJournal", "GetMountInfoByID")
				if mid and infoFn then
					local ib = PackRet(infoFn, mid)
					extra.midOK = ib ~= nil
				end
				local usableFn = Global("C_MountJournal", "GetMountUsabilityByID")
				if mid and usableFn then
					local ub = PackRet(usableFn, mid)
					if ub and ub[1] ~= nil and not IsSecret(ub[1]) then extra.usable = Bool(ub[1]) end
				end
				if AddCandidate(spellID, name, mid, "displayed", extra) then n = n + 1 end
			end
		end
		i = i + 1
		if tried > 400 then break end
	end
	return n > 0, sformat("GetDisplayedMountInfo 试%d 收录%d", tried, n)
end

-- 路径 C：法术书扫「召唤 / 骑乘」类法术（坐骑图鉴接口全废时的兜底）
local function DiscoverSpellBook()
	local n = 0
	-- 新接口：C_SpellBook.GetSpellBookItemInfo 可能返 table，也可能返一堆标量
	local itemFn = Global("C_SpellBook", "GetSpellBookItemInfo")
	if itemFn then
		local misses = 0
		for slot = 1, 300 do
			local boxed = PackRet(itemFn, slot, "spell")
			local name, spellID
			if boxed then
				if boxed.n == 1 and type(boxed[1]) == "table" then
					name = Str(Field(boxed[1], "name"))
					spellID = Num(Field(boxed[1], "spellID")) or Num(Field(boxed[1], "spellId"))
						or PickSpellID(boxed[1])
				else
					for k = 1, boxed.n do
						if not name then name = Str(boxed[k]) end
					end
					spellID = PickSpellID(boxed)
				end
			end
			if spellID and LooksLikeMount(name) then
				if AddCandidate(spellID, name, nil, "spellbook") then n = n + 1 end
			end
			if name then
				misses = 0
			else
				misses = misses + 1
				if misses >= 10 then break end
			end
		end
	end
	-- 老全局接口（本服可能移除，只试不崩）
	local oldFn = Global("GetSpellBookItemInfo")
	if n == 0 and oldFn then
		for i = 1, 200 do
			local boxed = PackRet(oldFn, i, "spell")
			local name = boxed and Str(boxed[1])
			if not name then break end
			local spellID = PickSpellID(boxed)
			if spellID and LooksLikeMount(name) then
				if AddCandidate(spellID, name, nil, "spellbook-old") then n = n + 1 end
			end
		end
	end
	return n > 0, sformat("法术书收录%d", n)
end

-- 路径 D（权威）：拿法术书里每个 spellID 去问 C_MountJournal.GetMountFromSpell，
-- 游戏自己说“这法术对应图鉴里一只坐骑”才算。不靠名字匹配、不猜 ID。
-- 二进制取证：GetMountFromSpell / GetMountInfoByID / GetMountUsabilityByID / GetIsFavorite 在本服都存在。
-- 返回值形态拿不准（可能回 mountID 数字，也可能只回一个布尔），两种都接：
--   拿不到 mountID 也先收下这条，后面靠 spellID 施法（不阻塞）。
local function DiscoverByMountFromSpell()
	local fromSpell = Global("C_MountJournal", "GetMountFromSpell")
	if not fromSpell then return false, "no GetMountFromSpell" end
	local newFn = Global("C_SpellBook", "GetSpellBookItemInfo")
	local oldFn = Global("GetSpellBookItemInfo")
	if not newFn and not oldFn then return false, "no spellbook iterator" end

	local infoFn   = Global("C_MountJournal", "GetMountInfoByID")
	local usableFn = Global("C_MountJournal", "GetMountUsabilityByID")
	local favFn    = Global("C_MountJournal", "GetIsFavorite")

	local n, tried = 0, 0

	local function consider(spellID, name, tag)
		if not spellID then return end
		tried = tried + 1
		local boxed = PackRet(fromSpell, spellID)
		if not boxed or boxed.n == 0 then return end
		local first = boxed[1]
		local mid = Num(first)
		if not mid and type(first) == "table" then
			mid = Num(Field(first, "mountID")) or Num(Field(first, "journalID")) or PickSpellID(nil)
		end
		-- 只回布尔的客户端：mid 为 nil 但确实是坐骑，也收
		if not mid and first ~= true then return end

		local extra = { note = tag }
		local nm = Str(name)
		if mid then
			if infoFn then
				local ib = PackRet(infoFn, mid)
				if ib then
					if not nm then nm = Str(ib[1]) end
					extra.midOK = true
				else
					extra.midOK = false
				end
			end
			-- usability 只当参考：拿不到 / 返密文都当“不知道”，不能当“不可用”而误杀坐骑
			if usableFn then
				local ub = PackRet(usableFn, mid)
				if ub and ub[1] ~= nil and not IsSecret(ub[1]) then extra.usable = Bool(ub[1]) end
			end
			if favFn then
				local fb = PackRet(favFn, mid)
				if fb and fb[1] ~= nil and not IsSecret(fb[1]) then extra.fav = Bool(fb[1]) end
			end
		end
		if AddCandidate(spellID, nm, mid, "mount-from-spell", extra) then n = n + 1 end
	end

	if newFn then
		local miss = 0
		for slot = 1, 300 do
			local boxed = PackRet(newFn, slot, "spell")
			local name, spellID
			if boxed then
				if boxed.n == 1 and type(boxed[1]) == "table" then
					name = Str(Field(boxed[1], "name")) or Str(Field(boxed[1], "spellName"))
					spellID = Num(Field(boxed[1], "spellID")) or Num(Field(boxed[1], "spellId")) or PickSpellID(boxed[1])
				else
					for k = 1, boxed.n do
						if not name then name = Str(boxed[k]) end
					end
					spellID = PickSpellID(boxed)
				end
			end
			if name or spellID then miss = 0 else miss = miss + 1 end
			consider(spellID, name, "C_SpellBook")
			if miss >= 10 then break end
		end
	else
		for i = 1, 200 do
			local boxed = PackRet(oldFn, i, "spell")
			local name = boxed and Str(boxed[1])
			if not name then break end
			consider(PickSpellID(boxed), name, "old-global")
		end
	end

	if n == 0 then return false, sformat("图鉴问过%d个法术，一个都不认", tried) end
	return true, sformat("图鉴问过%d个法术，认出%d只", tried, n)
end

-- 玩家手配优先：/whrmount spell 45864 或 /whrmount spell 召唤：闪电马
local function ApplyUserSpell()
	local id = Num(db.spellID)
	local name = Str(db.spellName)
	if not id and not name then return end
	if id then AddCandidate(id, SpellName(id) or name, nil, "user") end
	if name and not id then
		-- 名字反查 ID：坐骑图鉴 / 法术书里找同名
		for _, e in ipairs(S.pool) do
			if e.name == name then e.source = "user+pool"; return end
		end
		S.pool[#S.pool + 1] = { spellID = nil, name = name, source = "user-name" }
	end
end

function ns.Discover(force)
	if S.pool and #S.pool > 0 and not force then return S.pool end
	S.pool = {}
	-- 降级顺序（按二进制取证的可靠度排）：
	--   D 权威：法术书 spellID 问 GetMountFromSpell，游戏亲口说是坐骑才算
	--   B GetNumMounts + GetDisplayedMountInfo（本服疑似没 GetNumMounts，只试不崩）
	--   C 法术书名字匹配（最兼容但最脆，当兵底）
	--   A GetMountIDs（本服已证实没有，只当历史兼容放最后）
	local ok, why
	local report = {}
	local by = nil
	ok, why = DiscoverByMountFromSpell(); report[#report + 1] = "D图鉴反问:" .. (ok and "OK " or "降级 ") .. tostring(why)
	if ok then by = "D 图鉴反问 GetMountFromSpell" end
	if not ok then
		ok, why = DiscoverDisplayedMounts(); report[#report + 1] = "B:GetNumMounts+Displayed:" .. (ok and "OK " or "降级 ") .. tostring(why)
		if ok then by = "B GetNumMounts+GetDisplayedMountInfo" end
	else
		report[#report + 1] = "B:图鉴已出货，没再试"
	end
	if not ok then
		ok, why = DiscoverSpellBook(); report[#report + 1] = "C:名字匹配:" .. (ok and "OK " or "降级 ") .. tostring(why)
		if ok then by = "C 法术书名字匹配" end
	else
		report[#report + 1] = "C:图鉴已出货，没扫名字"
	end
	if not ok then
		ok, why = DiscoverMountJournal(); report[#report + 1] = "A:GetMountIDs:" .. (ok and "OK " or "降级 ") .. tostring(why)
		if ok then by = "A GetMountIDs(历史兼容)" end
	else
		report[#report + 1] = "A:已出货，没再试"
	end
	S.discoveredBy = by or "没发现任何坐骑法术"
	ns.discoveredBy = S.discoveredBy   -- 暴露给 dbg / 测试可读
	ApplyUserSpell()
	S.discoverReport = report
	return S.pool
end

function ns.Pool()
	if #S.pool == 0 then ns.Discover() end
	return S.pool
end

-- 重新探测：清掉旧池再来一遍（图鉴接口常在进世界后才就绪，首次可能只探到残缺的一条）。
-- 心跳里若发现"有坐骑但施法通路全废"也会自动调它一次，避免卡死在坏候选上。
function ns.Rediscover()
	S.pool = {}
	S.probed = false
	S.discoverReport = nil
	ns.Discover(true)
	return S.pool
end
ns.Rediscover = ns.Rediscover

---------------------------------------------------------------------------
-- 6. 抑制条件清单（照 AutoMountLite 逐条移植，全部 pcall + 密文守卫）
---------------------------------------------------------------------------
-- 坐骑法术集合（判定「正在上的吟唱」用）
local function MountSpellSet()
	local set = {}
	for _, e in ipairs(ns.Pool()) do
		if e.spellID then set[e.spellID] = true end
	end
	return set
end

-- 吟唱接口：CastingInfo()/UnitCastingInfo("player") 两代名字都试，全量返回打包
local function CastReturns()
	local out = {}
	local ci = Global("CastingInfo")
	if ci then out[#out + 1] = PackRet(ci) end
	local uci = Global("UnitCastingInfo")
	if uci then out[#out + 1] = PackRet(uci, "player") end
	local ch = Global("ChannelInfo")
	if ch then out[#out + 1] = PackRet(ch) end
	local uch = Global("UnitChannelInfo")
	if uch then out[#out + 1] = PackRet(uch, "player") end
	return out
end

-- 正在吟的法术是不是坐骑：只拿返回里的数字对坐骑法术表、字符串对坐骑关键字。
-- 不猜位序（spellID 在第 9 还是第 10 个随版本变，猜错 = 防抖失效）
local function IsCastingMount()
	local set = MountSpellSet()
	for _, boxed in ipairs(CastReturns()) do
		for i = 1, boxed.n do
			local v = boxed[i]
			local n = Num(v)
			if n and set[n] then return true end
			local s = Str(v)
			if s and LooksLikeMount(s) then return true end
		end
	end
	return false
end

local function IsCasting()
	for _, boxed in ipairs(CastReturns()) do
		if boxed.n and boxed.n > 0 and Readable(boxed[1]) ~= nil then return true end
	end
	return false
end
ns.IsCasting = IsCasting
ns.IsCastingMount = IsCastingMount

---------------------------------------------------------------------------
-- 6b. 进食/饮水检测（引导动作，上马会打断恢复）
--   吃喝在 WoW 里是 channel 法术：进食(Eating)/饮水(Drinking)。
--   两路证据：① UNIT_SPELLCAST_CHANNEL_START/STOP 事件参数（一般不加密）
--             ② ChannelInfo/UnitChannelInfo 全量返回的法术名
--   任一命中即视为"正在吃喝"，直到 STOP 或通道消失。
---------------------------------------------------------------------------
local EAT_WORDS = { "进食", "進食", "饮水", "飲水", "喝水", "吃东西", "吃東西",
	"eating", "drinking", "food", "drink", "refreshment", "partake" }

local function LooksLikeConsume(s)
	if type(s) ~= "string" then return false end
	local lower = s:lower()
	for _, w in ipairs(EAT_WORDS) do
		if lower:find(w, 1, true) then return true end
	end
	return false
end

-- 从当前引导状态读证据；返回 命中?, 提示串
local function ChannelConsumeEvidence()
	for _, boxed in ipairs(CastReturns()) do
		for i = 1, boxed.n do
			local v = boxed[i]
			local s = Str(v)
			if s and LooksLikeConsume(s) then return true, "通道:" .. s end
		end
	end
	return false, nil
end

-- 综合判定：事件内存标志优先，其次实时通道探测
local function IsConsuming()
	if not db.eatBlock then return false, nil end
	if S.consuming then return true, S.consumeHint or "事件:通道开始" end
	local hit, hint = ChannelConsumeEvidence()
	if hit then return true, hint end
	return false, nil
end
ns.IsConsuming = IsConsuming
ns.LooksLikeConsume = LooksLikeConsume

local function FrameVisible(name)
	local f = _G[name]
	if type(f) ~= "table" then return false end
	local vis = Readable(Call(f.IsShown, f))
	if vis == nil then vis = Readable(Call(f.IsVisible, f)) end
	return Bool(vis)
end
ns.FrameVisible = FrameVisible

-- 逐条实测；返回 抑制项集合 + 每一项的原始读数（dbg 用）
function ns.Blockers()
	S.now = GetTimeSafe()
	local b, raw = {}, {}

	local mounted = Bool(Call(Global("IsMounted")))
	raw.IsMounted = mounted and "true" or "false"
	if mounted then b.mounted = "已骑乘" end

	local dead = Bool(Call(Global("UnitIsDeadOrGhost"), "player"))
	raw.UnitIsDeadOrGhost = dead and "true" or "false"
	if dead then b.dead = "死亡或幽灵" end

	local combat = Bool(Call(Global("UnitAffectingCombat"), "player"))
	raw.UnitAffectingCombat = combat and "true" or "false"
	S.inCombat = combat
	if combat then b.combat = "战斗中" end

	local casting = IsCasting()
	raw.casting = casting and "true" or "false"
	if casting then
		if IsCastingMount() then
			b.mountCasting = "坐骑吟唱中(不打断)"
		else
			b.casting = "吟唱中"
		end
	end
	if Bool(Call(Global("UnitOnTaxi"), "player")) then b.taxi = "飞行点" end
	if Bool(Call(Global("UnitInVehicle"), "player")) or Bool(Call(Global("UnitUsingVehicle"), "player")) then
		b.vehicle = "载具"
	end
	if Num(Call(Global("GetShapeshiftForm")), 0) > 0 then b.shapeshift = "变形" end
	if Bool(Call(Global("IsStealthed"))) then b.stealth = "潜行" end

	-- 宠物战斗：本服疑似没有 C_PetBattles，问不出来就算不在
	local petFn = Global("C_PetBattles", "IsInBattle")
	if petFn then
		if Bool(Call(petFn)) then b.petbattle = "宠物战斗" end
	end

	if FrameVisible("LootFrame") then b.loot = "拾取框开着" end
	if db.castbarBlock and FrameVisible("CastingBarFrame") then b.castbar = "施法条显示" end

	if Bool(Call(Global("IsFlying"))) then b.flying = "正在飞行" end

	-- 三种"该安静待着"的状态：坐下 / 游泳 / 休息区
	if db.sitBlock and SitFresh() then
		b.sitting = sformat("坐着中(%s)", tostring(S.sitHint or "?"))
	end
	if db.swimBlock and Bool(Call(Global("IsSwimming"))) then b.swimming = "游泳中" end
	if db.restBlock and Bool(Call(Global("IsResting"))) then b.resting = "休息区" end

	-- 进食/饮水是引导动作：上马会打断恢复。事件标志 + 实时通道双证据。
	local consuming, consumeHint = IsConsuming()
	raw.consuming = consuming and "true" or "false"
	if consuming then b.consuming = sformat("进食/饮水中(%s)", tostring(consumeHint or "?")) end

	-- 刚下马是明确意图（捡东西 / 交互 / 看风景）：宽限 delay 秒再考虑上马。
	-- 计时从 Tick 检测到的"骑乘→未骑乘"跳变算起；过期就地清掉，不留残留状态。
	if S.dismountAt then
		local left = db.delay - (S.now - S.dismountAt)
		if left > 0 then
			b.recentDismount = sformat("刚下马(还%.1f秒)", left)
		else
			S.dismountAt = nil
		end
	end

	if db.indoorsBlock and Bool(Call(Global("IsIndoors"))) then b.indoors = "室内(已配阻止)" end
	if db.movingBlock and Bool(Call(Global("IsPlayerMoving"))) then b.moving = "移动中(已配阻止)" end

	if S.paused then b.paused = sformat("连续失败%d次已暂停", S.failStreak) end
	if #ns.Pool() == 0 then b.nospell = "没找到坐骑法术(/whrmount spell <id|名>)" end

	S.blockerRaw = raw
	return b
end

---------------------------------------------------------------------------
-- 7. 计时与冷却
---------------------------------------------------------------------------
-- 允许施法的时刻：脱战(或进世界)时刻 + delay；被打断过则从打断时刻重算
function ns.ReadyAt()
	local base = S.lastCombatEnd
	if S.retime and (not base or S.retime > base) then base = S.retime end
	if not base then return nil end
	return base + db.delay
end

function ns.Evaluate()
	S.now = GetTimeSafe()
	if S.hotkeyPaused then return false, "已临时暂停(按键恢复)" end
	if not db.enabled then return false, "已关闭" end
	local b = ns.Blockers()
	local order = { "paused", "combat", "mounted", "recentDismount", "dead", "flying", "vehicle", "taxi",
		"sitting", "swimming", "resting", "consuming",
		"shapeshift", "stealth", "petbattle", "casting", "mountCasting", "castbar",
		"loot", "indoors", "moving", "nospell" }
	for _, k in ipairs(order) do
		if b[k] then return false, b[k] end
	end
	if S.now - S.lastCast < db.cooldown then
		return false, sformat("冷却中(还%.1f秒)", db.cooldown - (S.now - S.lastCast))
	end
	local ready = ns.ReadyAt()
	if not ready then return false, "还没拿到脱战时刻" end
	if S.now < ready then return false, sformat("脱战未满%.0f秒(还%.1f秒)", db.delay, ready - S.now) end
	return true, "可以上马"
end

---------------------------------------------------------------------------
-- 8. 施放坐骑（核心通路：GatherBot 已实证 pcall(CastSpellByID)/(CastSpellByName)）
---------------------------------------------------------------------------
local function NextEntry()
	local pool = ns.Pool()
	local n = #pool
	if n == 0 then return nil end
	S.cursor = ((S.cursor or 0) % n) + 1
	-- 玩家手配的那条永远优先（包含只给了名字、没反查到 ID 的情况）
	for _, e in ipairs(pool) do
		if e.source == "user" or e.source == "user+pool" or e.source == "user-name" then return e end
	end
	-- 图鉴说“此地不可用”(usable == false) 的先跳过，免得当着面白报错；
	-- nil 是“不知道”（没接口 / 密文），不算不可用，照常候选。
	for k = 1, n do
		local e = pool[((S.cursor + k - 2) % n) + 1]
		if e.usable ~= false then return e end
	end
	-- 全都被标不可用：还是轮流试（可能是本服误报），宁可不骑也不要静默死掉
	return pool[S.cursor]
end

local function CastWithID(spellID)
	if not spellID then return false end
	local byID = Global("C_Spell", "CastSpellByID") or Global("CastSpellByID")
	if byID then
		if Try(byID, spellID) then return true, "CastSpellByID" end
	end
	local cast = Global("C_Spell", "CastSpell")
	if cast then
		if Try(cast, { spellID = spellID }) then return true, "C_Spell.CastSpell" end
	end
	return false
end

local function CastWithName(name)
	local byName = Global("CastSpellByName")
	if byName and name then
		if Try(byName, name) then return true, "CastSpellByName" end
	end
	return false
end

function ns.CastMount()
	local e = NextEntry()
	if not e then
		S.lastCast = GetTimeSafe()
		return false, "没有可用坐骑法术"
	end
	S.now = GetTimeSafe()
	S.lastCast = S.now
	S.castPending = true
	S.castAt = S.now
	local ok, how = false, nil
	-- 本服（无限服 / Midnight 规则）会静默吞掉后台计时器发起的受保护施法：
	-- pcall 照样回 true，但服务端根本没执行。图鉴召唤是本服最正统的召唤通路，优先走它。
	-- 【19:59 事故】路径 B 曾把循环序号 i 当 mountID 塞进 journal（=1），SummonByID(1) 召错/召空，
	-- 且 Try() 只看 pcall 不抛错就当成功 → 假成功。现在只认经 GetMountInfoByID 反问确认(midOK)的 journal。
	local summon = Global("C_MountJournal", "SummonByID")
	-- 【22:04 事故】实机反馈：CastSpellByID(黑狼) 在本服被静默吞，施法发出但永远上不了马。
	-- 同服成熟插件 !Pig 上马走的是 C_MountJournal.SummonByID(0)（0=让服务端自己挑可用坐骑），
	-- 事件驱动调用，实证可用。据此把图鉴召唤提为唯一首选通路。
	-- 顺序：① 经图鉴确认的精确 mountID → ② SummonByID(0) 随机可用坐骑 → ③ 老 CastSpellByID 兜底。
	if not ok and summon and e.journal and e.midOK then
		if Try(summon, e.journal) then ok, how = true, "SummonByID" end
	end
	if not ok and summon then
		-- 0 = 随机召唤一只可用坐骑；不依赖具体 spellID/mountID，本服实证可上马。
		if Try(summon, 0) then ok, how = true, "SummonByID(0)" end
	end
	-- 上面两条图鉴通路都失败才降级（多数服不会走到）。
	if not ok and e.spellID then ok, how = CastWithID(e.spellID) end
	if not ok and e.name then ok, how = CastWithName(e.name) end
	S.castBy = how or "failed"
	ns.RecordCast(e, ok, S.castBy)
	return ok, sformat("%s(%s)", tostring(e.name or e.spellID), S.castBy)
end

-- 施法结果记账：成功发出 ≠ 上马成功，失败靠后面 IsMounted / 事件确认
function ns.RecordCast(entry, ok, how)
	S.lastSpellID = entry and entry.spellID
	S.lastName = entry and entry.name
	if ok then
		-- 接口接受了这次施法（哪怕随后被打断）：不当失败，等结果或等被打断事件
		return
	end
	-- 调用本身失败（越权 / 没学 / spellID 不存在）：重试一百次也没用，算硬失败。
	-- 这里就地结掉 castPending，免得 assumeSecs 到点 MarkFail 再计一次（原实现会双计）。
	S.castPending = false
	S.failStreak = S.failStreak + 1
	S.retime = GetTimeSafe()
	ns.OnFail(how or "cast-blocked")
end

local LOG_MAX = 8

-- 只往固定环形槽里写一条短字符串：槽位复用、不建新表、不累积，内存占用恒定。
local function LogFail(why)
	local stamp = "?"
	local ok, s = pcall(date, "%H:%M:%S")
	if ok and s then stamp = s end
	S.logAt = S.logAt + 1
	S.log[(S.logAt - 1) % LOG_MAX + 1] = sformat("%s %s | %s | %s",
		stamp, tostring(why or "?"), tostring(S.castBy or "-"),
		tostring(S.lastName or S.lastSpellID or "-"))
	if S.logCount < LOG_MAX then S.logCount = S.logCount + 1 end
end
ns.LogFail = LogFail

function ns.ShowLog()
	if S.logCount == 0 then
		ns.Print("失败日志：空（最近没有上马失败）。")
		return
	end
	ns.Print("最近失败记录（仅内存，/reload 清空；新→旧）：")
	for i = 0, S.logCount - 1 do
		local idx = (S.logAt - 1 - i) % LOG_MAX + 1
		ns.Print("  " .. tostring(S.log[idx]))
	end
end

function ns.MarkSuccess()
	S.castPending = false
	S.failStreak = 0
	S.paused = false
end

-- 走到这里的一律是"法术已发出、但没上成"（被打断 / 服务端没给结果）：
-- 进战斗打断、移动施法失败都是正常玩法：不弹公告、不计数、不暂停，
-- 只在内存环形日志里留一条，想看就 /whrmount log。脱战后再等 delay 秒接着试。
-- 真正的硬失败（调用本身被拒：越权 / 没学 / spellID 不存在）由 RecordCast → OnFail 处理。
function ns.MarkFail(why)
	if not S.castPending then return end
	S.castPending = false
	S.retime = GetTimeSafe()
	LogFail(why or "没生效")
	ns.Debug(sformat("上坐骑被打断或没成(%s)，已记入日志，过一会再试。", tostring(why or "?")))
end

function ns.OnFail(why)
	LogFail("硬失败/" .. tostring(why or "?"))
	if S.failStreak >= db.maxFails then
		if not S.paused then
			S.paused = true
			ns.Print(sformat("连续%d次上坐骑没成功(%s)，自动暂停。修好后 /whrmount on 继续。",
				S.failStreak, tostring(why or "被挡或没学该坐骑")))
			if db.soundOnFail then ns.Beep() end
		end
	else
		ns.Debug(sformat("上坐骑未成功(%s)，脱战满%d秒后再试。第%d/%d次",
			tostring(why or "?"), db.delay, S.failStreak, db.maxFails))
	end
end

function ns.Beep()
	local fn = Global("PlaySound") or Global("PlaySoundFile")
	if fn then pcall(fn, "RAID_WARNING", "Master") end
end

---------------------------------------------------------------------------
-- 9. 心跳（真·全自动：不靠按键、不靠点击，纯计时器评估）
---------------------------------------------------------------------------
function ns.Tick()
	S.now = GetTimeSafe()
	if S.hotkeyPaused then
		S.castPending = false
		return false, "已临时暂停"
	end
	local mounted = Bool(Call(Global("IsMounted")))
	if mounted and S.castPending then ns.MarkSuccess() end

	-- 识别"玩家主动下马"：只有骑乘→未骑乘的跳变才算（施法没成功一直没骑上不会误触发）。
	-- 记下时刻后交给 Blockers 的 recentDismount 宽限 delay 秒，够捡东西/交互了。
	if mounted then
		S.wasMounted = true
	elseif S.wasMounted then
		S.wasMounted = false
		S.dismountAt = S.now
	end

	-- 发出去但没见效果：assumeSecs 内既没骑上也没吟唱 = 判失败（不刷错，只记账）
	if S.castPending and (S.now - S.castAt) >= db.assumeSecs then
		if mounted or IsCastingMount() then
			ns.MarkSuccess()
		else
			ns.MarkFail("施法没生效")
		end
	end

	if S.inCombat then
		-- 战斗中滚动重算，脱战后再等 delay 秒
		S.readyBase = S.now
		return
	end

	local want, why = ns.Evaluate()
	if want then
		local ok, info = ns.CastMount()
		if not ok then ns.Debug(sformat("施法被挡：%s", tostring(info))) end
	else
		S.holdReason = why
	end
	return want, why
end

function ns.UpdateEnabled()
	local newTicker = Global("C_Timer", "NewTicker")
	if db.enabled then
		if not newTicker then
			-- 本服这个接口没了（重载 / 降级 / 从未提供）：清掉旧句柄，
			-- 交给小条 OnUpdate 代跑心跳，并让诊断能看出当前走的是哪条路径。
			if ns.ticker then pcall(ns.ticker.Cancel, ns.ticker) end
			ns.ticker = nil
		elseif not ns.ticker then
			local ok, t = pcall(newTicker, 0.5, function() ns.Tick() end)
			if ok and t then ns.ticker = t end
		end
	else
		if ns.ticker then
			pcall(ns.ticker.Cancel, ns.ticker)
			ns.ticker = nil
		end
	end
	if db.enabled then return ns.ticker ~= nil end
	return true
end

---------------------------------------------------------------------------
-- 9b. 一键开关（默认 ALT+Z）：临时暂停 / 恢复
--   只改内存标志 S.hotkeyPaused，不写存档：/reload 后自动回到存档里的 enabled 状态。
--   暂停时掐掉在途施法；恢复时从当前重新起算脱战计时，免得刚恢复就立刻上马。
---------------------------------------------------------------------------
local function ParseCombo(combo)
	local s = Str(combo)
	if not s then return nil end
	s = s:upper():gsub("%s+", "")
	s = s:gsub("%+", "-")   -- 兼容 ALT+Z / CTRL+SHIFT+M 的 + 写法：统一成 - 再拆
	if s == "" or s == "OFF" or s == "NONE" then return nil end
	local ctrl = s:find("CTRL", 1, true) ~= nil
	local alt = s:find("ALT", 1, true) ~= nil
	local shift = s:find("SHIFT", 1, true) ~= nil
	local main = s:match("([^%-]+)$")
	if not main or main == "ALT" or main == "CTRL" or main == "SHIFT" then return nil end
	-- 必须带修饰键：单个字母会吞掉正常打字，不给用
	if not (ctrl or alt or shift) then return nil end
	return { ctrl = ctrl, alt = alt, shift = shift, key = main }
end
ns.ParseCombo = ParseCombo

local function FormatCombo(c)
	local parts = {}
	if c.ctrl then parts[#parts + 1] = "CTRL" end
	if c.alt then parts[#parts + 1] = "ALT" end
	if c.shift then parts[#parts + 1] = "SHIFT" end
	parts[#parts + 1] = c.key
	return tconcat(parts, "-")
end
ns.FormatCombo = FormatCombo

local function ComboMatches(key)
	local combo = ParseCombo(db.hotkey)
	if not combo then return false end
	local k = Str(key)
	if not k then return false end
	if k:upper() ~= combo.key then return false end
	local altDown = Bool(Call(Global("IsAltKeyDown")))
	local ctrlDown = Bool(Call(Global("IsControlKeyDown")))
	local shiftDown = Bool(Call(Global("IsShiftKeyDown")))
	return altDown == combo.alt and ctrlDown == combo.ctrl and shiftDown == combo.shift
end

-- force = true 强制暂停 / false 强制恢复 / nil 切换
function ns.ToggleHotkey(force)
	local paused
	if force == true then paused = true
	elseif force == false then paused = false
	else paused = not S.hotkeyPaused end
	S.hotkeyPaused = paused
	if paused then
		S.castPending = false       -- 掐掉在途施法，暂停期间不再判定成败
		ns.Paint()
		ns.Print("自动上坐骑已临时暂停（按 " .. tostring(db.hotkey or "快捷键") .. " 恢复）。")
	else
		S.lastCombatEnd = GetTimeSafe()  -- 恢复后重新等 delay 秒，不立刻上马
		S.retime = nil
		S.castPending = false
		ns.Paint()
		if not db.enabled then
			ns.Print("一键开关已恢复，但总开关还是关的：/whrmount on 才会真正自动上马。")
		else
			ns.Print("自动上坐骑已恢复：脱战满 " .. db.delay .. " 秒自动上马。")
		end
	end
	return paused
end

-- 一键开关的快捷键：SecureActionButton + OverrideBinding。
-- 为什么不用 OnKeyDown + SetPropagateKeyboardInput？
--   10.1.5 起 SetPropagateKeyboardInput 被标记为 restricted，战斗中不允许 insecure 代码调用；
--   一按 ALT+Z 就触发 ADDON_ACTION_BLOCKED（且 pcall 也挡不住安全系统报错）。
--   安全按钮走硬件绑定，战斗中完全合法；OverrideBinding 优先级高于动作条，
--   按 ALT+Z 不会再顺手放 Z 技能。
local toggleBtn
local boundKey
local pendingBind = false

local function ApplyHotkeyBinding()
	if not toggleBtn then return end
	if type(_G.InCombatLockdown) == "function" and _G.InCombatLockdown() then
		pendingBind = true
		return
	end
	pendingBind = false
	if boundKey then
		pcall(_G.ClearOverrideBindings, toggleBtn)
		boundKey = nil
	end
	local combo = ParseCombo(db.hotkey)
	if not combo then return end
	local keyName = FormatCombo(combo)
	local ok = pcall(_G.SetOverrideBindingClick, toggleBtn, true, keyName, "whrMountToggleButton")
	if ok then boundKey = keyName end
end
ns.ApplyHotkeyBinding = ApplyHotkeyBinding

function ns.SetupHotkey()
	if toggleBtn then return toggleBtn end
	if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" then return nil end
	local ok, btn = pcall(_G.CreateFrame, "Button", "whrMountToggleButton", _G.UIParent, "SecureActionButtonTemplate")
	if not ok or type(btn) ~= "table" then return nil end
	btn:RegisterForClicks("AnyDown")
	btn:SetAttribute("type", "macro")
	btn:SetAttribute("macrotext", "/whrmount toggle")
	btn:SetSize(1, 1)
	btn:SetPoint("TOPLEFT", _G.UIParent, "TOPLEFT", -100, -100)
	toggleBtn = btn
	ApplyHotkeyBinding()
	return btn
end

-- 脱战后补上战斗中未能应用的改键
function ns.ApplyPendingHotkey()
	if pendingBind then ApplyHotkeyBinding() end
end

---------------------------------------------------------------------------
-- 10. 输出
---------------------------------------------------------------------------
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
	-- 无限服的 print() 本身就写默认聊天框；再手动 AddMessage 一次会每条刷两遍。
	-- 只走一条：优先 print（本服实证可用），没有才退回 AddMessage。
	local dump = Global("print")
	if dump then
		pcall(dump, line)
	else
		local frame = _G.DEFAULT_CHAT_FRAME
		if type(frame) == "table" and type(frame.AddMessage) == "function" then
			pcall(frame.AddMessage, frame, line)
		end
	end
	return line
end

function ns.Debug(...)
	if not db.debug then return end
	return ns.Print(...)
end

---------------------------------------------------------------------------
-- 11. 下马（dismiss：本服疑似没有 Dismiss，实测逐级降级）
---------------------------------------------------------------------------
function ns.Dismiss()
	local dismiss = Global("C_MountJournal", "Dismiss")
	if dismiss and Try(dismiss) then
		ns.Print("已用 C_MountJournal.Dismiss 下马。")
		return true, "Dismiss"
	end
	-- 没有 Dismiss：退回到已学坐骑的「取消骑乘」法术，没有就提示手动下马
	local summon = Global("C_MountJournal", "SummonByID")
	local mountedID = Global("C_MountJournal", "GetMountedSummon")
	if summon and mountedID then
		local mid = Num(Call(mountedID))
		if mid and Try(summon, mid) then
			ns.Print("用 SummonByID 再召一次达成下马。")
			return true, "SummonByID"
		end
	end
	ns.Print("本服没找到可用的下马接口，请手动下马（待实机确认）。")
	return false, "no-api"
end

---------------------------------------------------------------------------
-- 12. 状态小条（/whrmount move|lock）
---------------------------------------------------------------------------
local bar
ns.TICK = 0.5
local acc = 0

function ns.Bar()
	if bar then return bar end
	if type(_G.CreateFrame) ~= "function" or type(_G.UIParent) ~= "table" then return nil end
	local f = _G.CreateFrame("Frame", "whrMountBar", _G.UIParent)
	f:SetSize(230, 26)
	f:SetFrameStrata("MEDIUM")
	f:SetMovable(true)
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetClampedToScreen(true)

	local txt = f:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	txt:SetPoint("LEFT", f, "LEFT", 6, 0)
	txt:SetText("whrMount")
	f.textString = txt   -- SetText/Paint 靠它刷新状态文字（原来漏存，文字一直卡在初始值）

	bar = f
	ns.ApplyPos()
	ns.ApplyLock()
	f:SetScript("OnDragStart", function(self)
		if Locked() or db.locked then return end
		self:StartMoving()
	end)
	f:SetScript("OnDragStop", function(self)
		if self.StopMovingOrSize then self:StopMovingOrSize() end
		local point, _, _, x, y = self:GetPoint()
		point = Str(point)
		if point then db.point = point end
		if Num(x) then db.x = Num(x) end
		if Num(y) then db.y = Num(y) end
		ns.Paint()
	end)
	f:SetScript("OnUpdate", function(_, elapsed)
		acc = acc + (Num(elapsed) or 0)
		if acc < ns.TICK then return end
		acc = 0
		-- 心跳优先给 C_Timer.NewTicker；本服没那个接口时才由小条代跑，避免双重心跳
		if not ns.ticker then ns.Tick() end
		ns.Paint()
	end)
	f:SetScript("OnEvent", function(_, event, ...)
		ns.OnEvent(event, ...)
	end)
	return bar
end

-- 把存库里的位置装回小条（/reload 后不跑位）
function ns.ApplyPos()
	if not bar or Locked() then return false end
	local point = Str(db.point)
	if not point then return false end
	return Try(bar.SetPoint, bar, point, _G.UIParent, Num(db.x, 0), Num(db.y, 0))
end

-- 锁住 = 不再接受鼠标（也不改其它 protected 属性）
function ns.ApplyLock()
	if not bar then return false end
	return Try(bar.EnableMouse, bar, not Bool(db.locked))
end

function ns.SetText(t)
	if not bar then return nil end
	if Locked() then return nil end
	local txt = bar.textString or bar.label
	if type(txt) == "table" and txt.SetText then
		pcall(txt.SetText, txt, tostring(t))
	end
	return t
end

function ns.Paint()
	if not bar then return nil end
	local want, why = ns.Evaluate()
	local line
	if S.hotkeyPaused then line = "已临时暂停(按" .. tostring(db.hotkey or "?") .. "恢复)"
	elseif not db.enabled then line = "已关闭"
	elseif want then line = sformat("准备上马(脱战满%d秒)", db.delay)
	else line = tostring(why) end
	S.paint = line
	return ns.SetText(line)
end

---------------------------------------------------------------------------
-- 13. 事件
---------------------------------------------------------------------------
function ns.OnEvent(event, a1, a2, a3)
	S.now = GetTimeSafe()
	-- 坐姿推断（DoEmote hook 之外的两条事件证据链）
	if type(ns.OnSitEvent) == "function" then
		pcall(ns.OnSitEvent, event, a1, a2, a3)
	end
	if event == "PLAYER_REGEN_DISABLED" then
		S.inCombat = true
		S.lastCombatEnd = nil
		if S.castPending then ns.MarkFail("进战斗打断") end
	elseif event == "PLAYER_REGEN_ENABLED" then
		S.inCombat = false
		S.lastCombatEnd = S.now      -- 硬性需求的计时起点
		S.retime = nil
		if type(ns.ApplyPendingHotkey) == "function" then ns.ApplyPendingHotkey() end
	elseif event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_ALIVE" or event == "PLAYER_UNGHOST" then
		S.lastCombatEnd = S.now
		ns.Probe(true)
		ns.Discover(true)
	elseif event == "PLAYER_MOUNT_DISPLAY_CHANGED" then
		if Bool(Call(Global("IsMounted"))) then ns.MarkSuccess() end
	elseif event == "UNIT_SPELLCAST_START" or event == "UNIT_SPELLCAST_SENT" then
		if a1 == "player" then
			local id = Num(a3)
			if id and MountSpellSet()[id] then
				S.castPending = true
				S.castAt = S.now
			end
		end
	elseif event == "UNIT_SPELLCAST_SUCCEEDED" then
		if a1 == "player" then
			local id = Num(a3)
			if (id and MountSpellSet()[id]) or LooksLikeMount(a2) then
				ns.MarkSuccess()
				if id then db.spellID = id end
			end
		end
	elseif event == "UNIT_SPELLCAST_INTERRUPTED" or event == "UNIT_SPELLCAST_STOP"
		or event == "UNIT_SPELLCAST_FAILED" or event == "UNIT_SPELLCAST_DELAYED" then
		if a1 == "player" then
			local id = Num(a3)
			local mine = (id and MountSpellSet()[id]) or LooksLikeMount(a2)
			if mine and S.castPending then ns.MarkFail(tostring(event)) end
			-- 进食/饮水通道结束：任何 STOP 类事件都清掉标志（吃喝只有一条通道，不会误伤）
			if S.consuming then
				S.consuming = false
				S.consumeHint = nil
				S.retime = S.now   -- 吃喝完重新起算 delay，别刚咽下去就上马
			end
		end
	elseif event == "UNIT_SPELLCAST_CHANNEL_START" then
		if a1 == "player" and type(ns.LooksLikeConsume) == "function" then
			-- 事件参数 a2=法术名 a3=spellID；任一像吃喝就记标志
			if LooksLikeMount(a2) == false and (ns.LooksLikeConsume(a2) or ns.LooksLikeConsume(Str(a3))) then
				S.consuming = true
				S.consumeHint = "通道开始:" .. tostring(Str(a2) or Str(a3) or "?")
				S.retime = S.now
				ns.Debug("检测到进食/饮水通道开始:", S.consumeHint)
			end
		end
	elseif event == "UNIT_SPELLCAST_CHANNEL_STOP" then
		if a1 == "player" and S.consuming then
			S.consuming = false
			S.consumeHint = nil
			S.retime = S.now
			ns.Debug("进食/饮水通道结束")
		end
	end
	if S.inCombat then S.readyBase = S.now end
end

---------------------------------------------------------------------------
-- 14. 斜杠命令 /whrmount
---------------------------------------------------------------------------
function ns.CmdList()
	local pool = ns.Pool()
	if #pool == 0 then
		ns.Print("没探到坐骑法术。三条降级路径都没出货，请用 /whrmount spell <法术ID> 手配。")
		for _, line in ipairs(S.discoverReport or {}) do ns.Print("  " .. line) end
		return 0
	end
	ns.Print(sformat("探到 %d 条候选坐骑法术：", #pool))
	for i, e in ipairs(pool) do
		ns.Print(sformat("  %d) %s ID=%s 图鉴=%s 来源=%s",
			i, tostring(e.name or "?"), tostring(e.spellID), tostring(e.journal), tostring(e.source)))
	end
	return #pool
end

function ns.Dbg()
	local probe = ns.Probe(true)
	-- 先打发现链：本服到底靠哪条路径认出坐骑（头号未知项，必须一眼看到）
	ns.Print("发现路径 = " .. tostring(ns.discoveredBy or S.discoveredBy or "未知"))
	for _, line in ipairs(S.discoverReport or {}) do ns.Print("  " .. line) end
	local pool = ns.Pool()
	ns.Print("候选坐骑 " .. #pool .. " 条：")
	for i, e in ipairs(pool) do
		ns.Print(sformat("  %d) %s spellID=%s 图鉴=%s 来源=%s usable=%s",
			i, tostring(e.name or "?"), tostring(e.spellID), tostring(e.journal),
			tostring(e.source), tostring(e.usable)))
	end
	if #pool == 0 then
		ns.Print("  → 一条都没探到：用 /whrmount spell <法术ID> 手配")
	end
	local missing = {}
	for k, v in pairs(probe) do
		if not v then missing[#missing + 1] = k end
	end
	table.sort(missing)
	ns.Print("接口实测 缺失: " .. (tconcat(missing, ",") ~= "" and tconcat(missing, ",") or "无"))
	ns.Blockers()
	local parts = {}
	for k, v in pairs(S.blockerRaw or {}) do parts[#parts + 1] = k .. "=" .. tostring(v) end
	table.sort(parts)
	ns.Print("原始读数 " .. tconcat(parts, " "))
	local b = ns.Blockers()
	local why = {}
	for k, v in pairs(b) do why[#why + 1] = k .. ":" .. v end
	table.sort(why)
	local want, reason = ns.Evaluate()
	ns.Print(sformat("上马判定=%s 原因=%s 脱战满需%d秒 冷却窗口%d秒 脱战时刻=%s 计时起点=%s 连续失败=%d 暂停=%s",
		tostring(want), tostring(reason), db.delay, db.cooldown,
		tostring(S.lastCombatEnd), tostring(ns.ReadyAt()), S.failStreak, tostring(S.paused)))
	ns.Print("抑制项 " .. (tconcat(why, " ") ~= "" and tconcat(why, " ") or "无"))
	ns.ShowLog()
	return want, reason
end

function ns.SetSpell(arg)
	local id = tonumber(arg)
	if id then
		db.spellID = id
		db.spellName = SpellName(id)
		S.pool = {}
		ns.Discover(true)
		ns.Print(sformat("坐骑法术 = ID %s (%s)", tostring(id), tostring(db.spellName or "名字未知")))
		return true
	end
	-- 按名字在候选池里找
	for _, e in ipairs(ns.Pool()) do
		if e.name == arg then
			db.spellID = e.spellID
			db.spellName = e.name
			ns.Print(sformat("坐骑法术 = %s (ID %s)", tostring(e.name), tostring(e.spellID)))
			return true
		end
	end
	db.spellName = arg
	db.spellID = nil
	S.pool = {}
	ns.Discover(true)
	ns.Print(sformat("坐骑法术名 = %s（ID 没反查到，施法走 CastSpellByName）", tostring(arg)))
	return false
end

local USAGE = {
	"/whrmount on|off                开/关（默认开，写存档）",
	"/whrmount toggle                按一下临时暂停、再按一下恢复",
	"/whrmount key <组合键|off>      一键开关按键（ALT-Z 或 ALT+Z；off=禁用）",
	"/whrmount delay <秒>            脱战多久后上马（默认 6）",
	"/whrmount cd <秒>               施法冷却窗口（默认 8）",
	"/whrmount spell <ID或名字>       指定坐骑法术",
	"/whrmount list                  列出探到的坐骑法术",
	"/whrmount rediscover            重新探测（图鉴接口晚就绪时刷新）",
	"/whrmount dismiss               手动下马",
	"/whrmount move | lock           挪/锁状态小条",
	"/whrmount reset                 恢复默认设置",
	"/whrmount eat on|off            进食/饮水中阻止上马（默认 on，防止打断吃喝恢复）",
	"/whrmount dbg                   打印当前所有抑制条件实测值（含最近失败日志）",
	"/whrmount log                   查看最近失败记录（不刷屏，需要时才查）",
	"/whrmount debug on|off          后台诊断输出（默认 off：被挡时不刷错）",
	"/whrmount fails <次数>          连续失败多少次后暂停（默认 5）",
		"/whrmount indoors on|off        室内要不要阻止（默认 off）",
		"/whrmount moving on|off         移动中要不要阻止（默认 on）",
		"/whrmount castbar on|off        施法条可见时阻止（默认 on；本服若常驻可见就 off）",
		"/whrmount sit on|off            坐下时阻止（默认 on，无API靠推断）",
		"/whrmount swim on|off           游泳时阻止（默认 on）",
		"/whrmount rest on|off           休息区阻止（默认 on）",
}

function ns.Handler(line)
	local msg = Str(line) or ""
	local cmd, rest = msg:match("^(%S+)%s*(.*)$")
	cmd = (strlower(cmd or "") or "")
	rest = Str(rest) or ""
	if cmd == "" or cmd == "help" or cmd == "?" then
		ns.Print("用法：")
		for _, u in ipairs(USAGE) do ns.Print("  " .. u) end
		return
	elseif cmd == "toggle" or cmd == "hotkey" then
		ns.ToggleHotkey()
	elseif cmd == "key" then
		if rest == "" then
			ns.Print("一键开关 = " .. tostring(db.hotkey or "未设置")
				.. "（写法 ALT-Z 或 ALT+Z / CTRL-SHIFT-M；off=禁用），当前="
				.. (S.hotkeyPaused and "临时暂停" or "执行中"))
		elseif rest == "off" or rest == "none" then
			db.hotkey = "OFF"
			S.hotkeyPaused = false
			if type(ns.ApplyHotkeyBinding) == "function" then ns.ApplyHotkeyBinding() end
			ns.Paint()
			ns.Print("一键开关已禁用；仍可用 /whrmount on|off 管理。")
		else
			local combo = ParseCombo(rest)
			if not combo then
				ns.Print("组合键写法不对：ALT-Z 或 ALT+Z / CTRL-SHIFT-M / SHIFT-SPACE；off=禁用。")
			else
				db.hotkey = FormatCombo(combo)
				S.hotkeyPaused = false
				if type(ns.ApplyHotkeyBinding) == "function" then ns.ApplyHotkeyBinding() end
				ns.Paint()
				ns.Print("一键开关 = " .. db.hotkey .. "（临时暂停/恢复，不写死开关状态）")
			end
		end
	elseif cmd == "on" then
		db.enabled = true
		S.paused = false
		S.failStreak = 0
		S.lastCombatEnd = S.lastCombatEnd or GetTimeSafe()
		ns.UpdateEnabled()
		ns.Print("自动上坐骑已开启：脱战满 " .. db.delay .. " 秒自动上马。")
	elseif cmd == "off" then
		db.enabled = false
		ns.UpdateEnabled()
		ns.Print("自动上坐骑已关闭。")
	elseif cmd == "delay" then
		local n = tonumber(rest)
		if n then
			db.delay = mathMax(0, mathMin(120, n))
			ns.Print("脱战等待 = " .. db.delay .. " 秒")
		else
			ns.Print("当前脱战等待 = " .. db.delay .. " 秒；用法 /whrmount delay 6")
		end
	elseif cmd == "cd" or cmd == "cooldown" then
		local n = tonumber(rest)
		if n then
			db.cooldown = mathMax(0, mathMin(120, n))
			ns.Print("施法冷却窗口 = " .. db.cooldown .. " 秒")
		else
			ns.Print("当前冷却窗口 = " .. db.cooldown .. " 秒；用法 /whrmount cd 8")
		end
	elseif cmd == "fails" or cmd == "maxfails" then
		local n = tonumber(rest)
		if n then
			db.maxFails = mathMax(1, mathMin(50, n))
			S.paused = false
			S.failStreak = 0
			ns.Print("连续失败上限 = " .. db.maxFails .. " 次")
		else
			ns.Print("当前连续失败上限 = " .. db.maxFails)
		end
	elseif cmd == "indoors" then
		db.indoorsBlock = (rest == "on" or rest == "1" or rest == "true")
		ns.Print("室内阻止上马 = " .. tostring(db.indoorsBlock))
	elseif cmd == "moving" then
		db.movingBlock = (rest == "on" or rest == "1" or rest == "true")
		ns.Print("移动中阻止上马 = " .. tostring(db.movingBlock))
	elseif cmd == "castbar" then
		db.castbarBlock = (rest == "on" or rest == "1" or rest == "true")
		ns.Print("施法条阻止上马 = " .. tostring(db.castbarBlock))
	elseif cmd == "sit" then
		db.sitBlock = (rest == "on" or rest == "1" or rest == "true")
		ns.Print("坐下时阻止上马 = " .. tostring(db.sitBlock) .. "（当前推断=" .. (SitFresh() and "坐着" or "站着") .. "）")
	elseif cmd == "swim" then
		db.swimBlock = (rest == "on" or rest == "1" or rest == "true")
		ns.Print("游泳时阻止上马 = " .. tostring(db.swimBlock))
	elseif cmd == "rest" then
		db.restBlock = (rest == "on" or rest == "1" or rest == "true")
		ns.Print("休息区阻止上马 = " .. tostring(db.restBlock))
	elseif cmd == "eat" then
		db.eatBlock = (rest == "on" or rest == "1" or rest == "true" or rest == "")
		ns.Print("进食/饮水中阻止上马 = " .. tostring(db.eatBlock)
			.. "（当前=" .. (S.consuming and "进食中" or "未在吃喝") .. "）")
	elseif cmd == "spell" then
		if rest == "" then
			ns.Print("当前坐骑法术 = " .. tostring(db.spellID or db.spellName or "自动探测"))
		else
			ns.SetSpell(rest)
		end
	elseif cmd == "rediscover" or cmd == "rescan" then
		local pool = ns.Rediscover()
		ns.Print(sformat("重新探测完成：收录 %d 条（路径=%s）", #pool, tostring(S.discoveredBy or "?")))
		for _, line in ipairs(S.discoverReport or {}) do ns.Print("  " .. line) end
		if ns.CmdList then ns.CmdList() end
	elseif cmd == "list" then
		ns.CmdList()
	elseif cmd == "dismiss" then
		ns.Dismiss()
	elseif cmd == "move" then
		if Locked() then
			ns.Print("战斗中不能挪小条，先脱战。")
			return
		end
		local f = ns.Bar()
		if not f then
			ns.Print("建不出小条，本服 CreateFrame 有问题。")
		else
			db.locked = false
			ns.ApplyLock()
			ns.Print("拖动小条摆位置，松手自动记下来；/whrmount lock 锁上。")
		end
	elseif cmd == "lock" or cmd == "unlock" then
		if Locked() then
			ns.Print("战斗中不能改小条锁定状态，先脱战。")
			return
		end
		db.locked = (cmd == "lock")
		ns.ApplyLock()
		ns.Print(db.locked and "小条已锁定（/whrmount move 可再拖）。" or "小条已解锁。")
	elseif cmd == "log" or cmd == "logs" then
		ns.ShowLog()
	elseif cmd == "dbg" or cmd == "debug" then
		if cmd == "debug" and rest ~= "" then
			db.debug = (rest == "on" or rest == "1" or rest == "true")
			ns.Print("诊断输出 = " .. tostring(db.debug))
		else
			ns.Dbg()
		end
	elseif cmd == "reset" then
		for k in pairs(db) do db[k] = nil end
		ns.ApplyDefaults()
		S.pool = {}
		S.failStreak = 0
		S.paused = false
		S.hotkeyPaused = false
		S.log, S.logAt, S.logCount = {}, 0, 0
		S.wasMounted, S.dismountAt = false, nil
		ns.Discover(true)
		ns.UpdateEnabled()
		ns.Print("已恢复默认：delay=" .. db.delay .. " cd=" .. db.cooldown
			.. " maxFails=" .. db.maxFails .. " indoors=" .. tostring(db.indoorsBlock)
			.. " moving=" .. tostring(db.movingBlock)
			.. " castbar=" .. tostring(db.castbarBlock))
	else
		ns.Print("不认识这条命令: " .. cmd .. "，/whrmount help 看用法。")
	end
end

---------------------------------------------------------------------------
-- 15. 启动
---------------------------------------------------------------------------
function ns.Init()
	ns.ApplyDefaults()
	ns.HookDoEmote()   -- 坐下检测主证据链：包住 DoEmote，抓 /sit /stand 的 token
	ns.Probe(true)
	ns.Discover()
	ns.Bar()
	ns.ApplyPos()
	ns.ApplyLock()
	ns.SetupHotkey()                  -- 一键开关：默认 ALT+Z 临时暂停/恢复
	S.lastCombatEnd = GetTimeSafe()   -- 进世界就评估：脱战满 delay 秒照样自动上马
end

function ns.Start()
	local f = ns.Bar()
	if f and f.RegisterEvent then
		for _, e in ipairs({
			"PLAYER_REGEN_ENABLED", "PLAYER_REGEN_DISABLED", "PLAYER_ENTERING_WORLD",
			"PLAYER_ALIVE", "PLAYER_UNGHOST", "PLAYER_MOUNT_DISPLAY_CHANGED",
			"UNIT_SPELLCAST_START", "UNIT_SPELLCAST_SENT", "UNIT_SPELLCAST_SUCCEEDED",
			"UNIT_SPELLCAST_INTERRUPTED", "UNIT_SPELLCAST_STOP", "UNIT_SPELLCAST_FAILED",
			"UNIT_SPELLCAST_DELAYED", "UNIT_SPELLCAST_CHANNEL_START", "UNIT_SPELLCAST_CHANNEL_STOP",
			"UI_ERROR_MESSAGE", "CHAT_MSG_EMOTE",
		}) do
			pcall(f.RegisterEvent, f, e)      -- 只用 RegisterEvent，不碰 RegisterUnitEvent
		end
	end
	if type(_G.SlashCmdList) == "table" then
		_G.SLASH_WHRMOUNT1 = "/whrmount"
_G.SLASH_WHRMOUNT9 = "/上马"
		_G.SLASH_WHRMOUNT2 = "/wmp"
		_G.SlashCmdList.WHRMOUNT = ns.Handler
	end
	ns.UpdateEnabled()
	ns.Print(sformat("%s 已加载。脱战满 %d 秒自动上坐骑；按 %s 临时暂停/恢复。/whrmount help 看用法。",
		ns.version, db.delay, tostring(db.hotkey or "?")))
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
