-- whrAmmo v1.0.0 -- 独立「弹药 / 投掷武器数量提示」（功能对标 !Pig 的 BABY_TISPAMMO + ammoMin1 / ammoMin2）
-- 目标客户端: 魔兽无限服 WOW_PROJECT_CAMELOT, Interface 16001。不依赖 !Pig / Deadeye / GearInsight。
-- 判定沿用同客户端已验证的两份实现（只读参考, 没抄代码）:
--   弓(子类2) / 弩(子类18) -> 箭 ; 枪(子类3) -> 子弹 ; 投掷(子类16) -> 数远程武器那一格自己的数量
--   新客户端弓 / 枪可能落在主手而不是远程格 -> 远程格(18)认不出来再看主手(16)
--   弹药发数: 弹药栏(0)读数 + 逐格数背包, 取大的（同客户端实测: 只读弹药栏一格会读成 0）
-- 无限服铁律:
--   1) 全局 GetSpellInfo 已移除 —— 本插件不取法术, 只用物品 / 背包 / 装备栏 API
--   2) 可能返保密值(secret)的 API 一律 pcall + Readable 守卫: 密文只赋值比较, 不拼接不当表键
--   3) UI 更新函数开头 InCombatLockdown() 就 return（比较 secret 会报错）, 记 pending, PLAYER_REGEN_ENABLED 脱战再刷
--   4) 双阈值: 低于 low(默认600) 黄, 低于 critical(默认100) 红, 耗尽 / 弹药槽空 = 红 + 聊天告警
-- 命令: /whrammo（别名 /pa）; /whrammo unlock 拖位置; /whrammo dbg 打印客户端真实读数

local ADDON = ...

---------------------------------------------------------------------------
-- 常量
---------------------------------------------------------------------------
local CLASS_WEAPON, CLASS_PROJECTILE = 2, 6
local SUB_BOW, SUB_GUN, SUB_CROSSBOW, SUB_THROWN = 2, 3, 18, 16
local SLOT_RANGED, SLOT_AMMO, SLOT_MAINHAND = 18, 0, 16

local KIND_ARROW, KIND_BULLET, KIND_THROWN, KIND_NONE = "arrow", "bullet", "thrown", "none"
local WEAPON_KIND = { [SUB_BOW] = KIND_ARROW, [SUB_CROSSBOW] = KIND_ARROW, [SUB_GUN] = KIND_BULLET }
local AMMO_SUB = { [KIND_ARROW] = SUB_BOW, [KIND_BULLET] = SUB_GUN }
local KIND_LABEL = { [KIND_ARROW] = "箭", [KIND_BULLET] = "子弹", [KIND_THROWN] = "投掷武器", [KIND_NONE] = "远程武器" }
-- 图标兜底用同客户端已在跑的纹理号（Deadeye 132382 / 132384, !Pig 135426 / 136520）
local FALLBACK_ICON = { [KIND_ARROW] = 132382, [KIND_BULLET] = 132384, [KIND_THROWN] = 135426, [KIND_NONE] = 136520 }
local COLOR = {
	ok = { 0.9, 0.9, 0.9 },
	low = { 1, 0.82, 0 },
	critical = { 1, 0.25, 0.25 },
	empty = { 1, 0.25, 0.25 },
	secret = { 0.6, 0.6, 0.6 },
}

local NONE_QUIET = 600
local REFRESH_SECONDS = 1.0
local PULSE_SECONDS = 3

local AMMO_TEXT = {
	low = "弹药偏低：|cffffd100%d|r 发%s（提醒线 %d）",
	critical = "弹药快打光了：只剩 |cffff4040%d|r 发%s（红线 %d）",
	empty = "弹药打光了：%s，|cffff4040该补弹药|r",
}
local THROWN_TEXT = {
	low = "投掷武器偏低：只剩 |cffffd100%d|r 把（提醒线 %d）",
	critical = "投掷武器快用完：只剩 |cffff4040%d|r 把（红线 %d）",
	empty = "投掷武器用光了：|cffff4040该补投掷武器|r",
}

