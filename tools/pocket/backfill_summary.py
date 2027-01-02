#!/usr/bin/env python3
"""给线上已有的推送批次补 aiSummary / aiDetail（不重跑抓取与排序，不换条目）。

跑法：

    python3 tools/pocket/backfill_summary.py                 # 补 digest.json 与其历史批次
    python3 tools/pocket/backfill_summary.py --dry-run       # 只看哪些条目缺字段
    python3 tools/pocket/backfill_summary.py --limit 3       # 先补 3 条试水
    python3 tools/pocket/backfill_summary.py --history 3     # 最近 3 批历史里有缺的都补
    python3 tools/pocket/backfill_summary.py --language       # 把「不是中文」的旧摘要重写
    python3 tools/pocket/backfill_summary.py --refresh-links  # 用新的链接下钻重写 X/知乎条目
    python3 tools/pocket/backfill_summary.py --refresh-links --history 6  # 连同最近 6 批历史
    python3 tools/pocket/backfill_summary.py --refresh-links --history 6 --ids id1,id2  # 只重写指定条目

为什么需要它：历史批次里常有缺失或不合格的摘要（例如 2026-12-04 主机模型桥把
reasoning 块当成了「非文本输出」，线上批次只有原文摘要；现在摘要已改为直连
llm-gateway）。cron 只会给**下一轮**条目补摘要；已经发出去的这批要用这个脚本
回填，否则 App 里「最近的文章」永远是旧的排版。历史批次文件同步改写，翻历史时
看到的也是补齐后的内容。

注意：模型调用有成本（每条 1-2 次），`--limit` 是给试跑用的；不带就是全部。
"""
from __future__ import annotations

import importlib.util
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DIGEST = os.path.join(HERE, 'digest.py')
PUBLISH_ROOT = '/srv/hermes/pocket'


def load_module():
    spec = importlib.util.spec_from_file_location('pocket_digest_backfill', DIGEST)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def batch_id_of(generated_at: str) -> str:
    """与 digest.write_history 同一条规则：YYYY-MM-DDTHH:MM → YYYYMMDD-HHMM。"""
    return generated_at[:16].replace('-', '').replace('T', '-').replace(':', '')


def history_paths(root: str, limit: int) -> list[str]:
    """最近 [limit] 批历史文件（最新在前，不含 index.json）。

    cron 只给「本轮」的条目补摘要；某一轮若因时间预算只补了一半，那些旧批次
    不会被再看见 —— `--history N` 就是补这个口子。
    """
    if limit <= 0:
        return []
    history = os.path.join(root, 'history')
    try:
        names = sorted((name for name in os.listdir(history) if name.endswith('.json') and name != 'index.json'),
                       reverse=True)
    except OSError:
        return []
    return [os.path.join(history, name) for name in names[:limit]]


def main() -> int:
    args = sys.argv[1:]
    dry_run = '--dry-run' in args
    limit = None
    history_rounds = 0
    fix_language = '--language' in args
    refresh_links = '--refresh-links' in args
    only_ids: set[str] = set()
    for index, value in enumerate(args):
        if value == '--limit' and index + 1 < len(args):
            limit = int(args[index + 1])
        if value == '--history' and index + 1 < len(args):
            history_rounds = int(args[index + 1])
        if value == '--ids' and index + 1 < len(args):
            only_ids = {part.strip() for part in args[index + 1].split(',') if part.strip()}

    digest = load_module()
    secret = digest._secret_path()
    if not secret:
        sys.exit('publish.json 里没有发布目录名')
    root = os.path.join(PUBLISH_ROOT, secret)
    if fix_language:
        return backfill_language(digest, root, limit=limit, dry_run=dry_run)
    if refresh_links:
        return refresh_link_items(digest, root, history_rounds=history_rounds, limit=limit,
                                  dry_run=dry_run, only_ids=only_ids)
    if history_rounds > 0:
        return backfill_history(digest, root, history_rounds, limit=limit, dry_run=dry_run)
    digest_path = os.path.join(root, 'digest.json')
    try:
        with open(digest_path, encoding='utf-8') as handle:
            payload = json.load(handle)
    except (OSError, json.JSONDecodeError) as exc:
        sys.exit(f'读不到 {digest_path}：{type(exc).__name__}')

    items = payload.get('items') or []
    missing = [item for item in items if not item.get('aiSummary') or not item.get('aiDetail')]
    print(f'{digest_path}：{len(items)} 条，缺 aiSummary/aiDetail {len(missing)} 条')
    if not missing:
        return 0
    targets = missing[:limit] if limit else missing
    for item in targets:
        print(f"  · {str(item.get('title') or '')[:70]}"
              f"  [summary={'✓' if item.get('aiSummary') else '✗'}"
              f" detail={'✓' if item.get('aiDetail') else '✗'}]")
    if dry_run:
        print('dry-run：不调用模型、不写文件')
        return 0

    cfg = digest.load_config()
    digest.generate_summaries(targets, cfg)

    generated = sum(1 for item in targets if item.get('aiSummary'))
    print(f'回填结果：{generated}/{len(targets)} 条拿到 aiSummary')

    digest._write_atomic(digest_path, payload)
    print(f'已写回 {digest_path}')

    batch_id = batch_id_of(str(payload.get('generatedAt') or ''))
    history_path = os.path.join(PUBLISH_ROOT, secret, 'history', f'{batch_id}.json')
    try:
        with open(history_path, encoding='utf-8') as handle:
            batch = json.load(handle)
    except (OSError, json.JSONDecodeError):
        print(f'（没有对应历史批次 {batch_id}.json，跳过）')
        return 0
    stored = {str(item.get('id')): item for item in batch.get('items') or [] if isinstance(item, dict)}
    for item in items:
        target = stored.get(str(item.get('id')))
        if target is None:
            continue
        for field in ('title', 'aiSummary', 'aiDetail'):
            if item.get(field):
                target[field] = item[field]
    digest._write_atomic(history_path, batch)
    print(f'已写回 {history_path}')
    return 0


