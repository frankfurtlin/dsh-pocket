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
    rank      = relevance × 源权重 + 新鲜度             新鲜度 0..3，见 relative_freshness()
items[].score 仍是 relevance（整数，便于人工核对）；rank / sourceWeight / freshness 只用于排查。

本文件 2026-11-30 第二批改动（第一批 R1+R5+R2）：
  R1  三个静默失效：arXiv 截断线放宽 + 14 天兜底；市场报告路径可配且缺失必 warn；
      新鲜度改为「批内相对」（最新 3 分、最旧 0 分），arXiv 仍用按天绝对曲线。
  R5  items[].why / section；summary 按句末截断；顶层 sources 统计每个抓取函数。
  R2  跨源同事件去重：标题词集 / 中文 2-gram + 64 位 simhash 第二把锁，
      合并进 alsoIn，最近 500 条 hash 存 state 供跨批次比对。
"""
from __future__ import annotations

import argparse
import glob
import gzip
import hashlib
import json
import os
import random
import re
import statistics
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

# 市场报告：既有日报管线只把 HTML 留在这些根目录下（用 POCKET_MARKET_REPORTS 覆盖，
# 冒号分隔多个根）。2026-11-25 起报告改为直接 POST 进 dsh-kb，本地可能一份都没有——
# 那就必须留 warn，而不是像旧实现那样静默返回空。
MARKET_REPORT_ROOTS = (
    '/root/scripts/market-report/data/reports',
    '/root/workspace/kb-data',
    '/root/workspace/market-report/data/reports',
    '/srv/hermes/market/reports',
)
MARKET_REPORT_MAX_AGE_H = 36

# arXiv 兜底：近 arxiv_days 天一条都没有时（周末/接口延迟），放宽到 14 天取最多 2 条。
ARXIV_WIDEN_DAYS = 14
ARXIV_WIDEN_MAX = 2

# R2 跨源去重阈值。英文按词集，中文没有词边界，用 2-gram 并放宽比例。
DEDUP_MIN_SHARED = 3
DEDUP_RATIO_EN = 0.6
DEDUP_RATIO_ZH = 0.45
SIMHASH_THRESHOLD = 0.92
SIMHASH_KEEP = 500

SUMMARY_LIMIT = 280
_SENTENCE_END = '。！？.!?'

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
    'arxiv_days': 7,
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


def source_kind(source: str, cfg: dict) -> str | None:
    """source 值 → 分档名（official / paper / media / social）；没命中返回 None。"""
    kind = (cfg.get('source_kinds') or {}).get(source)
    if kind:
        return kind
    for prefix, candidate in (cfg.get('source_kind_prefixes') or {}).items():
        if prefix and not prefix.startswith('_') and source.startswith(prefix):
            return candidate
    return None


def source_weight(source: str, cfg: dict) -> float:
    """source 值 → 质量倍数：精确名优先，其次前缀，最后 source_weights.default。"""
    weights = cfg.get('source_weights') or {}
    default = _as_float(weights.get('default'), 1.0)
    kind = source_kind(source, cfg)
    if not kind or kind == 'default':
        return default
    return _as_float(weights.get(kind), default)


SECTION_BY_KIND = {'official': '官方', 'paper': '论文', 'media': '媒体',
                   'social': '社交', 'market': '市场'}
WHY_BY_KIND = {'official': '一手官方', 'paper': '预印本论文', 'media': '媒体报道',
               'social': '社交源', 'market': '自家日报'}


def section_for(item: dict, cfg: dict) -> str:
    """把一条内容归到 App 页面的分区：官方 / 论文 / 媒体 / 社交 / 市场。

    市场报告是自家管线产物，即使它按官方档计权重也归「市场」，否则会被读成厂商公告。
    """
    if str(item.get('id') or '').startswith('market:'):
        return '市场'
    kind = source_kind(item.get('source') or '', cfg)
    return SECTION_BY_KIND.get(kind or '', '媒体')


def build_why(item: dict, cfg: dict, now_dt: datetime | None = None) -> list[str]:
    """给一条内容写「为什么推它」的短理由，全部由已有字段推导，不猜事实。

    只有真正成立的理由才会出现：官方源、论文源、多方向命中、6 小时内。跨源合并
    的「N 个源都在报」由 dedup_titles() 在合并时追加。
    """
    kind = source_kind(item.get('source') or '', cfg) or 'media'
    why: list[str] = []
    label = WHY_BY_KIND.get(kind)
    if label:
        why.append(label)
    if len(item.get('tags') or []) >= 2:
        why.append(f'{len(item["tags"])} 个方向命中')
    age = age_hours(item, now_dt or now())
    if age is not None and age <= 6:
        why.append('6 小时内')
    return why


def clip_summary(text: str, limit: int = SUMMARY_LIMIT) -> str:
    """摘要截断：优先截在句末标点（。！？.!?），截不到才硬截。

    多截几个字比截在半句话中间好读；硬截保持旧行为，不加省略号，App 端不动。
    """
    text = ' '.join((text or '').split())
    if len(text) <= limit:
        return text
    head = text[:limit]
    cut = max((idx for idx, ch in enumerate(head) if ch in _SENTENCE_END), default=-1)
    return head[:cut + 1] if cut >= 0 else head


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


def age_hours(item: dict, now_dt: datetime | None = None) -> float | None:
    """距发布多少小时；没有 / 解析不了 publishedAt 返回 None。"""
    when = _published_at(item)
    if when is None:
        return None
    return max(0.0, ((now_dt or now()) - when).total_seconds() / 3600.0)


def freshness(item: dict, now_dt: datetime | None = None) -> float:
    """绝对新鲜度 0..3：0h→3、12h→2、24h→1、36h→0；arXiv 按天：0d→3、1d→2、2d→1。

    2026-11-30 起整批排序改用 relative_freshness()（批内最新 3 分、最旧 0 分）——
    上游窗口是 7 天，绝对曲线 36h 就归零，会让 44 条候选全部 0 分、排序退化成
    「相关性 × 源权重」。这里保留绝对曲线给 arXiv 用：论文按天更新且周末有延迟，
    同一批里的两篇论文互相比较「谁更新」没有意义，按天绝对值更解释得通。
    """
    age_h = age_hours(item, now_dt)
    if age_h is None:
        return 0.0
    if item.get('source') == 'arXiv':
        return max(0.0, 3.0 - age_h / 24.0)
    return max(0.0, 3.0 - age_h / 12.0)


def relative_freshness(items: list[dict], now_dt: datetime | None = None) -> list[float]:
    """批内相对新鲜度：最新一条 3 分、最旧一条 0 分，线性插值。

    freshness = 3 × (1 - (age - min_age) / (max_age - min_age + 1e-9))
    本批只有一条（或全部同龄）时给 3 分；时间缺失的条目给 0 分（不知道多新就不加分）。
    arXiv 不参与相对化，走 freshness() 的按天绝对曲线。
    """
    stamp = now_dt or now()
    ages = [age_hours(it, stamp) for it in items]
    news = [age for it, age in zip(items, ages)
            if age is not None and it.get('source') != 'arXiv']
    lo = min(news) if news else 0.0
    hi = max(news) if news else 0.0
    span = hi - lo
    out: list[float] = []
    for item, age in zip(items, ages):
        if age is None:
            out.append(0.0)
        elif item.get('source') == 'arXiv':
            out.append(freshness(item, stamp))
        elif span < 1e-9:
            out.append(3.0)
        else:
            out.append(max(0.0, 3.0 * (1.0 - (age - lo) / (span + 1e-9))))
    return out


def age_stats(items: list[dict], now_dt: datetime | None = None) -> dict:
    """候选 age 分布（小时），日志用：n / min / median / max。"""
    ages = sorted(age for age in (age_hours(it, now_dt) for it in items) if age is not None)
    if not ages:
        return {'n': 0}
    return {'n': len(ages), 'min': round(ages[0], 1),
            'median': round(statistics.median(ages), 1), 'max': round(ages[-1], 1)}


def rank_items(items: list[dict], cfg: dict, now_dt: datetime | None = None) -> list[dict]:
    """给每条算 sourceWeight、freshness 与 rank（原地写入并返回，方便链式调用）。"""
    stamp = now_dt or now()
    fresh_scores = relative_freshness(items, stamp)
    for item, fresh in zip(items, fresh_scores):
        weight = source_weight(item.get('source') or '', cfg)
        item['sourceWeight'] = round(weight, 3)
        item['freshness'] = round(fresh, 3)
        item['rank'] = round(float(item.get('score') or 0) * weight + fresh, 3)
    return items


def _sort_key(item: dict) -> tuple[float, float]:
    """rank 高的在前；同分时新发布的在前（publishedAt 缺失按最旧）。"""
    when = _published_at(item)
    return (-float(item.get('rank') or 0.0), -(when.timestamp() if when else 0.0))


# ── 来源 1：AI HOT（公开匿名接口）────────────────────────────────────────────
def from_aihot(cfg: dict) -> list[dict]:
    """AI HOT 的 v1 公开接口（2026-11 从 /api/public/items 迁到 /api/v1/items，
    take → limit、since → window；window 只接受 24h / 7d）。

    ai_window_hours > 24 时接口只能给 7d，窗口会被放大；这不是截断候选的理由，
    排序的新鲜度已改成批内相对，这里只把「实际用的窗口」打进日志，不再悄悄放大。
    """
    window = '24h' if cfg['ai_window_hours'] <= 24 else '7d'
    print(f'[info] aihot window={window}（ai_window_hours={cfg["ai_window_hours"]}）',
          file=sys.stderr)
    url = f'https://aihot.news/api/v1/items?mode=selected&window={window}&limit=50'
    raw = fetch(url)
    if not raw:
        return []
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return []
    fetched = data.get('items') or []
    out = []
    for it in fetched:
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
            'summary': clip_summary(summary),
            'source': (source or {}).get('name') if isinstance(source, dict) else 'AI HOT',
            # arXiv 只给 http 的 abs 链接；App 内阅读器不放行明文（也会被系统拦），统一升 https。
            'url': link.replace('http://', 'https://', 1) if link.startswith('http://') else link,
            'publishedAt': it.get('publishedAt') or '',
            'tags': tags,
            'score': s,
        })
    print(f'[info] aihot 拉到 {len(fetched)} 条 → 命中 {len(out)} 条', file=sys.stderr)
    return out


# ── 来源 2：arXiv（按关键词检索最近的论文）────────────────────────────────────
def _select_arxiv(entries: list[dict], days: int, now_dt: datetime | None = None) -> tuple[list[dict], bool]:
    """按 arxiv_days 截断；一条都没有时放宽到 ARXIV_WIDEN_DAYS 天取最多 ARXIV_WIDEN_MAX 条。

    返回 (保留条目, 是否放宽)。arXiv 的 submittedDate 按美东时间、且周末不更新，
    「近 3 天」在周一早上必然为空——旧实现因此长期恒 0 而不是偶发为空。
    """
    stamp = now_dt or now()
    entries_sorted = sorted(entries, key=lambda e: _published_at(e) or datetime.min.replace(tzinfo=timezone.utc),
                            reverse=True)

    def within(limit_days: int) -> list[dict]:
        cutoff = stamp - timedelta(days=limit_days)
        kept = []
        for entry in entries_sorted:
            when = _published_at(entry)
            if when is None or when >= cutoff:   # 时间解析不了的保守留下
                kept.append(entry)
        return kept

    kept = within(days)
    if kept:
        return kept, False
    widened = within(ARXIV_WIDEN_DAYS)[:ARXIV_WIDEN_MAX]
    if widened:
        print(f'[warn] arXiv 近 {days} 天 0 条，放宽到 {ARXIV_WIDEN_DAYS} 天取 {len(widened)} 条',
              file=sys.stderr)
    else:
        print(f'[warn] arXiv 近 {ARXIV_WIDEN_DAYS} 天也是 0 条（接口延迟或检索词无结果）',
              file=sys.stderr)
    return widened, True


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
    parsed = []
    for entry in root.findall('a:entry', ns):
        title = ' '.join((entry.findtext('a:title', '', ns) or '').split())
        summary = ' '.join((entry.findtext('a:summary', '', ns) or '').split())
        link = entry.findtext('a:id', '', ns) or ''
        published = entry.findtext('a:published', '', ns) or ''
        if not title:
            continue
        s, tags = score(f'{title} {summary}', cfg, title=title)
        if not s:
            continue
        parsed.append({
            'id': f'arxiv:{link.rsplit("/", 1)[-1]}',
            'title': title,
            'summary': clip_summary(summary),
            'source': 'arXiv',
            'url': link,
            'publishedAt': published,
            'tags': tags,
            'score': s,   # 论文的稀缺性交给 source_weights 的 paper 档，不再给相关性加常数
        })
    kept, widened = _select_arxiv(parsed, cfg['arxiv_days'])
    print(f'[info] arXiv 解析 {len(parsed)} 条 → 保留 {len(kept)} 条'
          f'（窗口 {ARXIV_WIDEN_DAYS if widened else cfg["arxiv_days"]} 天）', file=sys.stderr)
    return kept


# ── 来源 3：既有日报管线（只指过去，不重算行情）──────────────────────────────
def _market_roots() -> list[str]:
    """市场报告根目录：POCKET_MARKET_REPORTS（冒号分隔）优先，否则用默认四个。"""
    raw = os.environ.get('POCKET_MARKET_REPORTS', '').strip()
    if raw:
        return [p.strip() for p in raw.split(':') if p.strip()]
    return list(MARKET_REPORT_ROOTS)


def _glob_reports(roots: list[str]) -> tuple[list[str], list[str]]:
    """返回 (所有 .html 报告, 不存在的根目录)。目录缺失单独返回，调用方负责 warn。"""
    files: list[str] = []
    missing: list[str] = []
    for root in roots:
        if not os.path.isdir(root):
            missing.append(root)
            continue
        files.extend(glob.glob(os.path.join(root, '**', '*.html'), recursive=True))
    return sorted(set(files)), missing


def from_market(cfg: dict) -> list[dict]:
    """指向用户自己的每日市场报告，不在这里算任何行情数字。

    找不到目录 / 目录里没有报告 / 最新一份太旧，三种情况都要留 warn：
    这一源贡献 0 条可以，但「为什么是 0」不能只留在 stderr 之外没人看见。
    """
    roots = _market_roots()
    files, missing = _glob_reports(roots)
    if missing:
        label = '都不存在' if len(missing) == len(roots) else '部分不存在'
        print(f'[warn] 市场报告目录{label}: {" ".join(missing)}', file=sys.stderr)
    if not files:
        print(f'[warn] 市场报告 0 份（根目录: {" ".join(roots)}）', file=sys.stderr)
        return []
    latest = max(files, key=os.path.getmtime)
    age_h = (time.time() - os.path.getmtime(latest)) / 3600
    if age_h > MARKET_REPORT_MAX_AGE_H:
        print(f'[warn] 市场报告最新一份 {os.path.basename(latest)} 已 {age_h:.1f}h'
              f'（阈值 {MARKET_REPORT_MAX_AGE_H}h），本轮不推', file=sys.stderr)
        return []
    print(f'[info] 市场报告最新 {os.path.basename(latest)}（{age_h:.1f}h 前）', file=sys.stderr)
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


# ── 跨批次去重状态 ──────────────────────────────────────────────────────────
def _parse_stamp(value) -> datetime | None:
    try:
        when = datetime.fromisoformat(str(value))
    except (TypeError, ValueError):
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=TZ)
    return when


def _clean_hashes(raw) -> list[dict]:
    """把 state['hash'] 洗成 [{h: 64 位整数, t: ISO, id: str}]，坏条目直接丢。"""
    out = []
    for record in raw if isinstance(raw, list) else []:
        if not isinstance(record, dict):
            continue
        try:
            value = int(record.get('h'))
        except (TypeError, ValueError):
            continue
        if not 0 <= value < (1 << 64):
            continue
        if not isinstance(record.get('t'), str):
            continue
        out.append({'h': value, 't': record['t'], 'id': str(record.get('id') or '')})
    return out


def load_state() -> dict:
    """读 STATE_FILE；缺失/损坏一律按「空状态」继续，绝不让整条流水线停。

    返回 {id: 首次推送时间 ISO, 'hash': [{h, t, id}]}：id 用于「7 天内推过就不再推」，
    'hash' 是最近 SIMHASH_KEEP 条内容的 64 位 simhash，供跨批次识别「同事件换了 id」。
    任何一条读不懂就整份丢弃——宁可多推一次，也不要因为半个坏文件把「推过」记错。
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
    state = {k: v for k, v in data.items()
             if isinstance(k, str) and k != 'hash' and isinstance(v, str)}
    hashes = _clean_hashes(data.get('hash'))
    if hashes:
        state['hash'] = hashes
    return state


