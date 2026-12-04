---------------------------------------------------------------------------
-- whrBankFix —— 独立银行界面布局补丁（不修改 !Pig 一个字节）
--
-- 病根（无限服 _forever_ / TOC 16001）：
--   1) !Pig/Business/AutoSellBuy/FastSave.lua 把「快捷存储专业物资」按钮排
--      锚在 BankPanel 的 BOTTOMRIGHT (-6, 4)。
--   2) 金币框本该由 !Pig/BagBank/BagBank.lua 挪到 BOTTOMLEFT (8, 4)，
--      但无限服 TOC 16001 命中 BagBank.lua:101
--        if PIG_MaxTocversion("f") then return end
--      —— 提前 return，金币框留在右下角，与按钮排重叠。
-- 手法：运行时拿到 BankPanel.MoneyFrame（金币框），用 SetPoint 挪到左下角，
--       右下角让给快捷按钮排。银行面板是延迟创建的，故做多次延迟探测。
-- 优点：独立 addon，!Pig 升级覆盖不了；可开关、可还原、可诊断。
---------------------------------------------------------------------------

local ADDON = ...
local ns = {}
_G.whrBankFix = ns

local title = "whrBankFix"
local SAVE_KEY = "whrBankFixDB"

local function sformat(fmt, ...)
	local ok, res = pcall(string.format, fmt, ...)
	if ok then return res end
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring((select(i, ...))) end
	return fmt .. " " .. table.concat(parts, " ")
end

---------------------------------------------------------------------------
-- 1. 存档（独立键，不碰 !Pig 的任何数据）
---------------------------------------------------------------------------
local DEFAULTS = {
	enabled = true,     -- 总开关：是否自动重排
	offsetX = 8,        -- 左下角 X 偏移（同 !Pig 正式服布局）
	offsetY = 4,        -- 左下角 Y 偏移
	verbose = false,    -- 诊断输出
}
local db

local function Bool(v) return v == true or v == 1 or v == "1" or v == "true" end
local function Num(v, fallback)
	local n = tonumber(v)
	return n or fallback
end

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
	db.offsetX = Num(db.offsetX, DEFAULTS.offsetX)
	db.offsetY = Num(db.offsetY, DEFAULTS.offsetY)
	ns.db = db
end

---------------------------------------------------------------------------
-- 2. 打印（只走一条通道，避免重复）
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
-- 3. 运行状态
---------------------------------------------------------------------------
local S = {
	applied = false,       -- 是否已经成功重排过
	applyCount = 0,        -- 重排次数
	origPoint = nil,       -- 金币框原始锚点（还原用）
	origRelFrame = nil,
	origRelPoint = nil,
	origX, origY,
	lastFrameState = nil,
	attempts = 0,          -- 探测尝试次数
	probeInfo = nil,       -- 最近一次 /probe 结果
}
ns.State = S

---------------------------------------------------------------------------
-- 4. 安全取框（延迟创建容错；BankPanel 是暴雪新版银行面板）
---------------------------------------------------------------------------
local function GetBankPanel()
	local bp = _G.BankPanel
	if type(bp) == "table" and type(bp.SetPoint) == "function" then return bp end
	return nil
end

local function GetMoneyFrame()
	local bp = GetBankPanel()
	if bp and type(bp.MoneyFrame) == "table" and type(bp.MoneyFrame.SetPoint) == "function" then
		return bp.MoneyFrame
	end
	-- 回退：老版全局名
	local mf = _G.BankFrameMoneyFrame
	if type(mf) == "table" and type(mf.SetPoint) == "function" then return mf end
	return nil
end
ns.GetMoneyFrame = GetMoneyFrame
ns.GetBankPanel = GetBankPanel

-- 捕获金币框当前锚点，仅第一次成功时记录（还原用）
local function CaptureOriginal(mf)
	if S.origPoint then return end
	local ok, point, relFrame, relPoint, x, y = pcall(function()
		return mf:GetPoint(1)
	end)
	if ok and point then
		S.origPoint, S.origRelFrame, S.origRelPoint = point, relFrame, relPoint
		S.origX, S.origY = x, y
		Debug("记录原始锚点:", tostring(point), tostring(relPoint), tostring(x), tostring(y))
	end