def is_link_item(item: dict, digest) -> bool:
    """这条是否走新的 X / 知乎链接下钻。"""
    url = str(item.get('url') or '')
    return bool(
        digest._X_STATUS_RE.match(url)
        or digest._ZHIHU_QUESTION_RE.match(url)
        or digest._ZHIHU_DAILY_RE.match(url)
    )


def _snapshot(item: dict) -> str:
    return json.dumps({'aiSummary': item.get('aiSummary'), 'aiDetail': item.get('aiDetail')},
                      ensure_ascii=False, sort_keys=True)


def _refresh_link_payload(digest, payload: dict, cfg: dict, label: str,
                          limit: int | None = None, dry_run: bool = False,
                          only_ids: set[str] | None = None) -> int:
    items = payload.get('items') or []
    targets = [item for item in items if isinstance(item, dict) and is_link_item(item, digest)]
    if only_ids:
        targets = [item for item in targets if str(item.get('id') or '') in only_ids]
    if limit:
        targets = targets[:limit]
    print(f'{label}：{len(items)} 条，X/知乎链接 {len(targets)} 条')
    if not targets:
        return 0
    if dry_run:
        for item in targets:
            print(f"  · {str(item.get('title') or '')[:70]}")
        return 0
    before = {id(item): _snapshot(item) for item in targets}
    size = max(1, min(12, digest.summary_config(cfg).get('max_items') or 12))
    for offset in range(0, len(targets), size):
        digest.generate_summaries(targets[offset:offset + size], cfg)
    changed = sum(1 for item in targets if _snapshot(item) != before[id(item)])
    print(f'  重写 {changed} 条')
    return changed


def refresh_link_items(digest, root: str, *, history_rounds: int = 0,
                       limit: int | None = None, dry_run: bool = False,
                       only_ids: set[str] | None = None) -> int:
    """重写当前批次（以及最近 N 批历史）里 X/知乎链接条目的摘要与提炼。

    新的正文抓取会改变缓存键，所以只有抓到了新内容才会重新调用模型；抓不到时
    退化成原有摘要/缓存，不会把旧摘要清空。`--history N` 跳过当前批次，避免和
    cron 写同一文件；当前批次的 `digest.json` 会同步到它对应的历史文件。
    """
    cfg = digest.load_config()
    digest_path = os.path.join(root, 'digest.json')
    touched = 0
    current_history = ''
    try:
        with open(digest_path, encoding='utf-8') as handle:
            payload = json.load(handle)
    except (OSError, json.JSONDecodeError) as exc:
        print(f'读不到 {digest_path}：{type(exc).__name__}')
        payload = None
    if isinstance(payload, dict):
        changed = _refresh_link_payload(digest, payload, cfg, 'digest.json', limit=limit,
                                        dry_run=dry_run, only_ids=only_ids)
        touched += changed
        if changed and not dry_run:
            digest._write_atomic(digest_path, payload)
            print(f'已写回 {digest_path}')
            current_history = f'{batch_id_of(str(payload.get("generatedAt") or ""))}.json'
            history_path = os.path.join(root, 'history', current_history)
            try:
                with open(history_path, encoding='utf-8') as handle:
                    batch = json.load(handle)
            except (OSError, json.JSONDecodeError):
                batch = None
            if isinstance(batch, dict):
                stored = {str(item.get('id')): item for item in batch.get('items') or [] if isinstance(item, dict)}
                for item in payload.get('items') or []:
                    target = stored.get(str(item.get('id')))
                    if isinstance(target, dict):
                        for field in ('title', 'aiSummary', 'aiDetail'):
                            if item.get(field):
                                target[field] = item[field]
                digest._write_atomic(history_path, batch)
                print(f'已写回 {history_path}')

    for path in history_paths(root, history_rounds):
        if os.path.basename(path) == current_history:
            continue
        try:
            with open(path, encoding='utf-8') as handle:
                batch = json.load(handle)
        except (OSError, json.JSONDecodeError):
            continue
        changed = _refresh_link_payload(digest, batch, cfg, os.path.basename(path), limit=limit,
                                        dry_run=dry_run, only_ids=only_ids)
        touched += changed
        if changed and not dry_run:
            digest._write_atomic(path, batch)
            print(f'已写回 {path}')
    print(f'共重写 {touched} 条链接摘要')
    return 0


