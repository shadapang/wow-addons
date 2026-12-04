-- whrSell core: saved variables, secret-safe API layer, sell / buy / drop engines.
-- Target client: WoW Forever (WOW_PROJECT_CAMELOT, Interface 16001).
-- UI lives in whrSellUI.lua (loaded after this file, shares the same ns table).

local ADDON, ns = ...
ns.ADDON = ADDON
ns.title = "|cffaad372whrSell|r"
ns.version = "1.0.0"
ns.LISTS = { "sell", "buy", "exclude", "drop" }

---------------------------------------------------------------------------
-- Secret guards. Forever runs the Midnight addon rules: APIs may hand back
-- secret values that must never be compared, printed or used as table keys.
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
	-- behaviour probe: a secret cannot even be compared with 0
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

-- pcall wrapper: every API that may be missing / secret goes through this.
-- table.pack keeps all return values (GetItemInfo hands back 13+).
local pack = table.pack or function(...) return { n = select("#", ...), ... } end
local unpack = table.unpack or unpack

local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, results = pcall(function(...) return pack(fn(...)) end, ...)
	if not ok or type(results) ~= "table" then return nil end
	return unpack(results, 1, results.n)
end

-- pick a function from a namespace table, falling back to a global
-- (a nil / non-string name is never a valid API: do not index tables with it)
local function F(t, name, t2, name2)
	if type(name) == "string" and type(t) == "table" and type(t[name]) == "function" then return t[name] end
	if type(name2) == "string" and type(t2) == "table" and type(t2[name2]) == "function" then return t2[name2] end
	return nil
end

ns.IsSecret, ns.Readable, ns.Num, ns.Str, ns.Call, ns.F = IsSecret, Readable, Num, Str, Call, F

---------------------------------------------------------------------------
-- API map (old globals may be gone on this client, C_* namespaces preferred)
-- { namespace, function, fallbackNamespace, fallbackFunction }; a nil
-- namespace means "plain global".
-- ⛔ looked up lazily, on every access. Do NOT snapshot the functions at load:
--    1) on this client a C_* namespace may not be filled in yet when this file
--       runs, and a snapshot would permanently disable sell / buy / drop;
--    2) Blizzard may re-point a namespace (BackCompat), and a stale reference
--       then calls the removed API and errors;
--    3) /whrsell 诊断 must report the API state of right now, not of load time.
---------------------------------------------------------------------------
local ASPEC = {}
ASPEC.NumSlots = { "C_Container", "GetContainerNumSlots", nil, "GetContainerNumSlots" }
ASPEC.ItemInfo = { "C_Container", "GetContainerItemInfo", nil, "GetContainerItemInfo" }
ASPEC.ItemID = { "C_Container", "GetContainerItemID", nil, "GetContainerItemID" }
ASPEC.ItemLink = { "C_Container", "GetContainerItemLink", nil, "GetContainerItemLink" }
ASPEC.QuestInfo = { "C_Container", "GetContainerItemQuestInfo", nil, "GetContainerItemQuestInfo" }
ASPEC.UseItem = { "C_Container", "UseContainerItem", nil, "UseContainerItem" }
ASPEC.PickupItem = { "C_Container", "PickupContainerItem", nil, "PickupContainerItem" }
ASPEC.GetCursor = { nil, "GetCursorInfo" }
ASPEC.HasCursor = { nil, "CursorHasItem" }
ASPEC.ClearCursor = { nil, "ClearCursor" }
ASPEC.DeleteCursor = { nil, "DeleteCursorItem" }
ASPEC.GetItemInfo = { "C_Item", "GetItemInfo", nil, "GetItemInfo" }
ASPEC.GetItemQuality = { "C_Item", "GetItemQualityByID", nil, "GetItemQualityByID" }
ASPEC.GetItemCount = { "C_Item", "GetItemCount", nil, "GetItemCount" }
ASPEC.GetItemInstant = { "C_Item", "GetItemInfoInstant", nil, "GetItemInfoInstant" }
ASPEC.RequestItem = { "C_Item", "RequestLoadItemDataByID", nil, "RequestLoadItemDataByID" }
ASPEC.MercNum = { "C_MerchantFrame", "GetMerchantNumItems", nil, "GetMerchantNumItems" }
ASPEC.MercID = { "C_MerchantFrame", "GetMerchantItemID", nil, "GetMerchantItemID" }
-- no global GetItemInfo fallback for MercInfo: that one wants an item ID, not a
-- merchant index, and its first return is a name (a string) - it can never be a
-- merchant slot. The real fallback is MercItemInfo below.
ASPEC.MercInfo = { "C_MerchantFrame", "GetItemInfo" }
ASPEC.MercItemInfo = { nil, "GetMerchantItemInfo" }
ASPEC.MercStack = { "C_MerchantFrame", "GetMerchantItemMaxStack", nil, "GetMerchantItemMaxStack" }
ASPEC.MercLink = { "C_MerchantFrame", "GetMerchantItemLink" }
ASPEC.BuyItem = { nil, "BuyMerchantItem", "C_MerchantFrame", "BuyItem" }
ASPEC.GetMoney = { nil, "GetMoney" }
ASPEC.MoneyString = { nil, "GetMoneyString" }
ASPEC.CoinString = { nil, "GetCoinTextureString" }
ASPEC.Combat = { nil, "InCombatLockdown" }
ASPEC.Interact = { "C_PlayerInteractionManager", "IsInteractingWithNpcOfType" }
ASPEC.SpellInfo = { "C_Spell", "GetSpellInfo", nil, "GetSpellInfo" }
ASPEC.ItemIcon = { "C_Item", "GetItemIconByID", nil, "GetItemIconByID" }

