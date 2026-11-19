# WoW 插件开发指南（本仓库 SOP）

> 目标：**下次照着这份走一遍，插件开发完就有可视化设置界面**，不用再靠斜杠命令当主入口。
> 本文所有 API 签名、类型 ID、坑点都来自 AutoMountLite 的实战（12.1.0 / 12.1.5 客户端），
> 不是凭记忆写的。凡拿不准的地方都标了「怎么自己查」。
>
> 配套阅读：[wow-api-pitfalls.md](wow-api-pitfalls.md)（踩坑记录）、[publishing.md](publishing.md)（发布 SOP）。

---

## 0. TL;DR —— 新插件「照抄清单」

```
addons/<插件名>/
├── <插件名>.toc          插件清单（Interface/Version/SavedVariables）
├── <插件名>.lua          全部逻辑（单文件，够用就别拆）
├── Bindings.xml          快捷键绑定声明（没有快捷键就别建这个文件！）
├── README.md             面向用户：安装/命令/设置面板说明
└── LICENSE               MIT（可复用仓库根的）
```

外加三件套，缺一不可：

| 动作 | 命令 | 期望 |
| --- | --- | --- |
| 语法检查 | `node _tools/check.js addons/<名>/<名>.lua` | `SYNTAX_OK` |
| 离线仿真 | `python _tools/test_runtime.py` | 全绿（新增插件需扩展 mock） |
| 打发布包 | `python _tools/package.py --addon <名>` | `dist/<名>-<版本>.zip` |

**核心约定：可视化面板不是可选项，是标配。** 见第 4 节。

---

## 1. 目录与命名约定

- 一个插件一个目录，`addons/<插件名>/`，**与游戏 `AddOns/<插件名>/` 同名**，可直接复制。
- `.toc` 文件名必须与目录名一致（`package.py` 靠这个找版本号）。
- 单文件优先。AutoMountLite 933 行仍是一个 `.lua`，拆文件只在「真的需要」时做。
- 共享工具一律放 `_tools/`，不要复制到插件目录里（发布包会带进去）。
- 不写进 `.toc` 的东西：`README.md`（用户看的）、`LICENSE`（可留在目录里，`package.py` 会带上）。

### `.toc` 模板

```toc
## Interface: 120100
## Title: 你的插件名
## Notes: 一句话说明 + 命令提示
## Author: OfficeAce
## Version: 1.0.0
## X-Category: Mounts
## X-License: MIT
## X-Website: https://cnb.cool/wuhuarou-2026_799/wow-addons
## SavedVariables: 你的插件名DB
你的插件名.lua
```

要点：

- `## Interface` 是**客户端版本 × 10000**：12.1.0 → `120100`。客户端升版本要跟着改，
  否则游戏标「过期插件」。
- `## SavedVariables` 名字**全局唯一**，建议 `<插件名>DB`，代码里用同名全局变量。
- `## Version` 是**唯一版本源**，`package.py` 从这读，不要再在别处维护一份。
- 文件列表只写 `.lua`（和其它真·UI XML）。**`Bindings.xml` 绝对不能写进来**（第 6 节）。

---

## 2. 骨架代码（可直接抄）

AutoMountLite 的结构就是标准答案，按这个顺序组织：

```lua
local ADDON  = "你的插件名"
local PREFIX = "|cff33ff99你的插件名|r: "   -- 聊天框前缀，带颜色

-- ① 默认配置表（唯一真源，设置面板、reset、首次登录都读它）
local DEFAULTS = {
    enabled = true,
    delay   = 1.0,
    mode    = "random",
    preferred = {},      -- 嵌套表：合并时要深拷贝
}

local db                  -- 指向 <插件名>DB
local ticker = nil        -- 心跳句柄

-- ② 基础工具
local function DeepCopy(dst, src) ... end
local function Print(msg) print(PREFIX .. tostring(msg)) end

-- ③ 业务逻辑（放最前，纯函数最容易被测试）
-- ④ 状态/诊断文本
-- ⑤ 斜杠命令 HandleSlash
-- ⑥ 可视化设置面板 BuildSettingsPanel   ← 别漏
-- ⑦ 快捷键（可选）
-- ⑧ 事件注册（放最后）
```

### 事件注册（固定写法）