---------------------------------------------------------------------------
-- 存档（默认值对标 !Pig: ammoMin2 = 600 黄线, ammoMin1 = 100 红线）
---------------------------------------------------------------------------
if type(whrAmmoDB) ~= "table" then whrAmmoDB = {} end
local db = whrAmmoDB

local DEFAULTS = {
	low = 600,
	critical = 100,
	show = "low",
	alert = true,
	sound = true,
	warnNoWeapon = true,
	enabled = true,
	scale = 1,
	locked = true,
	point = "TOP",
	x = -80,
	y = -200,
}

local function RestoreDefaults()
	for key, value in pairs(DEFAULTS) do
		db[key] = value
	end
end

if db.init ~= true then
	RestoreDefaults()
	db.init = true
end

---------------------------------------------------------------------------
-- 铁律工具: 保密值守卫 + pcall
---------------------------------------------------------------------------
local issecretvalue = issecretvalue

local function Secret(value)
	return issecretvalue ~= nil and issecretvalue(value) == true
end

-- 读得出来就原样返回; 保密值 / nil 一律换成 fallback（连 nil 比较都不能碰密文）
local function Readable(value, fallback)
	if Secret(value) then return fallback end
	if value == nil then return fallback end
	return value
end

-- 所有可能报错 / 返 secret 的 API 走这里, 直接透传 pcall 的 ok 和返回值
local function Call(fn, ...)
	if type(fn) ~= "function" then return false end
	return pcall(fn, ...)
end

-- 新版命名空间优先, 退化到旧全局
local function API(namespace, name)
	if type(name) ~= "string" then return nil end
	if type(namespace) == "table" then
		local fn = namespace[name]
		if type(fn) == "function" then return fn end
	end
	if type(_G) == "table" then
		local fn = _G[name]
		if type(fn) == "function" then return fn end
	end
	return nil
end

local function Number(value)
	if Secret(value) then return nil end
	return tonumber(value)
end

local function Print(text)
	if type(text) ~= "string" then return end
	if not DEFAULT_CHAT_FRAME then return end
	DEFAULT_CHAT_FRAME:AddMessage("|cffffd100whrAmmo|r " .. text)
end

---------------------------------------------------------------------------
-- 装备栏 / 物品读取（全部 pcall + Readable）
---------------------------------------------------------------------------
local function SlotID(name, fallback)
	local ok, slot = Call(API(C_PaperDollInfo, "GetInventorySlotInfo"), name)
	slot = ok and Readable(slot)
	if type(slot) == "number" then return slot end
	return fallback
end

local function SlotItem(unit, slot)
	if type(slot) ~= "number" then return nil end
	local ok, id = Call(API(C_Inventory, "GetInventoryItemID"), unit, slot)
	id = ok and Readable(id)
	if type(id) ~= "number" then
		ok, id = Call(API(nil, "GetInventoryItemID"), unit, slot)
		id = ok and Readable(id)
		if type(id) ~= "number" then id = nil end
	end
	return id
end

-- 返回 数量, 是不是保密值（数量 = nil 表示这个格没读到数）
local function SlotCount(unit, slot)
	if type(slot) ~= "number" then return nil, false end
	local value, secret = nil, false
	local ok, count = Call(API(C_Inventory, "GetInventoryItemCount"), unit, slot)
	if ok then
		value = Number(count)
		secret = Secret(count)
	end
	if not value then
		local ok2, count2 = Call(API(nil, "GetInventoryItemCount"), unit, slot)
		if ok2 then
			value = value or Number(count2)
			secret = secret or Secret(count2)
		end
	end
	return value, secret == true
end

local instantCache = {}

