#!/usr/bin/env python3
"""UI 库新版本巡检（.github/workflows/ui-libs-upgrade-watch.yml 每天跑一次）。

盯 material_ui / cupertino_ui / liquid_glass_widgets 三个包：根 pubspec.lock 锁的版本
落后 pub.dev 最新版时，把 fushi/pubspec.yaml 里的约束下限抬到最新版，并写一份升级 PR
描述（各包新增的 CHANGELOG 段落 + 升级规程清单）。之后由 workflow 重新 pub get、推到
固定分支、开 / 更新 PR；PR 合并前由合并任务按 docs/agent/material-ui-upgrade.md 做完
「M3E 自研件切官方实现」与 liquid_glass_widgets 测速（用户 2026-12-16 拍板：不让版本
浮动，改为定时检查、自动发起升级 PR）。

只升同一大版本内的新版（约束写 ^x.y.z）：大版本跳跃要改 API，按规程人工开。

用法：
  python3 tool/ui_libs_upgrade_watch.py check --lock pubspec.lock \
      --pubspec fushi/pubspec.yaml --body <输出 md> [--github-output $GITHUB_OUTPUT]
有新版时改写 --pubspec、写出 --body，并在 --github-output 里写 updates=<摘要>；
没有新版时 updates 为空串、不改任何文件。网络 / 解析失败直接非零退出（不把「查不到」
当成「没有新版」）。

另有子命令 branch-state：stdin 读 `git log origin/develop..origin/<分支> --format=%an`，
打印 absent / bot-only / human；workflow 据此决定能否重建分支（有人的提交就不覆盖）。

离线测试：tool/ui_libs_upgrade_watch_test.py（ci-config-gate.yml 跑）。
"""

from __future__ import annotations

import argparse
import io
import json
import re
import sys
import tarfile
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

PACKAGES: tuple[str, ...] = ('material_ui', 'cupertino_ui', 'liquid_glass_widgets')
PUB_API = 'https://pub.dev/api/packages/'
# 单个包的 CHANGELOG 摘录上限：PR 描述总长 GitHub 限 65536 字符。
CHANGELOG_LIMIT = 12000

_VERSION_RE = re.compile(r'^(\d+)\.(\d+)\.(\d+)(?:[-+].*)?$')


def parse_version(text: str) -> tuple[int, int, int] | None:
    m = _VERSION_RE.match(text.strip())
    return (int(m[1]), int(m[2]), int(m[3])) if m else None


def is_prerelease(text: str) -> bool:
    return '-' in text.split('+', 1)[0]


def locked_versions(lock_text: str, packages: tuple[str, ...] = PACKAGES) -> dict[str, str]:
    """从 pubspec.lock（YAML，pub 固定的排版）读各包锁定版本。缺包即报错。"""
    out: dict[str, str] = {}
    current: str | None = None
    for line in lock_text.splitlines():
        top = re.match(r'^  ([A-Za-z0-9_]+):\s*$', line)
        if top:
            current = top[1]
            continue
        if current in packages:
            ver = re.match(r'^    version: "?([^"\s]+)"?\s*$', line)
            if ver:
                out[current] = ver[1]
    missing = [p for p in packages if p not in out]
    if missing:
        raise ValueError(f'pubspec.lock 里没有这些包的版本：{", ".join(missing)}')
    return out


def newest_same_major(locked: str, published: list[str]) -> str | None:
    """同一大版本内比 locked 新的最高正式版；没有返回 None。"""
    base = parse_version(locked)
    if base is None:
        raise ValueError(f'看不懂锁定版本 {locked!r}')
    best: tuple[tuple[int, int, int], str] | None = None
    for v in published:
        parsed = parse_version(v)
        if parsed is None or is_prerelease(v) or parsed[0] != base[0] or parsed <= base:
            continue
        if best is None or parsed > best[0]:
            best = (parsed, v)
    return best[1] if best else None


def changelog_since(changelog: str, locked: str, latest: str) -> str:
    """CHANGELOG 里 (locked, latest] 区间的各段（以 `#`/`##` + 版本号开头的标题分段）。"""
    lo, hi = parse_version(locked), parse_version(latest)
    sections: list[str] = []
    keep = False
    buf: list[str] = []
    for line in changelog.splitlines():
        head = re.match(r'^#{1,3}\s*\[?v?(\d+\.\d+\.\d+[^\]\s]*)\]?', line)
        if head:
            if keep and buf:
                sections.append('\n'.join(buf).rstrip())
            ver = parse_version(head[1])
            keep = ver is not None and lo < ver <= hi
            buf = [line] if keep else []
        elif keep:
            buf.append(line)
    if keep and buf:
        sections.append('\n'.join(buf).rstrip())
    text = '\n\n'.join(sections).strip()
    if len(text) > CHANGELOG_LIMIT:
        text = text[:CHANGELOG_LIMIT].rstrip() + '\n\n…（已截断，完整内容见 pub.dev）'
    return text


def bump_constraint(pubspec_text: str, package: str, version: str) -> str:
    """把 `  <package>: ^x.y.z` 改成 `^<version>`；找不到恰好一处即报错。"""
    pattern = re.compile(rf'^(  {re.escape(package)}:\s*)\^[0-9][^\s#]*', re.M)
    new_text, n = pattern.subn(lambda m: f'{m[1]}^{version}', pubspec_text)
    if n != 1:
        raise ValueError(f'fushi/pubspec.yaml 里 {package} 的 ^ 约束应恰好一处，实际 {n} 处')
    return new_text