```lua
local frame = CreateFrame("Frame")
frame:RegisterEvent("ADDON_LOADED")
frame:RegisterEvent("PLAYER_LOGIN")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")   -- 过图，必须重新初始化区域相关状态

frame:SetScript("OnEvent", function(_, event, arg1)
    if event == "ADDON_LOADED" and arg1 == ADDON then
        -- ① 建存档
        if type(你的插件名DB) ~= "table" then 你的插件名DB = {} end
        db = 你的插件名DB
        -- ② 用 DEFAULTS 补缺失键（老用户升级时新增的键靠这补）
        for k, v in pairs(DEFAULTS) do
            if type(v) == "table" then
                if type(db[k]) ~= "table" then db[k] = DeepCopy({}, v) end
            elseif db[k] == nil then
                db[k] = v
            end
        end
        -- ③ 建设置面板（必须在 db 就绪后、ADDON_LOADED 里）
        BuildSettingsPanel()
    elseif event == "PLAYER_LOGIN" then
        Print("已加载 · " .. StatusText())
    elseif event == "PLAYER_ENTERING_WORLD" then
        lastMapUpdate = GetTime()
    end
end)
```

**为什么补键要在 `ADDON_LOADED` 而不是 `PLAYER_LOGIN`**：`ADDON_LOADED` 是
SavedVariables 被注入的时机，也是设置面板能拿到 `db` 的最早时机。放晚了面板会绑到空表。

**心跳用 `C_Timer.NewTicker`，并在开关关闭时 `:Cancel()`**，不要让 ticker 常驻空转：

```lua
local function UpdateEnabled()
    if db.enabled then
        if not ticker then
            ticker = C_Timer.NewTicker(0.5, function() ... end)
        end
    elseif ticker then
        ticker:Cancel()
        ticker = nil
    end
end
```

---

## 3. 守卫函数（「什么时候不该动手」）

自动类插件最容易翻车的地方不是逻辑，是**在不该动的时候动了**。
AutoMountLite 的守卫条件全部集中在一个 `if` 里，一条命中就返回：

```lua
if IsFlying() or IsPlayerMoving() or IsIndoors()
    or IsMounted()
    or UnitIsDead("player") or UnitIsGhost("player")
    or (C_PetBattles and C_PetBattles.IsInBattle())
    or (UnitOnTaxi and UnitOnTaxi("player"))
    or IsShapeShift()
    or (LootFrame and LootFrame:IsVisible())
    or IsCasting()
    or (GetTime() - lastCombatTime) <= 1
    or (UnitInVehicle and UnitInVehicle("player"))
    or (UnitUsingVehicle and UnitUsingVehicle("player"))
    or (CastingBarFrame and CastingBarFrame:IsVisible())
    or (GetTime() - lastMapUpdate) <= 1        -- 刚过图，区域 API 还没刷新
    or (GetTime() - lastMovingTime) <= 0.4
    or IsFalling() then
    return
end
```

三条铁律：

1. **可选 API 一律加存在性判断**：`(C_PetBattles and C_PetBattles.IsInBattle())`。
   客户端升级删函数是常态，裸调用会直接报错弹框。
2. **时间戳靠心跳打点，不要自己记「上次动作时间」的因果** —— 心跳里统一刷新
   `lastCombatTime / lastMovingTime / lastMountedTime`，判断时只读。
3. **刚过图的 1 秒是盲区**：`IsFlyableArea()` 等区域 API 在 `PLAYER_ENTERING_WORLD`
   之后才刷新，用 `lastMapUpdate` 兜住，否则会在地上直接召唤飞行坐骑。

---

## 4. 可视化设置面板（**本指南的核心**）

暴雪官方的 `Settings` API，插件配置会出现在「选项 → 插件 → 你的插件名」里。
AutoMountLite v1.3.0 起全部配置都能鼠标完成。

### 4.1 三条硬规则

1. **全部用冒号调用**：`Settings.RegisterVerticalLayoutCategory("名")` 是错的，
   必须 `Settings.RegisterVerticalLayoutCategory(category)` 这类按签名来；
   凡是 `xxx:Method(y)` 形式的都别写成 `xxx.Method`。