end

---------------------------------------------------------------------------
-- 5. 核心动作：把金币框挪到左下角
---------------------------------------------------------------------------
local function ApplyLayout()
	if not db.enabled then return false, "已关闭" end
	local mf = GetMoneyFrame()
	if not mf then
		S.lastFrameState = "金币框未出现"
		return false, "金币框未出现"
	end
	CaptureOriginal(mf)

	local parent = GetBankPanel() or _G.BankFrame
	local ok, err = pcall(function()
		mf:ClearAllPoints()
		mf:SetPoint("BOTTOMLEFT", parent, "BOTTOMLEFT", db.offsetX, db.offsetY)
	end)
	if not ok then
		S.lastFrameState = "SetPoint 失败: " .. tostring(err)
		return false, S.lastFrameState
	end

	S.applied = true
	S.applyCount = S.applyCount + 1
	S.lastFrameState = "已重排到左下角"
	Debug("金币框已重排到左下角，累计", S.applyCount, "次")
	return true, S.lastFrameState
end
ns.ApplyLayout = ApplyLayout

-- 还原：把金币框放回捕获时的原始锚点
local function Restore()
	if not S.origPoint then return false, "尚无原始锚点记录" end
	local mf = GetMoneyFrame()
	if not mf then return false, "金币框未出现" end
	local ok, err = pcall(function()
		mf:ClearAllPoints()
		mf:SetPoint(S.origPoint, S.origRelFrame or _G.BankFrame, S.origRelPoint or "BOTTOMRIGHT", S.origX or -10, S.origY or 11)
	end)
	if not ok then return false, "还原失败: " .. tostring(err) end
	S.applied = false
	return true, "已还原原始位置"
end
ns.Restore = Restore