def prune_state(state: dict) -> dict:
    """丢掉超过 STATE_KEEP_DAYS 的条目与 simhash，避免状态文件无限增长，最多留 SIMHASH_KEEP 条。

    时间戳解析不了的条目保留：那说明文件被手改过，保守当作「刚推过」，
    免得因为一条坏数据把同一篇反复推出去。
    """
    cutoff = now() - timedelta(days=STATE_KEEP_DAYS)
    kept: dict = {}
    for key, stamp in state.items():
        if key == 'hash':
            continue
        when = _parse_stamp(stamp)
        if when is None or when >= cutoff:
            kept[key] = stamp
    hashes = [record for record in _clean_hashes(state.get('hash'))
              if (when := _parse_stamp(record.get('t'))) is None or when >= cutoff]
    hashes.sort(key=lambda r: str(r.get('t') or ''), reverse=True)
    if hashes:
        kept['hash'] = hashes[:SIMHASH_KEEP]
    return kept


def save_state(state: dict) -> None:
    os.makedirs(STATE_DIR, exist_ok=True)
    os.chmod(STATE_DIR, 0o700)
    tmp = STATE_FILE + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(state, f, ensure_ascii=False, indent=1, sort_keys=True)
    os.replace(tmp, STATE_FILE)
    os.chmod(STATE_FILE, 0o600)


