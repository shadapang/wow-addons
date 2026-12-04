#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
自动清扫集合仓 addons/ 里混入的历史备份文件。

边界（重要）：
  - 只扫 <仓库>/addons/。绝不碰游戏 AddOns 目录（那是玩家自己留的回滚点），
    也不碰仓库外的完整备份目录（金库）。
  - 默认 dry-run 只报告；--apply 才真正处理。
  - --apply 时「移到仓库外隔离区」而非删除——误移可恢复。

识别规则与 deploy.py / package.py 的排除规则对齐：
  *.bak / *.orig / *.pyc / *.zip / *.pre-*（多点文件名）/ _backup_* /
  __pycache__ / 隐藏文件

用法：
    python _tools/clean_backups.py                # 预览（默认）
    python _tools/clean_backups.py --apply        # 移到隔离区
    python _tools/clean_backups.py --apply --quiet  # git hook 调用

git pre-commit hook 会在每次提交前自动以 --apply --quiet 调用本脚本。
"""
import argparse
import shutil
import sys
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ADDONS_DIR = ROOT / "addons"
# 隔离区放仓库外，git 完全无感；按时间戳分子目录，保留原相对路径
QUARANTINE_ROOT = ROOT.parent / "_quarantine_backups"

BACKUP_SUFFIXES = (".bak", ".orig", ".pyc", ".zip")


def is_backup(name: str) -> bool:
    """判断单级路径名是不是历史备份/垃圾（与另两个脚本规则对齐）。"""
    low = name.lower()
    if low == "__pycache__":
        return True
    if name.startswith("."):
        return True
    if low.startswith("_backup_"):
        return True
    if any(low.endswith(s) for s in BACKUP_SUFFIXES):
        return True
    # .pre-* 是多点文件名（xxx.lua.pre-keyfix / xxx.pre-keyfix.lua），用包含判断
    if ".pre-" in low:
        return True
    return False


def scan() -> list[Path]:
    """扫描 addons/ 下所有备份文件，按相对路径排序。"""
    found: list[Path] = []
    if not ADDONS_DIR.is_dir():
        return found
    for p in ADDONS_DIR.rglob("*"):
        if not p.is_file():
            continue
        rel = p.relative_to(ADDONS_DIR)
        # 任一级路径命中即算备份（覆盖 __pycache__/x.pyc 这种情况）
        if any(is_backup(part) for part in rel.parts):
            found.append(p)
    return sorted(found, key=lambda p: str(p.relative_to(ADDONS_DIR)).lower())


def main() -> int:
    ap = argparse.ArgumentParser(description="清扫集合仓 addons/ 里的历史备份文件")
    ap.add_argument("--apply", action="store_true", help="真正移到隔离区（默认只预览）")
    ap.add_argument("--quiet", action="store_true", help="静默模式：仅在移动了文件时输出一行")
    args = ap.parse_args()

    found = scan()
    if not found:
        if not args.quiet:
            print("[OK] addons/ 干净，没有历史备份文件。")
        return 0

    if not args.apply:
        print(f"[预览] 发现 {len(found)} 个备份文件（未移动）：")
        for p in found:
            print(f"   - {p.relative_to(ADDONS_DIR)}")
        print("加 --apply 才会移到隔离区。")
        return 0

    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    quarantine = QUARANTINE_ROOT / stamp
    moved = 0
    errors: list[str] = []
    for p in found:
        rel = p.relative_to(ADDONS_DIR)
        dst = quarantine / rel
        try:
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(p), str(dst))
            moved += 1
        except Exception as e:
            errors.append(f"{rel}: {e}")

    if args.quiet:
        if moved:
            print(f"[自动清扫] {moved} 个备份文件已移到隔离区：{quarantine}")
    else:
        print(f"[完成] 移动 {moved} 个备份文件到隔离区：{quarantine}")
        for p in found:
            rel = p.relative_to(ADDONS_DIR)
            print(f"   - {rel}")
            print(f"       -> {quarantine / rel}")

    if errors:
        print("[错误] 以下文件移动失败：", file=sys.stderr)
        for e in errors:
            print(f"   {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
