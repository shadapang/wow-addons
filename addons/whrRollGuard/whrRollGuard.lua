---------------------------------------------------------------------------
-- whrRollGuard —— 独立保护插件（不修改 !Pig 一个字节）
-- 目标：!Pig/FramePlus/RollFrame.lua 的掷骰框在无限服偶发 nil 崩溃
--       (RollFrame.lua:191 attempt to index local 'frame' (a nil value))
-- 手法：运行时拿到 !Pig 的全局框 PIG_RollLsitUI，给它挂的 OnEvent 外套一层
--       xpcall 保护。任何从该事件链冒出的错误都被静默兜住，不影响别的事件。
-- 优点：!Pig 升级覆盖不了我们（我们是独立 addon，运行时才挂钩）；可随时开关/卸载还原。
---------------------------------------------------------------------------

local ADDON = ...
local ns = {}
_G.whrRollGuard = ns

local title = "whrRollGuard"
local TARGET_FRAME = "PIG_RollLsitUI"   -- !Pig 掷骰框的全局名（PIGFrame 用 CreateFrame 注册）
local SAVE_KEY = "whrRollGuardDB"

---------------------------------------------------------------------------
-- 存档（独立键，不碰 !Pig 的任何数据）
---------------------------------------------------------------------------
local DEFAULTS = {
	enabled = true,    -- 总开关：是否挂钩保护
	report = false,    -- 被拦截时是否打印聊天框提示（默认静默）
	verbose = false,   -- 诊断输出
}
local db

local function Bool(v) return v == true or v == 1 or v == "1" or v == "true" end

local function ApplyDefaults()
	if type(_G[SAVE_KEY]) ~= "table" then _G[SAVE_KEY] = {} end
	db = _G[SAVE_KEY]
	for k, v in pairs(DEFAULTS) do
		if db[k] == nil then db[k] = v end
	end
	for k in pairs(db) do
		if DEFAULTS[k] == nil then db[k] = nil end
	end
end