# ── R2：跨源同事件去重（标题词集 / 中文 2-gram + simhash）────────────────────
# 停用词只放真正高频、无区分度的词；两边各一小表，宁少勿多——停用词表越大，
# 误合并的窗口越大（例如把 "agent" 当停用词会让一堆 agent 文章互相合并）。
EN_STOPWORDS = frozenset(
    'the a an of for and to in on with at by from is are was were be been it its '
    'this that these those as or but not no you your we our they their he she his her'.split())
ZH_STOP_CHARS = frozenset('的了与和在是等及之其而并或也就都还又')


def _normalize_title(text: str) -> str:
    """小写 → 横线/斜线当空格 → 去非 \\w\\s → 压缩空白。"""
    low = (text or '').lower()
    low = re.sub(r'[-/]+', ' ', low)
    low = re.sub(r'[^\w\s]+', ' ', low)
    return re.sub(r'\s+', ' ', low).strip()


def _has_cjk(text: str) -> bool:
    return bool(re.search(r'[\u4e00-\u9fff]', text or ''))


def en_tokens(text: str) -> set[str]:
    """英文词集：去停用词、纯数字、单字符，再去尾部 s（len>3 且不是 ss）。"""
    tokens = set()
    for raw in re.findall(r'[a-z][a-z0-9]*', _normalize_title(text)):
        if raw.isdigit() or len(raw) <= 1 or raw in EN_STOPWORDS:
            continue
        if len(raw) > 3 and raw.endswith('s') and not raw.endswith('ss'):
            raw = raw[:-1]
        tokens.add(raw)
    return tokens


