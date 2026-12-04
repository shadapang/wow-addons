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

## 目录结构

```
wow-addons/
├── addons/                 每个插件一个目录（与游戏 AddOns 目录同名）
│   └── AutoMountLite/
├── _tools/                 共享开发工具，新插件直接复用
│   ├── test_runtime.py     lupa + 全量 WoW API mock，离线跑真实 Lua 代码
│   ├── check.js            Lua 语法检查
│   ├── deploy.py           一键同步 addons/* → 游戏 AddOns 目录
│   └── wow_monitor2.py     游戏内存 / 日志 / 崩溃监控
├── docs/                   开发文档（开发指南 / 踩坑记录 / 发布指南）
└── README.md
```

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
