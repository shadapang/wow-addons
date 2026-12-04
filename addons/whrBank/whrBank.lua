-- whrBank : 背包 / 银行一键整理（自研独立插件）
-- 目标客户端：魔兽无限服 (Interface 16001)。不依赖 !Pig、不依赖 LibStub / Ace、不依赖 Deadeye。
-- 算法骨架参考暴雪公开示例 SortBags：先同类合堆，再按 item class / subclass 分组排布；
-- 专属袋（箭袋 / 专业袋）只收对应类型，带过滤旗标的包优先收对应类型，灰色垃圾集中到后面。
-- 接口全部现取（不快照）、一律 pcall + issecretvalue 守卫；挪物品是受保护动作，战斗中不做。

local ADDON, ns = ...
if type(ns) ~= "table" then ns = {} end
ns.ADDON = ADDON
ns.title = "|cffffd100whrBank|r"
ns.version = "1.0.0"

local strmatch = string.match
local sformat = string.format
local sgsub = string.gsub
local slower = string.lower
local tostring = tostring
local tonumber = tonumber
local type = type
local pcall = pcall
local ipairs = ipairs
local pairs = pairs
local select = select
local tinsert = table.insert
local tsort = table.sort
local tconcat = table.concat
local mathMax, mathMin = math.max, math.min

---------------------------------------------------------------------------
-- 0. 密文安全层：本服老全局可能已删，也可能返回 secret 值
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
	-- 密文值连跟 0 比较都不允许，用这个探针兜住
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
	if n then return n end
	return fallback
end

local function Str(value)
	if type(value) ~= "string" then return nil end
	if IsSecret(value) then return nil end
	return value
end

local function Bool(value)
	if value == nil then return false end
	if IsSecret(value) then return false end
	return value and true or false
end

local pack = table.pack or function(...) return { n = select("#", ...), ... } end
local unpack = table.unpack or unpack

-- 调用可能不存在 / 可能报错的接口：出错就当它没返回，绝不炸插件
local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, results = pcall(function(...) return pack(fn(...)) end, ...)
	if not ok or type(results) ~= "table" then return nil end
	return unpack(results, 1, results.n)
end

local function F(t, name, t2, name2)
	if type(name) == "string" and type(t) == "table" and type(t[name]) == "function" then return t[name] end
	if type(name2) == "string" and type(t2) == "table" and type(t2[name2]) == "function" then return t2[name2] end
	return nil
end

ns.IsSecret, ns.Readable, ns.Num, ns.Str, ns.Bool, ns.Call = IsSecret, Readable, Num, Str, Bool, Call

---------------------------------------------------------------------------
-- 1. 接口表：每次用时现取（本服 C_* 命名空间加载时可能还没填，快照会永久禁用功能）
---------------------------------------------------------------------------
local ASPEC = {
	NumSlots = { "C_Container", "GetContainerNumSlots", nil, "GetContainerNumSlots" },
	FreeSlots = { "C_Container", "GetContainerNumFreeSlots", nil, "GetContainerNumFreeSlots" },
	ItemInfo = { "C_Container", "GetContainerItemInfo", nil, "GetContainerItemInfo" },
	ItemID = { "C_Container", "GetContainerItemID", nil, "GetContainerItemID" },
	ItemLink = { "C_Container", "GetContainerItemLink", nil, "GetContainerItemLink" },
	QuestInfo = { "C_Container", "GetContainerItemQuestInfo", nil, "GetContainerItemQuestInfo" },
	BagName = { "C_Container", "GetBagName", nil, "GetBagName" },
	BagFlag = { "C_Container", "GetBagSlotFlag", nil, "GetBagSlotFlag" },
	PickupItem = { "C_Container", "PickupContainerItem", nil, "PickupContainerItem" },
	ClearCursor = { nil, "ClearCursor" },
	HasCursor = { nil, "CursorHasItem" },
	Combat = { nil, "InCombatLockdown" },
	GetItemInfo = { "C_Item", "GetItemInfo", nil, "GetItemInfo" },
	ItemInstant = { "C_Item", "GetItemInfoInstant", nil, "GetItemInfoInstant" },
	RequestItem = { "C_Item", "RequestLoadItemDataByID", nil, "RequestLoadItemDataByID" },
	ItemQuality = { "C_Item", "GetItemQualityByID", nil, "GetItemQualityByID" },
}

local A = setmetatable({}, {
	__index = function(_, key)
		local spec = ASPEC[key]
		if type(spec) ~= "table" then return nil end
		local t1 = (spec[1] == nil) and _G or _G[spec[1]]
		local t2 = (spec[3] == nil) and _G or _G[spec[3]]
		return F(t1, spec[2], t2, spec[4])
	end,
})
ns.A = A

function ns.HasAPI(key)
	return type(A[key]) == "function"
end

---------------------------------------------------------------------------
-- 2. 客户端常量：只信客户端真的给出的值，兜底值也记下来给诊断看
---------------------------------------------------------------------------
-- 返回 value, real（real = 客户端自己定义了这个常量；false = 我们兜底的经典值）
local function CONST(name, fallback)
	local v = Num(Readable(_G[name]))
	if v ~= nil then return v, true end
	return fallback, false
end

local function ENUM(nsName, key, fallback)
	local e = _G.Enum
	if type(e) == "table" then
		local sub = e[nsName]
		if type(sub) == "table" then
			local v = Num(Readable(sub[key]))
			if v ~= nil then return v, true end
		end
	end
	return fallback, false
end
ns.CONST, ns.ENUM = CONST, ENUM

local function constTable(rows)
	local out = {}
	for _, row in ipairs(rows) do
		local out_key = row[5] or row[1]
		local v, real = CONST(row[1], row[2])
		if not real and row[3] then
			local ev, ereal = ENUM(row[3], row[4], row[2])
			if ereal then
				v, real = ev, true
			end
		end
		out[out_key] = { v = v, real = real }
	end
	return out
end

local CLS, FLAGS, BAGTYPE

