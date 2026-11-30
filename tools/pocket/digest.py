#!/usr/bin/env python3
"""兴趣摘要生成器：按用户画像挑内容，写一份 App 能拉的 digest.json。

跑法（cron/systemd timer，每 6 小时）：

    /root/scripts/pocket/digest.py

产出（原子写）：
    /srv/hermes/pocket/<secret>/digest.json              公网可读，路径不可枚举
    /srv/hermes/pocket/<secret>/history/<id>.json        每一轮的存档（App 的「推送历史」）
    /srv/hermes/pocket/<secret>/history/index.json       批次清单（最新在前，含标题摘要）
    /srv/hermes/pocket/<secret>/index.html               ?（不做页面，只给 App 用）
    ~/.cache/pocket-digest/state.json                    跨批次去重状态（不公网可读）

设计约束（来自用户画像与项目约定）：
- 行情/投资类内容**不在这里现算**，只把既有日报管线的产物指过去；不猜、不补数据。
- 摘要里不放持仓、金额等隐私；只放公开内容与"为什么推荐"的标签。
- 任何一路数据源失败都跳过，不整体失败：宁可少几条，不可空着或报错。
- 同一篇内容 STATE_KEEP_DAYS 天内只推一次；本轮没有新东西就什么都不写。
- 零第三方 SDK：只用标准库 + 公开匿名接口。

排序（2026-11-30 起）：
    relevance = Σ 方向权重 × min(该方向命中词数, 3)     标题里的命中按 2 次计
    rank      = relevance × 源权重 + 新鲜度             新鲜度 0..3，见 freshness()
items[].score 仍是 relevance（整数，便于人工核对）；rank / sourceWeight 只用于排查。
"""
from __future__ import annotations

import argparse
import gzip
import json
import os
import random
import re
import string
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from datetime import datetime, timedelta, timezone

HOME = os.path.expanduser('~')
PUBLISH_ROOT = os.environ.get('POCKET_PUBLISH_ROOT', '/srv/hermes/pocket')
CONFIG = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'interests.json')
UA = 'dsh-pocket-digest/1.0 (+https://github.com/frankfurtlin/dsh-fusion)'
TZ = timezone(timedelta(hours=8))

# 跨批次去重状态：{id: 首次推送时间 ISO}。放在缓存目录，不进公网可读的 PUBLISH_ROOT。
STATE_DIR = os.environ.get('POCKET_STATE_DIR', os.path.join(HOME, '.cache', 'pocket-digest'))
STATE_FILE = os.path.join(STATE_DIR, 'state.json')
STATE_KEEP_DAYS = 7          # 同一个 id 多少天内算「推过了」

HISTORY_DIR = 'history'
HISTORY_KEEP_DAYS = 30
HISTORY_MAX_BATCHES = 240

# 兴趣权重：来自画像（DSH 插件与前端 / agent 基建 / A 股资源板块 / AI 工程）
DEFAULT_INTERESTS = {
    'topics': [
        {'id': 'dsh', 'label': 'DSH / agent 基建', 'weight': 3,
         'keywords': ['dsh', 'deepseek harness', 'cordis', 'agent', 'mcp', 'tool use', 'coding agent']},
        {'id': 'ai-eng', 'label': 'AI 工程', 'weight': 2,
         'keywords': ['llm', 'model', 'openai', 'anthropic', 'gemini', 'claude', 'gpt', 'release',
                      'inference', 'server', '本地', '模型']},
        {'id': 'frontend', 'label': '前端体验', 'weight': 2,
         'keywords': ['ui', 'frontend', 'flutter', 'react', 'design', 'design system', 'css']},
        {'id': 'market', 'label': 'A 股与资源品', 'weight': 2,
         'keywords': ['a股', '上证', '有色', '黄金', '稀土', '铜', '铝', '锂', '行情', '财报', '央行']},
        {'id': 'oss', 'label': '开源与工具', 'weight': 1,
         'keywords': ['open source', 'github', 'cli', 'tool', 'self-host', 'homelab', '开源']},
    ],
    'max_items': 6,
    'ai_window_hours': 30,
    'arxiv_days': 3,
    # 源质量分档：先按 source 值查 source_kinds（再查前缀），没命中的走 default。
    'source_weights': {
        'default': 1.0,
        'official': 1.4,
        'paper': 1.2,
        'media': 1.0,
        'social': 0.8,
    },
    'source_kinds': {},
    'source_kind_prefixes': {},
}