def zh_grams(text: str) -> set[str]:
    """中文 2-gram：按连续 CJK 串切片，去掉纯停用字符组成的 gram。"""
    grams: set[str] = set()
    for run in re.findall(r'[\u4e00-\u9fff]+', _normalize_title(text)):
        if len(run) == 1:
            grams.add(run)
            continue
        for i in range(len(run) - 1):
            gram = run[i:i + 2]
            if gram[0] in ZH_STOP_CHARS and gram[1] in ZH_STOP_CHARS:
                continue
            grams.add(gram)
    return grams


def _title_tokens(title: str, source: str) -> tuple[set[str], bool]:
    """标题 → (词集/2-gram 集, 是否按中文走)。源名里出现的词会被减掉。"""
    zh = _has_cjk(title)
    own = zh_grams(title) if zh else en_tokens(title)
    # "TechCrunch - xxx" / "公众号：数字生命卡兹克 - xxx" 这类标题里带着源名，
    # 不减掉的话所有同源文章都会因为源名而误判成同一事件。
    own -= zh_grams(source) if zh else en_tokens(source)
    return own, zh


def _titles_match(a: dict, b: dict) -> bool:
    tokens_a, zh = _title_tokens(a.get('title') or '', a.get('source') or '')
    tokens_b, zh_b = _title_tokens(b.get('title') or '', b.get('source') or '')
    if zh != zh_b or not tokens_a or not tokens_b:
        return False                      # 中英标题不硬配：分词口径不同，误合并代价更高
    shared = len(tokens_a & tokens_b)
    if shared < DEDUP_MIN_SHARED:
        return False
    ratio = shared / min(len(tokens_a), len(tokens_b))
    return ratio >= (DEDUP_RATIO_ZH if zh else DEDUP_RATIO_EN)