-- { icon, classID, subID }; 读不出来返回 nil（不缓存, 等物品信息下来了再问）
local function Instant(itemID)
	if type(itemID) ~= "number" then return nil end
	local hit = instantCache[itemID]
	if hit ~= nil then return hit end
	local ok, _, _, _, _, icon, classID, subID = Call(API(C_Item, "GetItemInfoInstant"), itemID)
	if not ok then return nil end
	icon, classID, subID = Readable(icon), Number(classID), Number(subID)
	if not classID then return nil end
	local info = { icon = icon, classID = classID, subID = subID }
	instantCache[itemID] = info
	return info
end

local function ItemName(itemID)
	if type(itemID) ~= "number" then return nil end
	local ok, name = Call(API(C_Item, "GetItemInfo"), itemID)
	if not ok then return nil end
	return Readable(name)
end

local function BagMax()
	return Number(NUM_BAG_SLOTS) or 4
end

local function ContainerSlotCount(bag)
	local ok, count = Call(API(C_Container, "GetContainerNumSlots"), bag)
	count = ok and Number(count)
	if not count then
		ok, count = Call(API(nil, "GetContainerNumSlots"), bag)
		count = ok and Number(count)
	end
	return count or 0
end

-- 背包 + 箭袋 / 弹药袋里某一类物品(classID + subID)一共多少个; 第二个返回量 = 有格子没读到数
local function CountInBags(classID, subID)
	local infoFn = API(C_Container, "GetContainerItemInfo") or API(nil, "GetContainerItemInfo")
	local total, unreadable = 0, false
	for bag = 0, BagMax() do
		for slot = 1, ContainerSlotCount(bag) do
			local ok, info = Call(infoFn, bag, slot)
			if ok then
				local id = (type(info) == "table") and Number(info.itemID) or nil
				local stack = (type(info) == "table") and Number(info.stackCount) or nil
				if id and stack then
					local item = Instant(id)
					if item and item.classID == classID and item.subID == subID then
						total = total + stack
					end
				elseif id then
					unreadable = true
				end
			else
				unreadable = true
			end
		end
	end
	return total, unreadable
end

---------------------------------------------------------------------------
-- 现在什么状态: kind / itemID / name / icon / count / secret / slotEmpty
---------------------------------------------------------------------------
local function FindWeapon()
	local slots = { { "RangedSlot", SLOT_RANGED }, { "MainHandSlot", SLOT_MAINHAND } }
	for _, def in ipairs(slots) do
		local itemID = SlotItem("player", SlotID(def[1], def[2]))
		local info = itemID and Instant(itemID)
		if info and info.classID == CLASS_WEAPON then
			local kind = WEAPON_KIND[info.subID]
			if kind then
				return kind, itemID
			elseif info.subID == SUB_THROWN then
				return KIND_THROWN, itemID
			end
		end
	end
	return nil, nil
end

local function ReadState()
	local st = { kind = nil, itemID = nil, name = nil, icon = nil, count = nil, secret = false, slotEmpty = false, partial = false }
	local kind, weaponID = FindWeapon()

	if kind == KIND_THROWN then
		local info = Instant(weaponID)
		st.kind, st.itemID, st.name = kind, weaponID, ItemName(weaponID)
		st.icon = info and info.icon or FALLBACK_ICON[kind]
		local slotCount, slotSecret = SlotCount("player", SlotID("RangedSlot", SLOT_RANGED))
		local bagCount, bagUnreadable = CountInBags(CLASS_WEAPON, SUB_THROWN)
		st.count = math.max(Number(slotCount) or 0, bagCount)
		st.partial = (slotSecret or bagUnreadable) == true
		-- 有东西读不出来（密文 / 背包没加载）而且数是 0 → 说「?」, 不能当成「打光了」乱叫
		st.secret = st.partial and st.count == 0
		return st
	end

	if kind then
		local ammoSlot = SlotID("AmmoSlot", SLOT_AMMO)
		local ammoID = SlotItem("player", ammoSlot)
		local slotCount, slotSecret = SlotCount("player", ammoSlot)
		local bagCount, bagUnreadable = CountInBags(CLASS_PROJECTILE, AMMO_SUB[kind])
		local info = ammoID and Instant(ammoID)
		st.kind, st.itemID, st.name = kind, ammoID, ItemName(ammoID)
		st.icon = info and info.icon or FALLBACK_ICON[kind]
		st.count = math.max(Number(slotCount) or 0, bagCount)
		st.partial = (slotSecret or bagUnreadable) == true
		st.secret = st.partial and st.count == 0
		st.slotEmpty = (ammoID == nil) and (st.count == 0)
		return st
	end

	st.kind, st.icon, st.count = KIND_NONE, FALLBACK_ICON[KIND_NONE], 0
	return st
