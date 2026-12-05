-- 冒烟测试：whrQuestieSort 守护逻辑
-- 模拟：白云飞把 profile 强改回 alphabetical/level，守护要能夺回 none/proximity
__log = {}
local __failed = false
local function log(s) __log[#__log + 1] = s end
local function check(cond, msg)
  if cond then log("PASS " .. msg) else log("FAIL " .. msg); __failed = true end
end

-- 最小 WoW mock
local profile = { trackerZoneSort = "alphabetical", trackerQuestSort = "level" }
local refreshCount = 0
_G.Questie = {
  db = { profile = profile, RegisterCallback = function() end },
  RefreshConfig = function() refreshCount = refreshCount + 1 end,
}
_G.CreateFrame = function() return { SetScript = function() end, RegisterEvent = function() end, UnregisterEvent = function() end } end
_G.print = function(...) end
_G.SlashCmdList = {}
_G.SLASH_WHRQUESTIESORT1 = nil

-- 加载插件（不触发 bootFrame 的 PLAYER_LOGIN，因为我们直接测 Handler）
local chunk = assert(loadfile("E:/Agent/OfficeAce/WowAddOns/addons/whrQuestieSort/whrQuestieSort.lua"))
local ns = chunk("whrQuestieSort")

check(type(ns) == "table", "插件返回 ns 表")
check(type(ns.Handler) == "function", "命令处理器存在")

-- 1. 初始状态错误
check(profile.trackerZoneSort == "alphabetical", "初始 zone 是被强改的 alphabetical")
check(profile.trackerQuestSort == "level", "初始 quest 是被强改的 level")

-- 2. apply 命令：夺回正确值
ns.Handler("apply")
check(profile.trackerZoneSort == "none", "apply 后 zone=none")
check(profile.trackerQuestSort == "proximity", "apply 后 quest=proximity")
check(refreshCount > 0, "apply 触发了 RefreshConfig")

-- 3. 模拟白云飞再次回灌，再 apply 仍能夺回
profile.trackerZoneSort = "alphabetical"
profile.trackerQuestSort = "level"
ns.Handler("apply")
check(profile.trackerZoneSort == "none", "二次回灌后仍能夺回 zone=none")
check(profile.trackerQuestSort == "proximity", "二次回灌后仍能夺回 quest=proximity")

-- 4. status 命令不崩
local ok = pcall(ns.Handler, "status")
check(ok, "status 命令不报错")

-- 5. off 命令
ns.Handler("off")
check(profile.trackerZoneSort == "none", "off 不改当前值")

_G.__failed = __failed

-- 6. 验证 profile 回调能夺回：模拟切 profile 后白云飞回灌
_G.Questie.db.profile.trackerZoneSort = "alphabetical"
_G.Questie.db.profile.trackerQuestSort = "level"
ns.Handler("apply")
check(_G.Questie.db.profile.trackerZoneSort == "none", "切 profile 回灌后 apply 夺回")