def now() -> datetime:
    return datetime.now(TZ)


def load_config() -> dict:
    cfg = json.loads(json.dumps(DEFAULT_INTERESTS))
    try:
        with open(CONFIG, encoding='utf-8') as f:
            override = json.load(f)
        cfg.update({k: v for k, v in override.items() if v})
    except FileNotFoundError:
        pass
    except Exception as exc:  # 配置坏了就用默认，别让整条流水线停
        print(f'[warn] interests.json 读取失败，用默认: {exc}', file=sys.stderr)
    return cfg


def fetch(url: str, timeout: int = 15) -> bytes | None:
    # aihot 要求请求带压缩（否则 406 Compression required），这里统一要 gzip 并自己解压。
    req = urllib.request.Request(url, headers={
        'User-Agent': UA,
        'Accept': '*/*',
        'Accept-Encoding': 'gzip',
    })
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read()
            if (resp.headers.get('Content-Encoding') or '').lower() == 'gzip':
                raw = gzip.decompress(raw)
            return raw
    except (urllib.error.URLError, urllib.error.HTTPError, TimeoutError, OSError) as exc:
        print(f'[warn] {url} -> {exc}', file=sys.stderr)
        return None


_WORD_CACHE: dict[str, 're.Pattern[str]'] = {}


def _hits(keyword: str, text: str) -> bool:
    """关键词命中：短的按词边界匹配（避免 ui 命中 build、mcp 命中 xmcp2），
    中文直接子串（没有词边界概念）。"""
    kw = keyword.lower()
    if not kw:
        return False
    if any('\u4e00' <= ch <= '\u9fff' for ch in kw):
        return kw in text
    if len(kw) <= 4:
        pat = _WORD_CACHE.get(kw)
        if pat is None:
            pat = _WORD_CACHE[kw] = re.compile(r'(?<![a-z0-9])' + re.escape(kw) + r'(?![a-z0-9])')
        return pat.search(text) is not None
    return kw in text


def _topic_hits(topic: dict, body: str, title: str) -> int:
    """一个方向命中了多少个关键词：标题里出现算 2 次，只在正文出现算 1 次。

    同一个词同时出现在标题和正文时只按标题算 2 次，不叠加成 3。
    """
    hits = 0
    for keyword in topic.get('keywords') or []:
        kw = str(keyword).lower()
        if not kw:
            continue
        if _hits(kw, title):
            hits += 2
        elif _hits(kw, body):
            hits += 1
    return hits


def score(text: str, cfg: dict, title: str = '') -> tuple[int, list[str]]:
    """相关性 = Σ 方向权重 × min(该方向命中词数, 3)，标签是命中的方向名。

    封顶 3 倍是为了避免一个方向堆词刷分：命中 1 个词和命中 3 个词有区别，
    命中 3 个和命中 8 个不再有区别。标题加成只按文本位置判断，不做 NLP。
    """
    low = (text or '').lower()
    title_low = (title or '').lower()
    total, tags = 0, []
    for topic in cfg['topics']:
        hits = _topic_hits(topic, low, title_low)
        if not hits:
            continue
        total += int(topic['weight']) * min(hits, 3)
        tags.append(topic['label'])
    return total, tags


def _as_float(value, fallback: float) -> float:
    try:
        return float(value)
    except (TypeError, ValueError):
        return fallback


def source_weight(source: str, cfg: dict) -> float:
    """source 值 → 质量倍数：精确名优先，其次前缀，最后 source_weights.default。"""
    weights = cfg.get('source_weights') or {}
    default = _as_float(weights.get('default'), 1.0)
    kind = (cfg.get('source_kinds') or {}).get(source)
    if not kind:
        for prefix, candidate in (cfg.get('source_kind_prefixes') or {}).items():
            if prefix and not prefix.startswith('_') and source.startswith(prefix):
                kind = candidate
                break
    if not kind or kind == 'default':
        return default
    return _as_float(weights.get(kind), default)