end

local function LevelOf(count)
	if type(count) ~= "number" then return "secret" end
	if count <= 0 then return "empty" end
	if count < (Number(db.critical) or 100) then return "critical" end
	if count < (Number(db.low) or 600) then return "low" end
	return "ok"
end

local function IsHunter()
	local ok, _, english = Call(API(nil, "UnitClassBase") or API(nil, "UnitClass"), "player")
	if not ok then return false end
	return Readable(english, "") == "HUNTER"
end

---------------------------------------------------------------------------
-- 聊天 + 声音告警（只在「往下掉档」时说一次, 补回去再说下一档）
---------------------------------------------------------------------------
local frame, driver
local seen = { kind = nil, count = nil, level = nil, noneAt = nil }
local pulseStop = 0

local function PlayAlert()
	if not db.sound then return end
	local kit = Readable(SOUNDKIT and SOUNDKIT.RAID_WARNING)
	if type(kit) == "number" then
		Call(API(nil, "PlaySound"), kit, "Master")
	end
end

local function Pulse()
	if not frame then return end
	pulseStop = GetTime() + PULSE_SECONDS
	frame:SetScript("OnUpdate", function(self, elapsed)
		local left = pulseStop - GetTime()
		if left <= 0 then
			self:SetAlpha(1)
			self:SetScript("OnUpdate", nil)
			return
		end
		self:SetAlpha(0.55 + 0.45 * math.abs(math.cos(left * 4)))
	end)
end

local function Warn(text)
	if not db.alert then return end
	Print(text)
	PlayAlert()
	Pulse()
end

local function CheckAlerts(st)
	if not db.alert or not st then return end
	if st.kind == KIND_NONE then
		seen.kind, seen.count, seen.level = nil, nil, nil
		if not db.warnNoWeapon or not IsHunter() then return end
		if seen.noneAt and GetTime() - seen.noneAt < NONE_QUIET then return end
		seen.noneAt = GetTime()
		Warn("未装备远程武器：弓 / 弩 / 枪 / 投掷武器都没装, 打不了远程。")
		return
	end
	if not db.enabled then return end
	local kind, count = Readable(st.kind, ""), Number(st.count)
	if st.secret or not count then return end
	local level = LevelOf(count)
	local dropped = (seen.kind ~= kind) or (seen.level == nil) or ((Number(seen.count) or count) > count)
	local changed = seen.level ~= level
	seen.kind, seen.count, seen.level = kind, count, level
	if not (dropped and changed) or level == "ok" then return end
	local label = KIND_LABEL[kind] or "弹药"
	if kind == KIND_THROWN then
		if level == "empty" then
			Warn(THROWN_TEXT.empty)
		else
			Warn(string.format(THROWN_TEXT[level], count, Number(db.low) or 600))
		end
	elseif level == "empty" then
		Warn(string.format(AMMO_TEXT.empty, st.slotEmpty and "弹药槽是空的" or (st.name or label)))
	else
		Warn(string.format(AMMO_TEXT[level], count, label, Number(db.low) or 600))
	end
end

---------------------------------------------------------------------------
-- 图标 + 数字
---------------------------------------------------------------------------
local function ShowText(text, color)
	frame.label:SetText("")
	frame.count:SetText(tostring(text))
	frame.count:SetTextColor(color[1], color[2], color[3])
