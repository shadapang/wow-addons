-- whrSuite · 其余功能页的占位（照 PageMount.lua 改造）
-- 每页三件事：① ns.RegisterSettings 登记设置 ② ns.RegisterPage 登记页（带 cat 归属）③ get/set 换原存档键
-- ⛔ 占位页不改任何原插件行为；cat 决定它挂在哪个一级大类下，页 key 不变。
local _, ns = ...

local STUBS = {
	{ key = "bank",    title = "背包整理", cat = "general", order = 20, hint = "专属袋保守判定 · 待接入；读写 whrBankDB" },
	{ key = "sell",    title = "自动买卖", cat = "general", order = 21, hint = "白名单卖垃圾 · 待接入；读写 whrSellDB" },
	{ key = "ammo",    title = "弹药提醒", cat = "class",   order = 30, hint = "密文弹药计数 · 待接入；读写 whrAmmoDB" },
	{ key = "feedpet", title = "宠物喂食", cat = "class",   order = 31, hint = "三级选粮（tier→等级→堆数）· 待接入；读写 whrFeedPetDB" },
	{ key = "aspect",  title = "守护提醒", cat = "class",   order = 32, hint = "守护到期提醒 · 待接入；读写 whrAspectDB" },
	{ key = "range",   title = "射程指示", cat = "monitor", order = 40, hint = "射程阶梯估算 · 待接入；读写 whrRangeDB" },
	{ key = "xp",      title = "经验监控", cat = "monitor", order = 41, hint = "经验/连读确认 · 待接入；读写 whrXPDB" },
	{ key = "fish",    title = "钓鱼助手", cat = "prof",    order = 50, hint = "钓鱼相关（ForeverFishing / FishingHelperPlus）· 单页大类直接一格 · 待接入" },
}

for _, s in ipairs(STUBS) do
	ns.RegisterPage({
		key = s.key, title = s.title, cat = s.cat, order = s.order,
		build = function(p)
			local h = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
			h:SetPoint("TOPLEFT", 16, -14); h:SetText(s.title)
			local n = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			n:SetPoint("TOPLEFT", 16, -48); n:SetText(s.hint)
			local tip = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			tip:SetPoint("TOPLEFT", 16, -76)
			tip:SetText("照 PageMount.lua 复制改造：登记设置 → 登记页(带 cat) → 读写原存档键")
		end,
	})
end