2. **整个构建过程用 `pcall` 包住**，末尾判断结果。老客户端没这套 API 时要**静默跳过**，
   不能报错、不能挡加载。
3. **`SetValueChangedCallback` 只在表键设置上有效**；用 `RegisterProxySetting` 的
   自定义 get/set 时，值变化要自己触发副作用（如重启心跳）。

### 4.2 完整模板

```lua
local settingsBuilt = false

local function BuildSettingsPanel()
    if settingsBuilt then return end
    settingsBuilt = true
    if not (Settings and Settings.RegisterVerticalLayoutCategory) then return end

    local ok, err = pcall(function()
        local VarType = Settings.VarType
            or { Boolean = "boolean", Number = "number", String = "string" }
        local canCheck = Settings.RegisterAddOnSetting and Settings.CreateCheckbox
        local canSlider = Settings.CreateSlider and Settings.CreateSliderOptions
        local canDrop  = Settings.CreateDropdown and Settings.CreateControlTextContainer
        local canProxy = Settings.RegisterProxySetting
        local canHead  = Settings.CreateElementInitializer
        local canBtn   = _G.CreateSettingsButtonInitializer

        local category, layout = Settings.RegisterVerticalLayoutCategory(ADDON)

        -- 分节标题
        local function AddHeader(text)
            if canHead then
                layout:AddInitializer(Settings.CreateElementInitializer(
                    "SettingsListSectionHeaderTemplate", { name = text, tooltip = "" }))
            end
        end

        ------------------------------------------------ 复选框（布尔）
        AddHeader("基础")
        if canCheck then
            local s = Settings.RegisterAddOnSetting(category, ADDON .. "_enabled",
                "enabled", db, VarType.Boolean, "启用", DEFAULTS.enabled)
            if s.SetValueChangedCallback then
                s:SetValueChangedCallback(function() UpdateEnabled() end)   -- 副作用在这
            end
            Settings.CreateCheckbox(category, s, "鼠标悬停显示的说明文字")
        end

        ------------------------------------------------ 下拉框
        if canCheck and canDrop then
            local s = Settings.RegisterAddOnSetting(category, ADDON .. "_mode",
                "mode", db, VarType.String, "模式", DEFAULTS.mode)
            local function GetOptions()
                local c = Settings.CreateControlTextContainer()
                c:Add("random",  "随机（推荐）")
                c:Add("fastest", "最快")
                return c:GetData()
            end
            Settings.CreateDropdown(category, s, GetOptions, "说明文字")
        end

        ------------------------------------------------ 滑块（数值）
        if canCheck and canSlider then
            local s = Settings.RegisterAddOnSetting(category, ADDON .. "_delay",
                "delay", db, VarType.Number, "延迟", DEFAULTS.delay)
            local opts = Settings.CreateSliderOptions(0, 10, 0.5)   -- min, max, step
            local Lbl = _G.MinimalSliderWithSteppersMixin
                and MinimalSliderWithSteppersMixin.Label
            if Lbl and opts.SetLabelFormatter then
                opts:SetLabelFormatter(Lbl.Right, function(v)
                    return string.format("%.1f 秒", v)
                end)
            end
            Settings.CreateSlider(category, s, opts, "说明文字")
        end

        ------------------------------------------------ 动态选项（自定义 get/set）
        -- 场景：下拉框选项依赖「当前已收集的坐骑」这类运行期数据，
        --       存取又要做 nil↔"auto" 之类的转换 → 用 RegisterProxySetting
        if canProxy and canDrop then
            local function GetValue()
                local v = db.preferred and db.preferred.main
                if v == nil then return "auto" end
                return tostring(v)
            end
            local function SetValue(val)
                db.preferred = db.preferred or {}
                if val == nil or val == "" or val == "auto" then
                    db.preferred.main = nil
                else
                    db.preferred.main = tonumber(val) or nil
                end
            end

            local s = Settings.RegisterProxySetting(category, ADDON .. "_pref_main",
                VarType.String, "优先目标", "auto", GetValue, SetValue)

            local function GetOptions()
                local c = Settings.CreateControlTextContainer()
                c:Add("auto", "自动")
                for _, item in ipairs(CollectAvailableItems()) do   -- 运行期收集
                    c:Add(tostring(item.id), item.name)
                end
                return c:GetData()
            end
            Settings.CreateDropdown(category, s, GetOptions, "说明文字")
        end

        ------------------------------------------------ 按钮
        AddHeader("工具")
        if canBtn then
            layout:AddInitializer(CreateSettingsButtonInitializer(
                "输出诊断到聊天框", "查看状态",
                function() Print(StatusText()) end,
                "把状态打印到聊天框。", true))
        end

        Settings.RegisterAddOnCategory(category)
    end)

    if not ok then
        Print("设置面板创建失败（不影响使用，斜杠命令照常）：" .. tostring(err))
    end
end
```