def needs_chinese_fix(item: dict, digest) -> bool:
    """这条的 aiSummary / aiDetail 里有没有「不是中文」的字段。"""
    summary = item.get('aiSummary') if isinstance(item.get('aiSummary'), dict) else {}
    fields = [summary.get('tldr', ''), *(summary.get('points') or []), summary.get('why', '')]
    detail = item.get('aiDetail') if isinstance(item.get('aiDetail'), dict) else {}
    for section in detail.get('sections') or []:
        if isinstance(section, dict):
            fields.append(section.get('h', ''))
            fields.append(section.get('p', ''))
    return any(isinstance(field, str) and field.strip() and not digest.is_chinese(field) for field in fields)


def backfill_language(digest, root: str, *, limit: int | None = None, dry_run: bool = False) -> int:
    """把已经发出去、但不是中文的摘要/提炼重写一遍（prompt_version 已换，缓存不会命中）。"""
    cfg = digest.load_config()
    paths = [os.path.join(root, 'digest.json')] + history_paths(root, 200)
    touched = 0
    for path in paths:
        if not os.path.isfile(path):
            continue
        try:
            with open(path, encoding='utf-8') as handle:
                payload = json.load(handle)
        except (OSError, json.JSONDecodeError):
            continue
        items = [item for item in (payload.get('items') or [])
                 if isinstance(item, dict) and needs_chinese_fix(item, digest)]
        if not items:
            continue
        print(f'{os.path.basename(path)}：{len(payload.get("items") or [])} 条，{len(items)} 条不是中文')
        targets = items[:limit] if limit else items
        if dry_run:
            for item in targets:
                print(f"  · {str(item.get('title') or '')[:60]}")
            continue
        before = {id(item): json.dumps(item.get('aiSummary'), ensure_ascii=False, sort_keys=True) for item in targets}
        digest.generate_summaries(targets, cfg)
        changed = [item for item in targets
                   if json.dumps(item.get('aiSummary'), ensure_ascii=False, sort_keys=True) != before[id(item)]]
        if not changed:
            continue
        digest._write_atomic(path, payload)
        touched += len(changed)
        print(f'已写回 {path}（{len(changed)} 条）')
    print(f'共重写 {touched} 条')
    return 0


def backfill_history(digest, root: str, rounds: int, *, limit: int | None = None,
                     dry_run: bool = False) -> int:
    """最近 [rounds] 批历史里逐批补缺；返回最后一轮有没有动过模型。

    当前这一批（digest.json 对应的 history 文件）跳过：cron 正在往那个文件里
    写新一轮，两边同时整文件原子写会互相盖字段。
    """
    cfg = digest.load_config()
    changed = 0
    current = ''
    try:
        with open(os.path.join(root, 'digest.json'), encoding='utf-8') as handle:
            current = batch_id_of(str(json.load(handle).get('generatedAt') or '')) + '.json'
    except (OSError, json.JSONDecodeError):
        current = ''
    for path in history_paths(root, rounds):
        if current and os.path.basename(path) == current:
            continue
        try:
            with open(path, encoding='utf-8') as handle:
                batch = json.load(handle)
        except (OSError, json.JSONDecodeError):
            continue
        items = batch.get('items') or []
        missing = [item for item in items if not item.get('aiSummary') or not item.get('aiDetail')]
        print(f'{os.path.basename(path)}：{len(items)} 条，缺 {len(missing)} 条')
        if not missing:
            continue
        targets = missing[:limit] if limit else missing
        if dry_run:
            continue
        digest.generate_summaries(targets, cfg)
        if any(item.get('aiSummary') for item in targets):
            digest._write_atomic(path, batch)
            changed += 1
            print(f'已写回 {path}')
    return 0 if changed >= 0 else 1


if __name__ == '__main__':
    sys.exit(main())