def simhash(text: str) -> int:
    """64 位 simhash（trafilatura 思路：词 blake2b → 加权位投票）。

    只依赖标准库；空文本返回 0（调用方跳过 0，避免所有空摘要互相相似）。
    """
    if _has_cjk(text):
        tokens = zh_grams(text)
    else:
        tokens = en_tokens(text)
    if not tokens:
        return 0
    vector = [0] * 64
    for token in tokens:
        digest = hashlib.blake2b(token.encode('utf-8'), digest_size=8).digest()
        value = int.from_bytes(digest, 'big')
        for bit in range(64):
            vector[bit] += 1 if (value >> bit) & 1 else -1
    signature = 0
    for bit in range(64):
        if vector[bit] > 0:
            signature |= 1 << bit
    return signature


def simhash_similarity(a: int, b: int) -> float:
    """1 - 汉明距离/64。"""
    return 1.0 - ((a ^ b).bit_count() / 64.0)


def item_simhash(item: dict) -> int:
    """只对 title + summary[:200] 做：正文没进 items，够判断同事件。"""
    return simhash(f"{item.get('title') or ''} {str(item.get('summary') or '')[:200]}")


def _record_merge(kept_item: dict, merged: list[dict], via: str) -> dict:
    also = kept_item.setdefault('alsoIn', [])
    for other in merged:
        if other.get('id') and other['id'] not in also:
            also.append(other['id'])
    sources = {str(kept_item.get('source') or '')}
    sources.update(str(other.get('source') or '') for other in merged)
    sources.discard('')
    if len(sources) >= 2:
        # 两条锁可能接连合并同一组：旧的「N 个源都在报」要换成最新的 N，别留两行不同数字。
        why = [w for w in (kept_item.get('why') or []) if not w.endswith('个源都在报')]
        why.append(f'{len(sources)} 个源都在报')
        kept_item['why'] = why
    return {'keep': kept_item.get('id'), 'also': [o.get('id') for o in merged],
            'sources': sorted(sources), 'n': len(sources), 'via': via}


