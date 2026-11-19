# 发布指南（CurseForge / Wago）

> 状态：2026-10-14 查证。渠道选择结论：**CurseForge 为主，Wago 顺手加**。

## 进度看板（2026-10-15 更新）

| 渠道 / 事项 | 状态 | 阻塞原因 | 下一步 |
| --- | --- | --- | --- |
| CNB Release v1.3.0 | ✅ 已发布 | — | ⚠️ 附件是**旧包**（3 文件、无 LICENSE、toc 含旧措辞），需在 Release 页重新上传 `dist/AutoMountLite-1.3.0.zip` |
| **v1.4.0（双语界面）** | ✅ 代码完成、已部署、已打包 | — | 待 tag `v1.4.0` + 推两路；CNB Release 由网页/NPC 建（附件用 `dist/AutoMountLite-1.4.0.zip`） |
| CNB → GitHub 镜像 | ✅ 已配（`.cnb.yml` → `github.com/shadapang/wow-addons`） | — | 自动发布（方案 A）的前置已就绪 |
| **CurseForge 流程文档** | ✅ [curseforge-walkthrough.md](curseforge-walkthrough.md) 已写好 | — | 字段逐项对照 + zip 红线 + 退回清单；项目名 `AutoMountLite` 已查重可用 |
| **CurseForge 项目** | ✅ **已创建** | — | Project ID **1746390**（已回填 toc + 重打发布包）；项目页 `curseforge.com/wow/addons/automountlite`；待上传 v1.4.0 文件 + 等审核 |
| Wago.io | ❌ 未开始 | 需账号 | 同一份 zip，描述复用英文版 |
| NGA 发帖 | 📝 文案已写好 | 需账号发帖 | 见 [nga-post.md](nga-post.md)，可直接粘贴 |
| `.toc` 的 Project ID | ❌ 待回填 | 需先有 CF/Wago 项目 | 项目过审后，项目页右侧 About Project 框里拿 ID，回填 `X-Curse-Project-ID` |

> ⚠️ **已知限制（实测）**：`cnb` CLI 有 `releases`（13 tools）和 `assets`（4 tools）模块，
> 但**都不能上传 Release 附件**——`post-release` 无文件参数，`assets` 只有 delete/list。
> 直接调 API（`/v1/repos/.../releases/{id}/assets` 等多种路径）均返回 404。
> **结论：Release 附件只能在网页上传。**
> 国服不用单独找平台——黑盒工坊、网易有爱等国服插件客户端的内容都从 CurseForge 同步，
> 发一处即覆盖全球 + 国服。NGA 属于「发帖引流」不是托管渠道，发布后去发个介绍贴带链接即可。
> WoWInterface 老牌但流量小，可略。
>
> 新插件怎么写到这一步：见 [addon-dev-guide.md](addon-dev-guide.md)。

## 一、发布渠道与全流程

**渠道结论：CurseForge 为主（发一处=全球+国服），Wago 顺手加，NGA 发帖引流。**
完整建项目/上传/审核/回填 ID 的逐步流程见
**[curseforge-walkthrough.md](curseforge-walkthrough.md)**（含字段逐项对照、zip 结构红线、
退回原因清单）。本文件只放「可直接粘贴」的文案。

## 二、发布前的硬性检查（每次发版都要走）

```bash
# 1. 离线仿真必须全绿（改了逻辑就要有对应新测试）
PYTHONPATH="<venv>/Lib/site-packages" python _tools/test_runtime.py
# 2. Lua 语法检查
node _tools/check.js addons/AutoMountLite/AutoMountLite.lua     # 期望 SYNTAX_OK
# 3. 打发布包（自动排除 .bak，版本号从 .toc 读）
python _tools/package.py
# 4. 真机验证：装进游戏跑一遍（自动化测不出客户端差异）
python _tools/deploy.py
```

**版本号必须先在 `.toc` 里改**（`## Version: x.y.z`），`package.py` 和文件名都从它读，
不要另外维护一份。

## 三、CurseForge 表单（可直接粘贴）

### 项目名
```
AutoMountLite
```

### Summary（一句话，会显示在列表页）
```
Automatically summons your mount when you start moving — lightweight, zero dependencies, bilingual (English / 简体中文), with a built-in options panel.
```

### Description（英文完整版，CurseForge 主站 / Wago 用）

````markdown
## AutoMountLite — Auto-Summon Your Mount

A tiny, dependency-free addon that summons your mount automatically when you
start moving and you're not doing anything else. Configuration lives in
**Options → AddOns → AutoMountLite** — no slash commands required.

### Features

- **Auto-summon on the move.** A 0.5s heartbeat checks a set of veto guards
  (in combat, casting, mounted, indoors, dead, in a vehicle, falling, looting,
  recently dismounted, ...) and only acts when you're actually idle-free.