---------------------------------------------------------------------------
-- 6. 诊断：现场看到底撞没撞、锚点在哪
---------------------------------------------------------------------------
local function Probe()
	local bp = GetBankPanel()
	local mf = GetMoneyFrame()
	local lines = {}
	lines[#lines + 1] = "BankPanel: " .. (bp and "存在" or "不存在")
	lines[#lines + 1] = "金币框 BankPanel.MoneyFrame: " .. (mf and "存在" or "不存在")
	if bp then
		local bpok, w, h = pcall(function() return bp:GetWidth(), bp:GetHeight() end)
		if bpok then lines[#lines + 1] = sformat("面板尺寸: %s x %s", tostring(w), tostring(h)) end
	end
	if mf then
		local ok, point, relFrame, relPoint, x, y = pcall(function() return mf:GetPoint(1) end)
		if ok and point then
			local relName = relFrame and type(relFrame.GetName) == "function" and relFrame:GetName() or "?"
			lines[#lines + 1] = sformat("金币框锚点: %s -> %s.%s (%s, %s)",
				tostring(point), tostring(relName), tostring(relPoint), tostring(x), tostring(y))
		else
			lines[#lines + 1] = "金币框锚点: 读取失败 " .. tostring(point)
		end
	end
	-- 找快捷按钮排：BankPanel/BankFrame 的子框里带 lyType 字段的按钮
	local found = 0
	for _, parent in ipairs({ bp, _G.BankFrame }) do
		if parent and type(parent.GetChildren) == "function" then
			local ok, kids = pcall(function() return { parent:GetChildren() } end)
			if ok then
				for _, child in ipairs(kids) do
					if child and child.lyType ~= nil then found = found + 1 end
				end
			end
		end
	end
	lines[#lines + 1] = "!Pig 快捷存储按钮数(带 lyType): " .. found
	lines[#lines + 1] = "状态: " .. (S.lastFrameState or "未探测") .. " / 已重排 " .. S.applyCount .. " 次"
	S.probeInfo = table.concat(lines, "\n")
	Print(S.probeInfo)
	return S.probeInfo
end
ns.Probe = Probe

---------------------------------------------------------------------------
-- 7. 命令
---------------------------------------------------------------------------
local HELP = {
	"whrBankFix —— 银行界面金币/快捷按钮重叠修复（不改动 !Pig）",
	"/whrbankfix on              开启自动重排（默认）",
	"/whrbankfix off             关闭自动重排",
	"/whrbankfix apply           立即把金币框挪到左下角",
	"/whrbankfix restore         还原金币框原始位置",
	"/whrbankfix probe           诊断：打印银行面板/金币框/按钮排实测信息",
	"/whrbankfix status          查看当前状态",
	"/whrbankfix x <数值>        调整左下角 X 偏移（默认 8）",
	"/whrbankfix y <数值>        调整左下角 Y 偏移（默认 4）",
	"/whrbankfix debug           切换诊断输出",
	"/whrbankfix options         打开设置面板",
}

function ns.Handler(cmd)
	local c = tostring(cmd or ""):lower()
	if c == "" or c == "help" or c == "?" then
		for _, line in ipairs(HELP) do Print(line) end
	elseif c == "on" then
		db.enabled = true
		Print("已开启自动重排")
		if GetMoneyFrame() then ApplyLayout() end
	elseif c == "off" then
		db.enabled = false
		Print("已关闭自动重排", "(金币框当前位置不强制还原，可 /whrbankfix restore)")
	elseif c == "apply" then
		local ok, msg = ApplyLayout()
		Print(ok and ("已应用: " .. msg) or ("未应用: " .. msg))
	elseif c == "restore" then
		local ok, msg = Restore()
		Print(ok and msg or ("还原失败: " .. msg))
	elseif c == "probe" or c == "dbg" then
		Probe()
	elseif c == "status" then
		Print("自动重排:", db.enabled and "开" or "关",
			"/ 已应用:", S.applied and "是" or "否",
			"/ 累计:", S.applyCount, "次",
			"/ 偏移:", "(" .. db.offsetX .. ", " .. db.offsetY .. ")")
	elseif c:match("^x ") then
		db.offsetX = Num(c:match("^x%s+(%-?%d+)"), db.offsetX)
		Print("X 偏移设为", db.offsetX)
		ApplyLayout()
	elseif c:match("^y ") then
		db.offsetY = Num(c:match("^y%s+(%-?%d+)"), db.offsetY)
		Print("Y 偏移设为", db.offsetY)
		ApplyLayout()
	elseif c == "debug" then
		db.verbose = not db.verbose
		Print("诊断输出:", db.verbose and "开" or "关")
	elseif c == "options" then
		if type(ns.openPanel) == "function" then ns.openPanel()
		else Print("面板不可用，请用 /whrbankfix help 查看命令") end
	else
		Print("未知命令:", c, "—— 输入 /whrbankfix help 看用法")
	end
end

---------------------------------------------------------------------------
-- 8. 事件：银行打开时延迟重排（面板延迟创建，做有限次重试）
---------------------------------------------------------------------------
local ev = CreateFrame("Frame", "whrBankFixEventFrame")
ev:RegisterEvent("PLAYER_LOGIN")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterEvent("BANKFRAME_OPENED")

local retimer = 0
ev:SetScript("OnEvent", function(self, event)
	if event == "BANKFRAME_OPENED" then
		S.attempts = 0
		ApplyLayout()
		retimer = 0.6
	elseif event == "PLAYER_LOGIN" or event == "PLAYER_ENTERING_WORLD" then
		retimer = 1.5
	end
end)

ev:SetScript("OnUpdate", function(self, elapsed)
	if retimer <= 0 then return end
	retimer = retimer - elapsed
	if retimer > 0 then return end
	retimer = 0
	S.attempts = S.attempts + 1
	if S.applied or S.attempts > 6 then return end
	if GetMoneyFrame() then
		ApplyLayout()
	else
		retimer = 0.4
	end
end)

---------------------------------------------------------------------------
-- 9. 启动引导
---------------------------------------------------------------------------
ApplyDefaults()
SLASH_WHRBANKFIX1 = "/whrbankfix"
SLASH_WHRBANKFIX2 = "/whrbank"
if type(SlashCmdList) == "table" then
	SlashCmdList["WHRBANKFIX"] = function(msg) ns.Handler(msg) end
end

Print("已加载。银行打开时自动把金币框挪到左下角，避开 !Pig 快捷按钮排。/whrbankfix help 看用法。")