def _published_at(item: dict) -> datetime | None:
    raw = item.get('publishedAt') or ''
    if not raw:
        return None
    try:
        when = datetime.fromisoformat(str(raw).replace('Z', '+00:00'))
    except ValueError:
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=timezone.utc)
    return when


def freshness(item: dict, now_dt: datetime | None = None) -> float:
    """轻量新鲜度 0..3：0h→3、12h→2、24h→1、36h→0。

    arXiv 按天更新，曲线放宽到 0d→3、1d→2、2d→1、3d→0。
    时间缺失或解析不了给 0：不知道多新就不额外加分。
    """
    when = _published_at(item)
    if when is None:
        return 0.0
    age_h = max(0.0, ((now_dt or now()) - when).total_seconds() / 3600.0)
    if item.get('source') == 'arXiv':
        return max(0.0, 3.0 - age_h / 24.0)
    return max(0.0, 3.0 - age_h / 12.0)


def rank_items(items: list[dict], cfg: dict, now_dt: datetime | None = None) -> list[dict]:
    """给每条算 sourceWeight 与 rank（原地写入并返回，方便链式调用）。"""
    stamp = now_dt or now()
    for item in items:
        weight = source_weight(item.get('source') or '', cfg)
        item['sourceWeight'] = round(weight, 3)
        item['rank'] = round(float(item.get('score') or 0) * weight + freshness(item, stamp), 3)
    return items


def _sort_key(item: dict) -> tuple[float, float]:
    """rank 高的在前；同分时新发布的在前（publishedAt 缺失按最旧）。"""
    when = _published_at(item)
    return (-float(item.get('rank') or 0.0), -(when.timestamp() if when else 0.0))


# ── 来源 1：AI HOT（公开匿名接口）────────────────────────────────────────────
def from_aihot(cfg: dict) -> list[dict]:
    """AI HOT 的 v1 公开接口（2026-11 从 /api/public/items 迁到 /api/v1/items，
    take → limit、since → window；window 只接受 24h / 7d）。"""
    window = '24h' if cfg['ai_window_hours'] <= 24 else '7d'
    url = f'https://aihot.news/api/v1/items?mode=selected&window={window}&limit=50'
    raw = fetch(url)
    if not raw:
        return []
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return []
    out = []
    for it in data.get('items') or []:
        title = (it.get('title') or it.get('originalTitle') or '').strip()
        summary = (it.get('summary') or '').strip()
        if not title:
            continue
        s, tags = score(f'{title} {summary}', cfg, title=title)
        if not s:
            continue
        links = it.get('links') or {}
        link = ''
        if isinstance(links, dict):
            link = links.get('original') or links.get('aihot') or ''
        elif isinstance(links, list) and links:
            first = links[0]
            link = first.get('url') if isinstance(first, dict) else str(first)
        if not link:
            continue                      # 点了没地方去的条目不发
        source = it.get('source')
        out.append({
            'id': f"aihot:{it.get('id') or title}",
            'title': title,
            'summary': summary[:280],
            'source': (source or {}).get('name') if isinstance(source, dict) else 'AI HOT',
            # arXiv 只给 http 的 abs 链接；App 内阅读器不放行明文（也会被系统拦），统一升 https。
            'url': link.replace('http://', 'https://', 1) if link.startswith('http://') else link,
            'publishedAt': it.get('publishedAt') or '',
            'tags': tags,
            'score': s,
        })
    return out


# ── 来源 2：arXiv（按关键词检索最近的论文）────────────────────────────────────
def from_arxiv(cfg: dict) -> list[dict]:
    terms = ['large language model agent', 'coding agent', 'llm agent tool use']
    query = ' OR '.join(f'all:"{t}"' for t in terms)
    url = ('http://export.arxiv.org/api/query?search_query='
           f'{urllib.parse.quote(query)}&sortBy=submittedDate&sortOrder=descending&max_results=20')
    raw = fetch(url, timeout=20)
    if not raw:
        return []
    try:
        root = ET.fromstring(raw)
    except ET.ParseError:
        return []
    ns = {'a': 'http://www.w3.org/2005/Atom'}
    cutoff = now() - timedelta(days=cfg['arxiv_days'])
    out = []
    for entry in root.findall('a:entry', ns):
        title = ' '.join((entry.findtext('a:title', '', ns) or '').split())
        summary = ' '.join((entry.findtext('a:summary', '', ns) or '').split())
        link = entry.findtext('a:id', '', ns) or ''
        published = entry.findtext('a:published', '', ns) or ''
        if not title:
            continue
        try:
            when = datetime.fromisoformat(published.replace('Z', '+00:00'))
            if when < cutoff:
                continue
        except ValueError:
            pass
        s, tags = score(f'{title} {summary}', cfg, title=title)
        if not s:
            continue
        out.append({
            'id': f'arxiv:{link.rsplit("/", 1)[-1]}',
            'title': title,
            'summary': summary[:280],
            'source': 'arXiv',
            'url': link,
            'publishedAt': published,
            'tags': tags,
            'score': s,   # 论文的稀缺性交给 source_weights 的 paper 档，不再给相关性加常数
        })
    return out


