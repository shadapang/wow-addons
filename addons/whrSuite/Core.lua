-- whrSuite · 五花肉工具箱（框架内核）
-- 设计抄自 GearInsightForever：单一命名空间 ns；功能文件只"登记描述"，框架统一渲染。
-- ⛔ 存档键铁律：各功能的设置继续读写原插件的存档键（whrMountDB 等），本框架不另起炉灶。
local ADDON, ns = ...
_G[ADDON] = ns

ns.VERSION = "0.1.0"
ns.TITLE   = "五花肉工具箱"
ns.modules = {}
ns.inited  = false

local Tinsert = table.insert
local Tconcat = table.concat

-- 中英对照（无限服中文客户端，缺翻译时给中文）
function ns.L(cn, en)
	if GetLocale and GetLocale() ~= "zhCN" and GetLocale() ~= "zhTW" and en then return en end
	return cn
end

-- 打印只走一条通道（不重复刷屏；print 本身就写默认聊天框）
function ns.Print(...)
	local n = select("#", ...)
	local parts = {}
	for i = 1, n do parts[i] = tostring((select(i, ...))) end
	local line = ns.TITLE .. ": " .. Tconcat(parts, " ")
	local dump = _G.print
	if type(dump) == "function" then
		pcall(dump, line)
	else
		local f = _G.DEFAULT_CHAT_FRAME
		if f and type(f.AddMessage) == "function" then pcall(f.AddMessage, f, line) end
	end
	return line
end

function ns.SafeCall(fn, ...)
	if type(fn) ~= "function" then return false end
	local ok, err = pcall(fn, ...)
	if not ok then ns.Print("模块出错: " .. tostring(err)) end
	return ok
end

-- 模块初始化队列（等 ADDON_LOADED 存档就绪后按顺序跑）
function ns.AddInit(fn)
	if type(fn) == "function" then Tinsert(ns.modules, fn) end
end

-- 框架自己的存档（只放框架级偏好：上次打开的页、窗口位置）；功能设置一律在原插件键里
local DBNAME = "whrSuiteDB"
if type(_G[DBNAME]) ~= "table" then _G[DBNAME] = {} end
ns.db = _G[DBNAME]
if type(ns.db.ui) ~= "table" then ns.db.ui = {} end

local evt = CreateFrame("Frame")
evt:RegisterEvent("ADDON_LOADED")
evt:SetScript("OnEvent", function(self, event, name)
	if name ~= ADDON or ns.inited then return end
	ns.inited = true
	for _, fn in ipairs(ns.modules) do ns.SafeCall(fn) end
	ns.Print(ns.L("已加载 v", "loaded v") .. ns.VERSION .. " · /whr " .. ns.L("打开面板", "opens panel"))
end)

-- 斜杠命令：/whr 打开面板；/whr <页key> 直达；/whr help
local function cmd(line)
	line = (tostring(line or ""):match("^%s*(.-)%s*$")) or ""
	if line == "" or line == "panel" then
		if ns.OpenPanel then ns.OpenPanel() else ns.Print(ns.L("面板尚未就绪", "panel not ready")) end
	elseif line == "help" then
		ns.Print("/whr                      " .. ns.L("打开面板", "open panel"))
		ns.Print("/whr <页名>                " .. ns.L("直达功能页，如 mount", "jump to a page, e.g. mount"))
		ns.Print("/whr features              " .. ns.L("功能总开关", "feature switches"))
		ns.Print("/whr settings              " .. ns.L("全部设置", "all settings"))
	elseif ns.OpenPanel then
		ns.OpenPanel(line)
	end
end
_G.SlashCmdList.WHR = cmd
_G.SLASH_WHR1 = "/whr"

-- 插件下拉菜单入口（toc 里 AddonCompartmentFunc 声明）
function whrSuite_OnAddonCompartmentClick()
	if ns.OpenPanel then ns.OpenPanel() end
end
