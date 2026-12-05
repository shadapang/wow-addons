---------------------------------------------------------------------------
-- whrQuestieSort —— Questie 任务追踪器「按远近排序」独立补丁
-- （无限服 _forever_ / TOC 16001 / 零依赖独立插件，不改第三方一个字节）
--
-- 病根：
--   BaiYunFeiQuestieCN（白云飞 Questie 简体中文）的 Questie.lua 里有一张
--   ns.FORCED.profile 强制表，把 Questie 设置拍照固化，其中写死：
--       trackerZoneSort  = "alphabetical"   -- 强制按区域分组
--       trackerQuestSort = "level"          -- 组内按等级
--   它在三条路径回灌：① db 就绪时一次；② PLAYER_LOGIN 一次 + 之后 30 秒
--   宽限窗口内每 0.5 秒检测漂移就回灌；③ AceDB profile 切换/复制/重置时。
--   所以游戏内把 zoneSort 改成 none、questSort 改成 proximity，一重启
--   又被打回「按区域」——不是 Questie 重置，是中文增强包按老照片还原。
--
-- 手法（本插件）：
--   不碰第三方文件，只在运行时把 Questie.db.profile 的两个键写成我们要的值。
--   ● 高频守护：每 0.5 秒写入，覆盖它 30 秒宽限窗口内的反复回灌；
--   ● 连续 N 次稳定才降频：确认值连续多次保持正确（窗口已关）后，
--     降为每 5 秒低频兜底，减少开销；
--   ● AceDB 回调：profile 切换/复制/重置后再写回，堵住路径③；
--   ● 只在值真正变化时才 RefreshConfig，避免追踪器抖动刷屏。
--   优点：独立 addon，中文包升级覆盖不了；可开关、可诊断、可手动应用。
---------------------------------------------------------------------------

local ADDON = ...
local ns = {}
_G.whrQuestieSort = ns

local title = "whrQuestieSort"
local SAVE_KEY = "whrQuestieSortDB"

---------------------------------------------------------------------------
-- 1. 工具
---------------------------------------------------------------------------
local function Bool(v) return v == true or v == 1 or v == "1" or v == "true" end
local function Call(fn, ...)
	if type(fn) ~= "function" then return nil end
	local ok, a, b, c = pcall(fn, ...)
	if ok then return a, b, c end
	return nil
end
local function Global(path, ...)
	local t = _G
	for key in string.gmatch(path, "[^%.]+") do
		if type(t) ~= "table" then return nil end
		t = t[key]
	end
	if type(t) ~= "function" then return nil end
	return t
end

---------------------------------------------------------------------------
-- 2. 存档（独立键，不碰 Questie / 白云飞任何数据）
---------------------------------------------------------------------------
local DEFAULTS = {
	enabled = true,     -- 总开关
	zoneSort = "none",  -- 不按区域分组（关键）
	questSort = "proximity", -- 组内按玩家距离远近
	verbose = false,    -- 诊断输出
}
local db

local function ApplyDefaults()
	if type(_G[SAVE_KEY]) ~= "table" then _G[SAVE_KEY] = {} end
	db = _G[SAVE_KEY]
	for k, v in pairs(DEFAULTS) do
		if db[k] == nil then db[k] = v end
	end
	for k in pairs(db) do
		if DEFAULTS[k] == nil then db[k] = nil end
	end
	db.enabled = Bool(db.enabled)
	db.verbose = Bool(db.verbose)
	if db.zoneSort ~= "none" and db.zoneSort ~= "alphabetical" and db.zoneSort ~= "proximity" then
		db.zoneSort = DEFAULTS.zoneSort
	end
	if db.questSort ~= "proximity" and db.questSort ~= "level" and db.questSort ~= "complete"
		and db.questSort ~= "latest" and db.questSort ~= "acceptOrder" then
		db.questSort = DEFAULTS.questSort
	end
end