### 4.3 API 速查（12.x 实测）

| 用途 | 调用 | 备注 |
| --- | --- | --- |
| 建分类 | `Settings.RegisterVerticalLayoutCategory(名)` | 返回 `category, layout` |
| 登记分类 | `Settings.RegisterAddOnCategory(category)` | 不调用则不显示 |
| 表键设置 | `Settings.RegisterAddOnSetting(cat, id, key, db, type, label, default)` | `key` 是 `db` 里的键名，自动读写 |
| 自定义设置 | `Settings.RegisterProxySetting(cat, id, type, label, default, get, set)` | 动态选项用它 |
| 复选框 | `Settings.CreateCheckbox(cat, s, tooltip)` | |
| 滑块 | `Settings.CreateSlider(cat, s, opts, tooltip)` | opts 来自 `CreateSliderOptions(min,max,step)` |
| 下拉框 | `Settings.CreateDropdown(cat, s, getOptions, tooltip)` | `getOptions` 返回 `container:GetData()` |
| 分节标题 | `layout:AddInitializer(Settings.CreateElementInitializer("SettingsListSectionHeaderTemplate", {name=t}))` | |
| 按钮 | `layout:AddInitializer(CreateSettingsButtonInitializer(名, 副标题, onclick, tooltip, fullWidth))` | 注意是**全局函数**，不是 `Settings.` 下的 |
| 打开按键设置 | `Settings.OpenToCategory(Settings.KEYBINDINGS_CATEGORY_ID)` | |

### 4.4 五个必踩的坑

**坑 1：`reset` 不能换表。** `db = DeepCopy({}, DEFAULTS)` 会让
`RegisterAddOnSetting` 绑定的旧表失效，之后面板写进去的值全部丢弃。
必须**原地**清空再填：

```lua
local function ApplyDefaults()
    for k in pairs(db) do db[k] = nil end
    for k, v in pairs(DEFAULTS) do
        db[k] = type(v) == "table" and DeepCopy({}, v) or v
    end
end
```

**坑 2：嵌套表要深拷贝。** `db.preferred = DEFAULTS.preferred` 是共享引用，
运行时改 `db.preferred.flying` 会污染 `DEFAULTS`，`reset` 就恢复不出厂值了。

**坑 3：面板写入的偏好必须被主逻辑真正采纳。** 测试要端到端覆盖：
面板 `set_value("2")` → 心跳后召唤的就是 ID 2。只测「值存进去了」是假绿。

**坑 4：无 Settings API 的老客户端要能跑。** 加一个 `no_settings=True` 的测试场景，
断言「正常加载」「无失败提示」「斜杠命令仍可用」。

**坑 5：`SetValueChangedCallback` 要判存在再调。** 部分控件类型没有这个方法，
直接调用会报错。

### 4.5 面板 + 斜杠命令的分工

**面板是主入口，命令是快捷方式与诊断出口。** 两边共用同一个 `db`，
不要为了面板改数据流。AutoMountLite 的做法：

- 所有配置项都能在面板改；
- 命令保留 `/am on|off|status|reset` 这类高频操作；
- 面板里放「输出诊断到聊天框」「打开按键设置」两个按钮，把命令能力的核心部分
  用鼠标也能触发。

---

## 5. 坐骑类型 ID 映射表（**已按 12.1.5 DBC 核实**）

这是 AutoMountLite 最容易过时的地方，也是本文档最硬的一块。
下面每个 ID 都来自 **wago.tools 的 12.1.5.70340 客户端 DB2 导出**，
通过 `MountType` 表（`Capability_*`）+ `MountCapability` 表（`ModSpellAuraID`）
+ `SpellName` 表反查能力文本得到，不是抄别人的插件。

