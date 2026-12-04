-- whrSuite · 自动上坐骑【样板页】
-- ⛔ 复制新页时照这个改：① 换 key/title/order ② get/set 换成那个功能自己的存档键 ③ 命令入口换掉
-- 本页设置全部直接读写 whrMountDB（原插件存档键），不改键 = 原功能一行都不失效。
local _, ns = ...

local function db(create)
	local d = _G.whrMountDB
	if create and type(d) ~= "table" then d = {}; _G.whrMountDB = d end
	return type(d) == "table" and d or {}
end
local DEF = {
	enabled = true, delay = 3, cooldown = 8, maxFails = 5, assumeSecs = 4,
	indoorsBlock = false, movingBlock = false, castbarBlock = true, soundOnFail = true,
}
local function cmd(line)
	local h = _G.SlashCmdList and _G.SlashCmdList.WHRMOUNT
	if type(h) == "function" then pcall(h, line) else ns.Print("whrMount 未加载，坐骑命令不可用") end
end

-- ---------------- 设置描述：只登记，不画控件 ----------------
ns.RegisterSettings({
	key = "mount", order = 10, page = "mount", title = ns.L("自动上坐骑", "Auto mount"),
	items = {
		{ id = "mount.on", type = "check", text = ns.L("启用自动上坐骑", "Enable auto mount"),
		  get = function() return db().enabled ~= false end,
		  set = function(v) db(true).enabled = v and true or false end,
		  after = function(v) cmd(v and "on" or "off") end },
		{ id = "mount.delay", type = "step", text = ns.L("脱战等待（秒）", "Out-of-combat delay (s)"),
		  lo = 0, hi = 120, step = 1, suffix = "s",
		  get = function() return tonumber(db().delay) or DEF.delay end,
		  set = function(v) db(true).delay = v end },
		{ id = "mount.cooldown", type = "step", text = ns.L("施法冷却窗口（秒）", "Cast cooldown (s)"),
		  lo = 0, hi = 120, step = 1, suffix = "s",
		  get = function() return tonumber(db().cooldown) or DEF.cooldown end,
		  set = function(v) db(true).cooldown = v end },
		{ id = "mount.assume", type = "step", text = ns.L("施法后判定失败（秒）", "Assume fail after (s)"),
		  lo = 1, hi = 30, step = 1, suffix = "s",
		  get = function() return tonumber(db().assumeSecs) or DEF.assumeSecs end,
		  set = function(v) db(true).assumeSecs = v end },
		{ id = "mount.maxfail", type = "step", text = ns.L("连续失败上限（次）", "Max consecutive fails"),
		  lo = 1, hi = 50, step = 1,
		  get = function() return tonumber(db().maxFails) or DEF.maxFails end,
		  set = function(v) db(true).maxFails = v end },
		{ id = "mount.indoors", type = "check", text = ns.L("室内阻止上马", "Block indoors"),
		  get = function() return db().indoorsBlock == true end,
		  set = function(v) db(true).indoorsBlock = v and true or nil end },
		{ id = "mount.moving", type = "check", text = ns.L("移动中阻止上马", "Block while moving"),
		  get = function() return db().movingBlock == true end,
		  set = function(v) db(true).movingBlock = v and true or nil end },
		{ id = "mount.castbar", type = "check", text = ns.L("施法条显示时阻止上马", "Block when cast bar visible"),
		  get = function() return db().castbarBlock ~= false end,
		  set = function(v) db(true).castbarBlock = v and true or false end },
		{ id = "mount.sound", type = "check", text = ns.L("失败暂停时提示音", "Sound on pause"),
		  get = function() return db().soundOnFail ~= false end,
		  set = function(v) db(true).soundOnFail = v and true or false end },
		{ id = "mount.debug", type = "check", text = ns.L("后台诊断输出（会刷屏）", "Debug output (spammy)"),
		  get = function() return db().debug == true end,
		  set = function(v) db(true).debug = v and true or nil end },
		{ id = "mount.spell", type = "edit", text = ns.L("指定坐骑法术（ID 或名字）", "Mount spell (ID or name)"),
		  get = function() return tostring(db().spellID or db().spellName or "") end,
		  set = function(s)
			s = tostring(s or ""):match("^%s*(.-)%s*$") or ""
			local d = db(true)
			if s == "" then d.spellID, d.spellName = nil, nil
			elseif tonumber(s) then d.spellID, d.spellName = tonumber(s), nil
			else d.spellID, d.spellName = nil, s end
			cmd("spell " .. s)
		  end },
		{ id = "mount.note", type = "note", text = ns.L("本服后台施法会被静默吞：已优先走图鉴召唤。若仍上不去，点【探测坐骑】把输出发给插件专员。", "Background casts are silenced on this server: journal summon is preferred. If it still fails, press [Probe] and send the output.") },
	},
})

-- ---------------- 页面：build 一次，refresh 每次切页 ----------------
local statusFS
ns.RegisterPage({
	key = "mount", title = ns.L("自动上坐骑", "Auto mount"), cat = "general", order = 10,
	build = function(p)
		local h = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
		h:SetPoint("TOPLEFT", 16, -10)
		h:SetText(ns.L("自动上坐骑 · 无限服", "Auto mount · Forever"))
		statusFS = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
		statusFS:SetPoint("TOPLEFT", 16, -36)
		local y = ns.SettingsBlock(p, "mount", 16, -64)

		local b1 = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
		b1:SetSize(120, 26); b1:SetPoint("TOPLEFT", 16, y - 12)
		b1:SetText(ns.L("探测坐骑列表", "Probe mounts")); b1:SetScript("OnClick", function() cmd("list") end)
		local b2 = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
		b2:SetSize(110, 26); b2:SetPoint("TOPLEFT", 144, y - 12)
		b2:SetText(ns.L("查看诊断", "Diagnostics")); b2:SetScript("OnClick", function() cmd("dbg") end)
		local b3 = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
		b3:SetSize(100, 26); b3:SetPoint("TOPLEFT", 262, y - 12)
		b3:SetText(ns.L("恢复默认", "Reset")); b3:SetScript("OnClick", function() cmd("reset") end)
		local b4 = CreateFrame("Button", nil, p, "UIPanelButtonTemplate")
		b4:SetSize(90, 26); b4:SetPoint("TOPLEFT", 370, y - 12)
		b4:SetText(ns.L("帮助", "Help")); b4:SetScript("OnClick", function() cmd("help") end)
	end,
	refresh = function(p)
		if not statusFS then return end
		local m = _G.whrMount
		local pool = m and type(m.Pool) == "function" and m.Pool() or nil
		local n = type(pool) == "table" and #pool or 0
		local on = db().enabled ~= false
		statusFS:SetText(ns.L("状态：", "Status: ") .. (on and ns.L("开启", "ON") or ns.L("关闭", "OFF"))
			.. "  |  " .. ns.L("候选坐骑", "Candidates") .. ": " .. n
			.. "  |  " .. ns.L("图鉴召唤优先", "Journal first"))
	end,
})