local A = setmetatable({}, {
	__index = function(_, key)
		local spec = ASPEC[key]
		if type(spec) ~= "table" then return nil end
		-- a namespace that is not there yet yields nil, never _G: the fallback
		-- global must be spelled out in ASPEC, not implied
		local t1 = (spec[1] == nil) and _G or _G[spec[1]]
		local t2 = (spec[3] == nil) and _G or _G[spec[3]]
		return F(t1, spec[2], t2, spec[4])
	end,
})
ns.A = A

function ns.HasAPI(key)
	return type(A[key]) == "function"
end

-- spell info without touching a possibly-removed global (task rule 1)
function ns.Spell(idOrName)
	if idOrName == nil then return nil end
	local name, rank, icon, cast, minR, maxR, id = Call(A.SpellInfo, idOrName)
	return { name = Str(Readable(name)), id = Num(Readable(id), Num(idOrName)), icon = Readable(icon) }
end

function ns.Combat()
	return Readable(Call(A.Combat)) and true or false
end

function ns.After(sec, fn)
	if C_Timer and C_Timer.After then
		if pcall(C_Timer.After, sec, fn) then return end
	end
	fn()
end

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
	print(ns.title .. " " .. table.concat(parts, " "))
end

function ns.Money(copper)
	copper = math.floor(Num(copper, 0) or 0)
	local s = Str(Call(A.CoinString, copper)) or Str(Call(A.MoneyString, copper))
	if s then return s end
	local g = math.floor(copper / 10000)
	local sv = math.floor(copper / 100) % 100
	if g > 0 then return g .. "金" .. ((sv > 0) and (" " .. sv .. "银") or "") end
	return tostring(math.floor(copper / 100)) .. "银"
end

---------------------------------------------------------------------------
-- Saved variables
---------------------------------------------------------------------------
local DEFAULTS = {
	version = 1,
	-- each list is a map keyed by itemID: { [id] = { qty = n, link = "..." } }
	sell = {},      -- qty = 清单内额外保留的数量（0 = 整格都卖）
	buy = {},       -- qty = 目标库存（背包里补到这个数）
	exclude = {},   -- 永不自动卖出 / 丢弃
	drop = {},      -- 一键丢弃的清单
	settings = {
		autoSell = false,     -- 打开商人窗口自动卖出
		autoBuy = false,      -- 打开商人窗口自动补货
		sellGray = true,      -- 自动卖出所有灰色物品
		sellWhite = false,    -- 自动卖出所有白色物品
		listQuality = 1,      -- 清单内物品允许卖到的最高品质（0灰 1白 2绿）
		buyKeep = 0,          -- 买空时至少留多少钱（铜）
		batch = 12,           -- 一批卖多少件（购回页只有 12 格）
		buyQty = 20,          -- 新加进买入清单的东西默认补到这个数
		gap = 0.35,           -- 两次出售之间隔多久（秒）
		buyGap = 0.6,         -- 两次购买之间隔多久（秒）
		dropQuality = 0,      -- 一键丢弃只丢这个品质及以下（默认只丢灰）
		dropGrayAll = false,  -- 一键丢弃顺便丢背包里所有灰色物品
		dropList = true,      -- 一键丢弃按丢弃清单
		anchor = "top",       -- 商人按钮条锚点：top（窗口上方）/ right / left / below
	},
	bar = nil,                -- 手动拖动过的按钮条位置 { x = , y = }
}

local db

function ns.Init()
	if type(whrSellDB) ~= "table" then whrSellDB = {} end
	db = whrSellDB
	ns.db = db
	local function copy(v)
		if type(v) ~= "table" then return v end
		local out = {}
		for k, x in pairs(v) do out[k] = copy(x) end
		return out
	end
	local function merge(target, source)
		for k, v in pairs(source) do
			if target[k] == nil then
				-- never hand the saved variables a reference into DEFAULTS
				target[k] = copy(v)
			elseif type(target[k]) == "table" and type(v) == "table" then
				merge(target[k], v)
			end
		end
	end
	merge(db, DEFAULTS)
	for _, key in ipairs(ns.LISTS) do
		if type(db[key]) ~= "table" then db[key] = {} end
	end
	ns.Normalize()
end

