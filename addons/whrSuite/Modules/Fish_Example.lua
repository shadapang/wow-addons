-- whrSuite 模块示例 · 钓鱼【多来源组合】
-- 展示用户的真实需求：
--   钓鱼佬(ForeverFishing/FishingHelperPlus) 整体更好 → 用它当框架
--   但缺"长时间没钓鱼提醒音效" → 我们自己做一块补上
--   ⛔ 不想要的零件不装；想要哪家的技术就摘哪家，这就是可插拔。
local _, ns = ...

-- ① 定义模块（addon=nil = 同包文件，不拆独立子插件）
local M = ns.DefineModule({
	key = "fish", addon = nil, zh = "钓鱼助手", cat = "prof", enabled = false,
	-- sources 只做声明/文档：真正接哪家由 init 里挂哪套，功能可以逐个开合
	sources = {
		{ key = "framework", zh = "钓鱼主框架", owner = "ForeverFishing / FishingHelperPlus", on = true },
		{ key = "idleSound", zh = "长时间没钓鱼提醒音效", owner = "whrSuite 自研补充", on = true },
	},
})

-- ② 模块的"零件"开关（每个来源单独可关，关了就不装这块）
ns.db.modParts = ns.db.modParts or {}
local function partOn(k, def)
	local v = ns.db.modParts[k]
	if v == nil then return def end
	return v and true or false
end
function ns.FishPart(key, v) ns.db.modParts[key] = v and true or false end

-- ③ 模块初始化：这里才真正接入各来源的逻辑
M.init = function()
	-- 来源 A：主框架（示范——真正接时调 ForeverFishing 的公开接口，不碰它内部）
	if partOn("framework", true) then
		-- ns.FishHooks = ...（留接口）
	end

	-- 来源 B：自研「长时间没钓鱼提醒」（别家缺的那块）
	if partOn("idleSound", true) then
		local IDLE_SEC = tonumber(ns.db.fishIdleSec) or 120
		local last, tick = GetTime(), CreateFrame("Frame")
		tick:SetScript("OnUpdate", function()
			if not InCombatLockdown or InCombatLockdown() then return end
			local now = GetTime()
			if now - last >= IDLE_SEC then
				last = now
				-- 提醒音效：本服可能没有老音效 ID，pcall 包住；ID 可在设置里换
				local sid = tonumber(ns.db.fishSoundID) or 8174
				if type(PlaySound) == "function" then pcall(PlaySound, sid) end
				ns.Print("钓鱼提醒：已经 " .. IDLE_SEC .. " 秒没上钩了")
			end
		end)
		-- 每次抛竿/上钩时重置计时：接真实事件时在这里注册
	end
end

-- ④ 模块的设置描述（只登记，框架画控件）
ns.RegisterSettings({
	key = "fish", order = 50, page = "fish", title = "钓鱼助手",
	items = {
		{ id = "fish.framework", type = "check", text = "钓鱼主框架（借用 ForeverFishing / 钓鱼佬）",
		  get = function() return partOn("framework", true) end, set = function(v) ns.FishPart("framework", v) end },
		{ id = "fish.idle", type = "check", text = "长时间没上钩提醒音效（自研补充，别家缺的）",
		  get = function() return partOn("idleSound", true) end, set = function(v) ns.FishPart("idleSound", v) end },
		{ id = "fish.idleSec", type = "step", text = "多久没上钩提醒（秒）", lo = 30, hi = 600, step = 10,
		  get = function() return tonumber(ns.db.fishIdleSec) or 120 end,
		  set = function(v) ns.db.fishIdleSec = v end },
	},
})

-- ⑤ 模块页：模块开着时才顶替占位的 fish 页（关着就留PageStubs的占位说明）
if ns.ModuleOn("fish") then
	ns.RegisterPage({
		key = "fish", title = "钓鱼助手", cat = "prof", order = 50,
		build = function(p)
			local h = p:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
			h:SetPoint("TOPLEFT", 16, -10); h:SetText("钓鱼助手 · 多来源拼装示例")
			local note = p:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
			note:SetPoint("TOPLEFT", 16, -36)
			note:SetText("框架用钓鱼佬的，提醒音效用自研的；不想要的零件单独关掉即可。")
			ns.SettingsBlock(p, "fish", 16, -64)
		end,
	})
end