def dedup_titles(items: list[dict]) -> tuple[list[dict], list[dict]]:
    """跨源同事件去重，返回 (保留条目, 合并组清单)；保留条目的 alsoIn/why 被原地写入。

    两把锁：
    1. 标题词集（英文）/ 2-gram（中文）：交集 ≥ 3 且比例 ≥ 0.6 / 0.45；
    2. simhash 第二把锁：title + summary[:200] 的 64 位签名相似度 ≥ 0.92，
       兜住「同一事件换了说法」的标题词集对不上的情况（同语言内）。
    保留 rank 最高的一条，其余 id 进 alsoIn，并给 kept.why 追加「N 个源都在报」。
    合并后条目变少不会放宽 pick_fresh 的配额——那是别的批次该做的事。
    """
    ordered = sorted(items, key=_sort_key)
    alive = list(ordered)
    groups: list[dict] = []

    def absorb(base: dict, others: list[dict], via: str) -> None:
        groups.append(_record_merge(base, others, via))
        for other in others:
            alive.remove(other)

    index = 0
    while index < len(alive):
        base = alive[index]
        matches = [other for other in alive[index + 1:] if _titles_match(base, other)]
        if matches:
            absorb(base, matches, 'words')
        index += 1

    index = 0
    while index < len(alive):
        base = alive[index]
        base_hash = item_simhash(base)
        matches = []
        for other in alive[index + 1:]:
            other_hash = item_simhash(other)
            if base_hash and other_hash and simhash_similarity(base_hash, other_hash) >= SIMHASH_THRESHOLD \
                    and _has_cjk(base.get('title') or '') == _has_cjk(other.get('title') or ''):
                matches.append(other)
        if matches:
            absorb(base, matches, 'simhash')
        index += 1
    return alive, groups