# ── 来源 3：既有日报管线（只指过去，不重算行情）──────────────────────────────
def from_market(cfg: dict) -> list[dict]:
    """指向用户自己的每日市场报告，不在这里算任何行情数字。"""
    candidates = sorted(
        (p for p in _glob_reports() if p),
        key=os.path.getmtime, reverse=True)
    if not candidates:
        return []
    latest = candidates[0]
    age_h = (time.time() - os.path.getmtime(latest)) / 3600
    if age_h > 36:
        return []
    return [{
        'id': f'market:{os.path.basename(latest)}',
        'title': '今日市场报告已更新',
        'summary': f'{os.path.basename(latest)}（{datetime.fromtimestamp(os.path.getmtime(latest), TZ):%m-%d %H:%M}）',
        'source': '每日市场报告',
        'url': 'https://hermes.frankfurtlin.top/kb-public/',
        'publishedAt': datetime.fromtimestamp(os.path.getmtime(latest), TZ).isoformat(),
        'tags': ['A 股与资源品'],
        'score': 2,
    }]


def _glob_reports():
    import glob
    for pattern in ('/root/scripts/market-report/data/reports/*.html',
                    '/root/workspace/kb-data/**/*.html'):
        yield from glob.glob(pattern, recursive=True)


# ── 跨批次去重状态 ──────────────────────────────────────────────────────────
def load_state() -> dict[str, str]:
    """读 STATE_FILE；缺失/损坏一律按「空状态」继续，绝不让整条流水线停。

    返回 {id: 首次推送时间 ISO}。任何一条读不懂就整份丢弃——宁可多推一次，
    也不要因为半个坏文件把「推过」记错，导致长期不推。
    """
    try:
        with open(STATE_FILE, encoding='utf-8') as f:
            data = json.load(f)
    except FileNotFoundError:
        return {}
    except (json.JSONDecodeError, OSError, UnicodeDecodeError) as exc:
        print(f'[warn] state 读取失败，按空状态继续: {exc}', file=sys.stderr)
        return {}
    if not isinstance(data, dict):
        print('[warn] state 不是对象，按空状态继续', file=sys.stderr)
        return {}
    return {k: v for k, v in data.items() if isinstance(k, str) and isinstance(v, str)}


def prune_state(state: dict[str, str]) -> dict[str, str]:
    """丢掉超过 STATE_KEEP_DAYS 的条目，避免状态文件无限增长。

    时间戳解析不了的条目保留：那说明文件被手改过，保守当作「刚推过」，
    免得因为一条坏数据把同一篇反复推出去。
    """
    cutoff = now() - timedelta(days=STATE_KEEP_DAYS)
    kept: dict[str, str] = {}
    for key, stamp in state.items():
        try:
            when = datetime.fromisoformat(stamp)
        except ValueError:
            kept[key] = stamp
            continue
        if when.tzinfo is None:
            when = when.replace(tzinfo=TZ)
        if when >= cutoff:
            kept[key] = stamp
    return kept


def save_state(state: dict[str, str]) -> None:
    os.makedirs(STATE_DIR, exist_ok=True)
    os.chmod(STATE_DIR, 0o700)
    tmp = STATE_FILE + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(state, f, ensure_ascii=False, indent=1, sort_keys=True)
    os.replace(tmp, STATE_FILE)
    os.chmod(STATE_FILE, 0o600)


