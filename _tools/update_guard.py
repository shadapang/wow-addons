#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
update_guard.py —— 第三方插件更新守门员（无限服 whr 补丁专用）

场景：!Pig 一升级，whrRollGuard / whrBankFix 挂钩的内部锚点可能变形。
本工具在升级前后各跑一次，自动比对锚点指纹，明确告诉你补丁是否还安全。

子命令：
  snapshot               升级前拍快照
  check                  升级后比对（默认取最近一份快照）
  check --snapshot FILE  指定某份快照比对
  inspect                只看当前锚点状态，不比对

公共参数：
  --addons-dir PATH      指定 AddOns 目录（默认无限服 _forever_）
  --snapshot-dir PATH    快照目录（默认仓库外 _update_snapshots）

退出码：0 = 安全，1 = 发现高危变化，2 = 工具/参数错误
判据用「文本锚点」而非行号——!Pig 升级行号会漂移，文本特征才稳。
"""
import argparse
import hashlib
import json
import sys
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_ADDONS = Path(r"D:\World of Warcraft\_forever_\Interface\AddOns")
DEFAULT_SNAP_DIR = ROOT.parent / "_update_snapshots"

VERSION_FILE = "!Pig/!Pig_Forever.toc"

# 四处锚点：文本特征 + 归属补丁 + 是否致命
# critical=True  → 消失就是高危（补丁直接失效）
# critical=False → 消失多半是官方自己修了，补丁变保险，不算坏消息
ANCHORS = [
    dict(key="roll_frame_name", file="!Pig/FramePlus/RollFrame.lua",
         needle="PIG_RollLsitUI", label="掷骰框全局名 PIG_RollLsitUI",
         patch="whrRollGuard", critical=True),
    dict(key="roll_crash", file="!Pig/FramePlus/RollFrame.lua",
         needle="frame:Hide()", label="掷骰 nil 崩溃点 frame:Hide()",
         patch="whrRollGuard", critical=False),
    dict(key="bank_quickstore", file="!Pig/Business/AutoSellBuy/FastSave.lua",
         needle='BOTTOMRIGHT", BankPanel, "BOTTOMRIGHT"',
         label="快捷存储按钮排右下锚点", patch="whrBankFix", critical=True),
    dict(key="bank_early_return", file="!Pig/BagBank/BagBank.lua",
         needle='PIG_MaxTocversion("f") then return end',
         label="银行金币框提前 return（重叠病根）", patch="whrBankFix", critical=True),
]

# 自研补丁本体：更新器若误删/覆盖，要能发现
PATCH_FILES = [
    "whrRollGuard/whrRollGuard.lua",
    "whrBankFix/whrBankFix.lua",
]


def md5(path: Path) -> str:
    h = hashlib.md5()
    try:
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(65536), b""):
                h.update(chunk)
        return h.hexdigest()
    except OSError:
        return ""


def read_version(addons: Path) -> str:
    p = addons / VERSION_FILE
    if not p.is_file():
        return "未知"
    try:
        for line in p.read_text(encoding="utf-8", errors="replace").splitlines():
            if line.lower().startswith("## version:"):
                return line.split(":", 1)[1].strip()
    except OSError:
        pass
    return "未知"


def scan(addons: Path) -> dict:
    """扫描当前锚点状态，生成一份快照字典。"""
    snap = {
        "time": datetime.now().strftime("%Y-%m-%d %H:%M:%S"),
        "addons_dir": str(addons),
        "version": read_version(addons),
        "anchors": {},
        "patches": {},
    }

    # 按文件缓存文本，避免重复读
    cache: dict[str, list[str]] = {}

    def lines_of(rel: str) -> list[str]:
        if rel not in cache:
            p = addons / rel
            if p.is_file():
                try:
                    cache[rel] = p.read_text(encoding="utf-8", errors="replace").splitlines()
                except OSError:
                    cache[rel] = []
            else:
                cache[rel] = []
        return cache[rel]

    for a in ANCHORS:
        lines = lines_of(a["file"])
        hits = [i + 1 for i, ln in enumerate(lines) if a["needle"] in ln]
        snap["anchors"][a["key"]] = {
            "exists": len(hits) > 0,
            "count": len(hits),
            "lines": hits[:5],
        }

    for rel in PATCH_FILES:
        p = addons / rel
        snap["patches"][rel] = {
            "exists": p.is_file(),
            "md5": md5(p) if p.is_file() else "",
        }

    return snap


def snapshot_cmd(addons: Path, snap_dir: Path) -> int:
    if not addons.is_dir():
        print(f"[错误] AddOns 目录不存在：{addons}", file=sys.stderr)
        return 2
    snap_dir.mkdir(parents=True, exist_ok=True)
    snap = scan(addons)
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    safe_ver = snap["version"].replace("/", "_").replace("\\", "_")
    out = snap_dir / f"pig_{safe_ver}_{stamp}.json"
    out.write_text(json.dumps(snap, ensure_ascii=False, indent=2), encoding="utf-8")

    print(f"[快照已存] {out}")
    print(f"  !Pig 版本：{snap['version']}")
    print(f"  锚点命中：{sum(1 for v in snap['anchors'].values() if v['exists'])}/{len(ANCHORS)}")
    for a in ANCHORS:
        st = snap["anchors"][a["key"]]
        mark = "OK" if st["exists"] else "MISS"
        print(f"    [{mark}] {a['label']}  行 {st['lines'] or '-'}")
    print("\n现在去插件管理器点更新；更完回来跑：python _tools/update_guard.py check")
    return 0


def latest_snapshot(snap_dir: Path) -> Path | None:
    if not snap_dir.is_dir():
        return None
    fs = sorted(snap_dir.glob("pig_*.json"), key=lambda p: p.name)
    return fs[-1] if fs else None


def check_cmd(addons: Path, snap_dir: Path, snap_file: Path | None) -> int:
    if not addons.is_dir():
        print(f"[错误] AddOns 目录不存在：{addons}", file=sys.stderr)
        return 2

    if snap_file is None:
        snap_file = latest_snapshot(snap_dir)
    if snap_file is None or not snap_file.is_file():
        print("[错误] 找不到快照。先跑一次：python _tools/update_guard.py snapshot", file=sys.stderr)
        return 2

    try:
        before = json.loads(snap_file.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as e:
        print(f"[错误] 快照读取失败：{e}", file=sys.stderr)
        return 2

    after = scan(addons)
    print("=" * 66)
    print("更新守门员 · 升级后体检")
    print(f"快照：{before['version']}  ({before['time']})")
    print(f"当前：{after['version']}  ({after['time']})")
    print(f"快照文件：{snap_file}")
    print("=" * 66)

    dangers: list[str] = []
    notices: list[str] = []

    print("\n[!Pig 锚点体检]")
    for a in ANCHORS:
        k = a["key"]
        b = before["anchors"].get(k, {})
        n = after["anchors"].get(k, {})
        be, ne = bool(b.get("exists")), bool(n.get("exists"))
        if be and ne:
            moved = b.get("lines") != n.get("lines")
            tail = f"（行号 {b.get('lines')} → {n.get('lines')}，文本未变，无碍）" if moved else ""
            print(f"  [保住] {a['label']}{tail}")
        elif be and not ne:
            if a["critical"]:
                print(f"  [高危] {a['label']} 消失了！{a['patch']} 的挂钩点没了")
                dangers.append(f"{a['label']} 消失（{a['patch']} 失效）")
            else:
                print(f"  [好消息] {a['label']} 消失 —— !Pig 可能已自带修复，补丁变保险")
                notices.append(f"{a['label']} 消失，疑似官方修复")
        elif not be and ne:
            print(f"  [注意] {a['label']} 又出现了（快照里本来就没有）")
            notices.append(f"{a['label']} 新出现")
        else:
            print(f"  [跳过] {a['label']}（前后都没有）")

    print("\n[自研补丁本体]")
    for rel in PATCH_FILES:
        b = before["patches"].get(rel, {})
        n = after["patches"].get(rel, {})
        if not n.get("exists"):
            print(f"  [高危] {rel} 不见了！可能被更新器删/覆盖")
            dangers.append(f"{rel} 丢失")
        elif b.get("md5") and b["md5"] != n.get("md5"):
            print(f"  [注意] {rel} 内容变了（快照 {b['md5'][:8]} → 现在 {n['md5'][:8]}）")
            notices.append(f"{rel} 被改动")
        else:
            print(f"  [完好] {rel}")

    print("\n" + "=" * 66)
    if dangers:
        print(f"结论：[警报] {len(dangers)} 处高危变化，补丁可能需要修：")
        for d in dangers:
            print(f"   - {d}")
        print("把这份输出发给插件专员（连同 !Pig 新版本号）即可定位。")
        return 1
    if after["version"] != before["version"]:
        print(f"结论：[安全] !Pig 从 {before['version']} 升到 {after['version']}，所有关键锚点都在，补丁继续有效。")
    else:
        print("结论：[安全] !Pig 版本没变，锚点完好。")
    if notices:
        print("附带提示：")
        for t in notices:
            print(f"   - {t}")
    return 0


def inspect_cmd(addons: Path) -> int:
    if not addons.is_dir():
        print(f"[错误] AddOns 目录不存在：{addons}", file=sys.stderr)
        return 2
    snap = scan(addons)
    print(f"AddOns：{addons}")
    print(f"!Pig 版本：{snap['version']}")
    print("锚点：")
    for a in ANCHORS:
        st = snap["anchors"][a["key"]]
        mark = "在" if st["exists"] else "无"
        print(f"  [{mark}] {a['label']}  行 {st['lines'] or '-'}")
    print("补丁：")
    for rel, st in snap["patches"].items():
        print(f"  [{'在' if st['exists'] else '无'}] {rel}")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="第三方插件更新守门员（!Pig → whr 补丁体检）")
    ap.add_argument("cmd", choices=["snapshot", "check", "inspect"], help="子命令")
    ap.add_argument("--addons-dir", default=str(DEFAULT_ADDONS), help="AddOns 目录")
    ap.add_argument("--snapshot-dir", default=str(DEFAULT_SNAP_DIR), help="快照目录")
    ap.add_argument("--snapshot", dest="snap_file", help="指定快照文件（check 用）")
    args = ap.parse_args()

    addons = Path(args.addons_dir)
    snap_dir = Path(args.snapshot_dir)
    snap_file = Path(args.snap_file) if args.snap_file else None

    if args.cmd == "snapshot":
        return snapshot_cmd(addons, snap_dir)
    if args.cmd == "check":
        return check_cmd(addons, snap_dir, snap_file)
    return inspect_cmd(addons)


if __name__ == "__main__":
    sys.exit(main())