end

local function ShowLabel(text, color)
	frame.count:SetText("")
	frame.label:SetText(tostring(text))
	frame.label:SetTextColor(color[1], color[2], color[3])
end

local function ApplyState(st)
	if not frame then return end
	if not db.enabled or not st then
		frame:Hide()
		return
	end
	if st.kind == KIND_NONE then
		if db.warnNoWeapon and IsHunter() then
			frame.icon:SetTexture(FALLBACK_ICON[KIND_NONE])
			frame.icon:SetDesaturated(false)
			ShowLabel("未装备远程武器", COLOR.critical)
			frame:Show()
		else
			frame:Hide()
		end
		return
	end
	frame.icon:SetTexture(Readable(st.icon, FALLBACK_ICON[Readable(st.kind, KIND_ARROW)]))
	if st.secret then
		frame.icon:SetDesaturated(true)
		ShowText("?", COLOR.secret)
		frame:Show()
		return
	end
	local level = LevelOf(st.count)
	local color = COLOR[level] or COLOR.ok
	frame.icon:SetDesaturated(level == "empty")
	if level == "ok" then
		if db.show == "always" then
			ShowText(st.count, color)
			frame:Show()
		else
			frame:Hide()
		end
	elseif level == "low" then
		ShowText(st.count .. " / " .. (Number(db.low) or 600), color)
		frame:Show()
	elseif level == "critical" then
		ShowText(st.count .. " / " .. (Number(db.critical) or 100), color)
		frame:Show()
	else
		ShowText("0", color)
		frame:Show()
	end
end

---------------------------------------------------------------------------
-- 刷新（铁律 3: 战斗中不刷, 记 pending, 脱战再刷）
---------------------------------------------------------------------------
local function Update(force)
	if not frame then return end
	if InCombatLockdown() then
		frame.pending = true
		return
	end
	local pending = frame.pending
	frame.pending = nil
	local st = ReadState()
	frame.state = st
	ApplyState(st)
	local now = GetTime()
	if force or pending or not frame.lastCheck or now - frame.lastCheck >= 1 then
		frame.lastCheck = now
		CheckAlerts(st)
	end
end

---------------------------------------------------------------------------
-- 界面
---------------------------------------------------------------------------
frame = CreateFrame("Button", "whrAmmoFrame", UIParent)
frame:SetSize(30, 30)
frame:SetFrameStrata("MEDIUM")
frame:SetMovable(true)
frame:SetScale(Number(db.scale) or 1)
frame:RegisterForDrag("LeftButton")
frame:SetClampedToScreen(true)

frame.icon = frame:CreateTexture(nil, "ARTWORK")
frame.icon:SetSize(30, 30)
frame.icon:SetPoint("LEFT", frame, "LEFT", 0, 0)
frame.icon:SetTexCoord(0.08, 0.92, 0.08, 0.92)

frame.count = frame:CreateFontString(nil, "OVERLAY", "GameFontNormalHuge")
frame.count:SetPoint("LEFT", frame.icon, "RIGHT", 5, 5)
frame.count:SetJustifyH("LEFT")

frame.label = frame:CreateFontString(nil, "OVERLAY", "GameFontNormal")
frame.label:SetPoint("LEFT", frame.icon, "RIGHT", 5, -7)
frame.label:SetJustifyH("LEFT")

local function SavePosition()
	local _, _, point, x, y = frame:GetPoint()
	if point and x and y then
		db.point, db.x, db.y = point, x, y
	end
end