- **Two summon modes.**
  - *Random favorite* (default): calls `C_MountJournal.SummonByID(0)` — the exact
    same call as the "Summon Random Favorite Mount" button in your Mount Journal.
    It only ever summons mounts **you** have marked as favorite.
  - *Fastest for the zone*: picks the fastest mount for the current environment
    (ground / flying / advanced flying / underwater) using a speed-weight table.
- **Per-environment mount preference.** Force a specific mount (or "none") for
  ground, flying and underwater separately.
- **Configurable delay** after spellcasting (0–10s, default 1.0s).
- **Bilingual interface.** Simplified Chinese and English — follows your client
  locale by default, or force either language in the options panel (`/am lang`).
  Chat output, panel labels, dropdowns and key-binding descriptions are all localized.
- **Built-in options panel** (Blizzard `Settings` API) and diagnostic commands.
- **ALT+Z** toggles the addon (rebindable in Key Bindings → AddOns).

### Commands

| Command | Effect |
| --- | --- |
| `/am` | Toggle on / off |
| `/am status` | Current state, config and detected environment |
| `/am favs` | List your favorite mounts grouped by type (with IDs) |
| `/am diag` | Diagnostics: zone availability, summon-API self-check, top-weight pool |
| `/am mode random\|fastest` | Switch summon mode |
| `/am delay <0-10>` | Delay after spellcasting |
| `/am lang auto\|zhCN\|enUS` | Interface language: follow client / Chinese / English |
| `/am pref <ground\|flying\|aquatic> auto\|none\|<mountID>` | Per-environment preference |
| `/am reset` | Restore defaults |

### Notes

- Only official Blizzard APIs are used (`C_Timer`, `C_MountJournal`). No key
  simulation, no hooking, no injection, no network calls.
- If you've marked no mounts as favorite, *Random favorite* mode has nothing to
  pick from — use the Mount Journal stars, or switch to `/am mode fastest`.
- The mount-type mapping is maintained for current mount type IDs
  (402/424 = advanced flying, 248 = flying, ...). See the repo for details.

### Credits

Functionality inspired by the auto-summon module of *Dugi Questing Essential*;
this addon is an independent implementation and contains none of its code.
Dugi is a third-party addon with no affiliation to this project.

MIT licensed. Source: https://github.com/shadapang/wow-addons
````

### Description（中文完整版，NGA / 国服社区发帖用；与英文版逐节对应）

````markdown
## AutoMountLite —— 自动上坐骑

零依赖小插件：当你开始移动、且没在做别的事时，自动召唤坐骑。
配置全部在「选项 → 插件 → AutoMountLite」里鼠标点完成，不需要记任何命令。

### 功能

- **移动即召唤。** 0.5 秒心跳检测一票否决条件（战斗中、施法中、已骑乘、室内、
  死亡、载具中、坠落中、拾取中、刚下坐骑等），只在真正空闲时才会召唤。
- **两种召唤模式。**
  - *随机偏好坐骑*（默认）：调用 `C_MountJournal.SummonByID(0)`——与你在坐骑图鉴里
    点「随机召唤偏好坐骑」按钮是完全相同的调用，**只会召唤你标记为收藏的坐骑**。
  - *区域内最快*：按当前环境（地面 / 飞行 / 御空 / 水下）的速度权重表挑选最快坐骑。
- **按环境指定坐骑。** 可分别为地面、飞行、水下强制指定某只坐骑（或「不骑」）。
- **施法后延迟可调**（0–10 秒，默认 1.0 秒）。
- **中英双语界面。** 简体中文与 English——默认跟随客户端语言，也可在选项面板
  （或 `/am lang`）中强制切换。聊天输出、面板文字、下拉选项、键位描述全部本地化。
- **内置选项面板**（暴雪 `Settings` API）+ 诊断命令。
- **ALT+Z** 开关插件（可在「按键设置 → 插件」中改键）。

### 命令

| 命令 | 作用 |
| --- | --- |
| `/am` | 开 / 关切换 |
| `/am status` | 当前状态、配置与检测到的环境 |
| `/am favs` | 按类型列出收藏坐骑（含 ID） |
| `/am diag` | 诊断：区域可用性、召唤 API 自检、权重最高候选池 |
| `/am mode random\|fastest` | 切换召唤模式 |
| `/am delay <0-10>` | 施法后延迟 |
| `/am lang auto\|zhCN\|enUS` | 界面语言：跟随客户端 / 中文 / 英文 |
| `/am pref <ground\|flying\|aquatic> auto\|none\|<坐骑ID>` | 按环境指定坐骑 |
| `/am reset` | 恢复默认 |

### 说明

- 只使用暴雪官方 API（`C_Timer`、`C_MountJournal`），不模拟按键、不 hook、不注入、不联网。
- 如果你没有标记任何收藏坐骑，*随机偏好坐骑*模式将无从选择——请在坐骑图鉴里点星星，
  或切换到 `/am mode fastest`。
- 坐骑类型映射表按当前坐骑类型 ID 维护（402/424 = 御空，248 = 飞行，…）。详见源码仓库。

### 致谢