-- accept hand written / older lists: a bare itemID or { id = n } becomes a map
function ns.Normalize()
	for _, key in ipairs(ns.LISTS) do
		local t = db[key]
		local fixed
		for k, v in pairs(t) do
			local id
			if type(v) == "number" then
				id = v
			elseif type(v) == "table" then
				id = Num(v.id) or (type(k) == "number" and k or nil)
			end
			id = Num(id)
			if id and id > 0 then
				if type(v) ~= "table" then
					fixed = fixed or {}
					fixed[id] = { qty = 0 }
				elseif t[id] ~= v then
					fixed = fixed or {}
					v.id = id
					fixed[id] = v
				end
			else
				t[k] = nil
			end
		end
		if fixed then
			for k in pairs(t) do t[k] = nil end
			for id, rec in pairs(fixed) do
				rec.id = id
				t[id] = rec
			end
		end
	end
end

ns.Init()

function ns.Set(key, value)
	if value ~= nil then db.settings[key] = value end
	return db.settings[key]
end

function ns.Get(key)
	return db.settings[key]
end

---------------------------------------------------------------------------
-- Lists
---------------------------------------------------------------------------
ns.LIST_TEXT = {
	sell = { "卖出", "卖出清单：里面的灰白物品会被自动卖出" },
	buy = { "买入", "买入清单：商人有的这些东西会补到设定数量" },
	exclude = { "排除", "排除清单：里面的物品永不自动卖出 / 丢弃" },
	drop = { "丢弃", "丢弃清单：一键丢弃按这份清单执行" },
}

function ns.ListName(list)
	local t = ns.LIST_TEXT[list]
	return t and t[1] or tostring(list)
end