frame:SetScript("OnDragStart", function(self)
	if db.locked then return end
	self:StartMoving()
end)
frame:SetScript("OnDragStop", function(self)
	self:StopMovingOrSizing()
	SavePosition()
end)
frame:SetScript("OnEnter", function(self)
	if not GameTooltip then return end
	GameTooltip:SetOwner(self, "ANCHOR_TOP")
	GameTooltip:SetText("弹药 / 投掷武器提示", 1, 1, 1)
	local st = self.state
	if st and st.kind and st.kind ~= KIND_NONE then
		if st.name then
			GameTooltip:AddLine(st.name, 0.9, 0.9, 0.9)
		end
		GameTooltip:AddLine("剩余 " .. tostring(st.count) .. " · 黄线 " .. tostring(Number(db.low) or 600) .. " · 红线 " .. tostring(Number(db.critical) or 100), 1, 1, 1)
		if st.secret then
			GameTooltip:AddLine("战斗中这个数读不出来（客户端保密值）, 脱战再刷。", 0.6, 0.6, 0.6, true)
		end
	else
		GameTooltip:AddLine("没装备远程武器：弓 / 弩 / 枪 / 投掷武器。", 1, 0.3, 0.3, true)
	end
	GameTooltip:AddLine("指令 /whrammo（挪位置: /whrammo unlock）", 0.6, 0.6, 0.6, true)
	GameTooltip:Show()
end)
frame:SetScript("OnLeave", function()
	if GameTooltip then GameTooltip:Hide() end
end)

frame:SetPoint(db.point or "TOP", UIParent, db.point or "TOP", Number(db.x) or -80, Number(db.y) or -200)
frame:Hide()

-- 事件 / 轮询挂在单独的驱动帧上: 告警闪烁会临时占用 frame 的 OnUpdate, 不能抢同一个脚本
driver = CreateFrame("Frame", "whrAmmoDriver", UIParent)
for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "PLAYER_EQUIPMENT_CHANGED", "PLAYER_REGEN_ENABLED",
	"PLAYER_REGEN_DISABLED", "PLAYER_LOGOUT", "BAG_UPDATE_DELAYED", "PLAYER_UPDATE_RESTING" }) do
	driver:RegisterEvent(event)
end
if driver.RegisterUnitEvent then
	driver:RegisterUnitEvent("UNIT_INVENTORY_CHANGED", "player")
else
	driver:RegisterEvent("UNIT_INVENTORY_CHANGED")
end
driver:SetScript("OnEvent", function(self, event)
	if event == "PLAYER_REGEN_DISABLED" then
		frame.pending = true
		return
	end
	if event == "PLAYER_LOGOUT" then
		SavePosition()
		return
	end
	Update(event == "PLAYER_ENTERING_WORLD")
end)
driver:SetScript("OnUpdate", function(self, elapsed)
	self.spent = (self.spent or 0) + elapsed
	if self.spent < REFRESH_SECONDS then return end
	self.spent = 0
	if InCombatLockdown() then
		frame.pending = true
		return
	end
	if frame.pending then
		Update(true)
	end
end)

---------------------------------------------------------------------------
-- 指令
---------------------------------------------------------------------------
local function Help()
	Print("|cffffd100on / off|r 开关  |cffffd100always|r 数字常驻（默认只在偏低时出来）  |cffffd100reset|r 恢复默认")
	Print("|cffffd100low 600|r 黄线  |cffffd100crit 100|r 红线  |cffffd100scale 1.5|r 放大  |cffffd100unlock|r 拖位置")
	Print("|cffffd100alert on/off|r 聊天提示  |cffffd100sound on/off|r 声音  |cffffd100noweapon on/off|r 没远程武器提示")
	Print("|cffffd100test|r 立刻按当前读数报一次  |cffffd100dbg|r 打印客户端真实读数（实机排查用）")
end

local function NextBoolean(arg, current)
	local value = string.lower(Readable(arg, ""))
	if value == "on" or value == "1" or value == "true" then return true end
	if value == "off" or value == "0" or value == "false" then return false end
	return not current
end