功能灵感来自 *Dugi Questing Essential* 的自动召唤坐骑模块；本插件为独立实现，
不含其任何代码。Dugi 是第三方插件，与本插件无隶属关系。

MIT 许可。源码：https://github.com/shadapang/wow-addons
````

### 其它字段

| 字段 | 值 |
| --- | --- |
| Class | Addons |
| Main category | **Companions**（WoW 无独立 Mounts 分类，坐骑/宠物均归此类；同类插件 Auto Mount 即此类） |
| Additional categories | Miscellaneous（可选，别乱加） |
| License | MIT（下拉搜 `MIT`；别选 All Rights Reserved） |
| Project distribution | **打开（允许第三方分发）**。关掉后黑盒工坊/网易有爱/WoWUp/Ajour 等第三方客户端全部无法通过 API 拉取，国服玩家装不到；代价仅是第三方下载不计奖励积分。项目页 License tab 随时可改 |
| Game Version | 12.1.0（`Interface: 120100`，与 `.toc` 一致） |
| Release Type | Release（必须，否则进不了 CF 客户端） |
| 附件 | `dist/AutoMountLite-<version>.zip` |
| 截图 | 设置面板截图（选项 → 插件 → AutoMountLite） |

### 拿到 Project ID 之后

注册并建好项目后，把 ID 回填到 `.toc`（自动化打包靠它认项目）：

```
## X-Curse-Project-ID: 123456
## X-Wago-ID: abcdefgh
```

## 四、Wago.io

建项目 → 上传同一个 zip → 描述可复用英文版。Wago 对作者有 HTTP API
（一个 POST 就能发版），后续可自动化。

## 五、发版流程（SOP）

```
改代码
  └─ test_runtime.py 加/改测试（先让它变红，再改代码变绿）
       └─ 改 .toc 的 ## Version
            └─ 语法检查 + 仿真测试 + package.py
                 └─ 真机验证（deploy.py + 进游戏跑）
                      └─ git commit → 双路推送（origin=CNB, backup=本地裸仓）
                           └─ git tag vX.Y.Z → 推 tag
                                └─ 上传 zip 到 CurseForge / Wago
                                     └─ CNB 上基于该 tag 发 Release（附 zip）
```

## 六、自动化发布（`_tools/release.py`，已就绪）

**一条命令发版**（预检 → 测试不绿即中止 → 语法检查 → 打包 → git 双路推送 → GitHub Release）：

```bash
python _tools/release.py                  # 按 toc 版本号发版
python _tools/release.py --version 1.5.0  # 先改 toc 版本号再发
python _tools/release.py --dry-run        # 只做 预检+测试+打包，不碰远端
```

已打通的链路（2026-10-15 实测）：

| 环节 | 状态 | 说明 |
| --- | --- | --- |
| 测试 / 语法 / 打包 / 部署 | ✅ 全自动 | 测试不绿直接中止，不发版 |
| git 双路推送 + tag | ✅ 全自动 | origin=CNB、backup=本地裸仓；tag 已存在即沿用，**绝不自动重指** |
| tag 同步到 GitHub | ✅ 已打通 | `.cnb.yml` 开启 `push_tags: true`，CNB 流水线自动同步 |
| **GitHub Release + 附件** | ✅ **已打通** | 令牌读 `~/.git-credentials`（权限 gist/repo/workflow）；建/复用 Release、删旧附件重传。v1.4.0 已发布：<https://github.com/shadapang/wow-addons/releases/tag/v1.4.0> |
| CurseForge 上传 | ⏳ 缺令牌 | 端点已探测存在（`wow.curseforge.com/api/projects/1746390/upload-file`，403=需鉴权）。拿到 API Token 后：`CF_API_TOKEN=xxx python _tools/release.py --cf` |
| Wago 上传 | ⏳ 缺令牌 | 需 Wago API Token + Project ID |

> **实测踩过的两个坑（都已修进脚本）**：① tag 已存在时若自动重指，会把发版后的工具/文档
> 提交拖进发版 tag（backup 推送被拒、三处 tag 对象分叉）——现改为沿用并告警；
> ② GitHub 附件上传必须带 `?name=` 查询参数，否则 400 Invalid name。

### 之后每次发新版就三步

```
1. 改代码 + _tools/test_runtime.py 加/改测试
2. python _tools/release.py --version X.Y.Z     # 自动跑完测试/打包/双路推/GitHub Release
3.（可选）CF_API_TOKEN=xxx python _tools/release.py --cf   # 有令牌后一并传 CurseForge
```

## 七、合规红线

1. **描述里不许写「复刻 / Dugi 版 / 官方分支」**——功能复刻不侵权，但措辞会被
   当成仿冒而招投诉。统一用「功能灵感来自 / 独立实现 / 不含其代码」。
2. 不引用暴雪未公开的 API、不打包任何第三方代码。
3. 12.x「至暗之夜」的新规主要卡**战斗数据**（secrets 机制）。本插件只用坐骑与
   `C_Timer` API，不受影响——已在 12.1.0 客户端实测跑通。