local function Print(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	local line = title .. ": " .. table.concat(parts, " ")
	Call(Global("print"), line)
end
local function Debug(...)
	if db and db.verbose then Print(...) end
end

---------------------------------------------------------------------------
-- 3. 核心：拿到 profile 并写入目标值
---------------------------------------------------------------------------
local function QuestieProfile()
	local questie = _G.Questie
	if type(questie) ~= "table" or type(questie.db) ~= "table" then return nil end
	return questie.db.profile
end

-- 返回本次是否发生了实际改动
local function WriteWanted()
	local profile = QuestieProfile()
	if not profile then return false, nil end
	local changed = false
	if profile.trackerZoneSort ~= db.zoneSort then
		profile.trackerZoneSort = db.zoneSort
		changed = true
	end
	if profile.trackerQuestSort ~= db.questSort then
		profile.trackerQuestSort = db.questSort
		changed = true
	end
	return changed, profile
end

local function Refresh()
	local questie = _G.Questie
	if type(questie) == "table" and type(questie.RefreshConfig) == "function" then
		Call(questie.RefreshConfig, questie)
	end
end

---------------------------------------------------------------------------
-- 4. 守护调度：高频 → 连续稳定后降频 → profile 回调兜底
---------------------------------------------------------------------------
local FAST_INTERVAL = 0.5   -- 高频守护间隔（覆盖白云飞 0.5 秒回灌）
local SLOW_INTERVAL = 5.0   -- 低频兜底间隔
local STABLE_NEEDED = 8     -- 连续 8 次检测到值正确（约 4 秒）认为窗口关闭
local MAX_FAST_SECONDS = 90 -- 高频守护最长 90 秒保险丝，超时强制降频

local guarding = false
local fastElapsed = 0
local stableStreak = 0
local slowMode = false
local tickerFrame

local function GuardTick()
	if not db or not db.enabled then return end
	local changed = WriteWanted()
	if changed then
		stableStreak = 0
		Debug("守护写入：zone=" .. tostring(db.zoneSort) .. " quest=" .. tostring(db.questSort))
		Refresh()
	else
		stableStreak = stableStreak + 1
	end

	if not slowMode and stableStreak >= STABLE_NEEDED then
		slowMode = true
		Debug("值已连续稳定，降为低频兜底（每 " .. SLOW_INTERVAL .. " 秒）")
	elseif not slowMode and fastElapsed >= MAX_FAST_SECONDS then
		slowMode = true
		Debug("高频守护达上限，降为低频兜底")
	end
end

local function StartGuard()
	if guarding then return end
	if not QuestieProfile() then return end  -- Questie.db 还没建，等下次尝试
	guarding = true
	fastElapsed = 0
	stableStreak = 0
	slowMode = false
	if not tickerFrame then
		tickerFrame = CreateFrame("Frame", "whrQuestieSortTicker")
	end
	tickerFrame:SetScript("OnUpdate", function(self, elapsed)
		if not db or not db.enabled then return end
		fastElapsed = fastElapsed + (elapsed or 0)
		local interval = slowMode and SLOW_INTERVAL or FAST_INTERVAL
		self.elapsedAccum = (self.elapsedAccum or 0) + (elapsed or 0)
		if self.elapsedAccum < interval then return end
		self.elapsedAccum = 0
		GuardTick()
	end)
	Debug("守护已启动（高频 " .. FAST_INTERVAL .. " 秒）")
end

local function StopGuard()
	guarding = false
	if tickerFrame then tickerFrame:SetScript("OnUpdate", nil) end
end

---------------------------------------------------------------------------
-- 5. AceDB profile 回调：切 profile 后再写回（堵白云飞路径③）
---------------------------------------------------------------------------
local hooksInstalled = false
local function InstallProfileHooks()
	if hooksInstalled then return end
	local questie = _G.Questie
	if type(questie) ~= "table" or type(questie.db) ~= "table"
		or type(questie.db.RegisterCallback) ~= "function" then return end
	local sink = {}
	local function OnProfileChange()
		if not db or not db.enabled then return end
		-- 白云飞的回调也会在这一刻回灌；我们的回调若在它之后触发就能盖回去。
		-- 同时把守护重新拉回高频，确保即便顺序不利也能在 0.5 秒内夺回。
		slowMode = false
		stableStreak = 0
		fastElapsed = 0
		WriteWanted()
		Refresh()
	end
	questie.db.RegisterCallback(sink, "OnProfileChanged", OnProfileChange)
	questie.db.RegisterCallback(sink, "OnProfileCopied", OnProfileChange)
	questie.db.RegisterCallback(sink, "OnProfileReset", OnProfileChange)
	hooksInstalled = true
	Debug("已注册 AceDB profile 回调")
end

---------------------------------------------------------------------------
-- 6. 启动：等 Questie.db 就绪
---------------------------------------------------------------------------
local bootFrame = CreateFrame("Frame")
bootFrame:RegisterEvent("PLAYER_LOGIN")
bootFrame:SetScript("OnEvent", function(self)
	self:UnregisterEvent("PLAYER_LOGIN")
	ApplyDefaults()
	if not db.enabled then return end
	InstallProfileHooks()
	-- Questie.db 在 ADDON_LOADED 建好，PLAYER_LOGIN 时通常已就绪；
	-- 若未就绪，StartGuard 里的检查会跳过，靠下面的轮询补一次。
	StartGuard()
	if not guarding then
		local wait = CreateFrame("Frame")
		wait:SetScript("OnUpdate", function(wf)
			if QuestieProfile() then
				wf:SetScript("OnUpdate", nil)
				InstallProfileHooks()
				StartGuard()
			end
		end)
	end
end)

---------------------------------------------------------------------------
-- 7. 命令
---------------------------------------------------------------------------
local USAGE = {
	"/whrquestiesort 或 /whrqs",
	"  status       查看当前值与守护状态",
	"  apply        立即写入一次并刷新",
	"  on / off     开启 / 关闭守护",
	"  verbose      开关诊断输出",
	"  reset        恢复默认（按远近 / 不按区域）",
}

function ns.Handler(line)
	local msg = tostring(line or "")
	local cmd, rest = msg:match("^(%S+)%s*(.*)$")
	cmd = string.lower(cmd or "")
	rest = tostring(rest or "")
	if cmd == "" or cmd == "help" or cmd == "?" then
		for _, u in ipairs(USAGE) do Print(u) end
		return
	end
	if cmd == "status" then
		local p = QuestieProfile()
		Print("守护=" .. (db.enabled and (guarding and "运行中" or "待启动") or "已关闭")
			.. " / 模式=" .. (slowMode and "低频兜底" or "高频")
			.. " / 目标 zone=" .. db.zoneSort .. ", quest=" .. db.questSort)
		if p then
			Print("当前 Questie: trackerZoneSort=" .. tostring(p.trackerZoneSort)
				.. ", trackerQuestSort=" .. tostring(p.trackerQuestSort))
		else
			Print("Questie.db.profile 尚未就绪")
		end
		return
	end
	if cmd == "apply" then
		local changed = WriteWanted()
		Refresh()
		Print(changed and "已写入目标排序并刷新追踪器。" or "当前已是目标排序，无需改动。")
		return
	end
	if cmd == "on" then
		db.enabled = true
		InstallProfileHooks()
		StartGuard()
		Print("守护已开启。")
		return
	end
	if cmd == "off" then
		db.enabled = false
		StopGuard()
		Print("守护已关闭（Questie 现有设置保持不动）。")
		return
	end
	if cmd == "verbose" then
		db.verbose = not db.verbose
		Print("诊断输出 " .. (db.verbose and "开" or "关"))
		return
	end
	if cmd == "reset" then
		db.zoneSort = DEFAULTS.zoneSort
		db.questSort = DEFAULTS.questSort
		WriteWanted()
		Refresh()
		Print("已恢复默认：不按区域分组、按距离远近排序。")
		return
	end
	Print("不认识这条命令：" .. cmd .. "，/whrquestiesort help 看用法。")
end

if type(_G.SlashCmdList) == "table" then
	_G.SLASH_WHRQUESTIESORT1 = "/whrquestiesort"
	_G.SLASH_WHRQUESTIESORT2 = "/whrqs"
	_G.SlashCmdList.WHRQUESTIESORT = ns.Handler
end

ApplyDefaults()
Print("已加载。目标：不按区域、按距离远近排序。/whrquestiesort help 看用法。")

return ns