### 5.1 当前客户端在用的全部类型 ID

`Mount` 表里共 1702 只坐骑，用到的 `MountTypeID` 只有 **26 个**：

| typeID | 坐骑数 | 能力（MountCapability → SpellName） | 归类 |
| --- | --- | --- | --- |
| 230 | 841 | Epic/Standard **Ground** | ground |
| 424 | 749 | **Skyriding** + Legendary/Epic/Standard **Flying** + Ground | advflying |
| 402 | 16 | **Skyriding** + Flying + Ground | advflying |
| 254 | 12 | Advanced **Swimming** + Flying + Ground | flying + aquatic |
| 291 | 12 | Epic Ground | ground |
| 242 | 10 | Epic Flying | flying |
| 437 | 10 | **Skyriding** + Flying + Ground | advflying |
| 436 | 9 | **Skyriding** + Flying/Underwater + Ground/Underwater | advflying + aquatic |
| 412 | 9 | Epic/Standard **Ground/Underwater** | ground + aquatic |
| 231 | 7 | Advanced Swimming + Walking Ground | ground + aquatic |
| 426 | 7 | Epic Ground（御空龙旧变体） | flying |
| 241 | 4 | Epic/Standard/Walking Ground | ground |
| 284 | 2 | Standard Ground | ground |
| 444 | 2 | **Skyriding** + Flying + Ground | advflying |
| 232 | 1 | Epic Swimming | aquatic |
| 408 | 1 | Walking Speed Ground | ground |
| 247 | 1 | Epic Flying + Ground | flying |
| 407 | 1 | Flying/Underwater + Ground/Underwater | flying + aquatic |
| 411 | 1 | Epic/Standard Ground | ground |
| 430 | 1 | Epic/Standard Ground | ground |
| 435 | 1 | **Skyriding** | advflying |
| 445 | 1 | **Skyriding** + Flying + Ground | advflying |
| 442 | 1 | Epic/Legendary/Standard Flying | flying |
| 446 | 1 | Epic Ground | ground |
| 447 | 1 | Epic Ground | ground |
| 409 | 1 | 无能力（特殊） | ground |

**判定规则**：能力里出现 `Skyriding` → `advflying`；只出现 `Flying` → `flying`；
只出现 `Ground` → `ground`；出现 `Swimming/Underwater` → 同时算 `aquatic`。

### 5.2 可直接使用的 Lua 映射表

```lua
-- 依据：12.1.5.70340 客户端 DB2（MountType + MountCapability + SpellName）
-- 核对日期：2026-10
-- 判定：能力含 Skyriding → advflying；含 Flying → flying；含 Ground → ground；
--       含 Swimming/Underwater → 并入 aquatic
local ADV_FLYING_TYPES = {
    [402] = true, [424] = true, [435] = true, [436] = true,
    [437] = true, [444] = true, [445] = true,
}
local FLYING_TYPES = {
    [242] = true, [247] = true, [248] = true, [254] = true,
    [407] = true, [426] = true, [442] = true,
}
local GROUND_TYPES = {
    [230] = true, [241] = true, [269] = true, [284] = true, [291] = true,
    [408] = true, [411] = true, [412] = true, [430] = true,
    [446] = true, [447] = true,
}
local AQUATIC_TYPES = {
    [231] = true, [232] = true, [254] = true, [407] = true,
    [412] = true, [436] = true,
}
```

> 旧的 `225/229/238/263/398/428/429` 在当前客户端 DB2 里**已不存在**，
> 留着无害，但别指望它匹配到东西 —— 这些是社区插件里传抄下来的老 ID。

### 5.3 怎么自己复查（别凭记忆改这张表）

```bash
# 1. 查当前客户端的最新 build（记住 12.x 的完整版本号）
curl -s "https://wago.tools/api/builds" | head -c 300

# 2. 拉 Mount 表（每只坐骑的 MountTypeID）与 MountType 表（type → Capability）
curl -sL "https://wago.tools/db2/Mount/csv?build=<build>"      -o mount.csv
curl -sL "https://wago.tools/db2/MountType/csv?build=<build>"  -o mounttype.csv
curl -sL "https://wago.tools/db2/MountCapability/csv?build=<build>" -o cap.csv
curl -sL "https://wago.tools/db2/SpellName/csv?build=<build>"  -o spellname.csv

# 3. Capability → ModSpellAuraID → SpellName，看名字就知道能不能飞/能不能御空
#    （SpellName 里的 "Mount Speed Mod: Standard Flying Mount" / "Skyriding" 等）
```