function ns.Classes()
	if not CLS then
		CLS = constTable({
			{ "LE_ITEM_CLASS_CONTAINER", 1, "ItemClass", "Container", "container" },
			{ "LE_ITEM_CLASS_WEAPON", 2, "ItemClass", "Weapon", "weapon" },
			{ "LE_ITEM_CLASS_GEM", 3, "ItemClass", "Gem", "gem" },
			{ "LE_ITEM_CLASS_ARMOR", 4, "ItemClass", "Armor", "armor" },
			{ "LE_ITEM_CLASS_REAGENT", 5, "ItemClass", "Reagent", "reagent" },
			{ "LE_ITEM_CLASS_PROJECTILE", 6, "ItemClass", "Projectile", "projectile" },
			{ "LE_ITEM_CLASS_TRADEGOODS", 7, "ItemClass", "Tradegoods", "tradegoods" },
			{ "LE_ITEM_CLASS_RECIPE", 8, "ItemClass", "Recipe", "recipe" },
			{ "LE_ITEM_CLASS_QUESTITEM", 12, "ItemClass", "Questitem", "quest" },
			{ "LE_ITEM_CLASS_KEY", 13, "ItemClass", "Key", "key" },
			{ "LE_ITEM_CLASS_MISCELLANEOUS", 15, "ItemClass", "Miscellaneous", "misc" },
			{ "LE_ITEM_QUALITY_POOR", 0, "ItemQuality", "Poor", "poor" },
			{ "LE_ITEM_BIND_QUEST", 4, nil, nil, "bindQuest" },
		})
	end
	return CLS
end

function ns.CLS(key)
	local c = ns.Classes()[key]
	return c and c.v
end

function ns.FilterFlags()
	if not FLAGS then
		FLAGS = constTable({
			{ "LE_BAG_FILTER_FLAG_EQUIPMENT", 1, "BagFilter", "Equipment", "equipment" },
			{ "LE_BAG_FILTER_FLAG_CONSUMABLES", 2, "BagFilter", "Consumables", "consumables" },
			{ "LE_BAG_FILTER_FLAG_CONTAINERS", 3, "BagFilter", "Containers", "containers" },
			{ "LE_BAG_FILTER_FLAG_TRADE_GOODS", 4, "BagFilter", "TradeGoods", "tradegoods" },
			{ "LE_BAG_FILTER_FLAG_JUNK", 5, "BagFilter", "Junk", "junk" },
			{ "LE_BAG_FILTER_FLAG_REAGENTS", 6, "BagFilter", "Reagents", "reagents" },
			{ "LE_BAG_FILTER_FLAG_IGNORE_CLEANUP", 7, "BagFilter", "IgnoreCleanup", "ignore" },
		})
	end
	return FLAGS
end

function ns.BagTypes()
	if not BAGTYPE then
		BAGTYPE = constTable({
			{ "LE_CONTAINER_SUBCLASS_SOUL_BAG", 1, "BagType", "Soul", "soul" },
			{ "LE_CONTAINER_SUBCLASS_QUIVER", 2, "BagType", "Quiver", "quiver" },
			{ "LE_CONTAINER_SUBCLASS_BULLET", 3, "BagType", "Ammo", "bullet" },
			{ "LE_CONTAINER_SUBCLASS_ENCHANTING", 4, "BagType", "Enchanting", "enchanting" },
			{ "LE_CONTAINER_SUBCLASS_HERB", 5, "BagType", "HerbsBag", "herbs" },
			{ "LE_CONTAINER_SUBCLASS_MINING", 6, "BagType", "Mining", "mining" },
			{ "LE_CONTAINER_SUBCLASS_ENGINEERING", 7, "BagType", "Engineering", "engineering" },
			{ "LE_CONTAINER_SUBCLASS_INSCRIPTION", 8, "BagType", "Inscription", "inscription" },
		})
	end
	return BAGTYPE
end

---------------------------------------------------------------------------
-- 3. 存档（只几个开关，不做配置界面）
---------------------------------------------------------------------------
local DEFAULTS = {
	settings = {
		gap = 0.05,          -- 两次挪动之间隔多久（秒）
		maxMoves = 900,      -- 一次整理最多挪几下手（防死循环）
		doMerge = true,      -- 先合并同类堆叠
		respectFlag = true,  -- 旗标包优先装对应类型
		exclusiveBag = true, -- 专属袋（箭袋 / 专业袋）只装对应类型
		greyLast = true,     -- 灰色垃圾集中到后面
	},
	stats = { runs = 0, moves = 0 },
}

local db

local function copy(v)
	if type(v) ~= "table" then return v end
	local out = {}
	for k, x in pairs(v) do out[k] = copy(x) end
	return out
end

function ns.Init()
	if type(_G.whrBankDB) ~= "table" then _G.whrBankDB = {} end
	db = _G.whrBankDB
	ns.db = db
	local function merge(target, source)
		for k, v in pairs(source) do
			if target[k] == nil then
				target[k] = copy(v)
			elseif type(target[k]) == "table" and type(v) == "table" then
				merge(target[k], v)
			end
		end
	end
	merge(db, DEFAULTS)
	if type(db.settings) ~= "table" then db.settings = copy(DEFAULTS.settings) end
	if type(db.stats) ~= "table" then db.stats = copy(DEFAULTS.stats) end
end
ns.Init()

function ns.S()
	return db.settings
end
local S = ns.S

function ns.Print(...)
	local parts = {}
	for i = 1, select("#", ...) do
		local v = select(i, ...)
		if v == nil then
			parts[i] = "nil"
		elseif IsSecret(v) then
			parts[i] = "?"
		else
			parts[i] = tostring(v)
		end
	end
	print(ns.title .. " " .. tconcat(parts, " "))
end

function ns.Combat()
	return Bool(Call(A.Combat))
end

function ns.Shown(name)
	local f = _G[name]
	if type(f) ~= "table" or type(f.IsShown) ~= "function" then return false end
	local ok, v = pcall(f.IsShown, f)
	return ok and Bool(v)
end