---------------------------------------------------------------------------
-- 打印（只走一条通道，避免重复）
---------------------------------------------------------------------------
local function Print(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	local line = title .. ": " .. table.concat(parts, " ")
	if type(print) == "function" then print(line)
	elseif _G.DEFAULT_CHAT_FRAME then _G.DEFAULT_CHAT_FRAME:AddMessage(line) end
end
ns.Print = Print

local function Debug(...)
	if db and db.verbose then Print("[diag]", ...) end
end

---------------------------------------------------------------------------
-- 挂钩状态
---------------------------------------------------------------------------
local S = {
	wrapped = false,      -- 是否已经套上保护罩
	origHandler = nil,    -- 原始 OnEvent 函数（卸载时还原用）
	lastEvent = nil,      -- 最近一次事件
	lastError = nil,      -- 最近一次被拦截的错误
	swallowed = 0,        -- 累计拦截次数
	installAttempts = 0,
}
ns.State = S

-- 健壮的错误处理器：把「错误消息 + 堆栈」合成一条字符串返回
-- 注意：本插件只挂钩 !Pig 掷骰框这一个框的 OnEvent，它只干掷骰一件事，
--       所以从这里冒出的任何错误都视为需要兜住的目标错误，不掩盖别的插件。
local function ErrHandler(err)
	local msg = tostring(err)
	local ok, stack = pcall(function()
		if type(debugstack) == "function" then return debugstack(3) end
		if type(debug) == "table" and type(debug.traceback) == "function" then
			return debug.traceback(msg, 3)
		end
		return nil
	end)
	if ok and stack and stack ~= "" then return msg .. " | " .. tostring(stack) end
	return msg
end

-- 目标框是否存在（延迟加载容错）
local function FindFrame()
	local f = _G[TARGET_FRAME]
	if type(f) == "table" and type(f.GetScript) == "function" and type(f.SetScript) == "function" then
		return f
	end
	return nil
end
ns.FindFrame = FindFrame

---------------------------------------------------------------------------
-- 安装 / 卸载保护罩
---------------------------------------------------------------------------
local ProtectedHandler  -- forward

function ns.Install()
	if S.wrapped then return true, "已挂钩" end
	local f = FindFrame()
	if not f then return false, "目标框尚未出现" end
	local orig = f:GetScript("OnEvent")
	if type(orig) ~= "function" then return false, "目标框没有 OnEvent 脚本" end
	S.origHandler = orig
	-- Lua 5.1 兼容：xpcall 不能透传额外参数，且内层闭包不能直接用外层 '...'。
	-- 先把变参收进表，再用 unpack 在闭包内转发。
	ProtectedHandler = function(self, event, ...)
		S.lastEvent = event
		local args, n = { ... }, select("#", ...)
		local ok, err = xpcall(function() return orig(self, event, unpack(args, 1, n)) end, ErrHandler)
		if not ok then
			S.swallowed = S.swallowed + 1
			S.lastError = err
			if db and db.report then Print("已拦截 !Pig 掷骰框错误：" .. tostring(err)) end
			return  -- 吞掉：这个框只干掷骰，任何错误都不该弹红色报错框
		end
	end
	f:SetScript("OnEvent", ProtectedHandler)
	S.wrapped = true
	Debug("保护罩已安装到 " .. TARGET_FRAME)
	return true, "已挂钩"
end

function ns.Uninstall()
	if not S.wrapped then return false, "未挂钩" end
	local f = FindFrame()
	if f and S.origHandler then f:SetScript("OnEvent", S.origHandler) end
	S.wrapped = false
	S.origHandler = nil
	ProtectedHandler = nil
	Debug("保护罩已卸载，原脚本已还原")
	return true, "已卸载并还原"
end

---------------------------------------------------------------------------
-- 命令
---------------------------------------------------------------------------
local function Status()
	local state = S.wrapped and "|cff00ff00已启用|r" or "|cffff0000未启用|r"
	Print("状态:", state,
		"· 目标框:", (FindFrame() and "存在" or "未出现"),
		"· 已拦截:", S.swallowed, "次")
	if S.lastEvent then Print("最近事件:", S.lastEvent) end
	if S.lastError then Print("最近错误:", tostring(S.lastError):gsub("\n", " ")) end
end
ns.Status = Status

ns.Handler = function(cmd, rest)
	cmd = tostring(cmd or ""):lower()
	if cmd == "" or cmd == "help" or cmd == "?" then
		Print("命令：")
		Print("  /rollguard on      启用保护（挂钩 !Pig 掷骰框）")
		Print("  /rollguard off     关闭保护（还原原脚本）")
		Print("  /rollguard status  查看状态与拦截统计")
		Print("  /rollguard report  切换：拦截时是否聊天框提示")
		Print("  /rollguard diag    切换：诊断输出")
		Print("  /rollguard test    模拟一次崩溃，验证保护罩")
	elseif cmd == "on" then
		db.enabled = true
		local ok, msg = ns.Install()
		Print("启用：" .. msg)
	elseif cmd == "off" then
		db.enabled = false
		local ok, msg = ns.Uninstall()
		Print("关闭：" .. msg)
	elseif cmd == "status" then
		Status()
	elseif cmd == "report" then
		db.report = not db.report
		Print("拦截提示 = " .. tostring(db.report))
	elseif cmd == "diag" then
		db.verbose = not db.verbose
		Print("诊断输出 = " .. tostring(db.verbose))
	elseif cmd == "test" then
		-- 真验证：临时把原 handler 换成「必崩」函数，走一遍真实事件链，
		-- 看保护罩是否吞掉（不弹错误）；随后立刻还原原 handler。
		local f = FindFrame()
		if not f or not S.wrapped then Print("测试失败：保护罩未安装（目标框未出现或未挂钩）") return end
		local real = S.origHandler
		local before = S.swallowed
		S.origHandler = function() error("attempt to index local 'frame' (a nil value)", 2) end
		local ok, err = pcall(function()
			f:GetScript("OnEvent")(f, "PLAYER_ENTERING_WORLD")
		end)
		S.origHandler = real
		local caught = (S.swallowed > before)
		Print("测试：" .. (ok and "外层未抛错" or ("外层抛错=" .. tostring(err))),
			"· 拦截计数", before, "->", S.swallowed)
		if caught and ok then Print("✅ 保护罩生效：同型崩溃已被吞掉，且未外泄")
		else Print("❌ 保护罩未生效，请检查") end
	else
		Print("未知命令：" .. cmd .. "（/rollguard help 看帮助）")
	end
end

SlashCmdList["WHRROLLGUARD"] = function(msg)
	msg = msg or ""
	local cmd, rest = msg:match("^(%S+)%s*(.*)$")
	if not cmd then cmd, rest = "", "" end
	ns.Handler(cmd, rest)
end
SLASH_WHRROLLGUARD1 = "/rollguard"
SLASH_WHRROLLGUARD2 = "/whrrollguard"

---------------------------------------------------------------------------
-- 事件：登录/进世界时尝试安装（!Pig 可能比我们晚加载，多次重试）
---------------------------------------------------------------------------
local boot = CreateFrame("Frame")
boot:RegisterEvent("PLAYER_LOGIN")
boot:RegisterEvent("PLAYER_ENTERING_WORLD")
boot:SetScript("OnEvent", function(self, event)
	S.installAttempts = S.installAttempts + 1
	if not db.enabled then return end
	if S.wrapped then return end
	local ok, msg = ns.Install()
	if not ok then
		Debug("第 " .. S.installAttempts .. " 次安装失败：" .. tostring(msg) .. "，稍后重试")
		-- 目标框还没出现（!Pig 晚加载）：2 秒后再试一次
		if S.installAttempts <= 6 then
			C_Timer.After(2, function()
				if db.enabled and not S.wrapped then ns.Install() end
			end)
		end
	else
		Debug("安装成功（第 " .. S.installAttempts .. " 次尝试）")
	end
end)

---------------------------------------------------------------------------
-- 小地图按钮旁边不加图标，保持零侵入；只注册设置面板
---------------------------------------------------------------------------
ns.title = title
ns.ApplyDefaults = ApplyDefaults
ApplyDefaults()