判据就是**能力法术名**，不用猜常量含义：

| SpellName | 含义 |
| --- | --- |
| `Skyriding` | 御空（动态飞行）能力 |
| `Mount Speed Mod: * Flying Mount` | 可飞 |
| `Mount Speed Mod: * Ground Mount` | 可地面骑乘 |
| `Mount Speed Mod: * Swimming Mount` | 可下水 |
| `... Flying/Underwater Mount` | 飞 + 水下两栖 |

### 5.4 自诊断：新类型 ID 一定要打出来

窗口里永远可能有下一个新类型。排查时**不要把未识别类型静默归到「其它」**，
把原始 ID 打给用户看：

```
收藏中有未识别类型: 类型424×43（请联系插件作者补充映射）
```

AutoMountLite 的 `/am favs` 就是这么干的，用户截图一发就能定位。

---

## 6. 快捷键（Bindings.xml）

只有当插件真需要快捷键时才建这个文件。

### 6.1 声明文件

`Bindings.xml`（**客户端按文件名自动加载，绝不能写进 `.toc`**）：

```xml
<Bindings>
	<Binding name="你的插件名_TOGGLE" category="你的插件名名">
		你的插件名_Toggle()
	</Binding>
</Bindings>
```

- `<Binding>` 的**正文是 Lua 代码**，不是按键名。按键写在 `bindings-cache.wtf` 里。
- 用 `category=`（现代写法）。`header=` 是过时的，配 `BINDING_HEADER_*` 用。
- 空行/缩进用 Tab，跟暴雪自带文件保持一致（非必须，但 diff 干净）。

Lua 侧：

```lua
BINDING_HEADER_你的插件名      = "你的插件名"
BINDING_NAME_你的插件名_TOGGLE = "开/关"

-- 供 Bindings.xml 正文调用
function 你的插件名_Toggle()
    ToggleEnabled()
end
```

### 6.2 默认键位要「自愈式」设置

不要在 `PLAYER_LOGIN` 里用一次性布尔标志「只绑一次」。**每次登录都核对实际状态**：

```lua
local function EnsureDefaultBinding()
    local key = GetBindingKey(BINDING_ID)
    if key and key ~= "" then return end          -- 已绑 → 不动

    local occupied = GetBindingAction("ALT-Z")
    if occupied and occupied ~= "" then
        if not db.bindingWarned then               -- 被占用只提醒一次
            db.bindingWarned = true
            Print("ALT+Z 已被占用，未自动绑定；可在「按键设置 → 插件」里设置")
        end
        return
    end
    SetBinding("ALT-Z", BINDING_ID)
    SaveBindings(GetCurrentBindingSet())
end
```

两个反例（都在 AutoMountLite 历史里真实翻过车）：

- **用 `bindingInit` 标志只绑一次** → 用户手动改了绑定就再也回不来。
- **旧版把动作绑成原始命令串**（`CLICK 某按钮:LeftButton`）→
  「按键设置 → 插件」里显示不出来，也不能改。改成具名绑定后要写**迁移逻辑**，
  检测到旧动作就 `SetBinding` 换掉。

---

## 7. 离线仿真测试

