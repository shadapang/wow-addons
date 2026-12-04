# wow-addons

> 仓库地址：<https://cnb.cool/wuhuarou-2026_799/wow-addons>

魔兽世界插件集合仓（正式服 / 无限服 / 怀旧服等）。每个插件一个目录，放在 `addons/` 下，
和游戏 `Interface/AddOns/` 的目录结构 1:1，可以直接复制或一键部署。

这是一个**插件集合仓**，不是某一个插件的专属仓库：`addons/` 下按插件名分目录，
可同时收录多个插件；新增插件只需加一个目录并在下方列表登记一行。
原则：不模拟按键、不注入客户端、不联网外传数据。

## 许可

MIT，见 [LICENSE](LICENSE)。

## 插件列表

收录的插件按客户端版本标注；每个插件一个独立目录，可单独取用。

| 插件 | 适用客户端 | 版本 | 说明 | 状态 |
| --- | --- | --- | --- | --- |
| --- | --- | --- | --- |
| [AutoMountLite](addons/AutoMountLite/README.md) | 正式服 retail | 1.4.0 | 自动上坐骑（功能灵感来自 Dugi 同名模块，独立实现），中英双语界面 + 图形设置面板 | ✅ 可用 |
| [whrMount](addons/whrMount/) | 无限服 forever | 1.0.0 | 五花肉自动上坐骑：脱战延迟、坐下/游泳/休息/进食/移动/刚下马抑制，ALT-Z 一键临时暂停，图形面板 | ✅ 可用 |
| [whrRollGuard](addons/whrRollGuard/) | 多版本（含无限服） | 1.0.0 | 掷骰守护：独立挂钩 `!Pig` 掷骰框，只吞已知的 nil 崩溃，可还原，不改第三方源码 | ✅ 可用 |
| [whrBankFix](addons/whrBankFix/) | 多版本（含无限服） | 1.0.0 | 银行布局修复：把金币框挪到左下角，避开 `!Pig` 快捷存储按钮排，独立补丁 | ✅ 可用 |
| [whrSuite](addons/whrSuite/) | 无限服 forever | 0.1.0 | 五花肉工具箱：两级导航 + 可插拔模块框架（通用/职业/监控/专业/设置），坐骑页为样板 | 🚧 框架 |
| [whrBank](addons/whrBank/) | 无限服 forever | 1.0.0 | 五花肉背包整理 | ✅ 可用 |
| [whrSell](addons/whrSell/) | 无限服 forever | 1.0.0 | 五花肉自动买卖 | ✅ 可用 |
| [whrFeedPet](addons/whrFeedPet/) | 无限服 forever | 1.0.0 | 五花肉宠物喂食 | ✅ 可用 |
| [whrAmmo](addons/whrAmmo/) | 无限服 forever | 1.0.0 | 五花肉弹药提醒 | ✅ 可用 |
| [whrAspect](addons/whrAspect/) | 无限服 forever | 1.1.0 | 五花肉守护提醒 | ✅ 可用 |
| [whrRange](addons/whrRange/) | 无限服 forever | 1.0.0 | 五花肉射程指示 | ✅ 可用 |
| [whrXP](addons/whrXP/) | 无限服 forever | 1.0.0 | 五花肉经验监控（含进食充分 buff 三层探测） | ✅ 可用 |

> **无限服插件说明**：`whr*` 系列面向 `_forever_`（Interface 16001 / Midnight 密文规则）。
> 无限服 ≠ 正式服：`Settings` API、受保护调用、静默吞调用等行为与正式服不同，
> 开发前先看 [docs/addon-dev-guide.md](docs/addon-dev-guide.md)（正式服 SOP）与
> [docs/wow-api-pitfalls.md](docs/wow-api-pitfalls.md)，并注意无限服专属铁律以实际验证为准。

## 目录结构

```
wow-addons/
├── addons/                 每个插件一个目录（与游戏 AddOns 目录同名）
│   ├── AutoMountLite/      正式服
│   └── whrMount/ ...       无限服 whr* 系列（共 11 个）
├── _tools/                 共享开发工具，新插件直接复用
│   ├── test_runtime.py     lupa + 全量 WoW API mock，离线跑真实 Lua 代码
│   ├── check.js            Lua 语法检查
│   ├── deploy.py           一键同步 addons/* → 游戏 AddOns 目录
│   ├── clean_backups.py    提交前自动清扫混入的历史备份文件
│   ├── update_guard.py     第三方插件升级守门员（!Pig → whr 补丁体检）
│   ├── pre-commit          git hook 模板（换机器时装到 .git/hooks/）
│   └── wow_monitor2.py     游戏内存 / 日志 / 崩溃监控
├── docs/                   开发文档（开发指南 / 踩坑记录 / 发布指南）
└── README.md
```

## 历史备份自动清扫（不用手动清）

集合仓 `addons/` 里若混入 `.bak` / `.orig` / `.pyc` / `.zip` / `*.pre-*` / `_backup_*` / `__pycache__`，
**每次 git 提交前会自动把它们移到仓库外隔离区**——不进仓库、不混进发布包、也不污染游戏目录。

- 隔离区：`E:/Agent/OfficeAce/_quarantine_backups/<时间戳>/`，保留原目录结构，误移可原样捞回（**移动不删除**）
- 边界：只扫 `addons/`；游戏目录的 `.pre-*` 回滚点、仓库外完整备份目录一律不碰
- 预览（不动手）：`python _tools/clean_backups.py`
- 手动清理：`python _tools/clean_backups.py --apply`