---------------------------------------------------------------------------
-- 4. 容器号：一律实测（背包 0..NUM_BAG_SLOTS，银行 = BANK_CONTAINER + 后面几格）
---------------------------------------------------------------------------
function ns.NumBags()
	return mathMax(0, Num(Readable(_G.NUM_BAG_SLOTS), 4) or 4)
end

function ns.NumBankBags()
	return mathMax(0, Num(Readable(_G.NUM_BANK_BAG_SLOTS), 7) or 7)
end

function ns.BankContainerID()
	return Num(Readable(_G.BANK_CONTAINER), -1) or -1
end

function ns.Slots(bag)
	return mathMax(0, Num(Call(A.NumSlots, bag), 0) or 0)
end

-- 槽数 > 0 才算这个容器真的存在
function ns.BagContainers()
	local out = {}
	for bag = 0, ns.NumBags() do
		if ns.Slots(bag) > 0 then out[#out + 1] = bag end
	end
	return out
end

function ns.BankContainers()
	local out = {}
	local main = ns.BankContainerID()
	if ns.Slots(main) > 0 then out[#out + 1] = main end
	local first = ns.NumBags() + 1
	for bag = first, first + ns.NumBankBags() - 1 do
		if ns.Slots(bag) > 0 then out[#out + 1] = bag end
	end
	return out
end

function ns.AllContainers()
	local out = {}
	for _, v in ipairs(ns.BagContainers()) do out[#out + 1] = v end
	for _, v in ipairs(ns.BankContainers()) do out[#out + 1] = v end
	return out
end

function ns.BankOpen()
	if ns.Shown("BankFrame") or ns.Shown("BankPanel") then return true end
	return ns.Slots(ns.BankContainerID()) > 0
end

---------------------------------------------------------------------------
-- 5. 物品信息（带缓存；读不到就按“未知”处理，不乱猜）
---------------------------------------------------------------------------
local cache = {}

function ns.ClearCache()
	cache = {}
end

function ns.Info(id)
	id = Num(id)
	if not id then return nil end
	local c = cache[id]
	if c then return c end
	c = { id = id, known = false }
	cache[id] = c

	local first = Call(A.GetItemInfo, id)
	if type(first) == "table" then
		-- 新版接口返回结构体
		c.name = Str(Readable(first.name))
		c.quality = Num(Readable(first.quality))
		c.stack = Num(Readable(first.maxCount)) or Num(Readable(first.stackCount)) or Num(Readable(first.itemSize))
		c.sell = Num(Readable(first.sellPrice))
		c.classID = Num(Readable(first.classID))
		c.subID = Num(Readable(first.subclassID)) or Num(Readable(first.subClassID))
		c.bind = Num(Readable(first.bindType))
	else
		-- 旧式多返回值：name, link, quality, level, minLevel, type, subType, stack, slot, icon, sell, classID, subClassID, bind
		local name, _, quality, _, _, _, _, stack, _, _, sell, classID, subID, bind = Call(A.GetItemInfo, id)
		c.name = Str(Readable(name))
		c.quality = Num(Readable(quality))
		c.stack = Num(Readable(stack))
		c.sell = Num(Readable(sell))
		c.classID = Num(Readable(classID))
		c.subID = Num(Readable(subID))
		c.bind = Num(Readable(bind))
	end

	if c.name then
		c.known = true
	else
		-- 名字都没有 = 客户端没缓存：试试本地瞬时接口（能给 class / 堆叠上限），并请求加载
		local itemID, typeID, _, subID, _, _, _, size = Call(A.ItemInstant, id)
		if Num(Readable(itemID)) then
			c.classID = c.classID or Num(Readable(typeID))
			c.subID = c.subID or Num(Readable(subID))
			c.stack = c.stack or Num(Readable(size))
		end
		Call(A.RequestItem, id)
	end
	if not c.quality then c.quality = Num(Call(A.ItemQuality, id)) end
	if not c.stack or c.stack < 1 then c.stack = nil end
	if not c.sell or c.sell < 0 then c.sell = 0 end
	return c
end

---------------------------------------------------------------------------
-- 6. 读一格
---------------------------------------------------------------------------
-- 同一堆的判定：链接里 item: 后面那一串完全一致才算同堆（不同附魔 / 词缀不并堆）
function ns.StackKey(link, id)
	local l = Str(link)
	if l then
		local body = strmatch(l, "item:(.-%)|h") or strmatch(l, "item:(.-%])")
		if body and body ~= "" then return "L:" .. body end
		local n = Num(strmatch(l, "item:(%d+)"))
		if n then return "I:" .. tostring(n) end
	end
	if id then return "I:" .. tostring(id) end
	return nil
end

function ns.ReadSlot(bag, pos)
	local r = { bag = bag, pos = pos, empty = true, movable = true }
	local raw = Call(A.ItemInfo, bag, pos)
	local id, link, count, quality, locked, noValue

	-- 密文表先判断再取字段：真机上对 secret 取值索引会直接报错
	if IsSecret(raw) then
		r.empty, r.secret, r.movable = false, true, false
		return r
	end

	if type(raw) == "table" then
		id, link, count, quality, locked, noValue = raw.itemID, raw.hyperlink, raw.stackCount, raw.quality, raw.isLocked, raw.hasNoValue
	else
		-- 旧式多返回值：icon, count, locked, quality, readable, lootable, link, filtered, noValue, itemID
		local icon, c, lk, q, readable, lootable, l, filtered, nv, iid
		icon, c, lk, q, readable, lootable, l, filtered, nv, iid = Call(A.ItemInfo, bag, pos)
		count, locked, quality, link, noValue, id = c, lk, q, l, nv, iid
	end

	id = Num(Readable(id))
	if not id then id = Num(Readable(Call(A.ItemID, bag, pos))) end
	if not id then
		link = Str(Readable(link)) or Str(Readable(Call(A.ItemLink, bag, pos)))
		if link then id = Num(strmatch(link, "item:(%d+)")) end
	end
	if not id then
		-- 值取不出来（密文）：这一格当“不能碰”，绝不当空位用
		if IsSecret(Call(A.ItemLink, bag, pos)) or IsSecret(Call(A.ItemID, bag, pos)) then
			r.empty, r.secret, r.movable = false, true, false
		end
		return r
	end

	r.empty, r.secret = false, false
	r.itemID = id
	r.link = Str(link) or Str(Readable(Call(A.ItemLink, bag, pos)))
	r.count = mathMax(1, Num(Readable(count), 1) or 1)
	r.key = ns.StackKey(r.link, id)
	r.locked = Bool(Readable(locked))
	r.noValue = Bool(Readable(noValue))
	r.quality = Num(Readable(quality))
	r.movable = not r.locked

	local m = ns.Info(id)
	if m then
		r.name, r.classID, r.subID, r.stack = m.name, m.classID, m.subID, m.stack
		r.sell = m.sell or 0
		if not r.quality and m.quality then r.quality = m.quality end
		if m.known == false then r.unknown = true end
		if m.classID == ns.CLS("quest") then r.quest = true end
		if m.bind == ns.CLS("bindQuest") then r.quest = true end
	end
	if r.quality ~= nil and r.quality <= (ns.CLS("poor") or 0) then r.junk = true end
	if r.noValue then r.junk = true end

	local qi = Call(A.QuestInfo, bag, pos)
	if type(qi) == "table" then
		if Bool(Readable(qi.isQuestItem)) then r.quest = true end
		if (Num(Readable(qi.questID), 0) or 0) > 0 then r.quest = true end
	end
	return r
end

---------------------------------------------------------------------------
-- 7. 分组键（bucket 越小越靠背包前面）
---------------------------------------------------------------------------
function ns.Bucket(r)
	if r.quest then return 1 end
	if r.junk and S().greyLast then return 80 end
	if r.unknown then return 70 end
	local cid = r.classID
	if cid == nil then return 60 end
	local c = ns.Classes()
	if cid == c.container.v then return 2 end
	if cid == c.projectile.v then return 3 end
	if cid == c.reagent.v or cid == c.tradegoods.v or cid == c.gem.v then return 4 end
	if cid == c.recipe.v then return 5 end
	if cid == c.weapon.v or cid == c.armor.v or cid == c.key.v then return 6 end
	return 7
end

local function Less(a, b)
	if (a.bucket or 0) ~= (b.bucket or 0) then return (a.bucket or 0) < (b.bucket or 0) end
	if (a.classID or 0) ~= (b.classID or 0) then return (a.classID or 0) < (b.classID or 0) end
	if (a.subID or 0) ~= (b.subID or 0) then return (a.subID or 0) < (b.subID or 0) end
	if (a.quality or 0) ~= (b.quality or 0) then return (a.quality or 0) > (b.quality or 0) end
	if (a.sell or 0) ~= (b.sell or 0) then return (a.sell or 0) > (b.sell or 0) end
	local an, bn = a.name or "", b.name or ""
	if an ~= bn then return an < bn end
	return (a.itemID or 0) < (b.itemID or 0)
end
ns.Less = Less

---------------------------------------------------------------------------
-- 8. 这个包的角色：忽略 / 专属 / 旗标优先 / 垃圾
-- 保守原则：专属袋只有在“里面现有物品确实都属于这一类”时才成立，
-- 免得客户端的 bagType 数值语义跟我们不一个，就把材料塞进箭袋。
---------------------------------------------------------------------------
function ns.BagRole(bag, slots)
	local role = {}
	if bag == ns.BankContainerID() then return role end

	local f, c = ns.FilterFlags(), ns.Classes()
	local function flagOn(row)
		if not row or not row.real then return false end
		if type(A.BagFlag) ~= "function" then return false end
		return Bool(Call(A.BagFlag, bag, row.v))
	end

	if S().respectFlag then
		if flagOn(f.ignore) then
			role.skip = true
			return role
		end
		local prefer, junk = {}, false
		if flagOn(f.equipment) then prefer[c.weapon.v] = true prefer[c.armor.v] = true end
		if flagOn(f.containers) then prefer[c.container.v] = true end
		if flagOn(f.tradegoods) then prefer[c.tradegoods.v] = true prefer[c.gem.v] = true end
		if flagOn(f.reagents) then prefer[c.reagent.v] = true end
		if flagOn(f.consumables) then prefer[c.reagent.v] = true prefer[c.tradegoods.v] = true end
		if flagOn(f.junk) then junk = true end
		if next(prefer) then role.prefer = prefer end
		if junk then role.junk = true end
	end

	if S().exclusiveBag and type(A.FreeSlots) == "function" and type(slots) == "table" then
		local _, bagType = Call(A.FreeSlots, bag)
		bagType = Num(Readable(bagType))
		local t = ns.BagTypes()
		local only
		if bagType then
			if bagType == t.quiver.v or bagType == t.bullet.v then
				only = { [c.projectile.v] = true }
			elseif bagType == t.enchanting.v then
				only = { [c.tradegoods.v] = true, [c.reagent.v] = true }
			elseif bagType == t.herbs.v or bagType == t.mining.v
				or bagType == t.engineering.v or bagType == t.inscription.v then
				only = { [c.tradegoods.v] = true, [c.reagent.v] = true, [c.gem.v] = true }
			end
		end
		if only then
			local fits = true
			for _, r in ipairs(slots) do
				if r.bag == bag and r.key and r.classID and not only[r.classID] then fits = false end
			end
			if fits then role.exclusive = only end
		end
	end
	return role
end

---------------------------------------------------------------------------
-- 9. 移动原语（PickupContainerItem 是受保护动作）
---------------------------------------------------------------------------
-- 光标状态：true / false；客户端没给 CursorHasItem 时返 nil（不知道）
-- 不知道就当“没拿东西”，只在明确知道有东西时才多补一下，避免误拾
local function CursorBusy()
	if type(A.HasCursor) ~= "function" then return nil end
	return Bool(Call(A.HasCursor))
end

-- 把 a 格的东西挪去 b 格：b 空 = 移动，b 同种 = 合堆，b 异种 = 交换；
-- 任何一种情况都不允许把东西留在光标上。
function ns.MoveSlot(m, a, b)
	local src, dst = m[a], m[b]
	if not src or not dst then return false, "no slot" end
	if not src.key or src.secret or not src.movable then return false, "fixed" end
	if dst.secret or not dst.movable then return false, "fixed" end
	if type(A.PickupItem) ~= "function" then return false, "nofunc" end

	Call(A.ClearCursor)
	if CursorBusy() == true then return false, "cursor" end
	Call(A.PickupItem, src.bag, src.pos)
	if CursorBusy() == false then return false, "pickup failed" end
	local mergedInto = true
	Call(A.PickupItem, dst.bag, dst.pos)
	if CursorBusy() == true then
		-- 换下来的 / 装不下的余数：放回原来那一格
		mergedInto = false
		Call(A.PickupItem, src.bag, src.pos)
	end
	if CursorBusy() == true then
		-- 宁可停在光标上让玩家自己放，也不要清光标（清光标对拿不回去的东西可能直接删掉）
		return false, "cursor stuck"
	end
	return true, mergedInto
end

---------------------------------------------------------------------------
-- 10. 整理任务
---------------------------------------------------------------------------
local model, plan, roles, jobName, jobPhase
local moves, fails, triedMerge, frozen, stuck, pendingJob, waitLeft
local Schedule   -- 前置声明：Run 要能喊它继续跑
local Done       -- 前置声明：CursorStuckStop 要先能用它

function ns.Model()
	return model, plan, roles, jobName, jobPhase
end

function ns.Busy()
	return model ~= nil
end

function ns.Pending()
	return pendingJob
end

local function Scan(containers)
	local out = {}
	for _, bag in ipairs(containers) do
		for pos = 1, ns.Slots(bag) do
			out[#out + 1] = ns.ReadSlot(bag, pos)
		end
	end
	return out
end
ns.Scan = Scan

function ns.Rescan()
	if not model then return end
	for i, r in ipairs(model) do
		model[i] = ns.ReadSlot(r.bag, r.pos)
	end
end

local function Usable(m, i)
	local r = m[i]
	return r and r.movable and not r.secret and not (frozen and frozen[i])
end

-- 目标排布：把当前“可挪的堆”按分类排到可用格子上；专属袋剩下的空格留空
function ns.BuildTarget(m)
	local stacks = {}
	for i = 1, #m do
		local r = m[i]
		if r.key and Usable(m, i) then
			stacks[#stacks + 1] = {
				idx = i, key = r.key, count = r.count or 1, itemID = r.itemID, name = r.name,
				classID = r.classID, subID = r.subID, quality = r.quality, sell = r.sell,
				junk = r.junk, quest = r.quest, unknown = r.unknown, bucket = ns.Bucket(r),
			}
		end
	end
	tsort(stacks, Less)

	-- 可用格子按背包顺序
	local positions = {}
	for i = 1, #m do
		if Usable(m, i) then positions[#positions + 1] = i end
	end

	local target, taken, placed = {}, {}, {}
	local function take(stack, at)
		if taken[at] or placed[stack.idx] then return false end
		target[at] = stack
		taken[at] = true
		placed[stack.idx] = true
		return true
	end

	local function allowExclusive(r, s)
		return r.exclusive and r.exclusive[s.classID] and true or false
	end
	local function allowPrefer(r, s)
		if r.junk then return s.junk and true or false end
		if s.junk then return false end          -- 灰品不往旗标包里塞，留给末尾
		if r.prefer and not r.prefer[s.classID] then return false end
		return true
	end

	-- ① 专属袋先吃走它那一类（按容器号顺序）
	local bags = {}
	for bag in pairs(roles) do bags[#bags + 1] = bag end
	tsort(bags)
	for _, bag in ipairs(bags) do
		local r = roles[bag]
		if r.exclusive then
			for _, at in ipairs(positions) do
				if not taken[at] and m[at].bag == bag then
					for _, s in ipairs(stacks) do
						if not placed[s.idx] and allowExclusive(r, s) then
							take(s, at)
							break
						end
					end
				end
			end
		end
	end

	-- ② 旗标包 / 垃圾包收对应类型
	for _, bag in ipairs(bags) do
		local r = roles[bag]
		if (r.prefer or r.junk) and not r.exclusive then
			for _, at in ipairs(positions) do
				if not taken[at] and m[at].bag == bag then
					for _, s in ipairs(stacks) do
						if not placed[s.idx] and allowPrefer(r, s) then
							take(s, at)
							break
						end
					end
				end
			end
		end
	end

	-- ③ 其余堆按分类顺序填剩余空格（专属袋用不到的空格保持空着，不往裡塞别的）
	local function freeFor(at)
		local r = roles[m[at].bag]
		if r and r.exclusive then return false end
		return true
	end
	local cursor = 1
	for _, s in ipairs(stacks) do
		if not placed[s.idx] then
			while cursor <= #positions and (taken[positions[cursor]] or not freeFor(positions[cursor])) do
				cursor = cursor + 1
			end
			if cursor <= #positions then
				take(s, positions[cursor])
				cursor = cursor + 1
			else
				-- 位子实在不够：原地保留
				take(s, s.idx)
			end
		end
	end
	return target
end

-- 合堆候选：同 key 的堆，往最大的那一堆上并
function ns.MergePairs(m)
	local byKey, out = {}, {}
	for i, r in ipairs(m) do
		if r.key and Usable(m, i) then
			local list = byKey[r.key]
			if not list then list = {} byKey[r.key] = list end
			list[#list + 1] = i
		end
	end
	for _, list in pairs(byKey) do
		if #list > 1 then
			tsort(list, function(a, b)
				local ra, rb = m[a], m[b]
				if (ra.count or 0) ~= (rb.count or 0) then return (ra.count or 0) > (rb.count or 0) end
				return a < b
			end)
			local dst = list[1]
			local stack = m[dst].stack
			for k = 2, #list do
				local room = stack and mathMax(0, stack - (m[dst].count or 0)) or nil
				out[#out + 1] = { src = list[k], dst = dst, room = room }
			end
		end
	end
	tsort(out, function(a, b)
		if a.dst ~= b.dst then return a.dst < b.dst end
		return a.src < b.src
	end)
	return out
end

-- 光标上还有东西：停下来让人自己放，别再点（防丢东西）
local function CursorStuckStop()
	if CursorBusy() == true then
		Done("光标上还拿着东西，已停手：请手动把它放回背包再继续")
		return true
	end
	return false
end

-- 合堆阶段：一次只挪一对，挪完重扫
local function StepMerge()
	for _, p in ipairs(ns.MergePairs(model)) do
		local k = p.src .. "|" .. p.dst
		if not triedMerge[k] then
			triedMerge[k] = true
			if p.room == 0 then
				-- 目标堆看起来已经满，不白点
			else
				local srcCount = model[p.src].count or 0
				local ok, why = ns.MoveSlot(model, p.src, p.dst)
				if why == "cursor stuck" and CursorStuckStop() then return true end
				if ok then
					moves = moves + 1
					ns.Rescan()
					if (model[p.src].count or 0) < srcCount then return true end
					-- 挪了但没并上（装满 / 不兼容）：换下一对
				end
			end
		end
	end
	return false
end

-- 排布阶段：找第一个跟目标不符的格子，返回 (src, dst) 或 nil（都对了）
function ns.NextMove(m, target)
	local function keyAt(i)
		return target[i] and target[i].key or nil
	end
	for i = 1, #m do
		if Usable(m, i) then
			local want = keyAt(i)
			local have = m[i].key
			if have ~= want then
				if want then
					-- 先找“拿错了东西”的来源（这样一换两全）
					for j = 1, #m do
						local o = m[j]
						if j ~= i and o.key == want and Usable(m, j) and o.key ~= keyAt(j) then
							return j, i
						end
					end
					-- 没有错位的来源：只能从对的格子上借
					for j = 1, #m do
						local o = m[j]
						if j ~= i and o.key == want and Usable(m, j) then
							return j, i
						end
					end
				else
					-- 这一格该空着：把手上的东西送去需要它的格子
					for j = 1, #m do
						local o = m[j]
						if j ~= i and keyAt(j) == have and Usable(m, j) and (o.key or nil) ~= have then
							return i, j
						end
					end
					for j = 1, #m do
						local o = m[j]
						if j ~= i and keyAt(j) == have and Usable(m, j) then
							return i, j
						end
					end
				end
				-- 换不到：这一格就地认了，别再打它主意（防死循环）
				return 0, i
			end
		end
	end
	return nil
end

local function Freeze(at)
	if not at or at <= 0 then return end
	frozen[at] = true
	plan = ns.BuildTarget(model)
end

function Done(why)
	db.stats.runs = (db.stats.runs or 0) + 1
	db.stats.moves = (db.stats.moves or 0) + (moves or 0)
	local n = moves or 0
	model, plan, roles, jobName, jobPhase = nil, nil, nil, nil, nil
	triedMerge, frozen, stuck = nil, nil, nil
	if why then
		ns.Print(why .. "（本次挪了 " .. tostring(n) .. " 下）")
	else
		ns.Print("整理完成，一共挪了 " .. tostring(n) .. " 下。")
	end
end
ns.Done = Done

-- 请求整理：战斗中先记下，脱战自动执行
function ns.Run(name)
	if ns.Combat() then
		pendingJob = name
		ns.Print("战斗中不挪物品，先记下，脱战后自动整理" .. ((name == "bank") and "银行" or "背包") .. "。")
		return false
	end
	if model then
		ns.Print("已经在整理了，/whrbank stop 可以先停下。")
		return false
	end
	if CursorBusy() == true then
		ns.Print("光标上拿着东西，先放回去再整理。")
		return false
	end

	local containers
	if name == "bank" then
		containers = ns.BankContainers()
		if #containers == 0 then
			ns.Print("读不到银行容器（银行没打开？）：先开银行再整理。")
			return false
		end
	elseif name == "all" then
		containers = ns.AllContainers()
	else
		name = "bag"
		containers = ns.BagContainers()
	end
	if #containers == 0 then
		ns.Print("没有可整理的容器。")
		return false
	end

	moves, fails = 0, 0
	triedMerge, frozen, stuck, roles = {}, {}, {}, {}
	local keep = {}
	for _, bag in ipairs(containers) do
		local role = ns.BagRole(bag, Scan({ bag }))
		if not role.skip then
			roles[bag] = role
			keep[#keep + 1] = bag
		end
	end
	if #keep == 0 then
		ns.Print("没有可整理的包（带忽略旗标的包会被跳过）。")
		roles = nil
		return false
	end
	model = Scan(keep)
	jobName = name
	-- 客户端还没缓存的物品：先等一会儿（RequestLoadItemDataByID 已发出），
	-- 别拿缺信息的数据去分组；等不到就按“未知”排到最后，不绑住不动
	local unknown = 0
	for _, r in ipairs(model) do
		if r.unknown then unknown = unknown + 1 end
	end
	if unknown > 0 and type(A.RequestItem) == "function" then
		jobPhase = "wait"
		waitLeft = 20
		ns.Print("有 " .. tostring(unknown) .. " 件物品信息还没下来，等一下…")
	else
		jobPhase = S().doMerge and "merge" or "arrange"
	end
	if jobPhase == "arrange" then plan = ns.BuildTarget(model) end
	ns.Print("开始整理" .. ((name == "bag") and "背包" or (name == "bank") and "银行" or "背包 + 银行") .. "…")
	Schedule()
	return true
end

ns.SortBags = function() return ns.Run("bag") end
ns.SortBank = function() return ns.Run("bank") end
ns.SortAll = function() return ns.Run("all") end

-- 走一步：move / phase / done / stop / idle
function ns.Step()
	if not model then return "idle" end
	if ns.Combat() then
		Done("进战斗了，停止整理")
		return "stop"
	end
	if moves >= mathMax(1, Num(S().maxMoves, 900) or 900) then
		Done("到了步数上限，停止")
		return "stop"
	end
	if fails > 400 then
		Done("太多格挪不动，停止")
		return "stop"
	end

	if jobPhase == "wait" then
		waitLeft = (waitLeft or 0) - 1
		ns.Rescan()
		local unknown = 0
		if waitLeft > 0 then
			for _, r in ipairs(model) do
				if r.unknown then unknown = unknown + 1 end
			end
		end
		if unknown == 0 then
			jobPhase = S().doMerge and "merge" or "arrange"
			if jobPhase == "arrange" then plan = ns.BuildTarget(model) end
			return "phase"
		end
		if waitLeft <= 0 then
			jobPhase = S().doMerge and "merge" or "arrange"
			if jobPhase == "arrange" then plan = ns.BuildTarget(model) end
			ns.Print("还有物品信息没下来，这些格本次先按未知排到最后。")
			return "phase"
		end
		return "phase"
	end

	if jobPhase == "merge" then
		if StepMerge() then return "move" end
		jobPhase = "arrange"
		plan = ns.BuildTarget(model)
		return "phase"
	end

	local a, b = ns.NextMove(model, plan)
	if a == nil then
		-- 排布到位：看看还有没有能合的堆（排布可能把同种堆凑到了一起）
		for _, p in ipairs(ns.MergePairs(model)) do
			if not triedMerge[p.src .. "|" .. p.dst] and p.room ~= 0 then
				jobPhase = "merge"
				return "phase"
			end
		end
		Done()
		return "done"
	end
	if a == 0 then
		local key = tostring(b) .. "|" .. tostring(plan[b] and plan[b].key or "nil")
		stuck[key] = (stuck[key] or 0) + 1
		Freeze(b)
		return "phase"
	end
	local pair = a .. ">" .. b
	if stuck[pair] and stuck[pair] > 2 then
		Freeze(b)
		return "phase"
	end
	stuck[pair] = (stuck[pair] or 0) + 1
	local ok, why = ns.MoveSlot(model, a, b)
	if why == "cursor stuck" and CursorStuckStop() then return "stop" end
	if ok then
		moves = moves + 1
		ns.Rescan()
		return "move"
	end
	fails = fails + 1
	Freeze(a)
	Freeze(b)
	return "phase"
end

-- 一口气跑完（离线测试 / 没有 C_Timer 时用）
function ns.Drain(limit)
	local n = limit or 4000
	local r
	repeat
		r = ns.Step()
		n = n - 1
	until (r ~= "move" and r ~= "phase") or n <= 0
	return r
end

local function ScheduleImpl()
	if not model then return end
	local gap = mathMax(0.02, Num(S().gap, 0.05) or 0.05)
	if type(C_Timer) == "table" and type(C_Timer.After) == "function" then
		local ok = pcall(C_Timer.After, gap, function()
			local r = ns.Step()
			if r == "move" or r == "phase" then Schedule() end
		end)
		if ok then return end
	end
	ns.Drain()
end
Schedule = ScheduleImpl
ns.Schedule = ScheduleImpl

function ns.Stop()
	if not model then
		ns.Print("现在没在整理。")
		return false
	end
	Done("手动停止")
	return true
end

---------------------------------------------------------------------------
-- 11. 界面：银行窗口 / 背包窗口挂按钮（找不到窗口就只留斜杠命令）
---------------------------------------------------------------------------
local bankButton, bagButton

local function MakeButton(parent, name, text, onClick)
	if type(_G.CreateFrame) ~= "function" then return nil end
	local ok, b = pcall(_G.CreateFrame, "Button", name, parent, "UIPanelButtonTemplate")
	if not ok or type(b) ~= "table" then return nil end
	pcall(function()
		b:SetSize(72, 22)
		b:SetText(text)
		b:SetScript("OnClick", onClick)
	end)
	return b
end

function ns.MountButtons()
	if type(_G.BankFrame) == "table" and not bankButton then
		bankButton = MakeButton(_G.BankFrame, "whrBankBankButton", "整理银行", function() ns.Run("bank") end)
		if bankButton and type(_G.BankFrameTitleText) == "table" then
			pcall(function()
				bankButton:ClearAllPoints()
				bankButton:SetPoint("TOPLEFT", _G.BankFrameTitleText, "BOTTOMLEFT", 6, -6)
			end)
		elseif bankButton then
			pcall(function()
				bankButton:ClearAllPoints()
				-- 避开 !Pig 自家那个整理按钮（它在 -10,-41）
				bankButton:SetPoint("TOPRIGHT", _G.BankFrame, "TOPRIGHT", -12, -66)
			end)
		end
	end
	local bagFrame = _G.ContainerFrameCombinedBags or _G.BackpackToolbar
	if type(bagFrame) == "table" and not bagButton then
		bagButton = MakeButton(bagFrame, "whrBankBagButton", "整理背包", function() ns.Run("bag") end)
		if bagButton then
			pcall(function()
				bagButton:ClearAllPoints()
				bagButton:SetPoint("BOTTOMLEFT", bagFrame, "TOPLEFT", 8, 4)
			end)
		end
	end
	return bankButton ~= nil or bagButton ~= nil
end

---------------------------------------------------------------------------
-- 12. 诊断（实机就靠这个确认银行容器号 / 旗标值 / 专属袋类型）
---------------------------------------------------------------------------
local function join(t)
	local s = {}
	for _, v in ipairs(t) do s[#s + 1] = tostring(v) end
	return #s > 0 and tconcat(s, ",") or "无"
end

function ns.Diag()
	ns.Print("背包容器 " .. join(ns.BagContainers()) .. " · 银行容器 " .. join(ns.BankContainers())
		.. " · 银行窗口开=" .. tostring(ns.BankOpen()))
	local f, t, c = ns.FilterFlags(), ns.BagTypes(), ns.Classes()
	local function row(tbl, keys)
		local out = {}
		for _, k in ipairs(keys) do
			local e = tbl[k]
			if e then out[#out + 1] = k .. "=" .. tostring(e.v) .. (e.real and "" or "(兜底)") end
		end
		return tconcat(out, " ")
	end
	ns.Print("旗标 " .. row(f, { "equipment", "consumables", "containers", "tradegoods", "junk", "reagents", "ignore" }))
	ns.Print("专属袋类型 " .. row(t, { "soul", "quiver", "bullet", "enchanting", "herbs", "mining", "engineering", "inscription" }))
	ns.Print("物品类别 " .. row(c, { "container", "weapon", "armor", "reagent", "projectile", "tradegoods", "quest" }))

	local containers = ns.AllContainers()
	local probed = Scan(containers)
	for _, bag in ipairs(containers) do
		local role = ns.BagRole(bag, probed)
		local n, free, junk, secret = 0, 0, 0, 0
		for _, r in ipairs(probed) do
			if r.bag == bag then
				if r.key then
					n = n + 1
					if r.junk then junk = junk + 1 end
				elseif not r.secret then free = free + 1 end
				if r.secret then secret = secret + 1 end
			end
		end
		local tag = {}
		if role.skip then tag[#tag + 1] = "忽略整理" end
		if role.exclusive then tag[#tag + 1] = "专属袋" end
		if role.prefer then tag[#tag + 1] = "旗标包" end
		if role.junk then tag[#tag + 1] = "垃圾包" end
		ns.Print(sformat("  容器 %2d 格 %2d 物品 %2d 空 %2d 灰 %2d 密文 %d %s", bag, ns.Slots(bag), n, free, junk, secret, join(tag)))
	end
	local api = {}
	for _, k in ipairs({ "NumSlots", "ItemInfo", "ItemLink", "BagFlag", "FreeSlots", "PickupItem", "GetItemInfo", "ItemInstant", "Combat" }) do
		api[#api + 1] = k .. (ns.HasAPI(k) and "=有" or "=无")
	end
	ns.Print("接口 " .. tconcat(api, " "))
	ns.Print("历史：整理 " .. tostring(db.stats.runs) .. " 次 · 挪动 " .. tostring(db.stats.moves) .. " 下")
end

---------------------------------------------------------------------------
-- 13. 斜杠命令
---------------------------------------------------------------------------
if type(SlashCmdList) == "table" then
	SLASH_WHRBANK1 = "/whrbank"
_G.SLASH_WHRBANK9 = "/整理"
	SLASH_WHRBANK2 = "/wbank"
	SlashCmdList.WHRBANK = function(input)
		local rest = sgsub(sgsub(input or "", "^%s+", ""), "%s+$", "")
		local low = slower(rest)
		if rest == "" or low == "help" or rest == "帮助" then
			ns.Print("|cffffd100/whrbank|r 整理背包 · |cffffd100/whrbank bank|r 整理银行 · |cffffd100/whrbank all|r 全都整")
			ns.Print("  stop 停止 · diag 诊断 · merge / flag / grey / exclusive on|off · gap 0.05")
			return
		end
		if low == "bank" or rest == "银行" then ns.Run("bank"); return end
		if low == "bag" or low == "bags" or rest == "背包" then ns.Run("bag"); return end
		if low == "all" or rest == "全部" then ns.Run("all"); return end
		if low == "stop" or rest == "停" then ns.Stop(); return end
		if low == "diag" or low == "status" or rest == "诊断" then ns.Diag(); return end
		local op, arg = strmatch(low, "^(%S+)%s+(%S+)$")
		local onOff = { merge = "doMerge", flag = "respectFlag", grey = "greyLast", exclusive = "exclusiveBag" }
		if op and onOff[op] then
			S()[onOff[op]] = (arg ~= "off")
			ns.Print(op .. " = " .. (S()[onOff[op]] and "开" or "关"))
			return
		end
		if op == "gap" then
			local g = tonumber(arg)
			if g then
				S().gap = mathMax(0.02, g)
				ns.Print("间隔 = " .. tostring(S().gap))
				return
			end
		end
		ns.Print("不认识这条命令，输入 /whrbank 看用法")
	end
end

---------------------------------------------------------------------------
-- 14. 事件 + 加载
---------------------------------------------------------------------------
if type(_G.CreateFrame) == "function" then
	local ok, pigFrame = pcall(_G.CreateFrame, "Frame", "whrBankFrame")
	if ok and type(pigFrame) == "table" then
		pigFrame:SetScript("OnEvent", function(_, event, arg1)
			if event == "PLAYER_REGEN_ENABLED" then
				local j = pendingJob
				pendingJob = nil
				if j then
					ns.Print("脱战了，继续整理。")
					ns.Run(j)
				end
			elseif event == "BANKFRAME_OPENED" or event == "PLAYER_ENTERING_WORLD" or event == "PLAYER_LOGIN" then
				ns.MountButtons()
			elseif event == "BANKFRAME_CLOSED" then
				if model and jobName ~= "bag" then
					Done("银行窗口关了，停止整理")
				end
			elseif event == "GET_ITEM_INFO_RECEIVED" then
				local id = Num(arg1)
				if id then cache[id] = nil end
			end
		end)
		for _, e in ipairs({ "PLAYER_REGEN_ENABLED", "BANKFRAME_OPENED", "BANKFRAME_CLOSED", "PLAYER_ENTERING_WORLD", "GET_ITEM_INFO_RECEIVED" }) do
			pcall(pigFrame.RegisterEvent, pigFrame, e)
		end
	end
end

if type(_G.CreateFrame) == "function" then
	local ok, boot = pcall(_G.CreateFrame, "Frame")
	if ok and type(boot) == "table" then
		pcall(boot.RegisterEvent, boot, "ADDON_LOADED")
		boot:SetScript("OnEvent", function(_, event, name)
			if name ~= ADDON then return end
			ns.Init()
			ns.MountButtons()
			ns.Print("|cffffd100whrBank|r 已加载：/whrbank 整背包，/whrbank bank 整银行，/whrbank diag 看诊断。")
			pcall(boot.UnregisterEvent, boot, "ADDON_LOADED")
		end)
	end
end

return ns