# ── 推送历史（App 的「历史」页读它）──────────────────────────────────────────
def write_history(base: str, payload: dict) -> str:
    """把这一轮存进 history/，并维护 index.json；返回 index 路径（空批次返回 ''）。

    为什么要有：digest.json 每 6 小时被覆盖，App 端也只留最新一份，翻不到几天前
    推过什么。这里每轮另存一份，App 的历史页按 index 列出批次、需要时再取详情。

    - 文件名就是批次 id：`YYYYMMDD-HHMM`（用 generatedAt，同一分钟重跑覆盖同一批）
    - index.json：`{schema, generatedAt, batches:[{id, at, count, titles}]}`，最新在前
    - 只留 HISTORY_KEEP_DAYS 天、最多 HISTORY_MAX_BATCHES 条；旧文件一起删
    - 没有任何条目的一轮不留档：历史里不该出现「0 条」的空批次
    """
    items = payload.get('items') or []
    if not items:
        print('[info] 本轮没有条目，不写历史批次', file=sys.stderr)
        return ''
    hist_dir = os.path.join(base, HISTORY_DIR)
    os.makedirs(hist_dir, exist_ok=True)
    os.chmod(hist_dir, 0o755)
    at = payload.get('generatedAt') or now().isoformat()
    batch_id = at[:16].replace('-', '').replace('T', '-').replace(':', '')
    batch = {
        'schema': payload.get('schema', 1),
        'generatedAt': at,
        'topics': payload.get('topics') or [],
        'items': items,
    }
    batch_path = os.path.join(hist_dir, f'{batch_id}.json')
    tmp = batch_path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(batch, f, ensure_ascii=False, indent=1)
    os.replace(tmp, batch_path)
    os.chmod(batch_path, 0o644)

    index_path = os.path.join(hist_dir, 'index.json')
    batches = []
    try:
        with open(index_path, encoding='utf-8') as f:
            old = json.load(f)
        if isinstance(old, dict) and isinstance(old.get('batches'), list):
            batches = [b for b in old['batches'] if isinstance(b, dict) and isinstance(b.get('id'), str)]
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        batches = []
    entry = {
        'id': batch_id,
        'at': at,
        'count': len(items),
        'titles': [str(it.get('title') or '')[:120] for it in items if it.get('title')],
    }
    batches = [b for b in batches if b.get('id') != batch_id]
    batches.append(entry)
    batches.sort(key=lambda b: str(b.get('id') or ''), reverse=True)

    cutoff = (now() - timedelta(days=HISTORY_KEEP_DAYS)).strftime('%Y%m%d')
    kept = [b for b in batches if str(b.get('id') or '')[:8] >= cutoff][:HISTORY_MAX_BATCHES]
    for stale in batches:
        if stale in kept:
            continue
        try:
            os.remove(os.path.join(hist_dir, f"{stale.get('id')}.json"))
        except OSError:
            pass

    index = {
        'schema': 1,
        'generatedAt': now().isoformat(),
        'batches': kept,
    }
    tmp = index_path + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(index, f, ensure_ascii=False, indent=1)
    os.replace(tmp, index_path)
    os.chmod(index_path, 0o644)
    return index_path


def _write_atomic(target: str, payload: dict) -> None:
    os.makedirs(os.path.dirname(target), exist_ok=True)
    tmp = target + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(payload, f, ensure_ascii=False, indent=1)
    os.replace(tmp, target)
    os.chmod(target, 0o644)


def pick_fresh(unique: list[dict], state: dict[str, str], cfg: dict) -> list[dict]:
    """剔掉 state 里 STATE_KEEP_DAYS 天内推过的，再按源配比 + 总条数截断。

    先剔后截：反过来的话老条目会一直占满名额，新内容永远挤不进来（等于停更）。
    """
    fresh = [it for it in unique if it['id'] not in state]
    per_source: dict[str, int] = {}
    picked = []
    for it in fresh:
        key = it['source'] if it['source'] in ('arXiv',) else 'news'
        if per_source.get(key, 0) >= (4 if key == 'arXiv' else 8):
            continue
        per_source[key] = per_source.get(key, 0) + 1
        picked.append(it)
    return picked[:cfg['max_items']]