> **换机器 / 重新 clone 后要重装安检门**（`.git/hooks/` 不随仓库同步）：
> ```bash
> cp _tools/pre-commit .git/hooks/pre-commit
> chmod +x .git/hooks/pre-commit
> ```

## !Pig 升级守门员（自研补丁不翻车）

`whrRollGuard` / `whrBankFix` 是挂钩 `!Pig` 内部锚点的独立补丁。第三方一升级，
锚点可能改名或消失。升级前后各跑一条命令，自动比对、坏了立刻告警：

```bash
python _tools/update_guard.py snapshot   # ① 升级前：拍锚点快照（存仓库外 _update_snapshots/）
# 去插件管理器点「全部更新」……
python _tools/update_guard.py check      # ② 升级后：体检，安全=0 / 高危=1
python _tools/update_guard.py inspect    # 随时单看当前锚点状态
```

检查 4 处锚点（掷骰框名 `PIG_RollLsitUI`、崩溃点 `frame:Hide()`、银行按钮排右下锚点、
`BagBank.lua` 提前 return）+ 两个补丁本体 md5。判据用文本特征不用行号，行号漂移不影响。
若报高危，把 `check` 输出连同 `!Pig` 新版本号发给插件专员即可定位。

## 安装

**方式一：一键部署（推荐，开发环境）**

```bash
python _tools/deploy.py            # 默认部署到 D:\World of Warcraft\_retail_\Interface\AddOns
python _tools/deploy.py --dest "D:\World of Warcraft\_forever_\Interface\AddOns"  # 无限服
python _tools/deploy.py --dry-run                # 只看会同步什么，不真写
```

**方式二：从 Release 下载（不用装 git）**

在 <https://cnb.cool/wuhuarou-2026_799/wow-addons> 的 Release 里下载
`AutoMountLite-<版本>.zip`，解压出 `AutoMountLite/` 文件夹，放进 AddOns 目录即可
（只含插件本体，不含 `_tools` 开发工具）。

**方式三：手动**

把 `addons/` 里需要的插件文件夹整个复制进：

```
<魔兽目录>\_retail_\Interface\AddOns\      # 正式服
<魔兽目录>\_forever_\Interface\AddOns\    # 无限服
```

然后**完全退出并重启游戏**（新插件要重启客户端才会被扫描到，`/reload` 不够）。

想跟着更新就克隆本仓库，之后重复上面两步即可：

```bash
git clone https://cnb.cool/wuhuarou-2026_799/wow-addons.git
```

## 开发

新插件直接复用 `_tools` 的离线仿真，不用重复搭测试环境：

```bash
PYTHONPATH="<venv>/Lib/site-packages" python _tools/test_runtime.py   # 跑全套仿真测试
node _tools/check.js addons/<插件名>/<插件名>.lua                      # 语法检查，期望 SYNTAX_OK
```

`test_runtime.py` 用 Python 实现了整套 WoW API 的 mock，然后用 lupa 把插件的 Lua
源码**真的跑起来**——事件、C_Timer 心跳、坐骑图鉴全都可模拟。这意味着不用上游戏
就能验证逻辑，也是能抓出「调用了根本不存在的 API」这类问题的唯一办法。

改代码前先让测试变红、改完再变绿（变异测试），避免写出「假绿」的测试。

### 新插件开发

照 [docs/addon-dev-guide.md](docs/addon-dev-guide.md) 走，那份指南把「开发完就有可视化设置界面」
的完整 SOP 写死了：目录结构、`.toc` 模板、事件骨架、守卫写法、暴雪 `Settings` API 面板、
坐骑类型 ID 映射表（含自行复查方法）、快捷键、仿真测试、提交前检查单。

最小的起步路径：

```bash
mkdir -p addons/新插件名
# 抄 docs/addon-dev-guide.md 第 1、2 节的 .toc 与骨架代码
node _tools/check.js addons/新插件名/新插件名.lua   # 期望 SYNTAX_OK
python _tools/package.py --addon 新插件名           # → dist/新插件名-<版本>.zip
```

## 打发布包

```bash
python _tools/package.py                 # 生成 dist/AutoMountLite-<版本>.zip
```

zip 内顶层是 `AutoMountLite/`，只含插件运行文件（自动排除 `.bak`），可直接上传到
CurseForge / Wago。版本号从 `.toc` 的 `## Version` 读，不用另外维护。

## 文档

- [docs/addon-dev-guide.md](docs/addon-dev-guide.md) —— **插件开发指南（新插件从这里开始）**。
  目录约定、`.toc` 模板、事件骨架、守卫写法、暴雪 `Settings` 可视化设置面板、
  坐骑类型 ID 映射表（按 12.1.5 客户端 DB2 核实 + 自行复查方法）、快捷键、仿真测试、
  提交前检查单。
- [docs/wow-api-pitfalls.md](docs/wow-api-pitfalls.md) —— WoW API 踩坑记录。
  里面每一个坑都是靠「在真实客户端里反复重试」才发现的，尤其是
  「调用了根本不存在的 API」这类只能靠离线仿真抓出来的问题。
- [docs/publishing.md](docs/publishing.md) —— 发布指南（CurseForge / Wago 表单、
  中英文介绍、发版 SOP）。