`_tools/test_runtime.py` 用 Python mock 全套 WoW API，再用 [lupa](https://pypi.org/project/lupa/)
把 Lua 源码真的跑起来。**这是抓「调用了不存在的 API」的唯一手段。**

### 7.1 铁律

1. **mock 必须严格等于真实 API。不确定的 API 一律不实现**，让 `obj.Foo` 返回 `nil`，
   测试会立刻暴露问题。
   > 历史教训：为了让测试过，mock 里顺手实现了 `SummonRandomFavoriteMount`，
   > 结果游戏里根本没这函数，全绿了一整个版本（见 pitfalls 第 1、4 条）。
2. **改 bug 先让测试变红（变异测试）。** 故意把代码改回错误版本，确认测试失败，
   再改回来确认通过。不会红的测试等于没写。
3. **lupa 调用约定**：Lua `obj:Method(x)` 会多传一个 self 进 Python，`obj.Method(x)` 不会。
   暴雪 Settings API 全是冒号调用，mock 里统一用 `def Method(self, *a)` 兼容两种形式。
4. **Python 对象访问不到属性要返回 `None`（=Lua nil），不能抛 AttributeError**，
   否则会掩盖「探测了不存在的 API」这类缺陷。见 `PyObjectMixin.__getitem__`。

### 7.2 新插件怎么起步

```
_tools/test_runtime.py 目前是 AutoMountLite 专用（写死了 LUA_PATH、坐骑 mock）。
新插件两种走法：

A. 轻量：加一个 _tools/test_<插件名>.py，复用 World/Frame 等基类思路，
   只 mock 这个插件用到的 API。
B. 泛化：把 mock 拆成 _tools/wowmock.py（通用 API + 事件驱动）+
   每个插件一个用例文件。插件多了就该做，现在只有一个不用急。
```

### 7.3 每个插件至少要覆盖

- 加载不报错（含「老客户端缺某 API」的降级场景）；
- 主逻辑的每条分支各一个用例；
- `reset` 后配置真的回默认（连接着面板一起测，见 4.4 坑 1）；
- 设置面板注册签名正确 + 面板写入的值能被主逻辑采纳（端到端）；
- 每个斜杠命令至少一次。

跑法：

```bash
python _tools/test_runtime.py            # 全绿
node _tools/check.js addons/<名>/<名>.lua # SYNTAX_OK
```

---

## 8. 打包与发布

```bash
python _tools/package.py --addon <插件名>   # → dist/<插件名>-<版本>.zip
```

`package.py` 的规则（写新插件时注意配合）：

- zip 内**顶层必须是 `<插件名>/`**，否则玩家解压后游戏认不出；
- 只带 `.lua/.toc/.xml/.txt/.md/.license` 与 `LICENSE/CHANGELOG`；
- 排除 `*.bak`（旧代码混进去会让玩家加载错版本）、`.git`、`__pycache__`；
- 版本号从 `.toc` 的 `## Version` 读。

发版流程与 CurseForge/Wago 表单见 [publishing.md](publishing.md)。

---

## 9. 提交前检查单

- [ ] `.toc` 的 `Interface` 与当前客户端一致，`Version` 已递增，`SavedVariables` 唯一
- [ ] `node _tools/check.js addons/<名>/<名>.lua` → `SYNTAX_OK`
- [ ] `python _tools/test_runtime.py` 全绿，且**新增逻辑有对应新用例**
- [ ] 关键 bug 走过变异测试（改动代码后测试确实变红）
- [ ] **可视化设置面板可用**：每个配置项都能在「选项 → 插件」里改
- [ ] `reset` 是原地重置，面板上的值跟着回默认（不是只改 `db` 引用）
- [ ] 老客户端缺 `Settings` API 时静默降级，斜杠命令照常
- [ ] 所有可选的 `C_*` / 全局函数调用都有存在性判断
- [ ] 类型 ID 映射表按第 5 节的方法核对过（不是抄的）
- [ ] `Bindings.xml` **没写进** `.toc`（如果有这个文件）
- [ ] `python _tools/package.py --addon <名>` 出包，`unzip -l` 看目录结构对不对
- [ ] 真机验证：`python _tools/deploy.py` + 重启游戏跑一遍
- [ ] 插件 README 写清：安装、命令表、设置面板截图位置、版本记录

---

## 10. 参考

- [docs/wow-api-pitfalls.md](wow-api-pitfalls.md) —— 踩坑记录（**改代码前先看一遍**）
- [docs/publishing.md](publishing.md) —— 发布 SOP 与上架表单
- [`addons/AutoMountLite/`](../addons/AutoMountLite/) —— 参考实现（933 行，含设置面板 + 快捷键 + 仿真）
- [wago.tools](https://wago.tools) —— DBC/DB2 数据查询（第 5 节用的就是它）
- [warcraft.wiki.gg](https://warcraft.wiki.gg) —— API 文档（**参数位置以此为准**）