local function Debug()
	local st = ReadState()
	Print("读数 kind=" .. tostring(st.kind) .. " itemID=" .. tostring(st.itemID) .. " name=" .. tostring(st.name))
	Print("读数 count=" .. tostring(st.count) .. " secret=" .. tostring(st.secret) .. " slotEmpty=" .. tostring(st.slotEmpty)
		.. " 背包没读到=" .. tostring(st.partial))
	Print("弹药栏格=" .. tostring(SlotID("AmmoSlot", SLOT_AMMO)) .. " 远程格=" .. tostring(SlotID("RangedSlot", SLOT_RANGED))
		.. " 背包格数=" .. tostring(BagMax()))
end

local function OnSlash(input)
	local cmd, arg = string.match(Readable(input, ""), "^(%S+)%s*(.*)$")
	cmd = string.lower(Readable(cmd, ""))
	if cmd == "" or cmd == "help" then
		Help()
	elseif cmd == "on" then
		db.enabled = true
		Update(true)
		Print("已打开。")
	elseif cmd == "off" then
		db.enabled = false
		frame:Hide()
		Print("已关闭（/whrammo on 再开）。")
	elseif cmd == "always" then
		db.show = (db.show == "always") and "low" or "always"
		Update(true)
		Print("显示方式：" .. tostring(db.show))
	elseif cmd == "low" or cmd == "crit" then
		local value = Number(arg)
		if not value then
			Print("要个数字, 例 /whrammo " .. cmd .. " " .. tostring(cmd == "low" and 600 or 100))
			return
		end
		if cmd == "low" then
			db.low = value
		else
			db.critical = value
		end
		Update(true)
		Print("黄线 " .. tostring(Number(db.low) or 600) .. " · 红线 " .. tostring(Number(db.critical) or 100))
	elseif cmd == "alert" then
		db.alert = NextBoolean(arg, db.alert)
		Print("聊天提示：" .. (db.alert and "开" or "关"))
	elseif cmd == "sound" then
		db.sound = NextBoolean(arg, db.sound)
		Print("声音：" .. (db.sound and "开" or "关"))
	elseif cmd == "noweapon" then
		db.warnNoWeapon = NextBoolean(arg, db.warnNoWeapon)
		Update(true)
		Print("未装备远程武器提示：" .. (db.warnNoWeapon and "开" or "关"))
	elseif cmd == "lock" or cmd == "unlock" then
		db.locked = (cmd == "lock")
		Print(db.locked and "位置已锁住。" or "现在可以左键拖动图标（拖完 /whrammo lock 锁住）。")
	elseif cmd == "scale" then
		local value = Number(arg) or 1.5
		db.scale = value
		frame:SetScale(value)
		Print("缩放：" .. tostring(value))
	elseif cmd == "reset" then
		RestoreDefaults()
		frame:SetPoint(db.point, UIParent, db.point, db.x, db.y)
		frame:SetScale(db.scale)
		instantCache = {}
		Update(true)
		Print("已恢复默认设置。")
	elseif cmd == "test" then
		local st = ReadState()
		ApplyState(st)
		if not db.alert then
			Print("（聊天提示现在是关的, /whrammo alert on 才会报）")
		end
		seen.kind, seen.count, seen.level = nil, nil, nil
		CheckAlerts(st)
		Debug()
	elseif cmd == "dbg" then
		Debug()
	else
		Print("不认识 " .. tostring(cmd) .. "（/whrammo help）")
	end
end

SLASH_WHRAMMO1 = "/whrammo"
_G.SLASH_WHRAMMO9 = "/弹药"
SLASH_WHRAMMO2 = "/wam"
if type(SlashCmdList) == "table" then
	SlashCmdList.WHRAMMO = OnSlash
end

---------------------------------------------------------------------------
-- 首登提示（每个角色只说一次）
---------------------------------------------------------------------------
if db.helpShown ~= ADDON then
	db.helpShown = ADDON
	Print("弹药提示已开：偏低变黄、快打光变红并叫一声。改阈值 /whrammo low 600 或 /whrammo crit 100, 挪位置 /whrammo unlock")
end

Update(true)