local QUALITY = { "灰色", "白色", "绿色", "蓝色", "紫色", "橙色", "传说" }
function ns.QualityName(q)
	q = math.max(0, Num(q, 0) or 0)
	return QUALITY[math.min(q + 1, #QUALITY)] or "?"
end

local HEX = { "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee", "ff8000", "e6cc80", "00ccff" }
function ns.QualityHex(q)
	q = math.max(0, Num(q, 1) or 1)
	return HEX[math.min(q + 1, #HEX)] or "ffffff"
end

function ns.Entry(list, id)
	id = Num(id)
	if not id then return nil end
	local t = db[list]
	return type(t) == "table" and t[id] or nil
end

function ns.Has(list, id)
	return ns.Entry(list, id) ~= nil
end

function ns.Count(list)
	local n = 0
	for _ in pairs(db[list] or {}) do n = n + 1 end
	return n
end

function ns.Add(list, id, link)
	id = Num(id)
	if not id or id <= 0 then return false, "拿不到物品 ID" end
	if list ~= "exclude" and ns.Has("exclude", id) then return false, "该物品在排除清单里" end
	if ns.Has(list, id) then return false, "已在" .. ns.ListName(list) .. "清单" end
	db[list][id] = { qty = (list == "buy") and math.max(1, Num(db.settings.buyQty, 20) or 20) or 0, link = Str(link) }
	ns.Cache[id] = nil
	return true, "已加入" .. ns.ListName(list) .. "清单"
end

function ns.Remove(list, id)
	id = Num(id)
	if not id or not db[list] or not db[list][id] then return false end
	db[list][id] = nil
	return true
end

function ns.Clear(list)
	local t = db[list]
	if type(t) ~= "table" then return end
	for k in pairs(t) do t[k] = nil end
end

---------------------------------------------------------------------------
-- Item info (cached; uncached ids are requested and refreshed later)
---------------------------------------------------------------------------
ns.Cache = {}

function ns.Info(id)
	id = Num(id)
	if not id then return nil end
	local c = ns.Cache[id]
	if c and c.known then return c end
	local name, link, q, ilvl, _, _, class, subclass, _, icon, sell, classID, subID = Call(A.GetItemInfo, id)
	name = Str(Readable(name))
	if not name then
		if not c then
			Call(A.RequestItem, id)
			local _, _, _, _, quickIcon, quickClass, quickSub = Call(A.GetItemInstant, id)
			c = { id = id, known = false, icon = Readable(quickIcon), classID = Num(Readable(quickClass)), subID = Num(Readable(quickSub)) }
			ns.Cache[id] = c
		end
		return c
	end
	c = c or { id = id }
	ns.Cache[id] = c
	c.known = true
	c.name = name
	c.link = Str(Readable(link))
	c.q = Num(Readable(q))
	c.icon = Readable(icon) or c.icon
	c.sell = math.max(0, Num(Readable(sell), 0) or 0)
	c.classID = Num(Readable(classID)) or c.classID
	c.subID = Num(Readable(subID)) or c.subID
	if not c.q then c.q = Num(Call(A.GetItemQuality, id)) end
	if not c.icon then c.icon = Readable(Call(A.ItemIcon, id)) end
	return c
end

-- quality of an item id (grey 0 .. orange 5), secret safe
function ns.Quality(id)
	local c = ns.Info(id)
	if c and c.q then return c.q end
	local q = Num(Call(A.GetItemQuality, id))
	if q and q >= 0 then return q end
	local _, _, infoQ = Call(A.GetItemInfo, id)
	return Num(Readable(infoQ))
end

---------------------------------------------------------------------------
-- Bags
---------------------------------------------------------------------------
function ns.NumBags()
	return math.max(0, Num(_G.NUM_BAG_SLOTS, 4) or 4)
end

-- one bag slot: { id, count, q, locked, noValue, link, icon } or nil
function ns.Slot(bag, slot)
	local info = Call(A.ItemInfo, bag, slot)
	if type(info) == "table" then
		local id = Num(Readable(info.itemID))
		if not id then return nil end
		return {
			id = id,
			count = Num(Readable(info.stackCount), 1),
			q = Num(Readable(info.quality)),
			locked = Readable(info.isLocked) and true or false,
			noValue = Readable(info.hasNoValue) and true or false,
			link = Str(Readable(info.hyperlink)),
			icon = Readable(info.iconFileID),
		}
	end
	local icon, count, locked, q, _, _, link, _, noValue, id = Call(A.ItemInfo, bag, slot)
	id = Num(Readable(id))
	if not id and type(A.ItemID) == "function" then id = Num(Readable(Call(A.ItemID, bag, slot))) end
	if not id then return nil end
	link = Str(Readable(link))
	if not link and type(A.ItemLink) == "function" then link = Str(Readable(Call(A.ItemLink, bag, slot))) end
	return {
		id = id,
		count = Num(Readable(count), 1),
		q = Num(Readable(q)),
		locked = Readable(locked) and true or false,
		noValue = Readable(noValue) and true or false,
		link = link,
		icon = Readable(icon),
	}
end

function ns.Slots(bag)
	return math.max(0, Num(Call(A.NumSlots, bag), 0) or 0)
end

function ns.IsQuest(bag, slot, info)
	local q = Call(A.QuestInfo, bag, slot)
	if type(q) == "table" then
		-- questID is 0 (not nil) for normal items: compare, never just test truthiness
		if Readable(q.isQuestItem) then return true end
		local id = Num(Readable(q.questID), 0) or 0
		return id > 0
	end
	if info and info.classID == 12 then return true end
	return false
end

-- how many of an item we carry (bags only, own scan is the authority here)
function ns.BagCount(id)
	id = Num(id)
	if not id then return 0 end
	local total = 0
	for bag = 0, ns.NumBags() do
		for slot = 1, ns.Slots(bag) do
			local s = ns.Slot(bag, slot)
			if s and s.id == id then total = total + (s.count or 1) end
		end
	end
	if total == 0 then
		local n = Num(Readable(Call(A.GetItemCount, id)), 0)
		if n and n > 0 then total = n end
	end
	return total
end

---------------------------------------------------------------------------
-- Are we really talking to a vendor?
-- ⛔ UseContainerItem eats / uses the item when no merchant window is open.
---------------------------------------------------------------------------
local merchantFlag = false

function ns.MerchantEvent(state)
	merchantFlag = (state == "show") and true or false
end

function ns.Shown(name)
	local f = rawget(_G, name)
	if type(f) ~= "table" or type(f.IsShown) ~= "function" then return false end
	local ok, v = pcall(f.IsShown, f)
	return ok and Readable(v) and true or false
end

-- nil = the client does not tell us; true / false = the game's own answer
function ns.Interacting()
	if type(A.Interact) ~= "function" then return nil end
	local en = _G.Enum
	local kind = type(en) == "table" and type(en.PlayerInteractionType) == "table" and en.PlayerInteractionType.Merchant or nil
	if kind == nil then return nil end
	local ok, v = pcall(A.Interact, kind)
	if not ok then return nil end
	v = Readable(v)
	if v == nil then return nil end
	return v and true or false
end

function ns.AtMerchant()
	local im = ns.Interacting()
	-- what the client itself says outranks a window that only looks open: when it
	-- reports we are NOT talking to a merchant, a MerchantFrame still visible
	-- (stale UI, another addon, a half-closed frame) is not permission -
	-- UseContainerItem without a merchant eats / uses the item instead of selling
	if im == false then return false end
	if ns.Shown("MerchantFrame") then return true end
	if im == true then return true end
	return merchantFlag and true or false
end

function ns.Blocker()
	for _, name in ipairs({ "BankFrame", "TradeFrame", "MailFrame", "SendMailFrame", "GuildBankFrame" }) do
		if ns.Shown(name) then return name end
	end
	return nil
end

function ns.CanSell()
	if not ns.AtMerchant() then return "merchant" end
	if ns.Combat() then return "combat" end
	if ns.Blocker() then return "blocked" end
	if not ns.HasAPI("UseItem") then return "nofunc" end
	return nil
end

function ns.CanBuy()
	if not ns.AtMerchant() then return "merchant" end
	if ns.Combat() then return "combat" end
	if not ns.HasAPI("BuyItem") then return "nofunc" end
	return nil
end

function ns.CanDrop()
	if ns.Combat() then return "combat" end
	if not ns.HasAPI("PickupItem") or not ns.HasAPI("DeleteCursor") then return "nofunc" end
	if ns.Blocker() then return "blocked" end
	return nil
end

ns.WHY = {
	merchant = "先跟商人对话打开商人窗口。",
	combat = "战斗中不碰物品，脱战再来（安全动作要求）。",
	blocked = "交易 / 银行 / 邮箱窗口开着，先关掉：那种情况下用物品是放窗口里，不是卖。",
	nofunc = "这个客户端没有对应的接口，插件不能自动做，只能手动。",
	changed = "这一格的物品变了（背包刚动过），刷新后再点一次。",
	locked = "这一格锁着（在交易 / 邮寄 / 刚点过），稍等再点。",
	cursor = "光标上拿着东西，先把它放回背包。",
	empty = "这一格已经空了。",
	api = "出售调用被游戏拦下了（安全动作保护），下面有原因。",
	money = "钱不够（或留了最低金币），停止购买。",
	batch = "一批卖完了。",
	done = "买完了。",
}
function ns.Why(why)
	return ns.WHY[why] or tostring(why)
end

function ns.CursorItem()
	local kind, id = Call(A.GetCursor)
	if Str(Readable(kind)) ~= "item" then return nil end
	return Num(Readable(id))
end

function ns.ClearCursorIfFull()
	if ns.HasAPI("HasCursor") and Readable(Call(A.HasCursor)) and ns.HasAPI("ClearCursor") then
		Call(A.ClearCursor)
	end
end

---------------------------------------------------------------------------
-- Vendor shelves
---------------------------------------------------------------------------
function ns.MerchantNum()
	return math.max(0, Num(Call(A.MercNum), 0) or 0)
end

function ns.MerchantID(index)
	local id = Num(Readable(Call(A.MercID, index)))
	if id then return id end
	local link = Str(Call(A.MercLink, index))
	if link then return tonumber(link:match("item:(%d+)")) end
	return nil
end

-- { id, index, name, price, stack, avail, maxStack } or nil
function ns.MerchantItem(index)
	local id = ns.MerchantID(index)
	if not id then return nil end
	local price, stack, avail, name
	local info = Call(A.MercInfo, index)
	if type(info) == "table" then
		name = Str(Readable(info.name))
		price = Num(Readable(info.price))
		stack = Num(Readable(info.stackCount), 1)
		avail = Num(Readable(info.numAvailable), -1)
	else
		local n, texture, p, q, a = Call(A.MercItemInfo, index)
		name = Str(Readable(n))
		price = Num(Readable(p))
		stack = Num(Readable(q), 1)
		avail = Num(Readable(a), -1)
	end
	if not price then return nil end
	return {
		id = id, index = index, name = name or ns.ItemName(id), price = price,
		stack = math.max(1, stack or 1), avail = avail or -1,
		maxStack = math.max(1, Num(Call(A.MercStack, index), 20) or 20),
	}
end

function ns.MerchantFind(id)
	id = Num(id)
	if not id then return nil end
	for i = 1, ns.MerchantNum() do
		local m = ns.MerchantItem(i)
		if m and m.id == id then return m end
	end
	return nil
end

---------------------------------------------------------------------------
-- Sell engine
---------------------------------------------------------------------------
function ns.ItemName(id)
	local c = ns.Info(id)
	return (c and c.name) or ("#" .. tostring(id))
end

function ns.Colored(id)
	local c = ns.Info(id)
	if c and c.name then
		return "|cff" .. ns.QualityHex(c.q) .. c.name .. "|r"
	end
	return "|cffff8040" .. "#" .. tostring(id) .. "(读取中)|r"
end

-- every slot that should be sold: grey / white by settings, or listed
function ns.SellTargets()
	local out = {}
	local maxQ = Num(db.settings.listQuality, 1) or 1
	for bag = 0, ns.NumBags() do
		for slot = 1, ns.Slots(bag) do
			local s = ns.Slot(bag, slot)
			if s then
				local q = s.q
				if not q or q < 0 then q = ns.Quality(s.id) end
				local info = ns.Info(s.id)
				if q and not s.locked and not s.noValue and not ns.IsQuest(bag, slot, info) and not ns.Has("exclude", s.id) then
					local listed = ns.Entry("sell", s.id)
					local want, keep = false, 0
					if listed then
						keep = math.max(0, Num(listed.qty, 0) or 0)
						want = (q <= maxQ) or listed.anyQ
					elseif q == 0 and db.settings.sellGray then
						want = true
					elseif q == 1 and db.settings.sellWhite then
						want = true
					end
					-- UseContainerItem sells the whole stack: keep = how many to leave alone
					local count = s.count or 1
					if keep > 0 and count <= keep then want = false end
					if want and count > 0 then
						out[#out + 1] = {
							bag = bag, slot = slot, id = s.id, count = count, q = q,
							price = (info and info.sell) or 0,
							total = ((info and info.sell) or 0) * count,
							link = s.link or (info and info.link), name = info and info.name,
						}
					end
				end
			end
		end
	end
	return out
end

local sellJob

function ns.SellOne(e)
	local s = ns.Slot(e.bag, e.slot)
	if not s then return false, "empty" end
	if s.id ~= e.id or (s.count or 1) ~= (e.count or 1) then return false, "changed" end
	if s.locked then return false, "locked" end
	if ns.HasAPI("HasCursor") and Readable(Call(A.HasCursor)) then return false, "cursor" end
	local ok, err = pcall(A.UseItem, e.bag, e.slot)
	if not ok then return false, "api", Str(err) end
	return true
end

function ns.FinishSell(job)
	if sellJob == job then sellJob = nil end
	if job.n > 0 then
		local extra = (job.left > 0) and ("，还剩 " .. job.left .. " 件，再点一次继续") or ""
		ns.Print(string.format("卖出 %d 件，获得 %s%s（商人「购回」页可买回最近的）。", job.n, ns.Money(job.money), extra))
	elseif job.stop then
		ns.Print(ns.Why(job.stop))
	else
		ns.Print("没有东西卖出去。")
	end
	if job.apiErr then ns.Print("|cffff6060出售接口报错：" .. job.apiErr .. "|r") end
	if #job.failed > 0 then
		local f = job.failed[1]
		local note = (f.why == "changed") and "（背包刚动过，刷新后再点一次）" or ""
		ns.Print("有 " .. #job.failed .. " 件没卖：" .. ns.ItemName(f.id) .. note)
	end
	-- the game may swallow a protected call without any error: look back
	if #job.done > 0 then
		local token = job.token
		ns.After(1.2, function()
			if ns.sellToken ~= token then return end
			local stuck = 0
			for _, e in ipairs(job.done) do
				local s = ns.Slot(e.bag, e.slot)
				if s and s.id == e.id and (s.count or 1) >= (e.count or 1) and not s.locked then stuck = stuck + 1 end
			end
			if stuck > 0 then
				ns.Print("|cffff6060有 " .. stuck .. " 件其实没卖掉：游戏没接受这次出售调用（自动卖被当越权）。|r")
				ns.Print("试试手动点「卖出」按钮（硬件事件），或输入 /whrsell 诊断 看接口状态。")
			end
		end)
	end
	ns.UIRefresh()
end

function ns.StartSell(opt)
	opt = opt or {}
	local why = ns.CanSell()
	if why then
		if not opt.silent then ns.Print(ns.Why(why)) end
		return nil
	end
	local targets = ns.SellTargets()
	if #targets == 0 then
		if not opt.silent then ns.Print("背包里没有符合条件的灰白物品（清单也是空的）。") end
		return nil
	end
	local cap = math.max(1, Num(db.settings.batch, 12) or 12)
	local job = { list = targets, i = 0, n = 0, money = 0, done = {}, failed = {}, left = math.max(0, #targets - cap), stop = nil, auto = opt.auto }
	ns.sellToken = (ns.sellToken or 0) + 1
	job.token = ns.sellToken
	sellJob = job
	local gap = math.max(0.15, Num(db.settings.gap, 0.35) or 0.35)
	local function step()
		if sellJob ~= job then return end
		if not ns.AtMerchant() then job.stop = "merchant"; return ns.FinishSell(job) end
		if ns.Combat() then job.stop = "combat"; return ns.FinishSell(job) end
		if job.i >= cap then job.stop = "batch"; return ns.FinishSell(job) end
		job.i = job.i + 1
		local e = job.list[job.i]
		if not e then return ns.FinishSell(job) end
		local ok, reason, err = ns.SellOne(e)
		if ok then
			job.n = job.n + 1
			job.money = job.money + (e.total or 0)
			job.done[#job.done + 1] = e
		else
			job.failed[#job.failed + 1] = { id = e.id, why = reason }
			if reason == "api" then
				job.apiErr = err
				job.stop = "api"
				return ns.FinishSell(job)
			end
		end
		ns.After(gap, step)
	end
	step()
	return job
end

---------------------------------------------------------------------------
-- Buy engine (restock the buy list from the vendor)
---------------------------------------------------------------------------
-- plan: { { id, index, name, need, stack, price, avail, maxStack } }
function ns.BuyPlan()
	local out = {}
	for id, rec in pairs(db.buy or {}) do
		local target = math.max(0, Num(rec.qty, 0) or 0)
		if target > 0 then
			local have = ns.BagCount(id)
			local need = target - have
			if need > 0 then
				local m = ns.MerchantFind(id)
				if m then
					if m.avail >= 0 then need = math.min(need, m.avail) end
					if need > 0 then
						out[#out + 1] = { id = id, index = m.index, name = m.name, need = need, stack = m.stack, price = m.price, maxStack = m.maxStack, left = need }
					end
				end
			end
		end
	end
	return out
end

local buyJob

function ns.FinishBuy(job)
	if buyJob == job then buyJob = nil end
	if job.bought > 0 then
		ns.Print(string.format("补货 %d 件，花了 %s。", job.bought, ns.Money(job.spent)))
	end
	if job.stop and job.stop ~= "done" then
		ns.Print(ns.Why(job.stop))
	end
	if job.apiErr then ns.Print("|cffff6060购买接口报错：" .. job.apiErr .. "|r") end
	if job.bought == 0 and not job.stop and not job.apiErr then
		ns.Print("商人这里没有买入清单要补的东西（或不缺）。")
	end
	ns.UIRefresh()
end

function ns.StartBuy(opt)
	opt = opt or {}
	local why = ns.CanBuy()
	if why then
		if not opt.silent then ns.Print(ns.Why(why)) end
		return nil
	end
	local plan = ns.BuyPlan()
	if #plan == 0 then
		if not opt.silent then ns.Print("不需要补货：商人没有清单里的东西，或背包里已经够了。") end
		return nil
	end
	local job = { plan = plan, i = 1, bought = 0, spent = 0, stop = nil }
	buyJob = job
	local gap = math.max(0.2, Num(db.settings.buyGap, 0.6) or 0.6)
	local keep = math.max(0, Num(db.settings.buyKeep, 0) or 0)
	local function step()
		if buyJob ~= job then return end
		if not ns.AtMerchant() then job.stop = "merchant"; return ns.FinishBuy(job) end
		if ns.Combat() then job.stop = "combat"; return ns.FinishBuy(job) end
		local e = job.plan[job.i]
		if not e then job.stop = "done"; return ns.FinishBuy(job) end
		if (e.left or 0) <= 0 then job.i = job.i + 1; return ns.After(gap, step) end
		local m = ns.MerchantItem(e.index)
		if not m or m.id ~= e.id then m = ns.MerchantFind(e.id) end
		if not m then e.left = 0; return ns.After(gap, step) end
		local batch = math.max(1, m.stack)
		local unit = math.max(1, (m.price or 0) / batch)
		local purse = Num(Call(A.GetMoney), 0) or 0
		local qty = e.left
		if m.avail >= 0 then qty = math.min(qty, m.avail) end
		qty = math.min(qty, m.maxStack)
		qty = math.min(qty, math.floor(math.max(0, purse - keep) / unit))
		if batch > 1 then
			-- the vendor sells whole stacks: round to a multiple of the stack size
			qty = math.floor(qty / batch) * batch
			if qty <= 0 and (m.avail < 0 or m.avail >= batch) and purse - keep >= unit * batch then qty = batch end
		end
		if qty <= 0 then job.stop = "money"; return ns.FinishBuy(job) end
		local ok, err = pcall(A.BuyItem, m.index, qty)
		if not ok then
			job.apiErr = Str(err) or "?"
			job.stop = "api"
			return ns.FinishBuy(job)
		end
		e.left = e.left - qty
		job.bought = job.bought + qty
		job.spent = job.spent + qty * unit
		if e.left <= 0 then job.i = job.i + 1 end
		ns.After(gap, step)
	end
	step()
	return job
end

---------------------------------------------------------------------------
-- Drop engine
-- ⛔ PickupContainerItem / DeleteCursorItem need a real mouse click: call
--    these only from a button OnClick, never from an event or a timer.
---------------------------------------------------------------------------
function ns.DropTargets()
	local out = {}
	local maxQ = math.min(1, Num(db.settings.dropQuality, 0) or 0)
	for bag = 0, ns.NumBags() do
		for slot = 1, ns.Slots(bag) do
			local s = ns.Slot(bag, slot)
			if s and not s.locked then
				local q = s.q or ns.Quality(s.id)
				if q and q <= maxQ and not ns.Has("exclude", s.id) then
					local listed = ns.Has("drop", s.id)
					local grayAll = db.settings.dropGrayAll and q == 0
					local sellList = db.settings.dropList and ns.Has("sell", s.id)
					if listed or grayAll or sellList or (q == 0 and ns.Count("drop") == 0 and not db.settings.dropList) then
						local info = ns.Info(s.id)
						if not ns.IsQuest(bag, slot, info) then
							out[#out + 1] = { bag = bag, slot = slot, id = s.id, count = s.count or 1, q = q, link = s.link or (info and info.link), name = info and info.name }
						end
					end
				end
			end
		end
	end
	return out
end

-- one click destroys as many slots as the client allows; returns the count
function ns.DropAll(opt)
	opt = opt or {}
	local why = ns.CanDrop()
	if why then ns.Print(ns.Why(why)); return 0 end
	local targets = ns.DropTargets()
	if #targets == 0 then
		ns.Print("没有可丢的东西：丢弃清单是空的（要连灰品一起丢，去设置里勾「顺手丢所有灰色」）。")
		return 0
	end
	if not opt.sure then
		ns.Print("|cffffd100再点一次确认丢弃 " .. #targets .. " 件（丢了就找不回来）。|r")
		ns.dropArmed = { t = (GetTime and GetTime()) or 0, n = #targets }
		return 0
	end
	ns.dropArmed = nil
	local cap = math.max(1, Num(db.settings.batch, 12) or 12)
	local n, stop = 0, nil
	for i = 1, math.min(#targets, cap) do
		local e = targets[i]
		local s = ns.Slot(e.bag, e.slot)
		if not s then
			stop = "empty"
		elseif s.id ~= e.id then
			stop = "changed"
		elseif s.locked then
			stop = "locked"
		else
			ns.ClearCursorIfFull()
			local ok = pcall(A.PickupItem, e.bag, e.slot)
			if not ok then
				stop = "nofunc"
			elseif ns.CursorItem() ~= e.id then
				stop = "cursor"
				ns.ClearCursorIfFull()
			else
				if not pcall(A.DeleteCursor) then stop = "nofunc" end
				if ns.CursorItem() == e.id then
					stop = "blocked"
					break
				end
				n = n + 1
			end
		end
		if stop then break end
	end
	if n > 0 then ns.Print("丢弃了 " .. n .. " 件物品。") end
	if stop == "blocked" then
		ns.Print("|cffff6060光标上还拿着物品：游戏可能要弹确认框或拦下了这一次，剩下的没丢。|r")
	elseif stop then
		ns.Print(ns.Why(stop))
	end
	ns.UIRefresh()
	return n
end

---------------------------------------------------------------------------
-- Diagnostics (run /whrsell 诊断 on the live client)
---------------------------------------------------------------------------
local function yn(v)
	if v == nil then return "没有这个接口" end
	return v and "是" or "否"
end

function ns.Diag()
	ns.Print("|cffffd100whrSell 诊断|r")
	ns.Print("  出售接口 UseContainerItem = " .. tostring(ns.HasAPI("UseItem")))
	ns.Print("  购买接口 BuyMerchantItem = " .. tostring(ns.HasAPI("BuyItem")))
	ns.Print("  丢弃接口 PickupContainerItem / DeleteCursorItem = " .. tostring(ns.HasAPI("PickupItem")) .. " / " .. tostring(ns.HasAPI("DeleteCursor")))
	ns.Print("  物品接口 C_Item.GetItemInfo = " .. tostring(ns.HasAPI("GetItemInfo")) .. " · GetItemQualityByID = " .. tostring(ns.HasAPI("GetItemQuality")))
	ns.Print("  商人接口 C_MerchantFrame.GetItemInfo = " .. tostring(ns.HasAPI("MercInfo")) .. " · GetMerchantItemInfo = " .. tostring(ns.HasAPI("MercItemInfo")))
	ns.Print(string.format("  在商人处 = %s（MerchantFrame 显示 %s · 事件记的 %s · 游戏交互状态 %s）",
		yn(ns.AtMerchant()), yn(ns.Shown("MerchantFrame")), yn(merchantFlag), yn(ns.Interacting())))
	ns.Print(string.format("  战斗中 = %s · 挡着的窗口 = %s · 光标拿东西 = %s",
		yn(ns.Combat()), tostring(ns.Blocker() or "无"), yn(ns.HasAPI("HasCursor") and Readable(Call(A.HasCursor)))))
	ns.Print("  现在能卖 = " .. (ns.CanSell() or "是") .. " · 能买 = " .. (ns.CanBuy() or "是") .. " · 能丢 = " .. (ns.CanDrop() or "是"))
	local list = ns.SellTargets()
	local c = 0
	for _, e in ipairs(list) do c = c + (e.total or 0) end
	ns.Print(string.format("  背包里可卖 %d 件，估计 %s · 商人货架 %d 格", #list, ns.Money(c), ns.MerchantNum()))
	ns.Print(string.format("  清单：卖出 %d · 买入 %d · 排除 %d · 丢弃 %d", ns.Count("sell"), ns.Count("buy"), ns.Count("exclude"), ns.Count("drop")))
	return true
end

---------------------------------------------------------------------------
-- Shared refresh hook (whrSellUI.lua fills this in)
---------------------------------------------------------------------------
ns.UIRefresh = function() end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------
local ev = CreateFrame("Frame")
for _, name in ipairs({ "MERCHANT_SHOW", "MERCHANT_CLOSED", "PLAYER_ENTERING_WORLD", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED",
	"BAG_UPDATE", "BAG_UPDATE_DELAYED", "GET_ITEM_INFO_RECEIVED" }) do
	pcall(ev.RegisterEvent, ev, name)
end

ev:SetScript("OnEvent", function(_, event, a1)
	if event == "MERCHANT_SHOW" then
		ns.MerchantEvent("show")
	elseif event == "MERCHANT_CLOSED" then
		ns.MerchantEvent("closed")
	end
	ns.OnEvent(event, a1)
end)

-- whrSellUI.lua replaces this no-op
function ns.OnEvent() end