def cross_batch_hashes(candidates: list[dict], state: dict) -> tuple[list[dict], list[dict]]:
    """用 state 里的 simhash 剔掉「7 天内推过的同一事件（换了新 id）」。

    同一 id 不在比较范围：那由 pick_fresh 按「推过」处理，再报一次只会刷屏。
    返回 (留下的候选, 命中记录)。命中只丢候选、不并进 alsoIn——被保留的那条在
    历史批次里，App 端拿不到它的字段，硬塞 id 只会指向不存在的条目。
    """
    records = _clean_hashes(state.get('hash'))
    if not records:
        return candidates, []
    kept, hits = [], []
    for item in candidates:
        if item.get('id') in state:
            kept.append(item)          # 老 id：交给 pick_fresh，按「推过」正常剔除
            continue
        value = item_simhash(item)
        match = None
        if value:
            for record in records:
                if simhash_similarity(value, int(record['h'])) >= SIMHASH_THRESHOLD:
                    match = record
                    break
        if match:
            hits.append({'id': item.get('id'), 'title': item.get('title'),
                         'same_as': match.get('id') or '推过的同事件'})
        else:
            kept.append(item)
    return kept, hits


def add_hashes(state: dict, items: list[dict], stamp: str) -> None:
    """把本轮条目的 simhash 并进 state['hash']（同值覆盖、最多 SIMHASH_KEEP 条）。"""
    records = {int(r['h']): {'h': int(r['h']), 't': str(r.get('t') or ''), 'id': str(r.get('id') or '')}
               for r in _clean_hashes(state.get('hash'))}
    for item in items:
        value = item_simhash(item)
        if value:
            records[value] = {'h': value, 't': stamp, 'id': str(item.get('id') or '')}
    ordered = sorted(records.values(), key=lambda r: str(r.get('t') or ''), reverse=True)
    if ordered:
        state['hash'] = ordered[:SIMHASH_KEEP]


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


