-- whrSuite · 功能总开关（单一真相源，抄 GI Features.lua）
-- 每条 = 一个"用户能感知的功能"。⛔ 只登记描述、不建框体、不注册事件。
-- 字段：key 唯一 · cat 分类 · zh/en 名称 · def 默认 · get/set 读写原存档键 · page 对应页
local _, ns = ...

-- 大类按"我要干什么"分（跟 GI 11-17 第 6 期同款），功能表与导航共用这套归属
local CATS = {
	{ key = "general", zh = "通用",   en = "General" },
	{ key = "class",   zh = "职业",   en = "Class" },
	{ key = "monitor", zh = "监控",   en = "Monitor" },
	{ key = "prof",    zh = "专业",   en = "Professions" },
	{ key = "set",     zh = "设置",   en = "Settings" },
}
ns.FEATURE_CATS = CATS
local CATBY = {}
for _, c in ipairs(CATS) do CATBY[c.key] = c end
ns.FEATURE_CATBY = CATBY

local LIST, BYKEY = {}, {}
ns._Features = LIST

function ns.RegisterFeature(f)
	if not (f and f.key and f.cat) or BYKEY[f.key] then return end
	BYKEY[f.key] = f
	LIST[#LIST + 1] = f
end
function ns.FeatureDef(key) return BYKEY[key] end

-- 判断开没开：优先自定义 get，否则读框架存档 ns.db.feat
function ns.FeatureOn(key)
	local f = BYKEY[key]
	if not f then return false end
	if type(f.get) == "function" then
		local ok, v = pcall(f.get)
		return ok and v and true or false
	end
	local t = ns.db.feat
	if t == nil then return f.def and true or false end
	local v = t[key]
	if v == nil then return f.def and true or false end
	return v and true or false
end

-- 勾选/取消：写回原存档键（get/set 自己负责），没有就写框架存档
function ns.SetFeature(key, v)
	local f = BYKEY[key]
	if not f then return false end
	v = v and true or false
	if type(f.set) == "function" then
		local ok, err = pcall(f.set, v)
		if not ok then ns.Print("切换功能失败: " .. tostring(err)) end
	else
		ns.db.feat[key] = v
	end
	return true
end

function ns.FeatureList() return LIST end

-- ---------------- 注册 8 个功能（样板：坐骑用原存档键；其余先占位） ----------------

-- 坐骑：直接读写 whrMountDB.enabled，点开关时调原插件的 on/off 命令让它立刻生效
local function mountDB(create)
	local d = _G.whrMountDB
	if create and type(d) ~= "table" then d = {}; _G.whrMountDB = d end
	return type(d) == "table" and d or nil
end
ns.RegisterFeature({
	key = "mount", cat = "general", zh = "自动上坐骑", en = "Auto mount",
	desc = "脱战 3 秒自动上马，本服图鉴召唤通路",
	def = true,
	page = "mount",
	get = function() local d = mountDB(); return d == nil or d.enabled ~= false end,
	set = function(v)
		local d = mountDB(true)
		d.enabled = v and true or false
		local h = _G.SlashCmdList and _G.SlashCmdList.WHRMOUNT
		if type(h) == "function" then pcall(h, v and "on" or "off") end
	end,
})

-- 其余 7 个：先用框架存档占位（等对应页做实时把 get/set 换成读原插件键）
local STUBS = {
	{ key = "range",   cat = "monitor", zh = "射程指示",   en = "Range",        page = "range",   def = false },
	{ key = "ammo",    cat = "class",   zh = "弹药提醒",   en = "Ammo",         page = "ammo",    def = false },
	{ key = "feedpet", cat = "class",   zh = "宠物喂食",   en = "Feed pet",     page = "feedpet", def = false },
	{ key = "bank",    cat = "general", zh = "背包整理",   en = "Bank",         page = "bank",    def = false },
	{ key = "sell",    cat = "general", zh = "自动买卖",   en = "Auto sell",    page = "sell",    def = false },
	{ key = "aspect",  cat = "class",   zh = "守护提醒",   en = "Aspect",       page = "aspect",  def = false },
	{ key = "xp",      cat = "monitor", zh = "经验监控",   en = "XP monitor",   page = "xp",      def = false },
	{ key = "fish",    cat = "prof",    zh = "钓鱼助手",   en = "Fishing",      page = "fish",    def = false },
}
for _, f in ipairs(STUBS) do
	f.desc = f.desc or (f.zh .. "（待接入）")
	ns.RegisterFeature(f)
end