@dataclass(frozen=True)
class Update:
    package: str
    locked: str
    latest: str
    changelog: str


def render_body(updates: list[Update]) -> str:
    rows = '\n'.join(f'| `{u.package}` | {u.locked} | **{u.latest}** |' for u in updates)
    names = {u.package for u in updates}
    checklist = [
        '- [ ] 本 PR 由定时巡检自动开出，只抬了约束并重新 pub get；**不能原样合并**，'
        '合并任务按下列规程补完再合。',
    ]
    if names & {'material_ui', 'cupertino_ui'}:
        checklist.append(
            '- [ ] 按 `docs/agent/material-ui-upgrade.md`：通读 CHANGELOG，在包源码里 grep '
            '`material3Expressive` / `MaterialShapes` / `RoundedPolygon` / `MaterialShapeBorder`，'
            '官方新覆盖的 M3E 组件切官方实现并删自研版；官方缺的 M3E 特性在官方组件上补齐。'
            'PR 描述逐项列「切了什么 / 补了什么 / 仍自研的」。'
        )
    if 'liquid_glass_widgets' in names:
        checklist.append(
            '- [ ] liquid_glass_widgets：先测速再合（各玻璃画质档新旧版帧耗时对比，'
            '有明显退化不合）；Cupertino 分支以库组件 + `GlassThemeData.ios27()` 为准。'
        )
    checklist.append('- [ ] 公共组件 M3E / Cupertino 两套复查，受影响的 widget / golden 测试转绿。')
    parts = [
        '定时巡检发现 UI 库有新版本（`.github/workflows/ui-libs-upgrade-watch.yml`）。',
        '',
        '| 包 | 当前锁定 | 最新 |',
        '|---|---|---|',
        rows,
        '',
        '## 合并前必须完成',
        '',
        *checklist,
    ]
    for u in updates:
        parts += [
            '',
            f'## `{u.package}` {u.locked} → {u.latest} CHANGELOG',
            '',
            u.changelog or f'（CHANGELOG 里没有找到 {u.locked} 之后的段落，见 https://pub.dev/packages/{u.package}/changelog）',
        ]
    return '\n'.join(parts) + '\n'


def _http_get(url: str) -> bytes:
    req = urllib.request.Request(url, headers={'User-Agent': 'fushi-ci-ui-libs-watch'})
    with urllib.request.urlopen(req, timeout=60) as resp:
        return resp.read()


def _changelog_from_archive(archive: bytes) -> str:
    with tarfile.open(fileobj=io.BytesIO(archive), mode='r:gz') as tar:
        for member in tar.getmembers():
            if member.isfile() and member.name.lstrip('./').lower() == 'changelog.md':
                f = tar.extractfile(member)
                return f.read().decode('utf-8', errors='replace') if f else ''
    return ''


def find_updates(locked: dict[str, str], get: Callable[[str], bytes] = _http_get) -> list[Update]:
    updates: list[Update] = []
    for package in PACKAGES:
        meta = json.loads(get(PUB_API + package))
        by_version = {v['version']: v for v in meta['versions']}
        latest = newest_same_major(locked[package], list(by_version))
        if latest is None:
            continue
        changelog = changelog_since(
            _changelog_from_archive(get(by_version[latest]['archive_url'])), locked[package], latest
        )
        updates.append(Update(package, locked[package], latest, changelog))
    return updates


BOT_AUTHOR = 'github-actions[bot]'


def branch_state(authors: list[str]) -> str:
    """升级分支（相对 develop 多出来的提交的作者列表）能否被机器人重建。

    - 'absent'：没有多出的提交（分支不存在 / 已并入 develop），可以新建；
    - 'bot-only'：多出的提交全是机器人自己的，可以整体重建（强推）；
    - 'human'：含非机器人提交（人 / 合并任务按升级规程补的活），绝不能覆盖。
    """
    names = [a.strip() for a in authors if a.strip()]
    if not names:
        return 'absent'
    return 'bot-only' if all(n == BOT_AUTHOR for n in names) else 'human'


def main(argv: list[str]) -> int:
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    check = sub.add_parser('check')
    check.add_argument('--lock', required=True, type=Path)
    check.add_argument('--pubspec', required=True, type=Path)
    check.add_argument('--body', required=True, type=Path)
    check.add_argument('--github-output', type=Path)
    sub.add_parser('branch-state')
    args = ap.parse_args(argv)

    if args.cmd == 'branch-state':
        print(branch_state(sys.stdin.read().splitlines()))
        return 0

    locked = locked_versions(args.lock.read_text(encoding='utf-8'))
    updates = find_updates(locked)
    summary = ', '.join(f'{u.package} {u.latest}' for u in updates)
    if updates:
        text = args.pubspec.read_text(encoding='utf-8')
        for u in updates:
            text = bump_constraint(text, u.package, u.latest)
        args.pubspec.write_bytes(text.encode('utf-8'))
        args.body.write_bytes(render_body(updates).encode('utf-8'))
        print(f'有新版：{summary}')
    else:
        print('三个 UI 库都已是同大版本内最新：' + ', '.join(f'{p} {v}' for p, v in locked.items()))
    if args.github_output:
        with args.github_output.open('a', encoding='utf-8') as f:
            f.write(f'updates={summary}\n')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