def pick_fresh(unique: list[dict], state: dict, cfg: dict) -> list[dict]:
    """剔掉 state 里 STATE_KEEP_DAYS 天内推过的，再按源配比 + 总条数截断。

    先剔后截：反过来的话老条目会一直占满名额，新内容永远挤不进来（等于停更）。
    同事件合并让条目变少时也不放宽这里的配额：配额是按「每轮最多几条」定的，
    不该因为某一轮撞车多就让别的源顶上来。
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


INGESTORS = (('AI HOT', from_aihot), ('arXiv', from_arxiv), ('市场报告', from_market))


def collect_items(cfg: dict, ingestors=None) -> tuple[list[dict], list[dict]]:
    """跑每个抓取函数，返回 (候选条目, sources 统计)。

    单个源抛异常只 warn 不整体失败；ok 表示「这一源这轮有没有可用内容」，
    有异常或 0 条都是 False，条数看 count——静默失效正是「ok 一直是 true、
    count 一直是 0」看不出来的那种，所以这里不让 0 条显示成健康。
    """
    items: list[dict] = []
    stats: list[dict] = []
    for name, fn in (ingestors or INGESTORS):
        try:
            got = fn(cfg) or []
        except Exception as exc:                       # 单源出错不影响整体
            print(f'[warn] {name} 抓取失败: {exc}', file=sys.stderr)
            stats.append({'name': name, 'ok': False, 'count': 0})
            continue
        items.extend(got)
        stats.append({'name': name, 'ok': bool(got), 'count': len(got)})
    return items, stats


def _dist_line(label: str, values: list[float]) -> str:
    if not values:
        return f'{label}: 无'
    ordered = sorted(values)
    return (f'{label}: n={len(ordered)} min={ordered[0]:.2f} '
            f'median={statistics.median(ordered):.2f} max={ordered[-1]:.2f}')


def _print_sources(sources: list[dict]) -> None:
    parts = [f"{s['name']}={'ok' if s['ok'] else 'fail'}({s['count']})" for s in sources]
    print(f"[info] sources: {' '.join(parts) or '无'}")


def _print_preview(items: list[dict]) -> None:
    """干跑用：把排序结果打成一张人看的表（不写任何文件）。"""
    print(' # | 相关性 | 源权重 | 新鲜 | rank  | 分区 | 来源 | why | 标题')
    print('---+--------+--------+------+-------+------+------+-----+-----')
    for idx, it in enumerate(items, 1):
        weight = it.get('sourceWeight')
        weight = 1.0 if weight is None else float(weight)
        why = '；'.join(it.get('why') or []) or '-'
        print(f"{idx:>2} | {int(it.get('score') or 0):>6} | "
              f"{weight:>6.2f} | {float(it.get('freshness') or 0.0):>4.2f} | "
              f"{float(it.get('rank') or 0.0):>5.2f} | {it.get('section') or '-':>4} | "
              f"{it.get('source') or '-'} | {why} | {str(it.get('title') or '')[:60]}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='生成兴趣摘要 digest.json')
    parser.add_argument('--dry-run', action='store_true',
                        help='只抓取、打分、打印排序；不写 digest.json / history / state')
    args = parser.parse_args(argv)

    cfg = load_config()
    items, sources = collect_items(cfg)

    # 相关性在抓取时算好；源权重、新鲜度在这里统一补上，排序分 = 相关性 × 源权重 + 新鲜度。
    rank_items(items, cfg)
    age = age_stats(items)
    if age.get('n'):
        print(f"[info] 候选 age 分布（小时，n={age['n']}）: "
              f"min={age['min']} median={age['median']} max={age['max']}", file=sys.stderr)
    else:
        print('[warn] 候选没有可解析的 publishedAt，age 分布无法计算', file=sys.stderr)
    print('[info] ' + _dist_line('候选新鲜度', [float(it.get('freshness') or 0) for it in items]),
          file=sys.stderr)

    for item in items:
        item['why'] = build_why(item, cfg)
        item['section'] = section_for(item, cfg)

    seen, unique = set(), []
    for it in sorted(items, key=_sort_key):
        if it['id'] in seen:
            continue
        seen.add(it['id'])
        unique.append(it)

    # R2：先按标题词集/2-gram、再按 simhash 把同一事件的多条合并成一条。
    unique, groups = dedup_titles(unique)
    for group in groups:
        print(f"[dedup] via={group['via']} keep={group['keep']} "
              f"alsoIn={len(group['also'])} merged={group['also']} "
              f"sources={len(group['sources'])}", file=sys.stderr)

    # 跨批次去重：7 天内推过的 id 直接剔掉；同事件换了新 id 的用 simhash 兜住。
    # 剔完再按源配比和条数截断，否则老条目会一直占满名额，新内容永远挤不进来。
    merged_count = len(unique)
    merged_total = merged_count + sum(len(g['also']) for g in groups)
    state = prune_state(load_state())
    unique, cross_hits = cross_batch_hashes(unique, state)
    for hit in cross_hits:
        print(f"[info] 跨批次同事件跳过 {hit['id']}（simhash ≥ {SIMHASH_THRESHOLD}，"
              f"已在 {hit['same_as']} 推过）", file=sys.stderr)
    picked = pick_fresh(unique, state, cfg)

    if args.dry_run:
        _print_sources(sources)
        print(f'[dry-run] 候选 {len(items)} 条 → id 去重后 {merged_total} 条'
              f' → 同事件合并后 {merged_count} 条（跨批次再剔 {len(cross_hits)} 条）'
              f' → 按已推送/源配额/上限筛后 {len(picked)} 条；'
              f'未写 digest.json / history / state')
        print('[info] ' + _dist_line('入选新鲜度', [float(it.get('freshness') or 0) for it in picked]))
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
                'sources': sources,
                'topics': [t['label'] for t in cfg['topics']],
            })
        save_state(state)                 # 没新条目也要落一次：把过期条目清掉
        return 0

    payload = {
        'schema': 1,
        'generatedAt': now().isoformat(),
        'items': picked,
        'sources': sources,
        'topics': [t['label'] for t in cfg['topics']],
    }
    _write_atomic(target, payload)
    index_path = write_history(os.path.dirname(target), payload)
    stamped = payload['generatedAt']
    for it in picked:
        state[it['id']] = stamped
    add_hashes(state, picked, stamped)
    save_state(state)
    print(f'{len(picked)} 条 → {target}')
    _print_sources(sources)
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