def _print_preview(items: list[dict]) -> None:
    """干跑用：把排序结果打成一张人看的表（不写任何文件）。"""
    print(' # | 相关性 | 源权重 | rank  | 方向 | 来源 | 标题')
    print('---+--------+--------+-------+------+------+-----')
    for idx, it in enumerate(items, 1):
        tags = '/'.join(it.get('tags') or []) or '-'
        weight = it.get('sourceWeight')
        weight = 1.0 if weight is None else float(weight)
        print(f"{idx:>2} | {int(it.get('score') or 0):>6} | "
              f"{weight:>6.2f} | "
              f"{float(it.get('rank') or 0.0):>5.2f} | {tags} | "
              f"{it.get('source') or '-'} | {str(it.get('title') or '')[:80]}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='生成兴趣摘要 digest.json')
    parser.add_argument('--dry-run', action='store_true',
                        help='只抓取、打分、打印排序；不写 digest.json / history / state')
    args = parser.parse_args(argv)

    cfg = load_config()
    items: list[dict] = []
    for fn in (from_aihot, from_arxiv, from_market):
        try:
            items.extend(fn(cfg))
        except Exception as exc:                       # 单源出错不影响整体
            print(f'[warn] {fn.__name__} 失败: {exc}', file=sys.stderr)

    # 相关性在抓取时算好；源权重与新鲜度在这里统一补上，排序分 = 相关性 × 源权重 + 新鲜度。
    rank_items(items, cfg)

    seen, unique = set(), []
    for it in sorted(items, key=_sort_key):
        if it['id'] in seen:
            continue
        seen.add(it['id'])
        unique.append(it)
    # 跨批次去重：7 天内推过的 id 直接剔掉。剔完再按源配比和条数截断，
    # 否则老条目会一直占满名额，新内容永远挤不进来（那样等于停更）。
    state = prune_state(load_state())
    picked = pick_fresh(unique, state, cfg)

    if args.dry_run:
        print(f'[dry-run] 候选 {len(items)} 条 → 去重 {len(unique)} 条 → '
              f'按已推送/源配额/上限筛后 {len(picked)} 条；未写 digest.json / history / state')
        _print_preview(picked)
        return 0

    secret_path = _secret_dir()
    target = os.path.join(PUBLISH_ROOT, secret_path, 'digest.json')
    if not picked:
        # 上游抖动/被限流时不要用空列表覆盖已有内容——用户看到的是「上一批」而不是白板。
        prev = 0
        try:
            with open(target, encoding='utf-8') as f:
                prev = len(json.load(f).get('items') or [])
        except Exception:
            pass
        if unique:
            reason = f'本轮无新条目（{len(unique)} 条候选都在 {STATE_KEEP_DAYS} 天内推过）'
        else:
            reason = '上游本轮 0 条'
        if prev:
            print(f'[warn] {reason}，保留上一份 {prev} 条（{target} 未改动）', file=sys.stderr)
        else:
            print(f'[warn] {reason}且无历史内容，仍写入空清单', file=sys.stderr)
            _write_atomic(target, {
                'schema': 1,
                'generatedAt': now().isoformat(),
                'items': [],
                'topics': [t['label'] for t in cfg['topics']],
            })
        save_state(state)                 # 没新条目也要落一次：把过期条目清掉
        return 0

    payload = {
        'schema': 1,
        'generatedAt': now().isoformat(),
        'items': picked,
        'topics': [t['label'] for t in cfg['topics']],
    }
    _write_atomic(target, payload)
    index_path = write_history(os.path.dirname(target), payload)
    stamped = payload['generatedAt']
    for it in picked:
        state[it['id']] = stamped
    save_state(state)
    print(f'{len(picked)} 条 → {target}')
    if index_path:
        print(f'历史 {HISTORY_DIR}/ ← {index_path}')
    return 0


def _secret_dir() -> str:
    """不可枚举的路径：只在本地配置里出现一次，公网无法猜。"""
    cfg_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'publish.json')
    try:
        with open(cfg_path, encoding='utf-8') as f:
            return json.load(f)['path']
    except (FileNotFoundError, KeyError, json.JSONDecodeError):
        path = ''.join(random.choice(string.ascii_lowercase + string.digits) for _ in range(20))
        with open(cfg_path, 'w', encoding='utf-8') as f:
            json.dump({'path': path}, f)
        os.chmod(cfg_path, 0o600)
        return path


if __name__ == '__main__':
    sys.exit(main())
