#!/usr/bin/env python3
"""兴趣摘要生成器：按用户画像挑内容，写一份 App 能拉的 digest.json。

跑法（cron，每小时；按内容决定发不发）：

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
- 同一篇内容 STATE_KEEP_DAYS（15 天）内只推一次；本轮没有新东西就什么都不写。
- 零第三方 SDK：只用标准库 + 公开匿名接口。

排序（2026-11-30 第四批 / R3 起）：
    relevance = Σ 方向权重 × [Σ 位置分×IDF] × min(命中数, 3)/命中数；再扣负向词，下限 0
                位置分：标题 2、正文 1（见 _topic_weighted_hits）
    rank      = w_rel×rel/max_rel + w_src×sw/max_sw + w_fresh×fresh/max_fresh
                三项各自除以本批最大值归一到 0..1（分母为 0 记 0），有权重来自
                interests.json 的 rank_weights（默认 0.55 / 0.20 / 0.25）
items[].score 是最终相关性（保留 1 位小数，便于人工核对）；rankParts 是三项的
归一化值，rank / sourceWeight / freshness 只用于排查。

本文件 2026-11-30 第二批改动（第一批 R1+R5+R2）：
  R1  三个静默失效：arXiv 截断线放宽 + 14 天兜底；市场报告路径可配且缺失必 warn；
      新鲜度改为「批内相对」（最新 3 分、最旧 0 分），arXiv 仍用按天绝对曲线。
  R5  items[].why / section；summary 按句末截断；顶层 sources 统计每个抓取函数。
  R2  跨源同事件去重：标题词集 / 中文 2-gram + 64 位 simhash 第二把锁，
      合并进 alsoIn，最近 500 条 hash 存 state 供跨批次比对。

本文件 2026-11-30 第三批改动（R4：配额与多样性）：
  R4.1 配额配置化：interests.json 的 quotas（新闻/论文/总数/单源/单主题/保留位/
       arXiv 相关性折扣/去重比例阈值）覆盖内置默认，坏值逐项回退，配置坏了不崩。
  R4.2 单源上限：同一 source 最多 per_source_max 条；命中 source_kind_prefixes 的
       （X：/公众号：）按前缀当同一个频道计数——实测「8 条里 5 条来自 X」是 5 个
       不同账号，按精确 source 计数永远不触发。arXiv 走自己的论文配额，不再受
       单源上限约束（否则 arxiv:4 永远用不满）。
  R4.3 单主题上限：按 tags[0]（配置里靠前的方向）计数，最多 per_topic_max 条。
  R4.4 保留位：reserved 指定的 section/源至少 N 条；第一轮没选进就挤掉排名最低的
       非保留位条目补上，候选 0 条时只记一行日志（市场报告目录不在时就是这种）。
  R4.5 arXiv 相关性折扣：rank 里的相关性乘 arxiv_relevance_discount（items[].score
       仍是原始相关性，schema 只增不改）。论文摘要关键词密度高，0.85 足以让新闻
       和论文交错进前几名。
  R4.6 两轮填充：第一轮严格执行所有上限；条数不够 max_items 时第二轮放开
       per_source_max / per_topic_max 补位（论文配额不放开，新闻可以吸收论文没占满
       的空位），日志打印两轮各选了多少。
  R4.7 去重阈值分档：严档（英文 / 论文↔论文 / 跨账号社交↔社交）与宽档（中文里
       同源或跨源的非社交组合）分开，取代原来按语言的 0.6 / 0.45 两档。

本文件 2026-11-30 第四批改动（R3：归一化排序 + 负向词 + IDF）：
  R3.1 归一化加权：相关性 / 源权重 / 新鲜度各自除以本批最大值（0..1），再按
       interests.json 的 rank_weights 求和，取代「相关性 × 源权重 + 新鲜度」。
       旧公式三个量纲不可比（相关性 2–14、新鲜度 0–3、源权重 0.8–1.4），official
       的 1.4 实际在替用户决定排序；归一化后每个维度最多贡献自己的权重。
       arXiv 相关性折扣改乘在归一后的相关性项上，所以归一化不会把折扣抵消掉。
  R3.2 负向词：全局 negative_keywords + 命中 topic 的 negative_keywords，每命中
       一个词扣 negative_penalty（默认 2.5，可配；2026-12-01 从 0.15 上调，见
       DEFAULT_NEGATIVE_PENALTY 的注释），最终相关性下限 0；扣到 0 的条目等同
       「不相关」，在排序前剔除。市场报告（自家管线指向器）不参与重算。
  R3.3 IDF：关键词权重乘 log(N/df)。语料 = 最近 30 批 history 标题 + 本批候选
       标题；样本 < 20 条标题时退回 1.0（噪声大）。只对配置里人工写的英文词与
       中文整词算；从标题机器切出来的中文 2-gram 不参与。
  R3.4 诊断：items[].rankParts = {relevance, source, freshness}（归一后的 0..1），
       与 rank / sourceWeight / freshness / score 并列；schema 只增不改。

本文件 2026-11-30 第五批改动（AI 中文摘要，替代「原文摘要 + 阅读器翻译」）：
  S1 items[].aiSummary = {tldr, points, why, lang, model, at}，只增不改；缺失时
     App 回退到 title/summary。摘要在「选出最终 N 条之后、写 digest.json 之前」
     生成，串行、带单次超时与整批预算。
  S2 摘要由本文件调用主机 pocketLlm 通用桥生成（提示词、JSON 解析与字数预算
     都在本文件，summary-v3：tldr ≤ 500 字、3-5 条要点、保留数字与专名）。
  S3 本地缓存 ~/.cache/pocket-digest/summary.json，键 sha256(title + summary 原文 +
     prompt_version)，7 天过期；命中不重复调用模型。
  S4 失败隔离：单条失败只缺该条 aiSummary，日志 warn 带 id；整批照常发布。
  S5 --dry-run 不调用模型，只打印「将生成 n 条摘要，dry-run 跳过」。
  S6 interests.json 的 summary 块可整块关闭（enabled=false）、可换 prompt_version
     （等于让缓存全量失效）、可限 max_items、可指定 model。

本文件 2026-12-01 第六批改动（AI 全文提炼 + 延伸阅读）：
  D1 items[].aiDetail = {sections:[{h,p}], chars, basis}，只增不改；缺失时 App
     回退到 aiSummary。sections 3-6 段、h ≤ 8 字、p 120-300 字、总字数 700-1500，
     h/p 一律纯文本（去 Markdown/emoji）；不合格整条不写（不写半成品、不凑字数）。
  D2 basis 由本文件按「有没有抓到原文」决定，不信模型自报：抓到 = fullText，
     抓不到 = summary（summary-v2 的提示词要求只基于 280 字摘要写 3 段）。
  D3 原文抓取只用标准库（urllib + html.parser）：6 秒超时、20000 字上限、正常 UA、
     http 升级 https；去 script/style/nav/header/footer/aside，按块聚合成纯文本；
     失败静默 None，不抛、不拖垮整批。
  D4 summary-v2 一次调用同时产出摘要与 detail（插件侧解析失败重试一次）；缓存键
     追加正文 sha256，正文没变就命中、变了就重新提炼。
  D5 items[].related = [{title,url,source,publishedAt,reason}]（0-3 条）。候选只来自
     本批 + 最近 30 批 history + 当日 arXiv；同 id 排除、档位 ≥ 原文、实体按 D5.1-D5.4
     的规则命中；排序 = 具体实体数↓命中实体数↓档位↑时间↓；凑不够就省略该字段，
     不调外部搜索。
  D6 日志：[detail] 抓取 ok/fail n/m · 生成 n · 缓存 m · 失败 k · 耗时 x s；
     [related] 写入 n 条 / 关联 n / 候选 m 条。单条 detail 失败只影响该条。
  D7 interests.json 新增 detail 块（enabled/max_chars/fetch_timeout/sections_min/
     sections_max/related_max），整块 enabled=false 即退回 v1 行为。

本文件 2026-12-01 第七批改动（D5 收紧：延伸阅读只认具体实体）：
  D5.1 实体只认四类：带版本号的模型/产品名（Gemini 4、Claude Opus 4.5、qwen4-max）、
       数据集/基准/命名问题（SWE-bench、MMLU、Hadwiger）、人名（Amodei、黄仁勋）、
       公司/机构（Google、Anthropic、蚂蚁）。research/blog/ai/model/agent/update/
       release 这类泛词和裸模型族名（Gemini、Claude）都不是实体。
  D5.2 命中门槛：共享 ≥1 个具体实体（带版本模型名/数据集/人名），或共享 ≥2 个实体；
       只共享一个公司名不算。同族但版本完全不相交（Gemini 4 vs Gemini 3.8）时，
       裸族名也不算命中——线上那条「Gemini 4 解 Hadwiger」的 OEMpocalypse 就是这么掉的。
  D5.3 reason 由命中的实体生成：同为 Gemini 4 的报道 / 同一数据集 Hadwiger /
       同一作者 Amodei 的另一篇；不再写「都提到 x、y」。
  D5.4 宁缺毋滥：合格候选不够就少写甚至不写 related（0-3 条），不拿泛词凑数。
"""
from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import email.utils
import glob
import gzip
import hashlib
import html
import json
import math
import os
import random
import re
import statistics
import string
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import xml.etree.ElementTree as ET
from collections import Counter
from datetime import datetime, timedelta, timezone
from html.parser import HTMLParser
from typing import NamedTuple

HOME = os.path.expanduser('~')
PUBLISH_ROOT = os.environ.get('POCKET_PUBLISH_ROOT', '/srv/hermes/pocket')
CONFIG = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'interests.json')
UA = 'dsh-pocket-digest/1.0 (+https://github.com/frankfurtlin/dsh-fusion)'
TZ = timezone(timedelta(hours=8))

# 跨批次去重状态：{id: 首次推送时间 ISO}。放在缓存目录，不进公网可读的 PUBLISH_ROOT。
STATE_DIR = os.environ.get('POCKET_STATE_DIR', os.path.join(HOME, '.cache', 'pocket-digest'))
STATE_FILE = os.path.join(STATE_DIR, 'state.json')
STATE_KEEP_DAYS = 15         # 同一个 id 15 天内算「推过了」；用户：15 天内不重复

# AI 中文摘要（2026-12-02 第七批）：模型调用走主机 pocketLlm 通用桥；提示词、
# JSON 解析、缓存与校验都在本文件，写进 items[].aiSummary / items[].aiDetail。
# 缓存与 state.json 同目录，键 = sha256(title + summary原文 + prompt_version)。
SUMMARY_CACHE_FILE = os.path.join(STATE_DIR, 'summary.json')
SUMMARY_TTL_DAYS = 7
SUMMARY_CACHE_MAX = 500      # 缓存条数上限，超了丢最旧的
SUMMARY_TIMEOUT = 130        # 单次 HTTP 请求上限（秒）：桥的整次预算 120s
SUMMARY_BUDGET = 1800        # 整批摘要的时间预算（秒）：思考型模型单条约 45-90s，
                             # 12 条要十几分钟；cron 每小时一次，带 flock 不会重叠。
# 输出上限必须把「思考」算进去：deepseek-v4.1-flash 是思考型模型，4096 会被
# reasoning 吃光（`pocket-llm/truncated`，2026-12-10 回填时实测）。摘要 + 全文提炼
# 本身约 1500-2000 token，留足思考余量给 12000；桥的请求上限是 128000。
SUMMARY_MAX_OUTPUT_TOKENS = 12000
# 单条 prompt 的上限：主机桥（dsh-pocket-llm）默认 maxChars=20000，超过就是
# `pocket-llm/too-long`，整条摘要白跑（2026-12-04～10 有一半失败是这个）。
# 留 2000 字余量给重试时的修复指令。
SUMMARY_INPUT_MAX = 18000
# summary-v3 的口径（2026-12-02；2026-12-10 起加中文强制，版本号 summary-v3-zh）：
# 提示词、JSON 解析、字数预算都在本文件，
# 主机侧只负责凭据与路由；改这些数字不再需要重启 DSH。
SUMMARY_TLDR_MAX = 500       # tldr 字数上限（提示词与解析同一口径）
SUMMARY_POINT_MIN = 20       # 每条要点字数下限
SUMMARY_POINT_MAX = 60       # 每条要点字数上限（提示词）
SUMMARY_POINTS_MIN = 3
SUMMARY_POINTS_MAX = 5
SUMMARY_POINT_LIMIT = 66     # 解析容忍度：60 的基础上留 10% 余量
SUMMARY_DEFAULTS = {
    'enabled': True,
    'prompt_version': 'summary-v3-zh',   # 2026-12-10 起强制中文；换版本号让旧缓存失效
    'max_items': 12,
    'model': 'deepseek-v4.1-flash',    # 与 profile 里 pocket-llm 行的 model 保持一致（漂移时告警）
}
# 全文提炼与延伸阅读（detail-v1，2026-12-01 第六批）：summary-v2 一次调用同时产出
# 摘要（aiSummary）与分段全文提炼（aiDetail）；原文抓取只用标准库，失败静默降级成
# basis=summary（只基于 280 字摘要写 3 段），延伸阅读只在本地候选里挑，不调外部搜索。
DETAIL_DEFAULTS = {
    'enabled': True,
    'max_chars': 20000,      # 抓回原文的字数上限
    'fetch_timeout': 6,      # 单次抓取的 socket 超时（秒）
    'sections_min': 3,       # aiDetail.sections 条数下限
    'sections_max': 6,       # 上限
    'related_max': 3,        # 延伸阅读条数上限（0 = 不写 related）
}
DETAIL_HEADING_MAX = 8       # 每段小标题字数上限
DETAIL_SECTION_MIN = 120     # 每段正文字数下限
DETAIL_SECTION_MAX = 300     # 每段正文字数上限
DETAIL_TOTAL_MIN = 700       # detail 总字数下限
DETAIL_TOTAL_MAX = 1500      # detail 总字数上限
DETAIL_SUMMARY_SECTION_MIN = 80   # 只有摘要（没有正文）时每段字数下限
DETAIL_SUMMARY_TOTAL_MIN = 240     # 只有摘要时 detail 总字数下限（信息少也要能出中文提炼）
DETAIL_MIN_BODY = 200        # 抓回纯文本少于这个字数算抓取失败（反爬壳页）
DETAIL_RELATED_BATCHES = 30  # 延伸阅读候选：最近 30 批 history
DETAIL_TIER = {'official': 3, 'paper': 3, 'media': 2, 'social': 1}
DSH_BASE_URL = os.environ.get('POCKET_DSH_URL', 'http://127.0.0.1:3080')
DSH_UNIT = os.environ.get('POCKET_DSH_UNIT', 'deepseek-harness.service')

HISTORY_DIR = 'history'
# 2026-12-10：历史不再按天删。用户要求「保留所有推送」——App 的消息页直接往下滑
# 就是全部历史，翻得到就说明服务端还在。HISTORY_MAX_BATCHES 只是防呆上限
# （每小时最多一批，20000 批 ≈ 2 年多），正常情况下永远碰不到。
HISTORY_MAX_BATCHES = 20000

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

# R2 跨源去重阈值。交集下限对两种语言都适用；比例阈值改成两档（见 dedup_threshold）：
#   严档：英文标题（实词集只有 7–12 个）/ 论文↔论文 / 跨账号的社交↔社交；
#   宽档：中文里同源或跨源的非社交组合（中文 2-gram 集合通常 15–30 个，0.32 已是 5 个
#         以上具体 gram）。取值依据见 interests.json 里的 _note_dedup 与校准报告。
DEDUP_MIN_SHARED = 3
SIMHASH_THRESHOLD = 0.92
SIMHASH_KEEP = 500

SUMMARY_LIMIT = 280
_SENTENCE_END = '。！？.!?'

# R4 配额默认值。interests.json 的 quotas 逐项覆盖；0 表示该上限不生效（不限）。
DEFAULT_QUOTAS = {
    'news': 10,                       # 非论文条目上限（第一轮；2026-12-12 扩容给新源）
    'arxiv': 2,                       # 论文条目上限（第一轮；用户反馈 arXiv 权重太大）
    'max_items': 12,                  # 总条数，两轮都受它约束
    'per_source_max': 2,              # 同一 source / 同一前缀频道最多几条
    'per_topic_max': 4,               # 同一主题（tags[0]）最多几条
    'reserved': {'每日市场报告': 1, 'GitHub Trending': 2, 'Product Hunt': 1},
    'arxiv_relevance_discount': 0.7,   # rank 里的相关性乘数（只对 arXiv）
    'hard_source_max': {'GitHub Trending': 4, 'Product Hunt': 3},  # 第二轮也生效的单源硬上限
    'dedup_ratio_social': 0.65,       # 严档比例阈值
    'dedup_ratio_other': 0.32,        # 宽档比例阈值
}

# R3 排序权重默认值：三项各自除以本批最大值归一到 0..1 后加权求和。
# 旧公式「相关性 × 源权重 + 新鲜度」把三个量纲直接相加（相关性 2–14、新鲜度 0–3、
# 源权重 0.8–1.4），官方源的 1.4 会盖过相关性差距；归一化后每个维度最多贡献自己的
# 权重，official 不再单独决定排序。interests.json 的 rank_weights 逐项覆盖。
DEFAULT_RANK_WEIGHTS = {'relevance': 0.55, 'source': 0.20, 'freshness': 0.25}
# R3.2 负向词默认扣分：2026-12-01 从 0.15 调到 2.5。IDF 把相关性抬到 5–61 之后，
# 0.15 只等于典型条目的 0.5%（等于没扣）；2.5 对典型条目是 -10%~-30%，单次命中就
# 明显影响名次，但仍然只是减分、不是一刀切（扣到 0 需要相关性 < 2.5）。
# interests.json 的 negative_penalty 覆盖这里；配置读不了时才落到这个值，所以两边同步。
DEFAULT_NEGATIVE_PENALTY = 2.5
# IDF 语料：最近多少个 history 批次、样本少于多少条标题时退回 1.0（避免噪声）。
IDF_MAX_BATCHES = 30
IDF_MIN_SAMPLES = 20

# 兴趣权重：来自画像（DSH 插件与前端 / agent 基建 / A 股资源板块 / AI 工程）
DEFAULT_INTERESTS = {
    'topics': [
        {'id': 'dsh', 'label': 'DSH / agent 基建', 'weight': 3,
         'keywords': ['dsh', 'deepseek harness', 'cordis', 'agent', 'mcp', 'tool use', 'coding agent']},
        {'id': 'ai-eng', 'label': 'AI 工程', 'weight': 2,
         'keywords': ['llm', 'model', 'openai', 'anthropic', 'gemini', 'claude', 'gpt', 'release',
                      'inference', 'server', '本地', '模型'],
         'negative_keywords': ['融资', 'funding', '招聘', 'hiring', 'webinar']},
        {'id': 'frontend', 'label': '前端体验', 'weight': 2,
         'keywords': ['ui', 'frontend', 'flutter', 'react', 'design', 'design system', 'css']},
        {'id': 'market', 'label': 'A 股与资源品', 'weight': 2,
         'keywords': ['a股', '上证', '有色', '黄金', '稀土', '铜', '铝', '锂', '行情', '财报', '央行']},
        {'id': 'oss', 'label': '开源与工具', 'weight': 1,
         'keywords': ['open source', 'github', 'cli', 'tool', 'self-host', 'homelab', '开源']},
    ],
    'max_items': 12,
    'ai_window_hours': 30,
    'arxiv_days': 7,
    # R3：排序权重、负向词与扣分。interests.json 覆盖；坏值逐项回退这里的默认。
    'rank_weights': dict(DEFAULT_RANK_WEIGHTS),
    'negative_keywords': [],
    'negative_penalty': DEFAULT_NEGATIVE_PENALTY,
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


# ── 订阅源覆盖（2026-12-15）────────────────────────────────────────────────────
# App 的「订阅源」页通过 /pocket/<secret>/sources 读写这个文件：disabled 里的
# 内置源不抓，feeds 是用户自定义 RSS/Atom（追加到 interests.json 的 feeds 后面）。
# 没有这个文件时行为和原来完全一样。
SOURCE_OVERRIDE_FILE = 'sources.json'
BUILTIN_INGESTORS = ('AI HOT', 'GitHub Trending', 'Product Hunt', 'Hacker News',
                     '知乎日报', 'arXiv', '市场报告')


def load_source_overrides() -> dict:
    secret = _secret_path()
    if not secret:
        return {}
    path = os.path.join(PUBLISH_ROOT, secret, SOURCE_OVERRIDE_FILE)
    try:
        with open(path, encoding='utf-8') as handle:
            data = json.load(handle)
    except (OSError, json.JSONDecodeError):
        return {}
    return data if isinstance(data, dict) else {}


def apply_source_overrides(cfg: dict, overrides: dict) -> dict:
    disabled = {str(x) for x in (overrides.get('disabled') or []) if isinstance(x, str)}
    cfg['disabled_builtins'] = [name for name in BUILTIN_INGESTORS if name in disabled]
    feeds = [f for f in (cfg.get('feeds') or [])
             if isinstance(f, dict) and str(f.get('name') or '') not in disabled]
    seen = {str(f.get('name') or '') for f in feeds}
    for feed in overrides.get('feeds') or []:
        if not isinstance(feed, dict):
            continue
        name = str(feed.get('name') or '').strip()
        url = str(feed.get('url') or '').strip()
        if not name or not url.startswith(('http://', 'https://')) or name in seen or name in disabled:
            continue
        feeds.append({
            'name': name,
            'url': url,
            'base': _as_int(feed.get('base'), 5, 0),
            'topic': str(feed.get('topic') or '').strip(),
            'max': _as_int(feed.get('max'), 20, 1),
        })
        seen.add(name)
    cfg['feeds'] = feeds
    kinds = dict(cfg.get('source_kinds') or {})
    for feed in feeds:
        kinds.setdefault(str(feed.get('name') or ''), 'media')
    cfg['source_kinds'] = kinds
    quotas_raw = cfg.setdefault('quotas', {})
    reserved = quotas_raw.get('reserved')
    if isinstance(reserved, dict):
        cleaned = {}
        for key, need in reserved.items():
            if key in disabled:
                continue
            if key == '每日市场报告' and '市场报告' in disabled:
                continue
            cleaned[key] = need
        quotas_raw['reserved'] = cleaned
    cfg['disabled_sources'] = sorted(disabled)
    return cfg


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


def _as_int(value, fallback: int, minimum: int = 0) -> int:
    """配置里的整数：解析不了或越界就用 fallback（bool 不算数字，别让 true 变成 1）。"""
    if isinstance(value, bool) or value is None:
        return fallback
    try:
        number = int(value)
    except (TypeError, ValueError):
        try:
            number = int(float(value))
        except (TypeError, ValueError):
            return fallback
    return number if number >= minimum else fallback


def _as_unit(value, fallback: float) -> float:
    """配置里的 (0, 1] 小数（折扣、比例阈值）；越界或解析不了用 fallback。"""
    try:
        number = float(value)
    except (TypeError, ValueError):
        return fallback
    return number if 0.0 < number <= 1.0 else fallback


_QUOTA_WARNED: set[str] = set()


def _warn_once(message: str) -> None:
    """同一条配置警告每次运行只打一次：去重要对几千对标题，逐对重复刷屏没有意义。"""
    if message in _QUOTA_WARNED:
        return
    _QUOTA_WARNED.add(message)
    print(f'[warn] {message}', file=sys.stderr)


def quotas(cfg: dict | None = None) -> dict:
    """读配额：cfg['quotas'] 逐项覆盖 DEFAULT_QUOTAS，坏值只丢那一项。

    配置坏了不能崩，也不能整份作废——把「用户改了 news 但把 per_source_max 写成
    字符串」这种半坏配置整体丢掉，等于用户以为改了、实际没生效。所以逐项校验：
    能读的读、读不了的用默认并保持其他项生效。
    """
    cfg = cfg or {}
    raw = cfg.get('quotas')
    if not isinstance(raw, dict):
        raw = {}
    out = {key: (dict(value) if isinstance(value, dict) else value)
           for key, value in DEFAULT_QUOTAS.items()}
    for key in ('news', 'arxiv'):
        if key in raw:
            out[key] = _as_int(raw[key], DEFAULT_QUOTAS[key], 0)
    # 旧的顶层 max_items 只作为兼容回退；quotas.max_items 才是准的。
    fallback_max = _as_int(cfg.get('max_items'), DEFAULT_QUOTAS['max_items'], 1)
    out['max_items'] = (_as_int(raw['max_items'], fallback_max, 1)
                        if 'max_items' in raw else fallback_max)
    for key in ('per_source_max', 'per_topic_max'):
        if key in raw:
            out[key] = _as_int(raw[key], DEFAULT_QUOTAS[key], 0)
    if 'arxiv_relevance_discount' in raw:
        out['arxiv_relevance_discount'] = _as_unit(raw['arxiv_relevance_discount'],
                                                   DEFAULT_QUOTAS['arxiv_relevance_discount'])
    for key in ('dedup_ratio_social', 'dedup_ratio_other'):
        if key in raw:
            out[key] = _as_unit(raw[key], DEFAULT_QUOTAS[key])
    reserved = raw.get('reserved')
    if isinstance(reserved, dict):
        cleaned = {}
        for key, value in reserved.items():
            if not isinstance(key, str) or not key.strip() or key.startswith('_'):
                continue
            need = _as_int(value, 0, 0)
            if need > 0:
                cleaned[key.strip()] = need
        out['reserved'] = cleaned
    elif reserved is not None:
        _warn_once(f'quotas.reserved 类型不对（{type(reserved).__name__}），用默认')
    hard = raw.get('hard_source_max')
    if isinstance(hard, dict):
        cleaned = {}
        for key, value in hard.items():
            if not isinstance(key, str) or not key.strip() or key.startswith('_'):
                continue
            cap = _as_int(value, 0, 0)
            if cap > 0:
                cleaned[key.strip()] = cap
        out['hard_source_max'] = cleaned
    elif hard is not None:
        _warn_once(f'quotas.hard_source_max 类型不对（{type(hard).__name__}），用空表')
    return out


def _as_weight(value, fallback: float) -> float:
    """rank_weights 里的非负权重：bool / 负数 / NaN / inf / 解析不了都回退。"""
    if isinstance(value, bool):
        return fallback
    try:
        number = float(value)
    except (TypeError, ValueError):
        return fallback
    return number if math.isfinite(number) and number >= 0.0 else fallback


def rank_weights(cfg: dict | None = None) -> dict:
    """读排序权重：cfg['rank_weights'] 逐项覆盖 DEFAULT_RANK_WEIGHTS。

    坏值只丢那一项（写坏了 relevance 不该把 source/freshness 也一起作废）；
    三项全 0 等于把排序关了，按「配置坏了」回退默认 0.55 / 0.20 / 0.25。
    权重和不强制为 1：用户想整体放大/缩小 rank 时不必被强行归一。
    """
    cfg = cfg or {}
    raw = cfg.get('rank_weights')
    out = dict(DEFAULT_RANK_WEIGHTS)
    if raw is None:
        return out
    if not isinstance(raw, dict):
        _warn_once(f'rank_weights 类型不对（{type(raw).__name__}），用默认 0.55/0.20/0.25')
        return out
    for key, fallback in DEFAULT_RANK_WEIGHTS.items():
        if key not in raw:
            continue
        parsed = _as_weight(raw[key], -1.0)
        if parsed < 0:
            _warn_once(f'rank_weights.{key} 不是非负数（{raw[key]!r}），用默认 {fallback}')
        else:
            out[key] = parsed
    if sum(out.values()) <= 0:
        _warn_once('rank_weights 全为 0，回退默认 0.55/0.20/0.25')
        return dict(DEFAULT_RANK_WEIGHTS)
    return out


def negative_penalty(cfg: dict | None = None) -> float:
    """命中一个负向词扣多少分（正数）；坏值回退 DEFAULT_NEGATIVE_PENALTY（2.5）。"""
    cfg = cfg or {}
    raw = cfg.get('negative_penalty', DEFAULT_NEGATIVE_PENALTY)
    parsed = _as_weight(raw, -1.0)
    if parsed < 0:
        _warn_once(f'negative_penalty 不是非负数（{raw!r}），用默认 {DEFAULT_NEGATIVE_PENALTY}')
        return DEFAULT_NEGATIVE_PENALTY
    return parsed


def _keyword_list(value) -> list[str]:
    """负向词列表：接受字符串或字符串列表，去空、去重、小写；坏类型当空列表。"""
    if isinstance(value, str):
        value = [value]
    if not isinstance(value, (list, tuple)):
        return []
    out: list[str] = []
    seen: set[str] = set()
    for entry in value:
        if not isinstance(entry, str):
            continue
        word = entry.strip().lower()
        if word and word not in seen:
            seen.add(word)
            out.append(word)
    return out


def _config_terms(cfg: dict) -> list[str]:
    """配置里所有正向关键词（小写去重）：IDF 只对这一组人工写的词生效。"""
    out: list[str] = []
    seen: set[str] = set()
    for topic in cfg.get('topics') or []:
        for keyword in topic.get('keywords') or []:
            word = str(keyword).strip().lower()
            if word and word not in seen:
                seen.add(word)
                out.append(word)
    return out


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


def _has_cjk(text: str) -> bool:
    return bool(re.search(r'[\u4e00-\u9fff]', text or ''))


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


# ── R3：IDF / 负向词 / 归一化之前的相关性重算 ─────────────────────────────────
def idf_weight(term: str, titles: list[str], eligible: set[str] | None = None,
               whole_word: bool = False,
               min_samples: int = IDF_MIN_SAMPLES) -> float:
    """关键词的 IDF 倍数 log(N/df)，df 是「包含该词的标题条数」。

    退回 1.0 的三种情况：
    - 标题样本 < min_samples（默认 20）：十几条标题里的出现次数没有统计意义；
    - eligible 给了但这个词不在里面：IDF 只算配置里人工写的兴趣词；
    - 中文 2-gram 没标 whole_word：从标题机器切出来的 2-gram 几乎必然高频，
      乘上去只是在放大噪声；配置里的中文整词由调用方显式标 whole_word=True。
    df=0（语料里没出现过）按 df=1 算（即 log N 的上限），否则会除以 0。
    """
    word = (term or '').strip().lower()
    if not word:
        return 1.0
    if eligible is not None and word not in eligible:
        return 1.0
    if _has_cjk(word) and len(word) == 2 and not whole_word:
        return 1.0
    total = len(titles)
    if total < min_samples:
        return 1.0
    df = sum(1 for title in titles if _hits(word, str(title).lower()))
    return round(math.log(total / max(df, 1)), 4)


def keyword_idf_map(cfg: dict, titles: list[str]) -> dict[str, float]:
    """配置里每个正向关键词的 IDF 倍数；样本不足时全部 1.0。"""
    terms = _config_terms(cfg)
    if len(titles) < IDF_MIN_SAMPLES:
        return {term: 1.0 for term in terms}
    eligible = set(terms)
    return {term: idf_weight(term, titles, eligible=eligible, whole_word=_has_cjk(term))
            for term in terms}


def keyword_df(cfg: dict, titles: list[str]) -> dict[str, int]:
    """每个关键词出现在多少条标题里（IDF 的 df，日志与验证用）。"""
    lowered = [str(title).lower() for title in titles]
    return {term: sum(1 for title in lowered if _hits(term, title))
            for term in _config_terms(cfg)}


def negative_hits(keywords, body: str, title: str) -> tuple[int, list[str]]:
    """负向词命中：每个词最多算一次（标题或正文命中都算），返回 (次数, 命中的词)。

    同一个词在标题和正文都出现不叠加——负向词表达的是「这类内容我不想要」，
    不是出现密度；叠加会让一条正常引用了该词的正文被扣两次。
    """
    body_low = (body or '').lower()
    title_low = (title or '').lower()
    count, words = 0, []
    for keyword in keywords or []:
        word = str(keyword).strip().lower()
        if not word:
            continue
        if _hits(word, title_low) or _hits(word, body_low):
            count += 1
            words.append(word)
    return count, words


def _topic_weighted_hits(topic: dict, body: str, title: str,
                         idf: dict[str, float]) -> tuple[int, float]:
    """一个方向的 (未加权命中数, 加权命中数)：标题 2 次、正文 1 次，各自乘 IDF。"""
    raw = 0
    weighted = 0.0
    for keyword in topic.get('keywords') or []:
        word = str(keyword).strip().lower()
        if not word:
            continue
        base = 2 if _hits(word, title) else (1 if _hits(word, body) else 0)
        if not base:
            continue
        raw += base
        weighted += base * float(idf.get(word, 1.0))
    return raw, weighted


def _cap_weighted(weighted: float, raw: int) -> float:
    """命中封顶 3：按未加权命中数算比例，再乘回加权分。

    全部 idf=1 时 weighted == raw，结果与旧公式 weight × min(hits, 3) 完全一致；
    IDF 只改「词与词之间的相对权重」，不改原来的封顶口径。
    """
    if raw <= 0:
        return 0.0
    return weighted * (min(raw, 3) / raw)


def rescore_items(items: list[dict], cfg: dict,
                  corpus_titles: list[str] | None = None) -> dict:
    """R3：用全批语料算 IDF，重算最终相关性并扣负向词（原地写 score / tags）。

    - IDF 语料 = corpus_titles（main 传最近 30 批 history 标题）+ 本批候选标题；
    - 负向词 = 全局 cfg['negative_keywords'] + 命中 topic 自己的 negative_keywords，
      每命中一个词扣 negative_penalty，最终相关性下限 0；两层同词各扣一次（叠加）；
    - 市场报告不重算：它只是自家管线的指向器，score 本来就是常量 2，没有正文可判；
    - 打分文本用抓取时留下的 _text（完整标题+摘要），没有就退回 title+summary。
    返回统计（语料 / df / idf / 负向命中），供日志与测试查看。
    """
    history = [str(title) for title in (corpus_titles or []) if str(title).strip()]
    batch = [str(item.get('title') or '') for item in items if item.get('title')]
    titles = history + batch
    idf = keyword_idf_map(cfg, titles)
    penalty = negative_penalty(cfg)
    global_negatives = _keyword_list(cfg.get('negative_keywords'))
    stats = {'corpus': len(titles), 'history': len(history),
             'idf_on': len(titles) >= IDF_MIN_SAMPLES,
             'idf': idf, 'df': keyword_df(cfg, titles),
             'penalty': penalty, 'negative': []}
    for item in items:
        text = item.pop('_text', '') or f"{item.get('title') or ''} {item.get('summary') or ''}"
        if str(item.get('id') or '').startswith('market:'):
            continue
        body = text.lower()
        title_low = str(item.get('title') or '').lower()
        total = 0.0
        tags: list[str] = []
        negative_count, negative_words = negative_hits(global_negatives, body, title_low)
        for topic in cfg.get('topics') or []:
            raw, weighted = _topic_weighted_hits(topic, body, title_low, idf)
            if not raw:
                continue
            total += _as_float(topic.get('weight'), 0.0) * _cap_weighted(weighted, raw)
            tags.append(topic.get('label'))
            hits, words = negative_hits(_keyword_list(topic.get('negative_keywords')),
                                        body, title_low)
            negative_count += hits
            negative_words.extend(words)
        relevance = max(0.0, total - penalty * negative_count)
        item['score'] = round(relevance, 1)
        item['tags'] = tags
        if negative_count:
            stats['negative'].append({'id': item.get('id'), 'words': negative_words,
                                      'hits': negative_count,
                                      'before': round(total, 2),
                                      'after': round(relevance, 2)})
    return stats


def drop_irrelevant(items: list[dict]) -> tuple[list[dict], list[dict]]:
    """最终相关性 <= 0 的条目等同「不相关」：排序与配额前剔掉。"""
    kept, dropped = [], []
    for item in items:
        (dropped if float(item.get('score') or 0.0) <= 0 else kept).append(item)
    return kept, dropped


def _log_idf(stats: dict | None) -> None:
    """打两行 IDF 诊断：5 个最高频词与 5 个最低频词的 df / idf。"""
    if not stats:
        return
    corpus = int(stats.get('corpus') or 0)
    if not stats.get('idf_on'):
        print(f'[idf] 语料 {corpus} 条标题 < {IDF_MIN_SAMPLES}，样本不足，IDF 全部按 1.0',
              file=sys.stderr)
        return
    print(f"[idf] 语料 {corpus} 条标题（历史 {stats.get('history', 0)} + 本批 "
          f"{corpus - int(stats.get('history') or 0)}）；"
          f"启用 IDF（英文/中文整词，中文 2-gram 不算）", file=sys.stderr)
    df, idf = stats.get('df') or {}, stats.get('idf') or {}
    ordered = sorted(df.items(), key=lambda kv: (-kv[1], kv[0]))

    def line(pairs) -> str:
        return ' | '.join(f'{term} df={count} idf={float(idf.get(term, 1.0)):.3f}'
                          for term, count in pairs)

    if ordered:
        print('[idf] 高频（权重最低）: ' + line(ordered[:5]), file=sys.stderr)
        print('[idf] 低频（权重最高）: ' + line(list(reversed(ordered[-5:]))), file=sys.stderr)


def _log_negative(stats: dict | None) -> None:
    """打负向词命中：总条数与扣分最多的 3 条。"""
    if not stats:
        return
    penalty = float(stats.get('penalty') or 0.0)
    hits = stats.get('negative') or []
    print(f'[neg] 命中负向词 {len(hits)} 条（每个词 -{penalty:g}，相关性下限 0）',
          file=sys.stderr)
    for entry in sorted(hits, key=lambda e: (-int(e['hits']), str(e['id'])))[:3]:
        words = ' '.join(entry.get('words') or [])
        print(f"[neg] {entry.get('id')} 命中 {entry['hits']} 个（{words}）: "
              f"{entry['before']} → {entry['after']}", file=sys.stderr)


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


def rank_items(items: list[dict], cfg: dict, now_dt: datetime | None = None,
               stats: dict | None = None) -> list[dict]:
    """给每条算 sourceWeight、freshness、rankParts 与 rank（原地写入并返回）。

    R3 公式（三项各自除以本批最大值归一到 0..1，再按 interests.json 的权重求和）：

        rank = w_rel × (score / max_score) + w_src × (sw / max_sw)
             + w_fresh × (fresh / max_fresh)

    分母为 0 时该项记 0（本批全部 0 分 / 全部没时间，不该除零）。
    arXiv 的 arxiv_relevance_discount 乘在**归一后**的相关性项上：如果先打折再
    归一，批次里相关性最高的论文会被归一成 1.0，折扣等于没生效。
    items[].score 始终是原始相关性（R3 后含 IDF 与负向词），折扣只进 rank。
    stats 给 main 打日志用（权重与三个分母），不传就不写。
    """
    stamp = now_dt or now()
    weights = rank_weights(cfg)
    discount = float(quotas(cfg)['arxiv_relevance_discount'])
    fresh_scores = relative_freshness(items, stamp)
    max_rel = max((float(item.get('score') or 0.0) for item in items), default=0.0)
    max_source = max((source_weight(item.get('source') or '', cfg) for item in items),
                     default=0.0)
    max_fresh = max(fresh_scores, default=0.0)
    for item, fresh in zip(items, fresh_scores):
        weight = source_weight(item.get('source') or '', cfg)
        rel_norm = float(item.get('score') or 0.0) / max_rel if max_rel > 0 else 0.0
        if item.get('source') == 'arXiv':
            rel_norm *= discount
        rel_norm = max(0.0, min(1.0, rel_norm))
        source_norm = weight / max_source if max_source > 0 else 0.0
        fresh_norm = fresh / max_fresh if max_fresh > 0 else 0.0
        parts = {'relevance': round(rel_norm, 4),
                 'source': round(source_norm, 4),
                 'freshness': round(fresh_norm, 4)}
        item['sourceWeight'] = round(weight, 3)
        item['freshness'] = round(fresh, 3)
        item['rankParts'] = parts
        item['rank'] = round(weights['relevance'] * parts['relevance']
                             + weights['source'] * parts['source']
                             + weights['freshness'] * parts['freshness'], 4)
    if stats is not None:
        stats.update({'weights': weights, 'max_relevance': round(max_rel, 3),
                      'max_sourceWeight': round(max_source, 3),
                      'max_freshness': round(max_fresh, 3)})
    return items


def _log_rank(stats: dict | None) -> None:
    """打排序权重与三个归一化分母，方便解释「为什么这条排前面」。"""
    if not stats:
        return
    weights = stats.get('weights') or {}
    print(f"[rank] 权重 relevance={weights.get('relevance')} source={weights.get('source')} "
          f"freshness={weights.get('freshness')}（interests.json rank_weights）", file=sys.stderr)
    print(f"[rank] 归一化分母 max(相关性)={stats.get('max_relevance')} "
          f"max(源权重)={stats.get('max_sourceWeight')} "
          f"max(新鲜度)={stats.get('max_freshness')}", file=sys.stderr)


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
            # R3：IDF/负向词要按完整标题+摘要重算，clip 之前留一份；落盘前会 pop 掉。
            '_text': f'{title} {summary}',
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
            '_text': f'{title} {summary}',
        })
    kept, widened = _select_arxiv(parsed, cfg['arxiv_days'])
    print(f'[info] arXiv 解析 {len(parsed)} 条 → 保留 {len(kept)} 条'
          f'（窗口 {ARXIV_WIDEN_DAYS if widened else cfg["arxiv_days"]} 天）', file=sys.stderr)
    return kept


# ── 来源 2b：GitHub Trending / Product Hunt / Hacker News（2026-12-12 第八批）──
# 用户：只推技术文档太窄，arXiv 权重也太大了；把「今天什么在涨」「今天出了什么产品」
# 也当成内容。三个源都按公开页面/公开 RSS 抓，失败跳过，不拖垮整批。
def _strip_tags(text: str) -> str:
    """去 HTML 标签并压空白；用于 RSS 的 description/content 字段。"""
    return ' '.join(html.unescape(re.sub(r'<[^>]+>', ' ', text or '')).split())


def _iso_stamp(raw: str) -> str:
    """RSS 的 RFC 822 / Atom 的 ISO 都归一成 ISO；解析不了就原样返回（下游按无时间处理）。"""
    text = (raw or '').strip()
    if not text:
        return ''
    try:
        when = datetime.fromisoformat(text.replace('Z', '+00:00'))
    except ValueError:
        try:
            when = email.utils.parsedate_to_datetime(text)
        except (TypeError, ValueError):
            return text
    if when.tzinfo is None:
        when = when.replace(tzinfo=timezone.utc)
    return when.isoformat()


def _feed_entry(title: str, url: str, published: str, summary: str,
                source: str, prefix: str, cfg: dict, now_dt: datetime | None = None,
                base: int = 0, default_tags: tuple[str, ...] = ()) -> dict | None:
    """把一条 RSS/Atom 条目变成候选；不相关（score=0）或没有链接的丢掉。"""
    title = ' '.join((title or '').split())
    if not title or not url:
        return None
    summary = clip_summary(_strip_tags(summary))
    s, tags = score(f'{title} {summary}', cfg, title=title)
    s += base
    if not s:
        return None
    if not tags and default_tags:
        tags = list(default_tags)
    return {
        'id': f'{prefix}:{url}',
        'title': title,
        'summary': summary,
        'source': source,
        'url': url,
        'publishedAt': _iso_stamp(published) or (now_dt or now()).isoformat(),
        'tags': tags,
        'score': s,
        '_text': f'{title} {summary}',
    }


def _parse_feed(raw: bytes, source: str, prefix: str, cfg: dict,
                now_dt: datetime | None = None, base: int = 0,
                default_tags: tuple[str, ...] = ()) -> list[dict]:
    """解析 RSS 2.0 或 Atom 的公开订阅；结构不认识就返回空列表。"""
    try:
        root = ET.fromstring(raw)
    except ET.ParseError:
        return []
    a = '{http://www.w3.org/2005/Atom}'
    out: list[dict] = []
    if root.tag == a + 'feed':
        for entry in root.findall(a + 'entry'):
            link = ''
            for cand in entry.findall(a + 'link'):
                if cand.get('rel', 'alternate') == 'alternate' and cand.get('href'):
                    link = cand.get('href') or ''
                    break
            item = _feed_entry(
                entry.findtext(a + 'title', '') or '',
                link,
                (entry.findtext(a + 'published', '') or entry.findtext(a + 'updated', '') or ''),
                (entry.findtext(a + 'content', '') or entry.findtext(a + 'summary', '') or ''),
                source, prefix, cfg, now_dt, base, default_tags,
            )
            if item:
                out.append(item)
    else:
        for entry in root.iter('item'):
            item = _feed_entry(
                entry.findtext('title', '') or '',
                entry.findtext('link', '') or '',
                entry.findtext('pubDate', '') or '',
                (entry.findtext('description', '') or entry.findtext('content:encoded', '') or ''),
                source, prefix, cfg, now_dt, base, default_tags,
            )
            if item:
                out.append(item)
    return out


def _parse_github_trending(page: str, cfg: dict, now_dt: datetime | None = None,
                           base: int = 0) -> list[dict]:
    """GitHub Trending 每日榜：仓库名 + 描述 + 今日新增 star。页面结构变了就少推，不报错。"""
    out: list[dict] = []
    stamp = (now_dt or now()).isoformat()
    for article in re.findall(r'<article class="Box-row".*?</article>', page, re.S):
        link = title = ''
        for m in re.finditer(r'href="/([^/"]+)/([^"]+)"', article):
            owner, repo = m.group(1), m.group(2)
            if owner in ('sponsors', 'login') or repo in ('stargazers', 'forks'):
                continue
            link = f'https://github.com/{owner}/{repo}'
            title = f'{owner}/{repo}'
            break
        if not link:
            continue
        desc = ''
        pm = re.search(r'<p[^>]*class="[^"]*col-9[^"]*"[^>]*>(.*?)</p>', article, re.S)
        if pm:
            desc = _strip_tags(pm.group(1))
        stars = ''
        sm = re.search(r'([\d,]+)\s+stars today', article)
        if sm:
            stars = sm.group(1)
        summary = desc + (f'（今日 +{stars} stars）' if stars else '')
        s, tags = score(f'{title} {summary}', cfg, title=title)
        s += base
        if not s:
            continue
        out.append({
            'id': f'gh-trending:{title}',
            'title': title,
            'summary': clip_summary(summary),
            'source': 'GitHub Trending',
            'url': link,
            'publishedAt': stamp,
            'tags': tags,
            'score': s,
            '_text': f'{title} {summary}',
        })
    print(f'[info] GitHub Trending 解析 {len(out)} 条', file=sys.stderr)
    return out


GITHUB_CACHE = os.path.join(STATE_DIR, 'github-trending.html')
GITHUB_CACHE_HOURS = 12


def from_github_trending(cfg: dict) -> list[dict]:
    # GitHub 从这台机器偶尔读超时（实测 20s/30s 都会抛）；重试两次，仍失败就用
    # 12 小时内的上一份页面兜底——不能因为一次超时就让当天榜单整批缺席。
    for timeout in (30, 45):
        raw = fetch('https://github.com/trending?since=daily', timeout=timeout)
        if raw:
            try:
                os.makedirs(STATE_DIR, exist_ok=True)
                with open(GITHUB_CACHE, 'wb') as handle:
                    handle.write(raw)
                os.chmod(GITHUB_CACHE, 0o600)
            except OSError:
                pass
            return _parse_github_trending(raw.decode('utf-8', 'replace'), cfg, base=4)
    try:
        if time.time() - os.path.getmtime(GITHUB_CACHE) <= GITHUB_CACHE_HOURS * 3600:
            with open(GITHUB_CACHE, 'rb') as handle:
                page = handle.read().decode('utf-8', 'replace')
            print('[warn] GitHub Trending 抓取失败，用 12 小时内的缓存页面', file=sys.stderr)
            return _parse_github_trending(page, cfg, base=4)
    except OSError:
        pass
    return []


def from_producthunt(cfg: dict) -> list[dict]:
    raw = fetch('https://www.producthunt.com/feed', timeout=20)
    if not raw:
        return []
    out = _parse_feed(raw, 'Product Hunt', 'producthunt', cfg, base=4)
    print(f'[info] Product Hunt 解析 {len(out)} 条', file=sys.stderr)
    return out


def from_hackernews(cfg: dict) -> list[dict]:
    raw = fetch('https://hnrss.org/frontpage', timeout=20)
    if not raw:
        return []
    out = _parse_feed(raw, 'Hacker News', 'hn', cfg, base=3)
    print(f'[info] Hacker News 解析 {len(out)} 条', file=sys.stderr)
    return out


# ── 来源 2c：配置里的 RSS/Atom 订阅源（2026-12-12 第九批）──────────────────────
# 用户：六路来源限制太死、相关性太窄。这里把「来源」变成配置：interests.json 的
# feeds 里加一行就是一路新源，不用改代码；每路可以给一个基础分与默认方向，
# 这样不在关键词表里的好内容（官方博客、产品/设计媒体）也不会被打 0 分丢掉。
def from_config_feeds(cfg: dict) -> list[dict]:
    feeds = [f for f in (cfg.get('feeds') or []) if isinstance(f, dict)]
    queued: list[tuple[str, str, int, str, int]] = []
    for feed in feeds:
        name = str(feed.get('name') or '').strip()
        url = str(feed.get('url') or '').strip()
        if not name or not url.startswith('http'):
            continue
        queued.append((name, url, _as_int(feed.get('base'), 6, 0),
                       str(feed.get('topic') or '').strip(), _as_int(feed.get('max'), 20, 1)))

    def load(entry: tuple[str, str, int, str, int]) -> tuple[str, list[dict]]:
        name, url, base, topic, limit = entry
        raw = fetch(url, timeout=20)
        if not raw:
            print(f'[warn] 订阅源 {name} 抓取失败', file=sys.stderr)
            return name, []
        got = _parse_feed(raw, name, f'feed:{name}', cfg, base=base,
                          default_tags=(topic,) if topic else ())[:limit]
        print(f'[info] 订阅源 {name} 解析 {len(got)} 条', file=sys.stderr)
        return name, got

    out: list[dict] = []
    # 默认源已有 20 多路；逐路 20s 超时最坏会拖到数分钟，这里并行抓，
    # 顺序仍按配置（结果收集后按 queued 顺序拼接），日志顺序不重要。
    with ThreadPoolExecutor(max_workers=min(8, max(1, len(queued)))) as pool:
        for _name, got in pool.map(load, queued):
            out.extend(got)
    return out


# ── 来源 2d：知乎日报（公开 API，免登录）──────────────────────────────────────
# 知乎热榜走 RSSHub 的 /zhihu/hot（在 interests.json 的 feeds 里）；知乎日报的
# 官方接口是公开 JSON，直接抓，不需要 key。默认方向「社会与热点」，基础分 4。
def from_zhihu_daily(cfg: dict) -> list[dict]:
    raw = fetch('https://news-at.zhihu.com/api/4/news/latest', timeout=20)
    if not raw:
        return []
    try:
        data = json.loads(raw)
    except (json.JSONDecodeError, UnicodeDecodeError):
        return []
    stories = data.get('stories') if isinstance(data, dict) else None
    if not isinstance(stories, list):
        return []
    day = str(data.get('date') or '')
    stamp = ''
    if len(day) == 8 and day.isdigit():
        stamp = f'{day[:4]}-{day[4:6]}-{day[6:8]}T08:00:00+08:00'
    out: list[dict] = []
    for story in stories[:10]:
        if not isinstance(story, dict):
            continue
        story_id = story.get('id')
        url = str(story.get('share_url') or story.get('url') or '').strip()
        title = str(story.get('title') or '').strip()
        if story_id is None or not title or not url.startswith('http'):
            continue
        hint = str(story.get('hint') or '').strip()
        item = _feed_entry(title, url, stamp or now().isoformat(), hint, '知乎日报',
                           f'zhihu-daily:{story_id}', cfg, base=4,
                           default_tags=('社会与热点',))
        if item:
            out.append(item)
    print(f'[info] 知乎日报 解析 {len(out)} 条', file=sys.stderr)
    return out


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

    返回 {id: 首次推送时间 ISO, 'hash': [{h, t, id}]}：id 用于「STATE_KEEP_DAYS 内推过就不再推」，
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


def dedup_threshold(a: dict, b: dict, cfg: dict | None = None, q: dict | None = None) -> float:
    """这一对标题用哪个比例阈值（交集下限始终是 DEDUP_MIN_SHARED）。

    R4 分档依据（上一批实测 + 本次回放）：
    - 严档 dedup_ratio_social：
      * 英文标题——实词集只有 7–12 个，4 个共享词（agent / tool / use / runtime）
        就能到 0.5，宽档会把「都提到 coding agents」的不同论文并成一条；
      * 论文↔论文——同一子领域的标题天然共享高频词；
      * 跨账号的社交↔社交——实测 0.62 的那对是两个账号在谈同一个话题（智能体循环），
        不是同一事件。这三个场景误合并的代价比漏合并高。
    - 宽档 dedup_ratio_other：中文里同源或跨源的非社交组合。中文 2-gram 集合通常
      15–30 个，0.32 已经相当于 5 个以上具体 gram；实测的真同事件对（IT之家 ×
      公众号复述同一条新闻等）就落在 0.33–0.40，原来的 0.45 全被漏掉。
    """
    q = q or quotas(cfg)
    title_a, title_b = str(a.get('title') or ''), str(b.get('title') or '')
    zh = _has_cjk(title_a)
    kind_a = source_kind(str(a.get('source') or ''), cfg or {})
    kind_b = source_kind(str(b.get('source') or ''), cfg or {})
    if kind_a == 'paper' and kind_b == 'paper':
        return float(q['dedup_ratio_social'])
    if not zh:
        return float(q['dedup_ratio_social'])
    if kind_a == 'social' and kind_b == 'social' \
            and (a.get('source') or '') != (b.get('source') or ''):
        return float(q['dedup_ratio_social'])
    return float(q['dedup_ratio_other'])


def _titles_match(a: dict, b: dict, cfg: dict | None = None, q: dict | None = None) -> bool:
    tokens_a, zh = _title_tokens(a.get('title') or '', a.get('source') or '')
    tokens_b, zh_b = _title_tokens(b.get('title') or '', b.get('source') or '')
    if zh != zh_b or not tokens_a or not tokens_b:
        return False                      # 中英标题不硬配：分词口径不同，误合并代价更高
    shared = len(tokens_a & tokens_b)
    if shared < DEDUP_MIN_SHARED:
        return False
    ratio = shared / min(len(tokens_a), len(tokens_b))
    return ratio >= dedup_threshold(a, b, cfg, q)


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


def dedup_titles(items: list[dict], cfg: dict | None = None) -> tuple[list[dict], list[dict]]:
    """跨源同事件去重，返回 (保留条目, 合并组清单)；保留条目的 alsoIn/why 被原地写入。

    两把锁：
    1. 标题词集（英文）/ 2-gram（中文）：交集 ≥ 3 且比例 ≥ 阈值（见 dedup_threshold：
       严档 0.65 / 宽档 0.32，按语言与来源类型分档）；
    2. simhash 第二把锁：title + summary[:200] 的 64 位签名相似度 ≥ 0.92，
       兜住「同一事件换了说法」的标题词集对不上的情况（同语言内）。
    保留 rank 最高的一条，其余 id 进 alsoIn，并给 kept.why 追加「N 个源都在报」。
    合并后条目变少不会放宽 pick_fresh 的配额——那是别的批次该做的事。
    """
    ordered = sorted(items, key=_sort_key)
    alive = list(ordered)
    groups: list[dict] = []
    q = quotas(cfg)                      # 逐对比较时复用，不必每对都重建一份配额

    def absorb(base: dict, others: list[dict], via: str) -> None:
        groups.append(_record_merge(base, others, via))
        for other in others:
            alive.remove(other)

    index = 0
    while index < len(alive):
        base = alive[index]
        matches = [other for other in alive[index + 1:] if _titles_match(base, other, cfg, q)]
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
    """用 state 里的 simhash 剔掉「保留期内推过的同一事件（换了新 id）」。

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

    为什么要有：digest.json 每批都会被覆盖，App 端也只留最新一份，翻不到几天前
    推过什么。这里每轮另存一份，App 的历史页按 index 列出批次、需要时再取详情。

    - 文件名就是批次 id：`YYYYMMDD-HHMM`（用 generatedAt，同一分钟重跑覆盖同一批）
    - index.json：`{schema, generatedAt, batches:[{id, at, count, titles}]}`，最新在前
    - 不按时间删：历史长期保留（App 的消息页一路滑到底就是它们），只留一个防呆上限
      [HISTORY_MAX_BATCHES]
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

    # 不按时间删：历史要留全。上限只是防呆，撞到时删最旧的（列表已按 id 倒序）。
    kept = batches[:HISTORY_MAX_BATCHES]
    for stale in batches[HISTORY_MAX_BATCHES:]:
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


# ── R3：IDF 的语料（最近 N 批 history 的标题）──────────────────────────────────
def _secret_path() -> str:
    """读 publish.json 里的路径；没有 / 读坏了返回 ''（只读，绝不生成）。"""
    cfg_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'publish.json')
    try:
        with open(cfg_path, encoding='utf-8') as f:
            return str(json.load(f)['path'])
    except (FileNotFoundError, KeyError, json.JSONDecodeError, TypeError, OSError):
        return ''


def history_dir() -> str:
    """当前发布目录下的 history/；path 未知时返回 ''（IDF 只用本批语料）。"""
    secret = _secret_path()
    return os.path.join(PUBLISH_ROOT, secret, HISTORY_DIR) if secret else ''


def history_titles(limit: int = IDF_MAX_BATCHES) -> list[str]:
    """最近 limit 批 history 的标题，最新批次在前；坏文件/缺目录都跳过、不报错。

    IDF 的 N/df 需要「历史语料」：history/*.json 里每条的 title，最多取最近
    IDF_MAX_BATCHES（30）批。文件名就是批次 id（YYYYMMDD-HHMM），按名字倒序即
    最近在前。读不了的一批跳过——少几批标题只会让 IDF 更钝，不该让整条流水线停。
    """
    root = history_dir()
    if not root or not os.path.isdir(root):
        return []
    files = sorted((path for path in glob.glob(os.path.join(root, '*.json'))
                    if os.path.basename(path) != 'index.json'), reverse=True)
    titles: list[str] = []
    read_batches = 0
    for path in files:
        if read_batches >= limit:                 # 坏文件不占名额：读满 limit 批可读的为止
            break
        try:
            with open(path, encoding='utf-8') as f:
                batch = json.load(f)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        read_batches += 1
        for entry in (batch.get('items') if isinstance(batch, dict) else None) or []:
            title = str((entry or {}).get('title') or '').strip()
            if title:
                titles.append(title)
    return titles


def _write_atomic(target: str, payload: dict, mode: int = 0o644) -> None:
    os.makedirs(os.path.dirname(target), exist_ok=True)
    tmp = target + '.tmp'
    with open(tmp, 'w', encoding='utf-8') as f:
        json.dump(payload, f, ensure_ascii=False, indent=1)
    os.replace(tmp, target)
    os.chmod(target, mode)


def _source_bucket(item: dict, cfg: dict) -> str:
    """单源上限的分组键：精确 source；命中 source_kind_prefixes 的按前缀归组。

    「X：某甲」「X：某乙」都属于 X 这一个频道。实测出现过「8 条里 5 条来自 X」——
    5 个不同 X 账号，按精确 source 计数各 1 条，上限永远不触发。
    """
    source = str(item.get('source') or '')
    for prefix in (cfg.get('source_kind_prefixes') or {}):
        if prefix and not prefix.startswith('_') and source.startswith(prefix):
            return prefix
    return source


def _is_arxiv(item: dict) -> bool:
    return (item.get('source') or '') == 'arXiv'


def _primary_topic(item: dict) -> str:
    """单主题上限的分组键：tags[0]（配置里靠前的方向，通常也是权重最高的那个）。

    「任一方向命中计数」那种口径会把命中 AI 工程的所有条目（本批 12 条里 12 条）
    一起卡住，配额从「保持多样性」变成「只能推 4 条」；所以按主方向算，次方向不计数。
    """
    tags = item.get('tags') or []
    return str(tags[0]) if tags else ''


def _reserved_hit(item: dict, key: str) -> bool:
    """保留位匹配：section 名或源名，两边都认。"""
    return key in (str(item.get('source') or ''), str(item.get('section') or ''))


def _apply_reserved(picked: list[dict], pool: list[dict], q: dict, max_items: int) -> list[str]:
    """保证 reserved 里每个 section/源至少 N 条；返回日志行。

    第一轮没选进时：有空位就补进去；没有空位就挤掉排名最低的**非保留位**条目
    （保留位之间互相不挤，否则两个保留位会来回把对方换出去）。
    候选 0 条（市场报告目录不在时的常态）只记一行日志，不报错、不影响其他条目。
    """
    notes: list[str] = []
    reserved = q.get('reserved') or {}
    for key, need in reserved.items():
        have = sum(1 for it in picked if _reserved_hit(it, key))
        missing = need - have
        if missing <= 0:
            continue
        chosen = {id(it) for it in picked}
        candidates = [it for it in pool if _reserved_hit(it, key) and id(it) not in chosen]
        if not candidates:
            notes.append(f'reserved「{key}」需要 {need} 条，本轮 0 条候选，跳过（不影响其他条目）')
            continue
        for cand in candidates[:missing]:
            if len(picked) < max_items:
                picked.append(cand)
                notes.append(f'reserved「{key}」补入空位：{cand.get("id")}')
                continue
            victims = sorted((it for it in picked
                              if not any(_reserved_hit(it, other) for other in reserved)),
                             key=_sort_key, reverse=True)   # 排名最低的排第一
            if not victims:
                notes.append(f'reserved「{key}」无法补入：入选条目全是保留位')
                break
            victim = victims[0]
            picked[picked.index(victim)] = cand
            notes.append(f'reserved「{key}」用 {cand.get("id")} 换出排名最低的 {victim.get("id")}')
    return notes


def select_by_quota(fresh: list[dict], cfg: dict) -> tuple[list[dict], dict]:
    """两轮选条，返回 (入选条目, 统计)。

    第一轮严格执行：新闻/论文配比（news / arxiv）→ 单源上限（per_source_max）→
    单主题上限（per_topic_max）→ 总条数（max_items）。arXiv 只受 arxiv 配额约束，
    不再叠加单源上限（否则 arxiv:4 永远用不满）。
    第二轮：条数仍 < max_items 时放开 per_source_max / per_topic_max 补位（先挑当前
    最不集中的来源/方向，同一集中度里按 rank），论文配额保持不放、新闻配额可以吸收
    论文没占满的空位。配额是「目标配比」不是硬上限：上游少一路时不该留着空位。
    """
    q = quotas(cfg)
    max_items = max(1, int(q['max_items']))
    news_limit, arxiv_limit = int(q['news']), int(q['arxiv'])
    source_limit, topic_limit = int(q['per_source_max']), int(q['per_topic_max'])
    hard_limits = q.get('hard_source_max') or {}
    picked: list[dict] = []
    news_count = arxiv_count = 0
    per_source: dict[str, int] = {}
    per_topic: dict[str, int] = {}
    for item in fresh:
        if len(picked) >= max_items:
            break
        arxiv = _is_arxiv(item)
        if arxiv and arxiv_limit and arxiv_count >= arxiv_limit:
            continue
        if not arxiv and news_limit and news_count >= news_limit:
            continue
        bucket = _source_bucket(item, cfg)
        hard = int(hard_limits.get(str(item.get('source') or ''), hard_limits.get(bucket, 0)) or 0)
        if not arxiv and hard and per_source.get(bucket, 0) >= hard:
            continue
        if not arxiv and source_limit and per_source.get(bucket, 0) >= source_limit:
            continue
        topic = _primary_topic(item)
        if topic_limit and topic and per_topic.get(topic, 0) >= topic_limit:
            continue
        picked.append(item)
        if arxiv:
            arxiv_count += 1
        else:
            news_count += 1
            per_source[bucket] = per_source.get(bucket, 0) + 1
        if topic:
            per_topic[topic] = per_topic.get(topic, 0) + 1
    round1 = len(picked)
    reserved_notes = _apply_reserved(picked, fresh, q, max_items)
    reserved_added = len(picked) - round1          # 保留位补进空位的条数（换出不算新增）
    chosen = {id(it) for it in picked}
    # 第二轮只放开 per_source_max / per_topic_max；论文配额不放：
    # 放开它会让 arXiv 富余的那几天重新占满名额（实测会从 4 篇涨到 8 篇）。
    # 新闻配额可以吸收论文没占满的空位（arXiv 一条都没有时不该只剩 8 条新闻）。
    news_room = max_items if not news_limit else min(max_items, max(news_limit, max_items - arxiv_count))
    remaining = [it for it in fresh if id(it) not in chosen]
    # 补位顺序：先挑当前最不集中的来源/方向（免得补位又把某个源或某个方向堆一摞），
    # 同一集中度里仍按 rank 从高到低。
    remaining.sort(key=lambda it: (per_source.get(_source_bucket(it, cfg), 0),
                                   per_topic.get(_primary_topic(it), 0),
                                   _sort_key(it)))
    round2 = 0
    for item in remaining:
        if len(picked) >= max_items:
            break
        if _is_arxiv(item):
            if arxiv_limit and arxiv_count >= arxiv_limit:
                continue
            arxiv_count += 1
        else:
            if news_count >= news_room:
                continue
            bucket = _source_bucket(item, cfg)
            hard = int(hard_limits.get(str(item.get('source') or ''), hard_limits.get(bucket, 0)) or 0)
            if hard and per_source.get(bucket, 0) >= hard:
                continue
            per_source[bucket] = per_source.get(bucket, 0) + 1
            news_count += 1
        picked.append(item)
        chosen.add(id(item))
        round2 += 1
    picked.sort(key=_sort_key)
    stats = {
        'quotas': q,
        'round1': round1,
        'reserved_added': reserved_added,
        'round2': round2,
        'total': len(picked),
        'max_items': max_items,
        'reserved': reserved_notes,
    }
    return picked, stats


def _cap_line(value: int) -> str:
    return '不限' if not value else str(value)


def _log_quota(stats: dict, picked: list[dict], cfg: dict) -> None:
    """把两轮各选了多少、保留位怎么处理、最终源/方向分布打进日志。"""
    q = stats['quotas']
    reserved_part = (f" + 保留位 {stats['reserved_added']} 条"
                     if stats.get('reserved_added') else '')
    print(f"[quota] 第一轮 {stats['round1']} 条（news≤{_cap_line(int(q['news']))} "
          f"arXiv≤{_cap_line(int(q['arxiv']))} 单源≤{_cap_line(int(q['per_source_max']))} "
          f"单主题≤{_cap_line(int(q['per_topic_max']))} 总≤{stats['max_items']}）{reserved_part}"
          f" → 第二轮 +{stats['round2']} 条（放开单源/单主题，论文配额不变）"
          f" → 共 {stats['total']} 条", file=sys.stderr)
    for note in stats['reserved']:
        print(f'[quota] {note}', file=sys.stderr)
    sources = Counter(_source_bucket(it, cfg) or '-' for it in picked)
    topics = Counter(t for t in (_primary_topic(it) for it in picked) if t)
    print('[quota] 源分布: ' + ' / '.join(f'{k} {v}' for k, v in sources.most_common()),
          file=sys.stderr)
    print('[quota] 方向分布: ' + ' / '.join(f'{k} {v}' for k, v in topics.most_common()),
          file=sys.stderr)


def pick_fresh(unique: list[dict], state: dict, cfg: dict) -> list[dict]:
    """剔掉 state 里 STATE_KEEP_DAYS 天内推过的，再按 R4 的两轮配额选条。

    先剔后截：反过来的话老条目会一直占满名额，新内容永远挤不进来（等于停更）。
    同事件合并让条目变少时也不放宽这里的配额：配额是按「每轮最多几条」定的，
    不该因为某一轮撞车多就让别的源顶上来。
    """
    fresh = sorted((it for it in unique if it['id'] not in state), key=_sort_key)
    picked, stats = select_by_quota(fresh, cfg)
    _log_quota(stats, picked, cfg)
    return picked


# ── 第八批：内容驱动的推送节奏（2026-12-12）──────────────────────────────────
# 用户：固定每 6 小时一次太死板。改成每小时跑一次、按内容决定发不发：
#   - 本轮有高分条目（≥ PUBLISH_BREAKING_SCORE）→ 立刻发；
#   - 攒够 PUBLISH_MIN_ITEMS 条 → 发；
#   - 距上次发布 ≥ PUBLISH_MAX_GAP_HOURS 且至少 1 条 → 发（最长间隔兜底）；
#   - 其余情况把候选存进 state['pending']，下一轮和新内容一起排队。
# 于是间隔在 1–4 小时之间随内容波动，而不是钉死在 6 小时。
PUBLISH_MIN_ITEMS = 3
PUBLISH_BREAKING_SCORE = 8.0
PUBLISH_MAX_GAP_HOURS = 4.0
PENDING_MAX = 30


def _item_hours_since(last: str | None, now_dt: datetime | None = None) -> float | None:
    if not last:
        return None
    try:
        when = datetime.fromisoformat(str(last).replace('Z', '+00:00'))
    except ValueError:
        return None
    if when.tzinfo is None:
        when = when.replace(tzinfo=timezone.utc)
    return ((now_dt or now()) - when).total_seconds() / 3600


def publish_decision(items: list[dict], state: dict, now_dt: datetime | None = None) -> tuple[bool, str]:
    """发不发这一批；只读 items 与 state，不修改任何东西（便于单测）。"""
    if not items:
        return False, '本轮无候选'
    # GitHub Trending / Product Hunt 是「今天什么在涨」的环境榜单，分数天然高，
    # 不能因为它们每小时都有高分条目就每小时发一次；它们只按条数/超时发。
    ambient = {'GitHub Trending', 'Product Hunt', 'Hacker News'}
    scores = [float(it.get('score') or 0) for it in items
              if str(it.get('source') or '') not in ambient]
    best = max(scores) if scores else 0.0
    if best >= PUBLISH_BREAKING_SCORE:
        return True, f'高分条目（{best:.1f} ≥ {PUBLISH_BREAKING_SCORE:.1f}）'
    if len(items) >= PUBLISH_MIN_ITEMS:
        return True, f'攒够 {len(items)} 条'
    gap = _item_hours_since(state.get('last_publish'), now_dt)
    if gap is None:
        return True, '第一次推送'
    if gap >= PUBLISH_MAX_GAP_HOURS:
        return True, f'距上次 {gap:.1f}h ≥ {PUBLISH_MAX_GAP_HOURS:.0f}h'
    return False, f'再等一等（{len(items)} 条，距上次 {gap:.1f}h）'


# ── 重要度分层（2026-12-15）────────────────────────────────────────────────────
# 用户：推送一会儿就一堆、分不出重点。P0 每次最多一条（非榜单、高分、且多源
# 都在报或排名很高），只给「突发」；P1 只进每日摘要；P2/P3 只进列表不打扰。
TIER_ORDER = {'P0': 0, 'P1': 1, 'P2': 2, 'P3': 3}


def assign_tiers(items: list[dict], cfg: dict | None = None) -> None:
    ambient = {'GitHub Trending', 'Product Hunt', 'Hacker News'}
    eligible = [
        it for it in items
        if str(it.get('source') or '') not in ambient
        and float(it.get('score') or 0) >= 9.0
        and (it.get('alsoIn') or float(it.get('rank') or 0) >= 0.85)
    ]
    p0 = max(eligible, key=lambda it: float(it.get('score') or 0)) if eligible else None
    for it in items:
        rank = float(it.get('rank') or 0)
        score = float(it.get('score') or 0)
        if it is p0:
            it['tier'] = 'P0'
        elif rank >= 0.6 or score >= 6:
            it['tier'] = 'P1'
        elif rank >= 0.35:
            it['tier'] = 'P2'
        else:
            it['tier'] = 'P3'


def slim_item(item: dict) -> dict:
    """落进 state['pending'] 的版本：去掉只给本轮排序用的临时字段，保留 App 渲染所需。"""
    drop = {k for k in item if str(k).startswith('_')}
    return {k: v for k, v in item.items() if k not in drop}


def merge_pending(pending: list[dict], fresh: list[dict], max_items: int) -> list[dict]:
    """旧 pending 与本轮候选按 id 合并（本轮版本优先），按 rank 排序后截断。"""
    merged: dict[str, dict] = {}
    for item in list(pending) + list(fresh):
        if not isinstance(item, dict) or not item.get('id'):
            continue
        merged[str(item['id'])] = item
    ordered = sorted(merged.values(), key=_sort_key)
    return ordered[:max_items]


# ── P1：阅读回执 → 来源/方向点击率（2026-12-12）───────────────────────────────
# App 在「手指按下卡片」时 POST 一条 read 回执到 /pocket/<secret>/feedback，
# log_server 落到 /root/logs/pocket/feedback/。这里把「发过的条目」当曝光、
# 「有 read 回执的条目」当点击，算来源/方向的平滑点击率，给下一轮 rank 乘一个
# 0.8–1.25 的系数——读得多的来源/方向自然往上走，没人读的慢慢沉下去。
FEEDBACK_DIR = os.environ.get('POCKET_FEEDBACK_DIR', '/root/logs/pocket/feedback')
ENGAGEMENT_DAYS = 30
ENGAGEMENT_SMOOTHING = 50.0     # 先验强度：少样本时把桶的点击率拉回全局均值
ENGAGEMENT_MIN_READS = 5        # 全局回执少于这个数，不做任何调整（噪声）
ENGAGEMENT_MIN_IMPRESSIONS = 10  # 单个来源/方向曝光少于这个数，不调整


def _read_feedback_ids(days: int = ENGAGEMENT_DAYS) -> set[str]:
    """读最近 days 天的 read 回执 id；坏行跳过，目录不存在返回空集。"""
    root = os.environ.get('POCKET_FEEDBACK_DIR', FEEDBACK_DIR)
    cutoff = now() - timedelta(days=days)
    ids: set[str] = set()
    for path in glob.glob(os.path.join(root, '*.jsonl')):
        try:
            if datetime.fromtimestamp(os.path.getmtime(path), timezone.utc) < cutoff:
                continue
            with open(path, encoding='utf-8') as handle:
                for line in handle:
                    try:
                        row = json.loads(line)
                    except json.JSONDecodeError:
                        continue
                    if not isinstance(row, dict):
                        continue
                    if row.get('event') not in ('read', 'digest_read'):
                        continue
                    item_id = str(row.get('id') or '').strip()
                    if item_id:
                        ids.add(item_id)
        except OSError:
            continue
    return ids


def _recent_history_items(days: int = ENGAGEMENT_DAYS) -> list[dict]:
    """最近 days 天发布过的条目（曝光集合）；目录缺失/坏文件都跳过。"""
    root = history_dir()
    if not root or not os.path.isdir(root):
        return []
    cutoff = now() - timedelta(days=days)
    out: list[dict] = []
    for path in glob.glob(os.path.join(root, '*.json')):
        if os.path.basename(path) == 'index.json':
            continue
        try:
            with open(path, encoding='utf-8') as handle:
                batch = json.load(handle)
        except (OSError, json.JSONDecodeError):
            continue
        try:
            batch_id = os.path.basename(path)[:-5]
            stamp = datetime.strptime(batch_id, '%Y%m%d-%H%M').replace(tzinfo=TZ)
        except ValueError:
            continue
        if stamp < cutoff:
            continue
        out.extend(it for it in (batch.get('items') or []) if isinstance(it, dict))
    return out


def engagement_factors(cfg: dict | None = None) -> dict:
    """来源/方向点击率 → 乘数。没有曝光或没有回执时返回空表（不改变排序）。"""
    shown = _recent_history_items()
    if not shown:
        return {'source': {}, 'topic': {}, 'shown': 0, 'reads': 0}
    reads = _read_feedback_ids()
    matched = [it for it in shown if it.get('id') in reads]
    if len(matched) < ENGAGEMENT_MIN_READS:
        return {'source': {}, 'topic': {}, 'shown': len(shown), 'reads': len(matched)}
    overall = (len(matched) + 2) / (len(shown) + ENGAGEMENT_SMOOTHING)

    def rates(key_fn) -> dict:
        buckets: dict[str, list[int]] = {}
        for item in shown:
            key = key_fn(item)
            if not key:
                continue
            hit, total = buckets.get(key, (0, 0))
            buckets[key] = (hit + (1 if item.get('id') in reads else 0), total + 1)
        out = {}
        for key, (hit, total) in buckets.items():
            if total < ENGAGEMENT_MIN_IMPRESSIONS:
                continue
            # 经验贝叶斯：桶的点击率先拉回全局均值，样本够了才让它偏离。
            rate = (hit + overall * ENGAGEMENT_SMOOTHING) / (total + ENGAGEMENT_SMOOTHING)
            out[key] = round(min(1.2, max(0.85, rate / overall)), 3)
        return out

    return {
        'source': rates(lambda it: _source_bucket(it, cfg or {})),
        'topic': rates(lambda it: _primary_topic(it)),
        'shown': len(shown),
        'reads': len(matched),
    }


def apply_engagement(items: list[dict], cfg: dict | None = None) -> dict:
    """把来源/方向点击率乘到 rank 上；返回统计（供日志/测试）。"""
    factors = engagement_factors(cfg)
    if not factors['source'] and not factors['topic']:
        return factors
    for item in items:
        base = float(item.get('rank') or 0.0)
        factor = factors['source'].get(_source_bucket(item, cfg or {}), 1.0)
        factor *= factors['topic'].get(_primary_topic(item), 1.0) ** 0.5
        item['rankBase'] = round(base, 4)
        item['engagementFactor'] = round(factor, 3)
        item['rank'] = round(base * factor, 4)
    items.sort(key=_sort_key)
    return factors


# ── P0：MMR 多样性与离线评估（2026-12-12）────────────────────────────────────
# 参考 MosaicFeed 的做法：排序之后按「相关性 − 与已选内容的相似度」做 MMR，
# 并对近似重复的入选条目做有限次换人；再用可复现的指标评估一批内容够不够散。
DIVERSITY_DEFAULTS = {
    'enabled': True,
    'mmr_lambda': 0.7,          # 1 = 纯相关性；0 = 纯多样性
    'duplicate_threshold': 0.9,  # simhash 相似度超过它就算「同一件事」
    'max_swaps': 2,              # 一批最多换掉几条近似重复
}


def diversity_config(cfg: dict | None = None) -> dict:
    raw = (cfg or {}).get('diversity')
    if not isinstance(raw, dict):
        raw = {}
    enabled = raw.get('enabled', DIVERSITY_DEFAULTS['enabled'])
    if not isinstance(enabled, bool):
        enabled = DIVERSITY_DEFAULTS['enabled']
    return {
        'enabled': enabled,
        'mmr_lambda': _as_unit(raw.get('mmr_lambda'), DIVERSITY_DEFAULTS['mmr_lambda']),
        'duplicate_threshold': _as_unit(raw.get('duplicate_threshold'),
                                        DIVERSITY_DEFAULTS['duplicate_threshold']),
        'max_swaps': _as_int(raw.get('max_swaps'), DIVERSITY_DEFAULTS['max_swaps'], 0),
    }


def _pair_similarity(a: dict, b: dict) -> float:
    """两条内容的相似度：title + summary 前 200 字的 simhash 汉明相似度。"""
    return simhash_similarity(item_simhash(a), item_simhash(b))


def mmr_order(items: list[dict], lam: float = DIVERSITY_DEFAULTS['mmr_lambda']) -> list[dict]:
    """最大边际相关性排序：第一条仍是 rank 最高，之后每条减去与已选的最大相似度。"""
    remaining = sorted(items, key=_sort_key)
    if len(remaining) <= 2:
        return remaining
    peak = max(float(it.get('rank') or 0.0) for it in remaining) or 1.0
    chosen = [remaining.pop(0)]
    while remaining:
        best_at, best_value = 0, -1e9
        for idx, item in enumerate(remaining):
            similarity = max(_pair_similarity(item, picked) for picked in chosen)
            value = lam * (float(item.get('rank') or 0.0) / peak) - (1.0 - lam) * similarity
            if value > best_value:
                best_at, best_value = idx, value
        chosen.append(remaining.pop(best_at))
    return chosen


def diversify_slate(slate: list[dict], pool: list[dict], cfg: dict | None = None) -> list[dict]:
    """把入选里「同一件事」的较低排名条目，换成池子里最不相似的高排名候选。

    只换同一类（论文换论文、新闻换新闻），不换保留位，且不突破单源硬上限；
    最多换 diversity.max_swaps 条。返回新列表，不修改入参。
    """
    conf = diversity_config(cfg)
    if not conf['enabled'] or len(slate) < 2:
        return list(slate)
    q = quotas(cfg)
    hard = q.get('hard_source_max') or {}
    reserved_keys = [key for key, need in (q.get('reserved') or {}).items() if need > 0]
    picked = list(slate)
    threshold = conf['duplicate_threshold']
    chosen = {id(it) for it in picked}
    pool_sorted = sorted((it for it in pool if id(it) not in chosen), key=_sort_key)
    swaps = 0
    while swaps < conf['max_swaps']:
        found = None
        for i in range(len(picked)):
            for j in range(i + 1, len(picked)):
                if _pair_similarity(picked[i], picked[j]) < threshold:
                    continue
                victim = picked[j] if _sort_key(picked[j]) > _sort_key(picked[i]) else picked[i]
                if any(_reserved_hit(victim, key) for key in reserved_keys):
                    continue
                found = victim
                break
            if found:
                break
        if found is None:
            break
        others = [it for it in picked if it is not found]
        replacement = None
        for candidate in pool_sorted:
            if _is_arxiv(candidate) != _is_arxiv(found):
                continue
            bucket = _source_bucket(candidate, cfg)
            cap = int(hard.get(str(candidate.get('source') or ''), hard.get(bucket, 0)) or 0)
            if cap:
                have = sum(1 for it in others if _source_bucket(it, cfg) == bucket)
                if have >= cap:
                    continue
            if any(_pair_similarity(candidate, it) >= threshold for it in others):
                continue
            replacement = candidate
            break
        if replacement is None:
            break
        picked = [it for it in picked if it is not found]
        picked.append(replacement)
        pool_sorted = [it for it in pool_sorted if it is not replacement]
        swaps += 1
    return mmr_order(picked, conf['mmr_lambda'])


def _entropy(counts: list[int]) -> float:
    total = sum(counts)
    if total <= 0:
        return 0.0
    value = 0.0
    for count in counts:
        if count:
            p = count / total
            value -= p * math.log2(p)
    return value


def slate_metrics(items: list[dict], cfg: dict | None = None) -> dict:
    """一批内容的可复现指标：来源/方向分布、多样性、近似重复与 arXiv 占比。"""
    cfg = cfg or {}
    sources = Counter(_source_bucket(it, cfg) for it in items)
    topics = Counter(t for t in (_primary_topic(it) for it in items) if t)
    pairs = [ _pair_similarity(items[i], items[j])
              for i in range(len(items)) for j in range(i + 1, len(items)) ]
    total = len(items) or 1
    return {
        'n': len(items),
        'sources': len(sources),
        'source_entropy': round(_entropy(list(sources.values())), 2),
        'max_source_share': round(max(sources.values()) / total, 2) if sources else 0.0,
        'topics': len(topics),
        'max_topic_share': round(max(topics.values()) / total, 2) if topics else 0.0,
        'arxiv_share': round(sum(1 for it in items if _is_arxiv(it)) / total, 2),
        'avg_similarity': round(sum(pairs) / len(pairs), 3) if pairs else 0.0,
    }


def _print_metrics(label: str, items: list[dict], cfg: dict | None = None) -> None:
    m = slate_metrics(items, cfg)
    print(f"[eval] {label}: n={m['n']} 源={m['sources']} 源熵={m['source_entropy']} "
          f"最大源占比={m['max_source_share']:.0%} 方向={m['topics']} "
          f"最大方向占比={m['max_topic_share']:.0%} arXiv={m['arxiv_share']:.0%} "
          f"平均相似度={m['avg_similarity']}")


def evaluate_history(limit: int = 6, cfg: dict | None = None) -> int:
    """回放最近几批已发布内容，打印同一组指标（没有历史就什么都不做）。"""
    root = history_dir()
    if not root or not os.path.isdir(root):
        print('[eval] 没有 history 目录', file=sys.stderr)
        return 0
    files = sorted((path for path in glob.glob(os.path.join(root, '*.json'))
                    if os.path.basename(path) != 'index.json'), reverse=True)[:limit]
    if not files:
        print('[eval] 没有历史批次', file=sys.stderr)
        return 0
    for path in files:
        try:
            with open(path, encoding='utf-8') as handle:
                batch = json.load(handle)
        except (OSError, json.JSONDecodeError):
            continue
        items = batch.get('items') or []
        _print_metrics(os.path.basename(path)[:-5], items, cfg)
    return 0


INGESTORS = (('AI HOT', from_aihot), ('GitHub Trending', from_github_trending),
              ('Product Hunt', from_producthunt), ('Hacker News', from_hackernews),
              ('订阅源', from_config_feeds), ('知乎日报', from_zhihu_daily),
              ('arXiv', from_arxiv), ('市场报告', from_market))


def collect_items(cfg: dict, ingestors=None) -> tuple[list[dict], list[dict]]:
    """跑每个抓取函数，返回 (候选条目, sources 统计)。

    单个源抛异常只 warn 不整体失败；ok 表示「这一源这轮有没有可用内容」，
    有异常或 0 条都是 False，条数看 count——静默失效正是「ok 一直是 true、
    count 一直是 0」看不出来的那种，所以这里不让 0 条显示成健康。
    """
    items: list[dict] = []
    stats: list[dict] = []
    disabled = set(cfg.get('disabled_builtins') or [])
    for name, fn in (ingestors or INGESTORS):
        if name in disabled:
            stats.append({'name': name, 'ok': False, 'count': 0, 'disabled': True})
            continue
        if name == '订阅源' and not (cfg.get('feeds') or []):
            stats.append({'name': name, 'ok': False, 'count': 0, 'disabled': True})
            continue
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
    """干跑用：把最终条目打成一张人看的表（不写任何文件）。

    相关性 = items[].score（R3 后含 IDF 与负向词，保留 1 位小数）；rel/src/fresh
    是 rankParts 里三个归一化到 0..1 的分量，rank 是它们按权重的加权和。
    相关性后面带 * 表示这一条的 rank 里按 arxiv_relevance_discount 折过（score 本身没改）。
    """
    print(' # | section | 源 | 相关性 | rel/src/fresh     | rank  | 档 | 方向 | 标题')
    print('---+---------+----+--------+-------------------+-------+----+------+-----')
    for idx, it in enumerate(items, 1):
        mark = '*' if _is_arxiv(it) else ' '
        source = str(it.get('source') or '-')
        topic = _primary_topic(it) or '-'
        parts = it.get('rankParts') or {}
        part_text = (f"{float(parts.get('relevance') or 0):.2f}/"
                     f"{float(parts.get('source') or 0):.2f}/"
                     f"{float(parts.get('freshness') or 0):.2f}")
        print(f"{idx:>2} | {it.get('section') or '-':^7} | {source[:26]:26} | "
              f"{float(it.get('score') or 0):>5.1f}{mark} | {part_text:17} | "
              f"{float(it.get('rank') or 0.0):>5.2f} | {str(it.get('tier') or '-'):>2} | "
              f"{topic} | {str(it.get('title') or '')[:56]}")


def _print_distribution(items: list[dict], cfg: dict) -> None:
    """干跑用：源 / 方向分布，用来说明多样性（同一批前后对比时直接抄这两行）。"""
    sources = Counter(_source_bucket(it, cfg) or '-' for it in items)
    topics = Counter(t for t in (_primary_topic(it) for it in items) if t)
    print('[dry-run] 源分布: ' + (' / '.join(f'{k} {v}' for k, v in sources.most_common()) or '无'))
    print('[dry-run] 方向分布: ' + (' / '.join(f'{k} {v}' for k, v in topics.most_common()) or '无'))


# ── AI 中文摘要（summary-v3，2026-12-02 第七批）────────────────────────────────
# 摘要由本文件调用主机 pocketLlm 通用桥生成：桥只负责凭据/路由，提示词、JSON
# 解析与字数预算都在本文件（改提示词或上限不再需要重启 DSH）。本文件的职责：
#   1. 组系统提示词与 user 消息（title + summary 原文 + 可选正文），串行调用；
#   2. 解析并校验模型返回（tldr ≤ 500、3-5 条要点、detail 3-6 段），不合格再试一次；
#   3. 本地缓存（~/.cache/pocket-digest/summary.json，7 天，键含 prompt_version）；
#   4. 失败隔离：任何一条失败只 warn 带 id，其它条目与整批发布照常。
# App 端按 items[].aiSummary 渲染；该字段缺失时回退到 title/summary。
#
# 调用通道（为什么是这个）：cron 里的 Python 没有 DSH 会话 cookie，DSH 的 /api
# 每个路由都要求浏览器会话。这里用「本机进程启动 token」换 cookie：
#   读 systemd journal 里最新一行 `dsh web: …?token=…` → GET /connect?token=…
#   → 拿 Set-Cookie → POST /api/pocketLlm/complete。
# 不新增监听面，鉴权仍由 DSH 自己签发；token/cookie 不进日志、不进异常、不进产物。
class SummaryError(RuntimeError):
    """摘要通道或摘要内容不可用。消息里永远不含 token / cookie。"""


class _Unauthorized(Exception):
    """/api 返回 401/403：cookie 过期，换一个新的再试一次。"""


class _NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None                    # /connect 的 302 自己看，别自动跟到首页


def summary_config(cfg: dict | None = None) -> dict:
    """读 interests.json 的 summary 块；坏值逐项回退默认，enabled 可整块关掉。"""
    cfg = cfg or {}
    raw = cfg.get('summary')
    if not isinstance(raw, dict):
        raw = {}
    enabled = raw.get('enabled', SUMMARY_DEFAULTS['enabled'])
    if not isinstance(enabled, bool):
        enabled = SUMMARY_DEFAULTS['enabled']
    version = raw.get('prompt_version')
    version = version.strip() if isinstance(version, str) and version.strip() else SUMMARY_DEFAULTS['prompt_version']
    model = raw.get('model')
    model = model.strip() if isinstance(model, str) and model.strip() else SUMMARY_DEFAULTS['model']
    return {
        'enabled': enabled,
        'prompt_version': version,
        'max_items': _as_int(raw.get('max_items'), SUMMARY_DEFAULTS['max_items'], 0),
        'model': model,
    }


def summary_cache_key(title: str, text: str, prompt_version: str, article: str = '') -> str:
    """缓存身份：sha256(title + summary 原文 + 正文 hash + prompt_version)。

    抽到原文时把正文的 sha256 也放进键里：同一篇被更新过（正文变了）就必须重新提炼，
    反过来二次运行正文没变就一定命中缓存、一次模型都不调。
    """
    body = hashlib.sha256(article.encode('utf-8')).hexdigest() if article else ''
    raw = f'{title}\x00{text}\x00{body}\x00{prompt_version}'.encode('utf-8')
    return hashlib.sha256(raw).hexdigest()


def _summary_cache_entries() -> dict:
    try:
        with open(SUMMARY_CACHE_FILE, encoding='utf-8') as f:
            data = json.load(f)
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return {}
    entries = data.get('entries') if isinstance(data, dict) else None
    return entries if isinstance(entries, dict) else {}


def prune_summary_cache(entries: dict, now_dt: datetime | None = None) -> dict:
    """丢掉过期（> SUMMARY_TTL_DAYS）与坏条目；超上限时保留最新的。"""
    now_dt = now_dt or now()
    cutoff = now_dt - timedelta(days=SUMMARY_TTL_DAYS)
    kept = {}
    for key, entry in (entries or {}).items():
        if not isinstance(key, str) or not isinstance(entry, dict):
            continue
        stamp = _parse_stamp(entry.get('at'))
        if stamp is None or stamp < cutoff:
            continue
        if validate_summary(entry.get('summary')) is None:
            continue
        kept[key] = entry
    if len(kept) > SUMMARY_CACHE_MAX:
        ordered = sorted(kept.items(), key=lambda pair: str(pair[1].get('at') or ''))
        kept = dict(ordered[-SUMMARY_CACHE_MAX:])
    return kept


def save_summary_cache(entries: dict) -> None:
    """原子写；缓存里有模型输出，权限 0600，不进公网目录。"""
    os.makedirs(STATE_DIR, exist_ok=True)
    _write_atomic(SUMMARY_CACHE_FILE, {'schema': 1, 'updatedAt': now().isoformat(), 'entries': entries}, mode=0o600)


def validate_summary(raw) -> dict | None:
    """校验模型返回：tldr / 3-5 条非空要点 / why。不合格返回 None（整条不要）。"""
    if not isinstance(raw, dict):
        return None
    tldr = raw.get('tldr')
    why = raw.get('why')
    points = raw.get('points')
    if not isinstance(tldr, str) or not tldr.strip():
        return None
    if not isinstance(why, str) or not why.strip():
        return None
    if not isinstance(points, list):
        return None
    if not is_chinese(tldr) or not is_chinese(why):
        return None
    cleaned = []
    for point in points:
        if not isinstance(point, str):
            continue
        text = point.strip()
        if text:
            cleaned.append(text)
    if len(cleaned) < 3:
        return None
    if any(not is_chinese(point) for point in cleaned[:5]):
        return None
    return {'tldr': tldr.strip(), 'points': cleaned[:5], 'why': why.strip()}


def ai_summary_payload(summary: dict, model: str, at: str) -> dict:
    """拼出 App 端渲染用的 aiSummary；字段与 schema 一一对应。"""
    return {
        'tldr': summary['tldr'],
        'points': list(summary['points']),
        'why': summary['why'],
        'lang': 'zh',
        'model': model,
        'at': at,
    }


# ── summary-v3 提示词与解析（2026-12-02 从主机插件搬回）─────────────────────────
# 主机侧只做一次通用模型调用（pocketLlm/complete），提示词、JSON 解析、字数预算
# 都在这里。好处：改提示词/上限不再需要重启 DSH；坏处：这些规则由本文件负责，
# 别处（插件）不再有副本。口径与旧插件 1.2.1 完全一致。
SUMMARY_LANGUAGE = '简体中文'
_CUT_SENTENCE = '。！？；…!?;'
_CUT_CLAUSE = '，、,：:'
_POINT_JUNK_CHARS = 8


class SummaryPayloadError(ValueError):
    """模型回答不是可用摘要；field 指出是哪一项不合格。"""

    def __init__(self, message: str, field: str | None = None, **details):
        super().__init__(message)
        self.field = field
        self.details = details


def build_summary_system_prompt(target_language: str = 'zh') -> str:
    """summary-v3 的系统指令；target_language 只区分 zh 与显式语言名。"""
    language = SUMMARY_LANGUAGE if target_language == 'zh' else target_language
    return '\n'.join([
        f'你是一个资讯精读引擎，为手机端资讯列表生成结构化摘要与全文提炼。输入是一条资讯的标题、摘要，可能还有原文正文（原文可能是英文），用{language}输出严格 JSON。',
        '要求：',
        '1. 只输出一个 JSON 对象，不要 Markdown 代码块、不要解释、不要任何前后缀。字段固定为：',
        '   {"tldr": string, "points": string[], "why": string, "detail": {"basis": "fullText"|"summary", "sections": [{"h": string, "p": string}]}}',
        f'2. tldr：结论，一到三句话，不超过 {SUMMARY_TLDR_MAX} 个字，直接给事实或结论，不要「本文介绍了」这类套话。',
        f'3. points：{SUMMARY_POINTS_MIN} 到 {SUMMARY_POINTS_MAX} 条要点，每条 {SUMMARY_POINT_MIN}-{SUMMARY_POINT_MAX} 个字（含标点），按重要性排序。',
        '   每条必须是一个写完整的短句：宁可换个更短的表达，也不要写到一半被截断，不要从句套从句。',
        '   必须保留原文里的具体数字、百分比、金额、模型名、公司名、产品名、数据集名、版本号、时间；',
        '   宁可写满 5 条，也不要把多条信息压成一句空话；没有把握的细节不要写，不要编造。',
        '4. why：2-3 句话说明这条为什么值得关心（读者是做 AI 工程、前端与投资的人），不要复述要点。',
        '5. detail：分段提炼，sections 是 3 到 6 段，每段 {"h": 小标题, "p": 正文}。',
        f'   有原文正文时 basis 写 "fullText"：按原文写 3-6 段，覆盖背景、核心内容、关键数据、影响或限制等不同侧面；每段 {DETAIL_SECTION_MIN}-{DETAIL_SECTION_MAX} 个字，全部段落合计 {DETAIL_TOTAL_MIN}-{DETAIL_TOTAL_MAX} 个字。',
        f'   只有摘要、没有正文时 basis 写 "summary"：恰好 3 段，每段 {DETAIL_SUMMARY_SECTION_MIN}-{DETAIL_SECTION_MAX} 个字，合计 {DETAIL_SUMMARY_TOTAL_MIN}-900 个字，只写摘要里已经出现的信息，不要补充背景知识；信息不够就写短一点，最低 {DETAIL_SUMMARY_TOTAL_MIN} 字，绝对不要编造。',
        f'   h 不超过 {DETAIL_HEADING_MAX} 个字，直接写小标题（如「背景」「核心内容」「关键数据」「影响」「限制」），不要编号、不要冒号。',
        '   p 是成段的完整句子，段内不要换行、不要列表符号；',
        '   p 要保留原文里的具体数字、百分比、金额、模型名、公司名、数据集名、版本号、日期，一条事实一句；',
        '   信息不够就写短一点、宁可 3 段也不凑数；绝对不要编造输入里没有的数字、结论或引述。',
        '6. 纯文本：不要 Markdown 语法（**、#、-、表格、代码块），不要 emoji，不要客套话和形容词堆砌。',
                '7. 无论原文是英文、日文还是中文，全部内容用简体中文：tldr、points、why、detail 的 h 与 p 都不许整句英文；'
        '专有名词保留原文写法（如 GPT-5、Claude Code、SWE-bench），其余一律用中文。',
    ])


def build_summary_repair(with_detail: bool = True) -> str:
    """解析失败后的那次重试附带的修复指令。"""
    detail = (f'、detail（{{basis, sections}}，{DETAIL_DEFAULTS["sections_min"]}-{DETAIL_DEFAULTS["sections_max"]} 段，'
              '每段 {h, p}）') if with_detail else ''
    text = (
        '上一次输出不合格（不是合法 JSON，或 tldr/要点/提炼字段超出规定）。\n'
        f'这次只输出一个 JSON 对象本身，字段为 tldr（字符串）、points（字符串数组，{SUMMARY_POINTS_MIN}-{SUMMARY_POINTS_MAX} 条）、why（字符串）'
        f'{detail}，不要代码块与解释。\n'
        f'tldr 不超过 {SUMMARY_TLDR_MAX} 个字；每条要点 {SUMMARY_POINT_MIN}-{SUMMARY_POINT_MAX} 个字。'
        '两者都必须是完整短句，保留原文的具体数字与专有名词。\n'
        '无论原文是什么语言，全部字段（tldr、points、why、detail 的 h 与 p）必须用简体中文；'
        '只有专有名词、模型名、版本号、代码与数据集名保留原文，不要整句英文。'
    )
    if with_detail:
        text += (f'\ndetail.sections 每段 p 是 {DETAIL_SECTION_MIN}-{DETAIL_SECTION_MAX} 个字的完整段落（没有正文时至少 {DETAIL_SUMMARY_TOTAL_MIN} 字），'
                 f'h 不超过 {DETAIL_HEADING_MAX} 个字，有正文时全部段落合计 {DETAIL_TOTAL_MIN}-{DETAIL_TOTAL_MAX} 个字。')
    return text


def _clip_prompt(text: str, limit: int = SUMMARY_INPUT_MAX) -> str:
    """把一条 prompt 压到主机桥的 maxChars 以内；截断处留一句说明。

    原文抓满 20000 字时，标题 + 原文 + 摘要 + 修复指令会超过桥的 20000 字上限，
    整条被拒（`pocket-llm/too-long`，重试也一样）。宁肯少给模型几百字，也不要
    让一条摘要白跑。
    """
    value = str(text or '')
    if len(value) <= limit:
        return value
    note = '\n\n（原文过长，以上为截断后的内容；请只依据已给出的文字写摘要与提炼。）'
    return _clip_at_boundary(value, limit - len(note), limit // 3) + note


def build_summary_messages(title: str, text: str, body: str = '', repair: bool = False) -> str:
    """一条 user 消息的正文：标题 +（可选）原文 + 摘要，重试时追加修复指令。"""
    parts = []
    clean_title = (title or '').strip()
    if clean_title:
        parts.append(f'标题：{clean_title}')
    article = (body or '').strip()
    if article:
        parts.append(f'原文：{article}')
    parts.append(f'正文：{(text or "").strip()}')
    head = '\n'.join(parts)
    return f'{head}\n\n{build_summary_repair()}' if repair else head


def _extract_json_object(raw: str) -> dict:
    """从模型回答里取出最外层的 JSON 对象（容忍代码块与前后废话）。"""
    text = str(raw or '').strip()
    start, end = text.find('{'), text.rfind('}')
    if start < 0 or end <= start:
        raise SummaryPayloadError('model answer contains no JSON object')
    candidates = [
        re.sub(r'^```(?:json)?\s*', '', text, flags=re.I).strip().removesuffix('```').strip(),
        text[start:end + 1],
    ]
    for candidate in candidates:
        try:
            value = json.loads(candidate)
        except json.JSONDecodeError:
            continue
        if isinstance(value, dict):
            return value
    raise SummaryPayloadError('model answer is not valid JSON')


def _tidy_cut(value: str) -> str:
    """截断后去掉悬空的分隔符，保留句末标点。"""
    return re.sub(r'[，、,：:；;]+$', '', value).strip()


def _clip_at_boundary(text: str, limit: int, min_chars: int = SUMMARY_POINT_MIN) -> str:
    """按句末 → 分句 → 空格的顺序截断，避免把数字/专名切成两半。"""
    if len(text) <= limit:
        return text
    window = text[:limit]
    for marks in (_CUT_SENTENCE, _CUT_CLAUSE, ' '):
        best = -1
        for mark in marks:
            best = max(best, window.rfind(mark))
        if best >= min_chars - 1:
            return _tidy_cut(window[:best + 1])
    return text[:limit].strip()


# 摘要与全文提炼必须出中文（用户口径：AI 摘要、AI 全文提炼都要是中文）。
# 判据刻意宽松：模型名/数据集名/数字占掉的字符不算「英文」——一句话里只要有一个
# 汉字（「与」「和」也算）就认；一个汉字都没有、又长到像一句话的，才判成整句英文。
SUMMARY_CJK_MIN_CHARS = 1
SUMMARY_LATIN_MIN_CHARS = 12


def cjk_chars(text: str) -> int:
    return sum(1 for char in str(text or '') if '\u4e00' <= char <= '\u9fff')


def latin_chars(text: str) -> int:
    return sum(1 for char in str(text or '') if char.isascii() and char.isalpha())


def is_chinese(text: str) -> bool:
    """够不够「中文」：至少有一个汉字，或者是短到不像句子的片段。

    反例（该重试）：「OpenAI releases GPT-6 with faster inference」；
    正例：「Claude Opus 4.5 发布，SWE-bench 得分 80.9%」。
    """
    value = str(text or '')
    if cjk_chars(value) >= SUMMARY_CJK_MIN_CHARS:
        return True
    return latin_chars(value) < SUMMARY_LATIN_MIN_CHARS


def _clip_chars(text: str, limit: int) -> str:
    """按上限截断，尽量落在自然边界（tldr 用）。"""
    return _clip_at_boundary(text, limit, limit // 3)


def _clip_point(text: str, limit: int = SUMMARY_POINT_LIMIT) -> str:
    """按解析上限截断一条要点。"""
    return _clip_at_boundary(text, limit, SUMMARY_POINT_MIN)


def _split_point(value: str, limit: int = SUMMARY_POINT_LIMIT,
                 min_chars: int = SUMMARY_POINT_MIN) -> list[str] | None:
    """超长要点在分句处拆成两条完整短句；拆不出就返回 None。"""
    chars = list(value)
    if len(chars) <= limit:
        return None
    for at in range(min(limit, len(chars) - 2), min_chars - 1, -1):
        if chars[at] not in _CUT_CLAUSE:
            continue
        head = ''.join(chars[:at]).strip()
        tail = ''.join(chars[at + 1:]).strip()
        if len(head) >= min_chars and len(tail) >= min_chars:
            return [head, tail]
    return None


def _clean_point(value) -> str:
    """清洗一条要点：去 Markdown/列表符号/emoji，过滤碎片。"""
    if not isinstance(value, str):
        return ''
    text = re.sub(r'^\s*(?:[-*•·]|\d{1,2}[.、)])\s*', '', _plain_text(value)).strip()
    return '' if len(text) < _POINT_JUNK_CHARS else text


def parse_summary_answer(raw: str, cfg: dict | None = None, basis: str | None = None,
                         strict: bool = True, require_detail: bool = False) -> dict:
    """解析并归一化一次模型回答；不合格抛 SummaryPayloadError。

    strict（第一次尝试）：tldr 超过 SUMMARY_TLDR_MAX 直接判失败，交给重试；
    require_detail：detail 不可用时同样判失败。最后一次尝试用宽松模式：
    tldr 按边界截断，detail 不合格就只丢 detail，不丢整条摘要。
    """
    value = _extract_json_object(raw)
    tldr = _plain_text(value.get('tldr'))
    if not tldr:
        raise SummaryPayloadError('summary has no tldr', 'tldr')
    if not is_chinese(tldr):
        raise SummaryPayloadError(
            f'summary tldr is not Chinese (cjk chars {cjk_chars(tldr)}); '
            'write every field in Simplified Chinese', 'tldr')
    if strict and len(tldr) > SUMMARY_TLDR_MAX:
        raise SummaryPayloadError(
            f'summary tldr has {len(tldr)} characters; the limit is {SUMMARY_TLDR_MAX}',
            'tldr', chars=len(tldr))
    raw_points = value.get('points') if isinstance(value.get('points'), list) else []
    cleaned = []
    for entry in raw_points:
        point = _clean_point(entry)
        if point:
            cleaned.append(point)
        if len(cleaned) >= SUMMARY_POINTS_MAX:
            break
    expanded: list[str] = []
    for point in cleaned:
        if len(point) > SUMMARY_POINT_LIMIT and len(expanded) + 2 <= SUMMARY_POINTS_MAX:
            split = _split_point(point)
            if split is not None:
                expanded.extend(split)
                continue
        expanded.append(point)
    points = [_clip_point(point) for point in expanded[:SUMMARY_POINTS_MAX]]
    if any(not is_chinese(point) for point in points):
        raise SummaryPayloadError('summary has a point that is not Chinese', 'points')
    if len(points) < SUMMARY_POINTS_MIN:
        raise SummaryPayloadError(
            f'summary has {len(points)} usable point(s); {SUMMARY_POINTS_MIN} are required', 'points')
    why = _plain_text(value.get('why'))
    if not why:
        raise SummaryPayloadError('summary has no why', 'why')
    if not is_chinese(why):
        raise SummaryPayloadError('summary why is not Chinese', 'why')
    detail = validate_detail(value.get('detail'), cfg, basis=basis)
    if detail is not None and any(not is_chinese(section['h']) or not is_chinese(section['p']) for section in detail['sections']):
        raise SummaryPayloadError('summary detail has a section that is not Chinese', 'detail')
    if detail is None and require_detail:
        raise SummaryPayloadError('summary has no usable detail block', 'detail')
    return {
        'tldr': _clip_chars(tldr, SUMMARY_TLDR_MAX),
        'points': points,
        'why': why,
        'detail': detail,
    }


class SummaryChannel:
    """本机 DSH 的 pocketLlm 通用模型桥（token → cookie → /api）。

    认证流程只发生在这一处：journal 里最新 token 换 /connect 的会话 cookie，
    401/403 时丢掉旧 cookie、重新取一次 token 再试一次，仍失败才抛 SummaryError。
    token 与 cookie 只留在内存里，日志最多打印 cookie 长度。
    """

    def __init__(self, base_url: str | None = None, unit: str | None = None,
                 token: str | None = None, timeout: int = SUMMARY_TIMEOUT):
        self.base_url = (base_url or DSH_BASE_URL).rstrip('/')
        self.unit = unit or DSH_UNIT
        self._token = token or os.environ.get('POCKET_DSH_TOKEN') or None
        self._cookie: str | None = None
        self.timeout = timeout
        self.calls = 0
        self.refreshes = 0

    def _launch_token(self) -> str:
        if self._token:
            return self._token
        done = None
        for executable in ('journalctl', '/usr/bin/journalctl'):   # cron 的 PATH 可能很窄
            # 不能只读最后 2000 行：dsh-wallstreet 等插件会持续刷日志，服务
            # 启动时那行 token 很快被挤出尾部（2026-12-15 实测）。让 journalctl
            # 先按消息过滤，只取匹配行再取最后 20 条。
            try:
                done = subprocess.run([executable, '-u', self.unit, '--no-pager', '-o', 'cat', '--grep', 'dsh web: ', '-n', '20'],
                                      capture_output=True, text=True, timeout=20)
                break
            except FileNotFoundError:
                continue
            except (OSError, subprocess.SubprocessError) as exc:
                raise SummaryError(f'journalctl 不可用（{type(exc).__name__}）') from None
        if done is None:
            raise SummaryError('找不到 journalctl')
        found = re.findall(r'dsh web: https?://[^\s]*[?&]token=([^\s&"]+)', done.stdout or '')
        if not found:
            raise SummaryError(f'journal 里没有 {self.unit} 的 dsh web token 行')
        self._token = found[-1]
        return self._token

    def _refresh_cookie(self) -> None:
        token = self._launch_token()
        url = f'{self.base_url}/connect?token={urllib.parse.quote(token)}&interactions=none'
        opener = urllib.request.build_opener(_NoRedirect)
        try:
            with opener.open(url, timeout=15) as response:
                status, headers = response.status, response.headers
        except urllib.error.HTTPError as error:
            status, headers = error.code, error.headers
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise SummaryError(f'/connect 连接失败（{type(exc).__name__}）') from None
        if status not in (200, 302):
            raise SummaryError(f'/connect HTTP {status}')
        pairs = [value.split(';', 1)[0].strip()
                 for value in (headers.get_all('Set-Cookie') or []) if '=' in value]
        if not pairs:
            raise SummaryError('/connect 没有返回会话 cookie')
        self._cookie = '; '.join(pairs)
        self.refreshes += 1
        print(f'[summary] 已取得 cookie（len={len(self._cookie)}）', file=sys.stderr)

    def call(self, method: str, args: dict) -> object:
        """调用一个 Remote 方法；401/403 自动刷新 cookie 并重试一次。"""
        for attempt in (0, 1):
            if self._cookie is None:
                self._refresh_cookie()
            try:
                return self._post(method, args)
            except _Unauthorized:
                if attempt == 1:
                    raise SummaryError('鉴权失败（401/403），刷新 cookie 后仍失败') from None
                self._cookie = None
        raise SummaryError('鉴权失败（401/403）')

    def info(self) -> dict:
        """桥的可用性、路由与限额。"""
        value = self.call('info', {})
        return value if isinstance(value, dict) else {}

    def complete(self, system: str, messages: list[dict],
                 max_output_tokens: int | None = SUMMARY_MAX_OUTPUT_TOKENS) -> dict:
        """一次模型调用：系统指令 + 消息 → {text, usage, finish}。"""
        args = {'system': system, 'messages': messages}
        if max_output_tokens is not None:
            args['maxOutputTokens'] = max_output_tokens
        value = self.call('complete', args)
        return value if isinstance(value, dict) else {}

    def _post(self, method: str, args: dict) -> object:
        body = {'type': 'client-request', 'rpcId': str(uuid.uuid4()),
                'method': f'pocketLlm/{method}', 'payload': {'args': args}}
        request = urllib.request.Request(
            f'{self.base_url}/api/pocketLlm/{method}',
            data=json.dumps(body, ensure_ascii=False).encode('utf-8'),
            headers={'content-type': 'application/json', 'cookie': self._cookie or ''},
            method='POST',
        )
        self.calls += 1
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                raw = response.read().decode('utf-8')
        except urllib.error.HTTPError as error:
            if error.code in (401, 403):
                raise _Unauthorized() from None
            raise SummaryError(f'{method} HTTP {error.code}') from None
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise SummaryError(f'{method} 请求失败（{type(exc).__name__}）') from None
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            raise SummaryError(f'{method} 响应不是 JSON') from None
        result = payload.get('result') if isinstance(payload, dict) else None
        if not isinstance(result, dict):
            raise SummaryError(f'{method} 响应缺少 result')
        if result.get('ok') is True:
            return result.get('value')
        error = result.get('error') if isinstance(result.get('error'), dict) else {}
        raise SummaryError(f"{method} 失败：{error.get('code') or 'unknown'} {error.get('message') or ''}".strip())


def _bridge_info(client: SummaryChannel | None, configured: str) -> str:
    """优先用桥自报的模型（info.model），拿不到再用 interests.json 的配置值。"""
    if client is None:
        return configured
    try:
        info = client.info()
    except SummaryError as exc:
        print(f'[warn] [summary] 主机模型桥不可用：{exc}', file=sys.stderr)
        raise
    if info.get('available') is not True:
        raise SummaryError(f"主机模型桥不可用（{info.get('reason') or 'unknown'}）")
    live = info.get('model')
    if isinstance(live, str) and live.strip():
        if live != configured:
            print(f'[warn] [summary] interests.json 的 summary.model={configured} 与主机实际模型 {live} 不一致，按主机模型记录',
                  file=sys.stderr)
        return live.strip()
    return configured


# ── 原文抓取（标准库 urllib + html.parser）──────────────────────────────────────
# 只为「全文提炼」服务：拿到多少算多少，失败静默返回 None，由调用方降级成
# basis=summary，绝不因为一个站点反爬就把整条流水线拖停。
class _ArticleParser(HTMLParser):
    """把 HTML 按块聚合成纯文本：丢掉脚本/样式/导航/页眉页脚/侧栏/表单。

    块级标签（p/div/h1/li/br/…）结束就落一段，段内空白压成一个空格；整页重复的
    块（页脚免责声明、面包屑）只保留第一次出现。宁可少几段，也不要导航菜单进正文。
    """

    SKIP = frozenset({'script', 'style', 'noscript', 'nav', 'header', 'footer', 'aside',
                      'form', 'svg', 'iframe', 'canvas', 'template', 'button', 'select'})
    BLOCK = frozenset({'p', 'div', 'section', 'article', 'main', 'li', 'br', 'h1', 'h2', 'h3',
                       'h4', 'h5', 'h6', 'blockquote', 'pre', 'td', 'th', 'tr', 'ul', 'ol',
                       'dd', 'dt', 'figcaption', 'hr', 'table'})

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._skip = 0
        self._buf: list[str] = []
        self._blocks: list[str] = []

    def handle_starttag(self, tag, attrs):        # noqa: D102 - HTMLParser 协议
        tag = tag.lower()
        if tag in self.SKIP:
            self._skip += 1
        elif tag in self.BLOCK:
            self._flush()

    def handle_startendtag(self, tag, attrs):     # noqa: D102 - <br/>、<img/>
        if tag.lower() in self.BLOCK:
            self._flush()

    def handle_endtag(self, tag):                 # noqa: D102
        tag = tag.lower()
        if tag in self.SKIP:
            if self._skip:
                self._skip -= 1
        elif tag in self.BLOCK:
            self._flush()

    def handle_data(self, data):                  # noqa: D102
        if self._skip or not data.strip():
            return
        self._buf.append(data)

    def _flush(self) -> None:
        if not self._buf:
            return
        text = ' '.join(''.join(self._buf).split())
        self._buf = []
        if text:
            self._blocks.append(text)

    def text(self) -> str:
        """落最后一段、去重后按换行拼接。"""
        self._flush()
        seen, out = set(), []
        for block in self._blocks:
            if len(block) < 2 or block in seen:
                continue
            seen.add(block)
            out.append(block)
        return '\n'.join(out)


def _charset_of(content_type: str, head: bytes) -> str:
    """从 Content-Type 或 <meta charset> 猜编码；猜不到按 UTF-8（errors=replace 兜底）。"""
    match = re.search(r'charset=([\w-]+)', content_type or '', re.I)
    if match:
        return match.group(1)
    match = re.search(rb'charset=["\']?([\w-]+)', head or b'', re.I)
    if match:
        try:
            return match.group(1).decode('ascii', 'ignore')
        except Exception:
            return 'utf-8'
    return 'utf-8'


def fetch_article(url: str, max_chars: int = DETAIL_DEFAULTS['max_chars'],
                  timeout: int = DETAIL_DEFAULTS['fetch_timeout']) -> str | None:
    """抓一篇原文并转成纯文本；任何失败（网络/状态码/空壳页）都静默返回 None。

    20000 字上限、6 秒超时、正常 UA；只读 800KB，避免把一个视频站整页拖下来。
    """
    if not isinstance(url, str):
        return None
    target = url.strip()
    if target.lower().startswith('http://'):
        # arXiv 的 feed 给的是 http:// 链接，实测 403；主站都是 https，统一升级。
        target = 'https://' + target[7:]
    if not target.lower().startswith('https://'):
        return None
    request = urllib.request.Request(target, headers={
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,text/plain;q=0.8,*/*;q=0.5',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    })
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            status = getattr(response, 'status', 0) or 0
            if status not in (0, 200):
                return None
            content_type = (response.headers.get('Content-Type') or '').lower()
            content_encoding = (response.headers.get('Content-Encoding') or '').lower()
            raw = response.read(800_000)
    except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError, TimeoutError):
        return None
    except Exception:                                  # noqa: BLE001 - 抓取永远不该抛
        return None
    if not raw:
        return None
    if 'gzip' in content_encoding:
        try:
            raw = gzip.decompress(raw)
        except OSError:
            return None
    try:
        document = raw.decode(_charset_of(content_type, raw[:4096]), errors='replace')
    except LookupError:
        document = raw.decode('utf-8', errors='replace')
    if not document.strip():
        return None
    head = document[:2000].lower()
    if 'html' in content_type or '<html' in head or '<p' in head or '<div' in head:
        parser = _ArticleParser()
        try:
            parser.feed(document)
            parser.close()
        except Exception:                              # noqa: BLE001 - 坏 HTML 当抓取失败
            return None
        text = parser.text()
    else:                                              # 纯文本 / markdown 源
        text = '\n'.join(line.strip() for line in document.splitlines() if line.strip())
    if len(text) < DETAIL_MIN_BODY:
        return None                                    # 反爬壳页 / 只有导航的页面
    return text[:max(1, int(max_chars))].rstrip()


# ── aiDetail：分段校验（3-6 段、h ≤ 8 字、p 120-300 字、总字数 700-1500）──────────
_MARKUP_RE = re.compile(r'\*\*|__|~~|`{1,3}')
_LIST_RE = re.compile(r'^\s*(?:[-*•·]|\d{1,2}[.、)])\s*', re.M)
_HEADING_RE = re.compile(r'^\s{0,3}#{1,6}\s*', re.M)
_QUOTE_RE = re.compile(r'^\s*>\s?', re.M)
_EMOJI_RE = re.compile('[\U0001F000-\U0001FAFF\u2600-\u27BF\uFE0F\u200D\u2B00-\u2BFF]')


def _plain_text(value) -> str:
    """纯文本化：去 Markdown 标记、列表符号、引用号与 emoji，空白压成一个空格。"""
    text = str(value or '')
    text = _MARKUP_RE.sub('', text)
    text = _HEADING_RE.sub('', text)
    text = _LIST_RE.sub('', text)
    text = _QUOTE_RE.sub('', text)
    text = _EMOJI_RE.sub('', text)
    return re.sub(r'\s+', ' ', text).strip()


def _clip_plain(text: str, limit: int) -> str:
    """按句末 → 分句 → 空格的顺序截断，避免把数字/专名切成两半。"""
    if len(text) <= limit:
        return text
    window = text[:limit]
    for marks in ('。！？!?', '；;', '，、,：:'):
        cut = max(window.rfind(mark) for mark in marks)
        if cut >= limit // 3:
            return window[:cut + 1].strip()
    cut = window.rfind(' ')
    if cut >= limit // 3:
        return window[:cut].strip()
    return window.strip()


def detail_config(cfg: dict | None = None) -> dict:
    """读 interests.json 的 detail 块；坏值逐项回退默认，enabled 可整块关掉。"""
    raw = (cfg or {}).get('detail')
    if not isinstance(raw, dict):
        raw = {}
    enabled = raw.get('enabled', DETAIL_DEFAULTS['enabled'])
    if not isinstance(enabled, bool):
        enabled = DETAIL_DEFAULTS['enabled']
    return {
        'enabled': enabled,
        'max_chars': _as_int(raw.get('max_chars'), DETAIL_DEFAULTS['max_chars'], 1000),
        'fetch_timeout': _as_int(raw.get('fetch_timeout'), DETAIL_DEFAULTS['fetch_timeout'], 1),
        'sections_min': _as_int(raw.get('sections_min'), DETAIL_DEFAULTS['sections_min'], 1),
        'sections_max': _as_int(raw.get('sections_max'), DETAIL_DEFAULTS['sections_max'], 1),
        'related_max': _as_int(raw.get('related_max'), DETAIL_DEFAULTS['related_max'], 0),
    }


def validate_detail(raw, cfg: dict | None = None, basis: str | None = None) -> dict | None:
    """校验模型返回的 detail：不合格返回 None（该条只保留 aiSummary，不写半成品）。

    basis 由调用方按「有没有抓到正文」决定，不信模型自报；p 超上限按自然边界截断，
    低于下限的段落直接丢掉（宁可少一段，不凑字数），最后再卡条数与总字数。
    """
    spec = detail_config(cfg)
    if not isinstance(raw, dict):
        return None
    entries = raw.get('sections')
    if not isinstance(entries, list):
        return None
    label = basis if basis in ('fullText', 'summary') else (
        'fullText' if raw.get('basis') == 'fullText' else 'summary')
    section_min = DETAIL_SECTION_MIN if label == 'fullText' else DETAIL_SUMMARY_SECTION_MIN
    total_min = DETAIL_TOTAL_MIN if label == 'fullText' else DETAIL_SUMMARY_TOTAL_MIN
    sections = []
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        heading = _plain_text(entry.get('h'))[:DETAIL_HEADING_MAX]
        body = _plain_text(entry.get('p'))
        if not heading or not body:
            continue
        # AI 全文提炼同样必须中文；英文段落直接判这条 detail 不合格。
        if not is_chinese(heading) or not is_chinese(body):
            return None
        if len(body) > DETAIL_SECTION_MAX:
            body = _clip_plain(body, DETAIL_SECTION_MAX)
        if len(body) < section_min:
            continue
        sections.append({'h': heading, 'p': body})
    if not spec['sections_min'] <= len(sections) <= spec['sections_max']:
        return None
    chars = sum(len(section['p']) for section in sections)
    # 超总字数时从尾部丢段，丢到下限为止（与插件侧 normalizeDetail 同一口径）。
    while len(sections) > spec['sections_min'] and chars > DETAIL_TOTAL_MAX:
        chars -= len(sections.pop()['p'])
    if not total_min <= chars <= DETAIL_TOTAL_MAX:
        return None
    return {'sections': sections, 'chars': chars, 'basis': label}


# ── related：只在本地候选里挑（本批 + 最近 30 批 history + 当日 arXiv）──────────
# 实体只认四类，且只有「具体」的那三类能单独撑起一条 related：
#   model    带版本号的模型/产品名（Gemini 4、Claude Opus 4.5、qwen4-max）→ 具体
#   dataset  数据集/基准/命名问题（SWE-bench、MMLU、Hadwiger）             → 具体
#   person   人名（Amodei、黄仁勋）                                       → 具体
#   company  公司/机构（Google、Anthropic、蚂蚁）                          → 弱
# 裸模型族名（Gemini、Claude）与 research/blog/ai/model/agent/update/release 这类
# 泛词都不是实体：它们只能凑出「同一档位的泛化词命中」，正是 2026-12-01 要治的病。
# 下面这张 stop 词表在编译期套在四条抽取路径（模型族 / 公司 / 数据集 / 人名）上，
# 任何一条路径都不可能把泛词变成实体。
_ENTITY_STOP = frozenset("""
a about after agi agent agentic agents ai all also an analysis and any api app
apps are article articles as at be been before being benchmark benchmarks best
between blog build by can code coding companies company could data dataset
datasets day deep developer developers dev did do does down during each engine
every feature features first for free from funding get good got guide had has
have how in into is it its just know last launch learn learning like llm llms
machine made make many market may might model models more most much must new
news next no not now of off on once one only open or other our out over own
paper papers part people per platform post posts preview product products
program release releases report reports research said same science sdk see
series service services should since so some source sources startup startups
still study studies such system systems take task tasks team teams tech
technology test tests than that the their them then there these they thing
think this those three through time to today tool tools top tutorial two under
update updates up us use used using version versions very via want was way we
week were what when where which while who why will with within work works world
would year you your
""".split())

# 归一化：key 去掉空格/下划线/连字符（qwen4-max ≡ Qwen4 Max），小写。
def _norm_key(text: str) -> str:
    return re.sub(r'[\s_\-]+', '', str(text).lower())


def _is_generic(word: str) -> bool:
    """泛词？stop 词表里的一律不当实体（编译期过滤别名与族名）。"""
    return str(word).strip().lower() in _ENTITY_STOP


# 模型/产品族：必须带版本号才算实体；裸族名是弱实体，同族版本冲突时还不作数。
_MODEL_FAMILIES = (
    'claude code', 'stable diffusion', 'chatgpt', 'claude', 'gemini', 'gemma',
    'gpt', 'qwen', 'llama', 'mistral', 'mixtral', 'deepseek', 'grok', 'kimi',
    'glm', 'minimax', 'hunyuan', 'ernie', 'doubao', 'seedream', 'seedance',
    'sora', 'veo', 'imagen', 'midjourney', 'kling', 'hailuo', 'vidu', 'pika',
    'nemotron', 'jamba', 'olmo', 'step',
)
# 族名和版本号之间、版本号之后允许出现的档位词（Claude Opus 4.5 / Gemini 3.8 Flash）。
_MODEL_QUALIFIERS = ('opus|sonnet|haiku|thinking|reasoner|preview|instruct|omni|'
                     'ultra|turbo|premier|flash|nano|lite|mini|plus|max|air|pro|'
                     'chat|high|low')
# 族名太像日常词的，要求上下文里有模型语境才认（「Step 3: 装依赖」不是 Step 5 模型）。
_MODEL_CONTEXT = {
    'step': re.compile(r'模型|旗舰|发布|预览|参数|开源|性能|model|release|preview|benchmark',
                       re.I),
}
_MODEL_CONTEXT_WINDOW = 24
# 短且像日常词的英文别名只在原样大写时才算（Meta / Apple / Runway）。
_CASE_SENSITIVE_ALIASES = frozenset({'meta', 'apple', 'tesla', 'intel', 'arm', 'runway'})

_MODEL_TAIL_RE = re.compile(
    r'[-_.\s]*'
    r'(?:(' + _MODEL_QUALIFIERS + r')[-_.\s]+)?'
    r'(?:(' + _MODEL_QUALIFIERS + r')[-_.\s]+)?'
    r'v?[-_.\s]*(?-i:([A-Z]))?'
    r'(\d{1,2}(?:\.\d{1,2}){0,2})(?![\d.])'
    r'(?:[-\s]*(' + _MODEL_QUALIFIERS + r'))?',
    re.I)


class Entity(NamedTuple):
    """一条实体：key 用于交集，label 是表里的写法（reason 直接读它）。"""

    key: str
    label: str
    kind: str
    family: str = ''      # 仅 model：族名，用于「同族不同版本」冲突判断
    version: str = ''     # 仅 model：归一化版本号（4.0 → 4、K2 → k2）

    @property
    def specific(self) -> bool:
        """能不能单独撑起一条 related：带版本模型名 / 数据集 / 人名。"""
        return (self.kind in ('dataset', 'person')
                or (self.kind == 'model' and bool(self.version)))

    @property
    def rank(self) -> int:
        """reason 取 rank 最高的一条，排序也用它：人名 > 数据集 > 带版本模型 > 裸族名 > 公司。"""
        if self.kind == 'person':
            return 4
        if self.kind == 'dataset':
            return 3
        if self.kind == 'model':
            return 2 if self.version else 1
        return 0


def _alias_regex(alias: str) -> re.Pattern:
    """别名 → 正则：ASCII 两端加词边界（不被更长的词/数字吞掉），中文按原文匹配。"""
    body = r'\s+'.join(re.escape(part) for part in alias.split())
    head = r'(?<![A-Za-z0-9])' if alias[0].isascii() and alias[0].isalnum() else ''
    tail = r'(?![A-Za-z0-9])' if alias[-1].isascii() and alias[-1].isalnum() else ''
    flags = 0 if alias.lower() in _CASE_SENSITIVE_ALIASES else re.IGNORECASE
    return re.compile(head + body + tail, flags)


# (key, kind, aliases)：同一家的中英文名共用一个 key，否则「Google（谷歌）」会被
# 算成两个实体，两家公司就能凑够「≥2 个实体」的门槛。
_COMPANY_ROWS = (
    ('google', 'company', ('Google', '谷歌')),
    ('deepmind', 'company', ('Google DeepMind', 'DeepMind')),
    ('openai', 'company', ('OpenAI',)),
    ('anthropic', 'company', ('Anthropic',)),
    ('microsoft', 'company', ('Microsoft', '微软')),
    ('meta', 'company', ('Meta',)),
    ('nvidia', 'company', ('NVIDIA', 'Nvidia', '英伟达')),
    ('apple', 'company', ('Apple', '苹果')),
    ('amazon', 'company', ('Amazon', '亚马逊')),
    ('tesla', 'company', ('Tesla', '特斯拉')),
    ('xai', 'company', ('xAI',)),
    ('bytedance', 'company', ('ByteDance', '字节跳动', '字节')),
    ('alibaba', 'company', ('Alibaba', '阿里巴巴', '阿里')),
    ('tencent', 'company', ('Tencent', '腾讯')),
    ('baidu', 'company', ('Baidu', '百度')),
    ('ant', 'company', ('Ant Group', '蚂蚁集团', '蚂蚁')),
    ('huawei', 'company', ('Huawei', '华为')),
    ('xiaomi', 'company', ('Xiaomi', '小米')),
    ('samsung', 'company', ('Samsung', '三星')),
    ('qualcomm', 'company', ('Qualcomm', '高通')),
    ('intel', 'company', ('Intel', '英特尔')),
    ('huggingface', 'company', ('Hugging Face', 'HuggingFace')),
    ('github', 'company', ('GitHub',)),
    ('figma', 'company', ('Figma',)),
    ('vercel', 'company', ('Vercel',)),
    ('databricks', 'company', ('Databricks',)),
    ('palantir', 'company', ('Palantir',)),
    ('scaleai', 'company', ('Scale AI',)),
    ('midjourney', 'company', ('Midjourney',)),
    ('stability', 'company', ('Stability AI',)),
    ('runway', 'company', ('Runway',)),
    ('elevenlabs', 'company', ('ElevenLabs',)),
    ('moonshot', 'company', ('Moonshot AI', '月之暗面')),
    ('minimax', 'company', ('MiniMax', '稀宇科技')),
    ('zhipu', 'company', ('智谱AI', '智谱')),
    ('stepfun', 'company', ('StepFun', '阶跃星辰')),
    ('sensetime', 'company', ('SenseTime', '商汤')),
    ('megvii', 'company', ('Megvii', '旷视')),
    ('baichuan', 'company', ('百川智能', '百川')),
    ('zeroone', 'company', ('零一万物',)),
    ('deepseek', 'company', ('DeepSeek', '深度求索')),
    ('openbmb', 'company', ('面壁智能', '面壁', 'OpenBMB')),
    ('shanghailab', 'company', ('上海人工智能实验室',)),
)
# 数据集/基准/命名问题：Hadwiger 是数学猜想的名字，和 SWE-bench 同类——专名，不是泛词。
_DATASET_ROWS = (
    ('swe-bench', 'dataset', ('SWE-bench', 'SWE-Bench', 'swebench')),
    ('swe-gym', 'dataset', ('SWE-Gym',)),
    ('swe-lancer', 'dataset', ('SWE-Lancer',)),
    ('mmlu', 'dataset', ('MMLU',)),
    ('gsm8k', 'dataset', ('GSM8K', 'GSM-8K')),
    ('hellaswag', 'dataset', ('HellaSwag',)),
    ('arc-agi', 'dataset', ('ARC-AGI', 'ARC AGI')),
    ('gpqa', 'dataset', ('GPQA',)),
    ('mmmu', 'dataset', ('MMMU',)),
    ('humaneval', 'dataset', ('HumanEval', 'Human-Eval')),
    ('mbpp', 'dataset', ('MBPP',)),
    ('livecodebench', 'dataset', ('LiveCodeBench',)),
    ('bigbench', 'dataset', ('BIG-bench', 'BIG bench')),
    ('tau-bench', 'dataset', ('TAU-bench', 'tau2-bench')),
    ('webarena', 'dataset', ('WebArena',)),
    ('osworld', 'dataset', ('OSWorld', 'OS-World')),
    ('terminal-bench', 'dataset', ('Terminal-Bench',)),
    ('lmarena', 'dataset', ('LMArena', 'Chatbot Arena')),
    ('math-500', 'dataset', ('MATH-500',)),
    ('olympiadbench', 'dataset', ('OlympiadBench',)),
    ('browsecomp', 'dataset', ('BrowseComp',)),
    ('mle-bench', 'dataset', ('MLE-bench',)),
    ('bfcl', 'dataset', ('BFCL',)),
    ('simplebench', 'dataset', ('SimpleBench',)),
    ('agieval', 'dataset', ('AGIEval',)),
    ('cmmlu', 'dataset', ('CMMLU',)),
    ('ceval', 'dataset', ('C-Eval',)),
    ('superclue', 'dataset', ('SuperCLUE',)),
    ('mteb', 'dataset', ('MTEB',)),
    ('hadwiger', 'dataset', ('Hadwiger',)),
)
_PERSON_ROWS = (
    ('amodei', 'person', ('Amodei',)),
    ('altman', 'person', ('Altman', '奥尔特曼', '奥特曼')),
    ('brockman', 'person', ('Brockman', '布罗克曼')),
    ('musk', 'person', ('Musk', '马斯克')),
    ('huang', 'person', ('黄仁勋', 'Jensen Huang')),
    ('hassabis', 'person', ('Hassabis', '哈萨比斯')),
    ('sutskever', 'person', ('Sutskever', '苏茨克维', '伊利亚')),
    ('karpathy', 'person', ('Karpathy', '卡帕西')),
    ('lecun', 'person', ('LeCun', '杨立昆')),
    ('hinton', 'person', ('Hinton', '辛顿')),
    ('nadella', 'person', ('Nadella', '纳德拉')),
    ('pichai', 'person', ('Pichai', '皮查伊')),
    ('zuckerberg', 'person', ('Zuckerberg', '扎克伯格')),
    ('tim-cook', 'person', ('Tim Cook',)),
    ('fei-fei-li', 'person', ('Fei-Fei Li', '李飞飞')),
    ('andrew-ng', 'person', ('Andrew Ng', '吴恩达')),
    ('yang-zhilin', 'person', ('杨植麟',)),
    ('liang-wenfeng', 'person', ('梁文锋',)),
    ('kai-fu-lee', 'person', ('李开复',)),
)
_ENTITY_ALIASES = tuple(
    (alias, _alias_regex(alias), Entity(f'{kind}:{_norm_key(key)}', alias, kind))
    for rows in (_COMPANY_ROWS, _DATASET_ROWS, _PERSON_ROWS)
    for key, kind, aliases in rows
    for alias in aliases
    if not _is_generic(alias)
)

_BENCH_TOKEN_RE = re.compile(
    r'(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)*[-\s]?[Bb]ench)(?![A-Za-z0-9])')


def _normalize_version(raw: str) -> str:
    """4.0 → 4、2.0.0 → 2；3.8 / 4.5 / K2 原样保留（版本不相交才算两张皮）。"""
    parts = str(raw).split('.')
    while len(parts) > 1 and parts[-1] in ('0', ''):
        parts.pop()
    return '.'.join(parts).lower()


def _pick_non_overlapping(hits: list[tuple[int, int, Entity]]) -> list[Entity]:
    """长别名优先：被更长命中盖住的位置不再单算一条（阿里巴巴 ≠ 阿里 + 阿里巴巴）。"""
    spans: list[tuple[int, int]] = []
    picked: list[Entity] = []
    for start, end, entity in sorted(hits, key=lambda hit: (-(hit[1] - hit[0]), hit[0])):
        if any(start < other_end and other_start < end for other_start, other_end in spans):
            continue
        spans.append((start, end))
        picked.append(entity)
    return picked


def _model_entities(text: str) -> list[Entity]:
    """带版本号的模型/产品名；同族裸名单独一条（弱实体，见 _related_shared）。"""
    versioned: list[tuple[int, int, Entity]] = []
    bare: list[tuple[int, int, Entity]] = []
    for family in _MODEL_FAMILIES:
        if _is_generic(family):
            continue
        # 结尾只挡字母不挡数字：qwen4 / GPT-5 / llama3 的族名与版本是连着的。
        pattern = (r'(?<![A-Za-z0-9])'
                   + r'[\s-]+'.join(re.escape(word) for word in family.split())
                   + r'(?![A-Za-z])')
        family_key = _norm_key(family)
        guard = _MODEL_CONTEXT.get(family)
        for match in re.finditer(pattern, text, re.IGNORECASE):
            if guard and not guard.search(
                    text[max(0, match.start() - _MODEL_CONTEXT_WINDOW):
                         match.end() + _MODEL_CONTEXT_WINDOW]):
                continue                               # 「Step 3: 装依赖」不是模型
            bare.append((match.start(), match.end(),
                         Entity(f'model:{family_key}',
                                re.sub(r'\s+', ' ', text[match.start():match.end()]).strip(),
                                'model', family_key)))
            tail = _MODEL_TAIL_RE.match(text, match.end())
            if not tail:
                continue
            label = re.sub(r'\s+', ' ', text[match.start():tail.end()]).strip()
            versioned.append((match.start(), tail.end(),
                              Entity(f'model:{_norm_key(label)}', label, 'model',
                                     family_key,
                                     _normalize_version((tail.group(3) or '') + tail.group(4)))))
    return _pick_non_overlapping(versioned) + _pick_non_overlapping(bare)


def _table_entities(text: str) -> list[Entity]:
    """公司/机构、数据集/基准、人名：表驱动的专名。"""
    hits = [(match.start(), match.end(), entity)
            for alias, pattern, entity in _ENTITY_ALIASES
            for match in pattern.finditer(text)]
    return _pick_non_overlapping(hits)


def _bench_entities(text: str) -> list[Entity]:
    """兜底：没进表但长成 X-bench 的基准名（Vending-Bench 这种）。"""
    hits = []
    for match in _BENCH_TOKEN_RE.finditer(text):
        label = re.sub(r'\s+', ' ', match.group(1)).strip()
        hits.append((match.start(), match.end(),
                     Entity(f'dataset:{_norm_key(label)}', label, 'dataset')))
    return _pick_non_overlapping(hits)


def extract_entities(text: str) -> dict[str, Entity]:
    """抽实体：{key: Entity}。只认四类，泛词在编译期已被 stop 表挡掉。"""
    raw = str(text or '')
    found: dict[str, Entity] = {}
    if not raw:
        return found
    for entity in _model_entities(raw) + _table_entities(raw) + _bench_entities(raw):
        found.setdefault(entity.key, entity)
    return found


def _related_text(item: dict) -> str:
    """参与实体匹配的文本：标题 + 摘要前 160 字（与旧实现同口径）。"""
    return f"{item.get('title') or ''} {str(item.get('summary') or '')[:160]}"


def _related_shared(anchor_entities: dict[str, Entity],
                    candidate_entities: dict[str, Entity]) -> list[Entity]:
    """两条内容共享的实体；同族但版本完全不相交时，裸族名不算命中。

    Gemini 4 的报道 vs Gemini 3.8 的报道：族名相同、版本互斥，不是同题，
    所以连「裸 Gemini」这条弱实体也不认——线上那三条泛词命中就是这么掉的。
    """
    anchor_versions: dict[str, set[str]] = {}
    candidate_versions: dict[str, set[str]] = {}
    for entities, bucket in ((anchor_entities, anchor_versions),
                             (candidate_entities, candidate_versions)):
        for entity in entities.values():
            if entity.kind == 'model' and entity.version:
                bucket.setdefault(entity.family, set()).add(entity.version)
    conflicts = {family for family, versions in candidate_versions.items()
                 if anchor_versions.get(family)
                 and not (anchor_versions[family] & versions)}
    shared = []
    for key, entity in anchor_entities.items():
        if key not in candidate_entities:
            continue
        if entity.kind == 'model' and not entity.version and entity.family in conflicts:
            continue
        shared.append(entity)
    return sorted(shared, key=lambda entity: (-entity.rank, entity.label))


def _related_qualifies(shared: list[Entity]) -> bool:
    """命中门槛：≥1 个具体实体，或 ≥2 个共享实体；只共享一个公司名不算。"""
    return any(entity.specific for entity in shared) or len(shared) >= 2


def _related_reason(shared: list[Entity]) -> str:
    """reason 直接由命中的实体生成，不写「都提到 x、y」。"""
    best = shared[0]
    if best.kind == 'person':
        return f'同一作者 {best.label} 的另一篇'
    if best.kind == 'dataset':
        return f'同一数据集 {best.label}'
    if best.kind == 'model':
        return f'同为 {best.label} 的报道' if best.version else f'同一模型族：{best.label}'
    partners = [entity.label for entity in shared
                if entity.kind == 'company' and entity.key != best.key][:1]
    if partners:
        return f'同一赛道：{best.label}、{partners[0]}'
    return f'同一机构：{best.label}'


def related_tier(item: dict, cfg: dict) -> int:
    """来源档位：official/paper=3、media=2、social=1；未登记源按 default 当 media。"""
    kind = source_kind(str(item.get('source') or ''), cfg)
    return DETAIL_TIER.get(kind or '', DETAIL_TIER['media'])


def build_related(anchor: dict, pool: list[dict], cfg: dict | None = None,
                  limit: int | None = None) -> list[dict]:
    """给一条原文挑延伸阅读：同 id 排除、档位 ≥ 原文、实体按 D5.1-D5.4 命中。

    命中门槛：共享 ≥1 个具体实体（带版本模型名/数据集/人名），或 ≥2 个共享实体；
    只共享一个公司名不算。排序：具体实体多 → 命中实体多 → 档位高 → 新者优先。
    凑不够就返回短的（0 条也行），宁缺毋滥。
    """
    cfg = cfg or {}
    spec = detail_config(cfg)
    limit = spec['related_max'] if limit is None else max(0, int(limit))
    if limit <= 0:
        return []
    anchor_id = str(anchor.get('id') or '')
    anchor_tier = related_tier(anchor, cfg)
    anchor_entities = extract_entities(_related_text(anchor))
    if not anchor_entities:
        return []
    picked: dict[str, dict] = {}
    for candidate in pool:
        if not isinstance(candidate, dict):
            continue
        candidate_id = str(candidate.get('id') or '')
        if not candidate_id or candidate_id == anchor_id:
            continue
        title = str(candidate.get('title') or '').strip()
        url = str(candidate.get('url') or '').strip()
        if not title or not url or title == str(anchor.get('title') or '').strip():
            continue
        if url in picked:
            continue
        tier = related_tier(candidate, cfg)
        if tier < anchor_tier:
            continue                                   # 来源档位不得低于原文
        shared = _related_shared(anchor_entities,
                                 extract_entities(_related_text(candidate)))
        if not _related_qualifies(shared):
            continue
        stamp = _parse_stamp(candidate.get('publishedAt'))
        picked[url] = {
            'title': title[:120],
            'url': url,
            'source': str(candidate.get('source') or ''),
            'publishedAt': str(candidate.get('publishedAt') or ''),
            'reason': _related_reason(shared),
            '_specific': sum(1 for entity in shared if entity.specific),
            '_shared': len(shared),
            '_tier': tier,
            '_stamp': stamp.timestamp() if stamp else 0.0,
        }
    ordered = sorted(picked.values(),
                     key=lambda e: (-e['_specific'], -e['_shared'], -e['_tier'],
                                    -e['_stamp'], e['title']))
    return [{key: value for key, value in entry.items() if not key.startswith('_')}
            for entry in ordered[:limit]]


def history_items(limit: int = DETAIL_RELATED_BATCHES) -> list[dict]:
    """最近 limit 批 history 的全部条目（最新批次在前）；坏文件跳过、不报错。"""
    root = history_dir()
    if not root or not os.path.isdir(root):
        return []
    files = sorted((path for path in glob.glob(os.path.join(root, '*.json'))
                    if os.path.basename(path) != 'index.json'), reverse=True)
    out: list[dict] = []
    read_batches = 0
    for path in files:
        if read_batches >= limit:
            break
        try:
            with open(path, encoding='utf-8') as handle:
                batch = json.load(handle)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        read_batches += 1
        for entry in (batch.get('items') if isinstance(batch, dict) else None) or []:
            if isinstance(entry, dict):
                out.append(entry)
    return out


def related_pool(items: list[dict], cfg: dict | None = None) -> list[dict]:
    """延伸阅读候选池：本批条目 + 最近 30 批 history；当日 arXiv 已在本轮候选里。"""
    seen: set[str] = set()
    pool: list[dict] = []

    def add(entry) -> None:
        if not isinstance(entry, dict):
            return
        key = str(entry.get('id') or '') or str(entry.get('url') or '')
        if not key or key in seen:
            return
        seen.add(key)
        pool.append(entry)

    for item in items:
        add(item)
    for entry in history_items(DETAIL_RELATED_BATCHES):
        add(entry)
    return pool


def attach_related(items: list[dict], cfg: dict | None = None,
                   pool: list[dict] | None = None) -> dict:
    """给每条入选条目写 related（没有合格候选就不写这个字段，不凑数）。"""
    spec = detail_config(cfg)
    stats = {'candidates': 0, 'written': 0, 'links': 0}
    if not spec['enabled'] or spec['related_max'] <= 0:
        return stats
    candidates = pool if pool is not None else related_pool(items, cfg)
    stats['candidates'] = len(candidates)
    for item in items:
        related = build_related(item, candidates, cfg)
        if related:
            item['related'] = related
            stats['written'] += 1
            stats['links'] += len(related)
    print(f"[related] 写入 {stats['written']} 条 / 关联 {stats['links']} / "
          f"候选 {stats['candidates']} 条", file=sys.stderr)
    return stats


def generate_summaries(items: list[dict], cfg: dict | None = None, client: SummaryChannel | None = None,
                       dry_run: bool = False) -> dict:
    """给最终入选的条目补 aiSummary 与 aiDetail；失败只影响该条，返回统计给日志/测试用。

    统计字段：enabled / limit / generated（本次真的调模型成功的条数）/
    cached（命中缓存）/ failed（调用或校验失败）/ skipped（空正文、预算用尽）/
    elapsed（秒）/ model；detail_* 与 fetch_* 是全文提炼那一层自己的计数。
    """
    spec = summary_config(cfg)
    limit = min(len(items), spec['max_items']) if spec['max_items'] > 0 else len(items)
    dspec = detail_config(cfg)
    stats = {'enabled': spec['enabled'], 'limit': limit, 'generated': 0, 'cached': 0,
             'failed': 0, 'skipped': 0, 'elapsed': 0.0, 'model': spec['model'],
             'model_calls': 0, 'fetch_ok': 0, 'fetch_total': 0, 'detail_generated': 0,
             'detail_cached': 0, 'detail_failed': 0}
    if not spec['enabled']:
        print('[summary] 未启用（interests.json summary.enabled=false）', file=sys.stderr)
        return stats
    if limit == 0:
        print('[summary] 没有可摘要的条目（summary.max_items=0 或本轮 0 条）', file=sys.stderr)
        return stats
    if dry_run:
        print(f'[summary] 将生成 {limit} 条摘要，dry-run 跳过（不调用模型）', file=sys.stderr)
        if dspec['enabled']:
            print(f'[detail] dry-run：{limit} 条将抓原文并提炼（跳过，不联网）', file=sys.stderr)
        return stats

    started = time.time()
    cache = prune_summary_cache(_summary_cache_entries())
    channel = client
    model = spec['model']
    try:
        if channel is None:
            channel = SummaryChannel()
        model = _bridge_info(channel, spec['model'])
    except SummaryError as exc:
        print(f'[warn] [summary] 本轮跳过摘要：{exc}', file=sys.stderr)
        stats['failed'] = limit
        stats['elapsed'] = time.time() - started
        return stats

    for index, item in enumerate(items[:limit]):
        if time.time() - started > SUMMARY_BUDGET:
            stats['skipped'] += limit - index
            print(f'[warn] [summary] 时间预算 {SUMMARY_BUDGET}s 用尽，剩余 {limit - index} 条跳过', file=sys.stderr)
            break
        title = str(item.get('title') or '')
        text = str(item.get('summary') or '')
        if not text.strip():
            stats['skipped'] += 1
            continue
        body = None
        if dspec['enabled']:
            url = str(item.get('url') or '').strip()
            if url:
                stats['fetch_total'] += 1
                body = fetch_article(url, max_chars=dspec['max_chars'],
                                     timeout=dspec['fetch_timeout'])
                if body:
                    stats['fetch_ok'] += 1
        basis = 'fullText' if body else 'summary'
        key = summary_cache_key(title, text, spec['prompt_version'], body or '')
        cached = cache.get(key)
        if isinstance(cached, dict):
            summary = validate_summary(cached.get('summary'))
            if summary is not None:
                item['aiSummary'] = ai_summary_payload(summary, str(cached.get('model') or model),
                                                       str(cached.get('at') or now().isoformat()))
                if dspec['enabled']:
                    detail = validate_detail(cached.get('detail'), cfg, basis=basis)
                    if detail is not None:
                        item['aiDetail'] = detail
                        stats['detail_cached'] += 1
                    else:
                        stats['detail_failed'] += 1
                stats['cached'] += 1
                continue
        # 一次模型调用 → 本文件解析；失败时最多再调一次（第二次带修复指令）。
        system = build_summary_system_prompt()
        parsed = None
        parse_rounds = 0
        last_error = None
        for _call_round in range(2):
            user_text = _clip_prompt(build_summary_messages(title, text, body or '', repair=parse_rounds > 0))
            messages = [{'role': 'user', 'content': [{'type': 'text', 'text': user_text}]}]
            stats['model_calls'] += 1
            try:
                value = channel.complete(system, messages)
            except SummaryError as exc:
                print(f'[warn] [summary] 调用失败 id={item.get("id")}：{exc}'
                      f'{"（重试一次）" if _call_round == 0 else ""}', file=sys.stderr)
                continue
            raw = value.get('text') if isinstance(value, dict) else None
            if not isinstance(raw, str) or not raw.strip():
                last_error = '返回值不是可用摘要（空回答）'
                print(f'[warn] [summary] 返回值不可用 id={item.get("id")}（重试一次）',
                      file=sys.stderr)
                parse_rounds += 1
                continue
            try:
                parsed = parse_summary_answer(raw, cfg, basis=basis,
                                              strict=(parse_rounds == 0),
                                              require_detail=(parse_rounds == 0 and dspec['enabled']))
                break
            except SummaryPayloadError as exc:
                last_error = exc
                if parse_rounds == 0:
                    print(f'[warn] [summary] 返回值不可用 id={item.get("id")}（重试一次）：{exc}',
                          file=sys.stderr)
                parse_rounds += 1
        if parsed is None:
            stats['failed'] += 1
            reason = (f'返回值不是可用摘要（{last_error}）'
                      if isinstance(last_error, SummaryPayloadError) else '模型调用失败或返回空')
            print(f'[warn] [summary] 生成失败 id={item.get("id")}：{reason}', file=sys.stderr)
            continue
        stamp = now().isoformat()
        item['aiSummary'] = ai_summary_payload(
            {'tldr': parsed['tldr'], 'points': parsed['points'], 'why': parsed['why']}, model, stamp)
        cache[key] = {'at': stamp, 'model': model, 'summary': {
            'tldr': parsed['tldr'], 'points': parsed['points'], 'why': parsed['why']}}
        if dspec['enabled']:
            detail = parsed.get('detail')
            if detail is None:
                stats['detail_failed'] += 1
                print(f'[warn] [detail] 提炼不合格 id={item.get("id")}（basis={basis}）',
                      file=sys.stderr)
            else:
                item['aiDetail'] = detail
                cache[key]['detail'] = detail
                stats['detail_generated'] += 1
        stats['generated'] += 1

    stats['elapsed'] = time.time() - started
    if stats['generated'] or stats['cached']:
        try:
            save_summary_cache(cache)
        except OSError as exc:
            print(f'[warn] [summary] 缓存写入失败：{type(exc).__name__}', file=sys.stderr)
    print(f"[summary] 生成 {stats['generated']} 条 / 命中缓存 {stats['cached']} 条 / "
          f"失败 {stats['failed']} 条 / 模型调用 {stats['model_calls']} 次 / "
          f"耗时 {stats['elapsed']:.1f} s", file=sys.stderr)
    if dspec['enabled']:
        print(f"[detail] 抓取 ok/fail {stats['fetch_ok']}/{stats['fetch_total']} · "
              f"生成 {stats['detail_generated']} · 缓存 {stats['detail_cached']} · "
              f"失败 {stats['detail_failed']} · 耗时 {stats['elapsed']:.1f} s", file=sys.stderr)
    return stats


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='生成兴趣摘要 digest.json')
    parser.add_argument('--dry-run', action='store_true',
                        help='只抓取、打分、打印排序；不写 digest.json / history / state')
    parser.add_argument('--evaluate', action='store_true',
                        help='对比 baseline 与 MMR 多样性重排的指标；不写任何文件')
    parser.add_argument('--evaluate-history', type=int, default=0, metavar='N',
                        help='回放最近 N 批已发布内容，打印多样性指标')
    args = parser.parse_args(argv)

    cfg = load_config()
    cfg = apply_source_overrides(cfg, load_source_overrides())
    if args.evaluate_history:
        return evaluate_history(args.evaluate_history, cfg)
    items, sources = collect_items(cfg)

    # R3：抓取时算的 score 只用于第一道过滤（0 分不入候选）；这里用「历史 + 本批」
    # 语料补 IDF、扣负向词，重算最终相关性。扣到 0 的条目等同不相关，先剔掉再排序。
    hist_titles = history_titles()
    score_stats = rescore_items(items, cfg, hist_titles)
    items, negative_dropped = drop_irrelevant(items)
    _log_idf(score_stats)
    _log_negative(score_stats)
    if negative_dropped:
        dropped_ids = ', '.join(str(it.get('id')) for it in negative_dropped[:5])
        print(f'[neg] 相关性扣到 0，剔出候选 {len(negative_dropped)} 条：{dropped_ids}'
              f'{" …" if len(negative_dropped) > 5 else ""}', file=sys.stderr)

    # 源权重、新鲜度、三项归一化与加权 rank；stats 只用于日志。
    rank_stats: dict = {}
    rank_items(items, cfg, stats=rank_stats)
    _log_rank(rank_stats)
    engagement = apply_engagement(items, cfg)
    if engagement.get('shown'):
        print(f"[engage] 曝光 {engagement['shown']} 条 / 已读 {engagement['reads']} 条；"
              f"来源系数 {len(engagement.get('source') or {})} 个、方向系数 {len(engagement.get('topic') or {})} 个",
              file=sys.stderr)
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
    # R4：比例阈值按语言/来源类型分档，所以要把 cfg 传下去（dedup_threshold）。
    unique, groups = dedup_titles(unique, cfg)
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

    # 第八批：内容驱动的节奏。state['pending'] 存上一轮没发出去的候选，
    # 本轮按「高分 / 攒够 / 超时」决定发不发；不发就继续排队。
    pending = [it for it in (state.get('pending') or []) if isinstance(it, dict)]
    max_items = int(cfg['quotas']['max_items'])
    combined = merge_pending(pending, picked, max_items)
    baseline = combined
    combined = diversify_slate(combined, unique, cfg)
    assign_tiers(combined, cfg)
    if args.evaluate:
        _print_metrics('baseline', baseline, cfg)
        _print_metrics('mmr', combined, cfg)
        _print_preview(combined)
        print('[eval] --evaluate：不写 digest.json / history / state')
        return 0
    go, why = publish_decision(combined, state)
    if not args.dry_run:
        if not go:
            state['pending'] = [slim_item(it) for it in combined][:PENDING_MAX]
            save_state(state)
            print(f'[hold] {why}；累计 {len(combined)} 条待发', file=sys.stderr)
            return 0
        picked = combined
        state.pop('pending', None)
        print(f'[publish] {why}', file=sys.stderr)
    else:
        picked = combined
        print(f'[dry-run] 推送决策：{"发" if go else "等"}（{why}）')

    if args.dry_run:
        generate_summaries(picked, cfg, dry_run=True)
        _print_sources(sources)
        print(f'[dry-run] 候选 {len(items)} 条 → id 去重后 {merged_total} 条'
              f' → 同事件合并后 {merged_count} 条（跨批次再剔 {len(cross_hits)} 条）'
              f' → 按已推送/配额两轮筛后 {len(picked)} 条；'
              f'未写 digest.json / history / state')
        print('[info] ' + _dist_line('入选新鲜度', [float(it.get('freshness') or 0) for it in picked]))
        _print_preview(picked)
        _print_distribution(picked, cfg)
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

    # AI 中文摘要：只给最终入选的条目补 aiSummary；任何一条失败都不影响整批。
    # 这里再兜一层：摘要阶段自己出意外（配置/通道/未知异常）也不能拖垮发布。
    try:
        generate_summaries(picked, cfg)
    except Exception as exc:  # noqa: BLE001 - 摘要永远不是发布的必要条件
        print(f'[warn] [summary] 摘要阶段异常，本轮按无摘要发布：{type(exc).__name__}: {exc}',
              file=sys.stderr)

    # 延伸阅读：不调外部搜索，只在本批 + 最近 30 批 history 里按实体交集挑；
    # 出意外就当没有 related，不影响 aiSummary/aiDetail 与整批发布。
    try:
        attach_related(picked, cfg)
    except Exception as exc:  # noqa: BLE001 - 同上，related 不是发布的必要条件
        print(f'[warn] [related] 延伸阅读异常，本轮不写 related：{type(exc).__name__}: {exc}',
              file=sys.stderr)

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
    state['last_publish'] = stamped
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
    path = _secret_path()
    if path:
        return path
    path = ''.join(random.choice(string.ascii_lowercase + string.digits) for _ in range(20))
    cfg_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'publish.json')
    with open(cfg_path, 'w', encoding='utf-8') as f:
        json.dump({'path': path}, f)
    os.chmod(cfg_path, 0o600)
    return path


if __name__ == '__main__':
    sys.exit(main())
def _clip_chars(text: str, limit: int) -> str:
    """按上限截断，尽量落在自然边界（tldr 用）。"""
    return _clip_at_boundary(text, limit, limit // 3)


def _clip_point(text: str, limit: int = SUMMARY_POINT_LIMIT) -> str:
    """按解析上限截断一条要点。"""
    return _clip_at_boundary(text, limit, SUMMARY_POINT_MIN)


def _split_point(value: str, limit: int = SUMMARY_POINT_LIMIT,
                 min_chars: int = SUMMARY_POINT_MIN) -> list[str] | None:
    """超长要点在分句处拆成两条完整短句；拆不出就返回 None。"""
    chars = list(value)
    if len(chars) <= limit:
        return None
    for at in range(min(limit, len(chars) - 2), min_chars - 1, -1):
        if chars[at] not in _CUT_CLAUSE:
            continue
        head = ''.join(chars[:at]).strip()
        tail = ''.join(chars[at + 1:]).strip()
        if len(head) >= min_chars and len(tail) >= min_chars:
            return [head, tail]
    return None


def _clean_point(value) -> str:
    """清洗一条要点：去 Markdown/列表符号/emoji，过滤碎片。"""
    if not isinstance(value, str):
        return ''
    text = re.sub(r'^\s*(?:[-*•·]|\d{1,2}[.、)])\s*', '', _plain_text(value)).strip()
    return '' if len(text) < _POINT_JUNK_CHARS else text


def parse_summary_answer(raw: str, cfg: dict | None = None, basis: str | None = None,
                         strict: bool = True, require_detail: bool = False) -> dict:
    """解析并归一化一次模型回答；不合格抛 SummaryPayloadError。

    strict（第一次尝试）：tldr 超过 SUMMARY_TLDR_MAX 直接判失败，交给重试；
    require_detail：detail 不可用时同样判失败。最后一次尝试用宽松模式：
    tldr 按边界截断，detail 不合格就只丢 detail，不丢整条摘要。
    """
    value = _extract_json_object(raw)
    tldr = _plain_text(value.get('tldr'))
    if not tldr:
        raise SummaryPayloadError('summary has no tldr', 'tldr')
    if not is_chinese(tldr):
        raise SummaryPayloadError(
            f'summary tldr is not Chinese (cjk chars {cjk_chars(tldr)}); '
            'write every field in Simplified Chinese', 'tldr')
    if strict and len(tldr) > SUMMARY_TLDR_MAX:
        raise SummaryPayloadError(
            f'summary tldr has {len(tldr)} characters; the limit is {SUMMARY_TLDR_MAX}',
            'tldr', chars=len(tldr))
    raw_points = value.get('points') if isinstance(value.get('points'), list) else []
    cleaned = []
    for entry in raw_points:
        point = _clean_point(entry)
        if point:
            cleaned.append(point)
        if len(cleaned) >= SUMMARY_POINTS_MAX:
            break
    expanded: list[str] = []
    for point in cleaned:
        if len(point) > SUMMARY_POINT_LIMIT and len(expanded) + 2 <= SUMMARY_POINTS_MAX:
            split = _split_point(point)
            if split is not None:
                expanded.extend(split)
                continue
        expanded.append(point)
    points = [_clip_point(point) for point in expanded[:SUMMARY_POINTS_MAX]]
    if any(not is_chinese(point) for point in points):
        raise SummaryPayloadError('summary has a point that is not Chinese', 'points')
    if len(points) < SUMMARY_POINTS_MIN:
        raise SummaryPayloadError(
            f'summary has {len(points)} usable point(s); {SUMMARY_POINTS_MIN} are required', 'points')
    why = _plain_text(value.get('why'))
    if not why:
        raise SummaryPayloadError('summary has no why', 'why')
    if not is_chinese(why):
        raise SummaryPayloadError('summary why is not Chinese', 'why')
    detail = validate_detail(value.get('detail'), cfg, basis=basis)
    if detail is not None and any(not is_chinese(section['h']) or not is_chinese(section['p']) for section in detail['sections']):
        raise SummaryPayloadError('summary detail has a section that is not Chinese', 'detail')
    if detail is None and require_detail:
        raise SummaryPayloadError('summary has no usable detail block', 'detail')
    return {
        'tldr': _clip_chars(tldr, SUMMARY_TLDR_MAX),
        'points': points,
        'why': why,
        'detail': detail,
    }


class SummaryChannel:
    """本机 DSH 的 pocketLlm 通用模型桥（token → cookie → /api）。

    认证流程只发生在这一处：journal 里最新 token 换 /connect 的会话 cookie，
    401/403 时丢掉旧 cookie、重新取一次 token 再试一次，仍失败才抛 SummaryError。
    token 与 cookie 只留在内存里，日志最多打印 cookie 长度。
    """

    def __init__(self, base_url: str | None = None, unit: str | None = None,
                 token: str | None = None, timeout: int = SUMMARY_TIMEOUT):
        self.base_url = (base_url or DSH_BASE_URL).rstrip('/')
        self.unit = unit or DSH_UNIT
        self._token = token or os.environ.get('POCKET_DSH_TOKEN') or None
        self._cookie: str | None = None
        self.timeout = timeout
        self.calls = 0
        self.refreshes = 0

    def _launch_token(self) -> str:
        if self._token:
            return self._token
        done = None
        for executable in ('journalctl', '/usr/bin/journalctl'):   # cron 的 PATH 可能很窄
            # 不能只读最后 2000 行：dsh-wallstreet 等插件会持续刷日志，服务
            # 启动时那行 token 很快被挤出尾部（2026-12-15 实测）。让 journalctl
            # 先按消息过滤，只取匹配行再取最后 20 条。
            try:
                done = subprocess.run([executable, '-u', self.unit, '--no-pager', '-o', 'cat', '--grep', 'dsh web: ', '-n', '20'],
                                      capture_output=True, text=True, timeout=20)
                break
            except FileNotFoundError:
                continue
            except (OSError, subprocess.SubprocessError) as exc:
                raise SummaryError(f'journalctl 不可用（{type(exc).__name__}）') from None
        if done is None:
            raise SummaryError('找不到 journalctl')
        found = re.findall(r'dsh web: https?://[^\s]*[?&]token=([^\s&"]+)', done.stdout or '')
        if not found:
            raise SummaryError(f'journal 里没有 {self.unit} 的 dsh web token 行')
        self._token = found[-1]
        return self._token

    def _refresh_cookie(self) -> None:
        token = self._launch_token()
        url = f'{self.base_url}/connect?token={urllib.parse.quote(token)}&interactions=none'
        opener = urllib.request.build_opener(_NoRedirect)
        try:
            with opener.open(url, timeout=15) as response:
                status, headers = response.status, response.headers
        except urllib.error.HTTPError as error:
            status, headers = error.code, error.headers
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise SummaryError(f'/connect 连接失败（{type(exc).__name__}）') from None
        if status not in (200, 302):
            raise SummaryError(f'/connect HTTP {status}')
        pairs = [value.split(';', 1)[0].strip()
                 for value in (headers.get_all('Set-Cookie') or []) if '=' in value]
        if not pairs:
            raise SummaryError('/connect 没有返回会话 cookie')
        self._cookie = '; '.join(pairs)
        self.refreshes += 1
        print(f'[summary] 已取得 cookie（len={len(self._cookie)}）', file=sys.stderr)

    def call(self, method: str, args: dict) -> object:
        """调用一个 Remote 方法；401/403 自动刷新 cookie 并重试一次。"""
        for attempt in (0, 1):
            if self._cookie is None:
                self._refresh_cookie()
            try:
                return self._post(method, args)
            except _Unauthorized:
                if attempt == 1:
                    raise SummaryError('鉴权失败（401/403），刷新 cookie 后仍失败') from None
                self._cookie = None
        raise SummaryError('鉴权失败（401/403）')

    def info(self) -> dict:
        """桥的可用性、路由与限额。"""
        value = self.call('info', {})
        return value if isinstance(value, dict) else {}

    def complete(self, system: str, messages: list[dict],
                 max_output_tokens: int | None = SUMMARY_MAX_OUTPUT_TOKENS) -> dict:
        """一次模型调用：系统指令 + 消息 → {text, usage, finish}。"""
        args = {'system': system, 'messages': messages}
        if max_output_tokens is not None:
            args['maxOutputTokens'] = max_output_tokens
        value = self.call('complete', args)
        return value if isinstance(value, dict) else {}

    def _post(self, method: str, args: dict) -> object:
        body = {'type': 'client-request', 'rpcId': str(uuid.uuid4()),
                'method': f'pocketLlm/{method}', 'payload': {'args': args}}
        request = urllib.request.Request(
            f'{self.base_url}/api/pocketLlm/{method}',
            data=json.dumps(body, ensure_ascii=False).encode('utf-8'),
            headers={'content-type': 'application/json', 'cookie': self._cookie or ''},
            method='POST',
        )
        self.calls += 1
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                raw = response.read().decode('utf-8')
        except urllib.error.HTTPError as error:
            if error.code in (401, 403):
                raise _Unauthorized() from None
            raise SummaryError(f'{method} HTTP {error.code}') from None
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise SummaryError(f'{method} 请求失败（{type(exc).__name__}）') from None
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            raise SummaryError(f'{method} 响应不是 JSON') from None
        result = payload.get('result') if isinstance(payload, dict) else None
        if not isinstance(result, dict):
            raise SummaryError(f'{method} 响应缺少 result')
        if result.get('ok') is True:
            return result.get('value')
        error = result.get('error') if isinstance(result.get('error'), dict) else {}
        raise SummaryError(f"{method} 失败：{error.get('code') or 'unknown'} {error.get('message') or ''}".strip())


def _dsh_gateway_key() -> str:
    """本机 gw 网关的 key：环境变量优先，否则读 DSH 的 .credentials.yaml refs。

    只留在内存里，不打印；读不到返回空串（调用方当作通道不可用）。
    """
    key = os.environ.get('POCKET_DSH_GATEWAY_KEY') or os.environ.get('DSH_GATEWAY_KEY') or ''
    if key.strip():
        return key.strip()
    path = os.environ.get('DSH_CREDENTIALS_FILE', os.path.expanduser('~/.dsh/.credentials.yaml'))
    try:
        with open(path, encoding='utf-8') as handle:
            text = handle.read()
    except OSError:
        return ''
    try:
        import yaml  # type: ignore[import-not-found]
        data = yaml.safe_load(text)
        value = ((data or {}).get('refs') or {}).get('DSH_GATEWAY_KEY')
        return str(value).strip() if isinstance(value, str) else ''
    except Exception:                                  # noqa: BLE001 - 退回逐行解析
        match = re.search(r'^\s+DSH_GATEWAY_KEY:\s*["\']?([^\s"\']+)', text, re.M)
        return match.group(1).strip() if match else ''


class DirectSummaryChannel:
    """DSH 桥认证失败时的退路：直接调本机 OpenAI 兼容网关（同 profile 的 gw 路由）。

    DSH web 的 launch token 会在 Connection 热重载后失效，journal 里的旧行取不到
    当前值；桥日志/配置不变时模型仍可用，所以 digest 先走桥、失败再走这个网关。
    提示词、语言校验、缓存仍全部在 digest 这一层，网关只负责一次模型调用。
    """

    def __init__(self, base_url: str | None = None, key: str | None = None,
                 model: str | None = None, timeout: int = 180):
        self.base_url = (base_url or os.environ.get('POCKET_DSH_GATEWAY_URL')
                         or 'http://127.0.0.1:4010/v1').rstrip('/')
        self.key = key if key is not None else _dsh_gateway_key()
        self.model = model or 'deepseek-v4.1-flash'
        self.timeout = timeout

    def info(self) -> dict:
        if not self.key:
            return {'available': False, 'reason': '未找到 DSH_GATEWAY_KEY', 'model': self.model}
        return {'available': True, 'model': self.model}

    def complete(self, system: str, messages: list[dict],
                 max_output_tokens: int | None = SUMMARY_MAX_OUTPUT_TOKENS) -> dict:
        if not self.key:
            raise SummaryError('gw 网关不可用：未找到 DSH_GATEWAY_KEY')
        converted: list[dict] = []
        if system:
            converted.append({'role': 'system', 'content': system})
        for entry in messages or []:
            if not isinstance(entry, dict):
                continue
            role = entry.get('role')
            content = entry.get('content')
            if isinstance(content, list):
                text = ''.join(str(block.get('text') or '') for block in content
                               if isinstance(block, dict))
            else:
                text = str(content or '')
            if role in ('user', 'assistant'):
                converted.append({'role': role, 'content': text})
        payload = {'model': self.model, 'messages': converted, 'stream': False,
                   'max_tokens': int(max_output_tokens or SUMMARY_MAX_OUTPUT_TOKENS)}
        request = urllib.request.Request(
            f'{self.base_url}/chat/completions', data=json.dumps(payload).encode('utf-8'),
            headers={'Content-Type': 'application/json', 'Authorization': f'Bearer {self.key}'})
        try:
            with urllib.request.urlopen(request, timeout=self.timeout) as response:
                data = json.load(response)
        except urllib.error.HTTPError as exc:
            raise SummaryError(f'gw 网关 HTTP {exc.code}') from None
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            raise SummaryError(f'gw 网关连接失败（{type(exc).__name__}）') from None
        except (json.JSONDecodeError, UnicodeDecodeError):
            raise SummaryError('gw 网关返回不是 JSON') from None
        if not isinstance(data, dict):
            raise SummaryError('gw 网关返回格式不对')
        choices = data.get('choices')
        if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
            err = data.get('error')
            raise SummaryError('gw 网关没有返回 choices' if not err else 'gw 网关返回错误')
        message = choices[0].get('message')
        text = message.get('content') if isinstance(message, dict) else ''
        if not isinstance(text, str):
            text = ''
        usage = data.get('usage') if isinstance(data.get('usage'), dict) else None
        finish = str(choices[0].get('finish_reason') or '')
        return {'text': text, 'usage': usage, 'finish': finish}


def _bridge_info(client: SummaryChannel | None, configured: str) -> str:
    """优先用桥自报的模型（info.model），拿不到再用 interests.json 的配置值。"""
    if client is None:
        return configured
    try:
        info = client.info()
    except SummaryError as exc:
        print(f'[warn] [summary] 主机模型桥不可用：{exc}', file=sys.stderr)
        raise
    if info.get('available') is not True:
        raise SummaryError(f"主机模型桥不可用（{info.get('reason') or 'unknown'}）")
    live = info.get('model')
    if isinstance(live, str) and live.strip():
        if live != configured:
            print(f'[warn] [summary] interests.json 的 summary.model={configured} 与主机实际模型 {live} 不一致，按主机模型记录',
                  file=sys.stderr)
        return live.strip()
    return configured


# ── 原文抓取（标准库 urllib + html.parser）──────────────────────────────────────
# 只为「全文提炼」服务：拿到多少算多少，失败静默返回 None，由调用方降级成
# basis=summary，绝不因为一个站点反爬就把整条流水线拖停。
class _ArticleParser(HTMLParser):
    """把 HTML 按块聚合成纯文本：丢掉脚本/样式/导航/页眉页脚/侧栏/表单。

    块级标签（p/div/h1/li/br/…）结束就落一段，段内空白压成一个空格；整页重复的
    块（页脚免责声明、面包屑）只保留第一次出现。宁可少几段，也不要导航菜单进正文。
    """

    SKIP = frozenset({'script', 'style', 'noscript', 'nav', 'header', 'footer', 'aside',
                      'form', 'svg', 'iframe', 'canvas', 'template', 'button', 'select'})
    BLOCK = frozenset({'p', 'div', 'section', 'article', 'main', 'li', 'br', 'h1', 'h2', 'h3',
                       'h4', 'h5', 'h6', 'blockquote', 'pre', 'td', 'th', 'tr', 'ul', 'ol',
                       'dd', 'dt', 'figcaption', 'hr', 'table'})

    def __init__(self) -> None:
        super().__init__(convert_charrefs=True)
        self._skip = 0
        self._buf: list[str] = []
        self._blocks: list[str] = []

    def handle_starttag(self, tag, attrs):        # noqa: D102 - HTMLParser 协议
        tag = tag.lower()
        if tag in self.SKIP:
            self._skip += 1
        elif tag in self.BLOCK:
            self._flush()

    def handle_startendtag(self, tag, attrs):     # noqa: D102 - <br/>、<img/>
        if tag.lower() in self.BLOCK:
            self._flush()

    def handle_endtag(self, tag):                 # noqa: D102
        tag = tag.lower()
        if tag in self.SKIP:
            if self._skip:
                self._skip -= 1
        elif tag in self.BLOCK:
            self._flush()

    def handle_data(self, data):                  # noqa: D102
        if self._skip or not data.strip():
            return
        self._buf.append(data)

    def _flush(self) -> None:
        if not self._buf:
            return
        text = ' '.join(''.join(self._buf).split())
        self._buf = []
        if text:
            self._blocks.append(text)

    def text(self) -> str:
        """落最后一段、去重后按换行拼接。"""
        self._flush()
        seen, out = set(), []
        for block in self._blocks:
            if len(block) < 2 or block in seen:
                continue
            seen.add(block)
            out.append(block)
        return '\n'.join(out)


def _charset_of(content_type: str, head: bytes) -> str:
    """从 Content-Type 或 <meta charset> 猜编码；猜不到按 UTF-8（errors=replace 兜底）。"""
    match = re.search(r'charset=([\w-]+)', content_type or '', re.I)
    if match:
        return match.group(1)
    match = re.search(rb'charset=["\']?([\w-]+)', head or b'', re.I)
    if match:
        try:
            return match.group(1).decode('ascii', 'ignore')
        except Exception:
            return 'utf-8'
    return 'utf-8'


def fetch_article(url: str, max_chars: int = DETAIL_DEFAULTS['max_chars'],
                  timeout: int = DETAIL_DEFAULTS['fetch_timeout']) -> str | None:
    """抓一篇原文并转成纯文本；任何失败（网络/状态码/空壳页）都静默返回 None。

    20000 字上限、6 秒超时、正常 UA；只读 800KB，避免把一个视频站整页拖下来。
    """
    if not isinstance(url, str):
        return None
    target = url.strip()
    if target.lower().startswith('http://'):
        # arXiv 的 feed 给的是 http:// 链接，实测 403；主站都是 https，统一升级。
        target = 'https://' + target[7:]
    if not target.lower().startswith('https://'):
        return None
    request = urllib.request.Request(target, headers={
        'User-Agent': UA,
        'Accept': 'text/html,application/xhtml+xml,text/plain;q=0.8,*/*;q=0.5',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.8',
    })
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            status = getattr(response, 'status', 0) or 0
            if status not in (0, 200):
                return None
            content_type = (response.headers.get('Content-Type') or '').lower()
            content_encoding = (response.headers.get('Content-Encoding') or '').lower()
            raw = response.read(800_000)
    except (urllib.error.URLError, urllib.error.HTTPError, OSError, ValueError, TimeoutError):
        return None
    except Exception:                                  # noqa: BLE001 - 抓取永远不该抛
        return None
    if not raw:
        return None
    if 'gzip' in content_encoding:
        try:
            raw = gzip.decompress(raw)
        except OSError:
            return None
    try:
        document = raw.decode(_charset_of(content_type, raw[:4096]), errors='replace')
    except LookupError:
        document = raw.decode('utf-8', errors='replace')
    if not document.strip():
        return None
    head = document[:2000].lower()
    if 'html' in content_type or '<html' in head or '<p' in head or '<div' in head:
        parser = _ArticleParser()
        try:
            parser.feed(document)
            parser.close()
        except Exception:                              # noqa: BLE001 - 坏 HTML 当抓取失败
            return None
        text = parser.text()
    else:                                              # 纯文本 / markdown 源
        text = '\n'.join(line.strip() for line in document.splitlines() if line.strip())
    if len(text) < DETAIL_MIN_BODY:
        return None                                    # 反爬壳页 / 只有导航的页面
    return text[:max(1, int(max_chars))].rstrip()


# ── aiDetail：分段校验（3-6 段、h ≤ 8 字、p 120-300 字、总字数 700-1500）──────────
_MARKUP_RE = re.compile(r'\*\*|__|~~|`{1,3}')
_LIST_RE = re.compile(r'^\s*(?:[-*•·]|\d{1,2}[.、)])\s*', re.M)
_HEADING_RE = re.compile(r'^\s{0,3}#{1,6}\s*', re.M)
_QUOTE_RE = re.compile(r'^\s*>\s?', re.M)
_EMOJI_RE = re.compile('[\U0001F000-\U0001FAFF\u2600-\u27BF\uFE0F\u200D\u2B00-\u2BFF]')


def _plain_text(value) -> str:
    """纯文本化：去 Markdown 标记、列表符号、引用号与 emoji，空白压成一个空格。"""
    text = str(value or '')
    text = _MARKUP_RE.sub('', text)
    text = _HEADING_RE.sub('', text)
    text = _LIST_RE.sub('', text)
    text = _QUOTE_RE.sub('', text)
    text = _EMOJI_RE.sub('', text)
    return re.sub(r'\s+', ' ', text).strip()


def _clip_plain(text: str, limit: int) -> str:
    """按句末 → 分句 → 空格的顺序截断，避免把数字/专名切成两半。"""
    if len(text) <= limit:
        return text
    window = text[:limit]
    for marks in ('。！？!?', '；;', '，、,：:'):
        cut = max(window.rfind(mark) for mark in marks)
        if cut >= limit // 3:
            return window[:cut + 1].strip()
    cut = window.rfind(' ')
    if cut >= limit // 3:
        return window[:cut].strip()
    return window.strip()


def detail_config(cfg: dict | None = None) -> dict:
    """读 interests.json 的 detail 块；坏值逐项回退默认，enabled 可整块关掉。"""
    raw = (cfg or {}).get('detail')
    if not isinstance(raw, dict):
        raw = {}
    enabled = raw.get('enabled', DETAIL_DEFAULTS['enabled'])
    if not isinstance(enabled, bool):
        enabled = DETAIL_DEFAULTS['enabled']
    return {
        'enabled': enabled,
        'max_chars': _as_int(raw.get('max_chars'), DETAIL_DEFAULTS['max_chars'], 1000),
        'fetch_timeout': _as_int(raw.get('fetch_timeout'), DETAIL_DEFAULTS['fetch_timeout'], 1),
        'sections_min': _as_int(raw.get('sections_min'), DETAIL_DEFAULTS['sections_min'], 1),
        'sections_max': _as_int(raw.get('sections_max'), DETAIL_DEFAULTS['sections_max'], 1),
        'related_max': _as_int(raw.get('related_max'), DETAIL_DEFAULTS['related_max'], 0),
    }


def validate_detail(raw, cfg: dict | None = None, basis: str | None = None) -> dict | None:
    """校验模型返回的 detail：不合格返回 None（该条只保留 aiSummary，不写半成品）。

    basis 由调用方按「有没有抓到正文」决定，不信模型自报；p 超上限按自然边界截断，
    低于下限的段落直接丢掉（宁可少一段，不凑字数），最后再卡条数与总字数。
    """
    spec = detail_config(cfg)
    if not isinstance(raw, dict):
        return None
    entries = raw.get('sections')
    if not isinstance(entries, list):
        return None
    label = basis if basis in ('fullText', 'summary') else (
        'fullText' if raw.get('basis') == 'fullText' else 'summary')
    section_min = DETAIL_SECTION_MIN if label == 'fullText' else DETAIL_SUMMARY_SECTION_MIN
    total_min = DETAIL_TOTAL_MIN if label == 'fullText' else DETAIL_SUMMARY_TOTAL_MIN
    sections = []
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        heading = _plain_text(entry.get('h'))[:DETAIL_HEADING_MAX]
        body = _plain_text(entry.get('p'))
        if not heading or not body:
            continue
        # AI 全文提炼同样必须中文；英文段落直接判这条 detail 不合格。
        if not is_chinese(heading) or not is_chinese(body):
            return None
        if len(body) > DETAIL_SECTION_MAX:
            body = _clip_plain(body, DETAIL_SECTION_MAX)
        if len(body) < section_min:
            continue
        sections.append({'h': heading, 'p': body})
    if not spec['sections_min'] <= len(sections) <= spec['sections_max']:
        return None
    chars = sum(len(section['p']) for section in sections)
    # 超总字数时从尾部丢段，丢到下限为止（与插件侧 normalizeDetail 同一口径）。
    while len(sections) > spec['sections_min'] and chars > DETAIL_TOTAL_MAX:
        chars -= len(sections.pop()['p'])
    if not total_min <= chars <= DETAIL_TOTAL_MAX:
        return None
    return {'sections': sections, 'chars': chars, 'basis': label}


# ── related：只在本地候选里挑（本批 + 最近 30 批 history + 当日 arXiv）──────────
# 实体只认四类，且只有「具体」的那三类能单独撑起一条 related：
#   model    带版本号的模型/产品名（Gemini 4、Claude Opus 4.5、qwen4-max）→ 具体
#   dataset  数据集/基准/命名问题（SWE-bench、MMLU、Hadwiger）             → 具体
#   person   人名（Amodei、黄仁勋）                                       → 具体
#   company  公司/机构（Google、Anthropic、蚂蚁）                          → 弱
# 裸模型族名（Gemini、Claude）与 research/blog/ai/model/agent/update/release 这类
# 泛词都不是实体：它们只能凑出「同一档位的泛化词命中」，正是 2026-12-01 要治的病。
# 下面这张 stop 词表在编译期套在四条抽取路径（模型族 / 公司 / 数据集 / 人名）上，
# 任何一条路径都不可能把泛词变成实体。
_ENTITY_STOP = frozenset("""
a about after agi agent agentic agents ai all also an analysis and any api app
apps are article articles as at be been before being benchmark benchmarks best
between blog build by can code coding companies company could data dataset
datasets day deep developer developers dev did do does down during each engine
every feature features first for free from funding get good got guide had has
have how in into is it its just know last launch learn learning like llm llms
machine made make many market may might model models more most much must new
news next no not now of off on once one only open or other our out over own
paper papers part people per platform post posts preview product products
program release releases report reports research said same science sdk see
series service services should since so some source sources startup startups
still study studies such system systems take task tasks team teams tech
technology test tests than that the their them then there these they thing
think this those three through time to today tool tools top tutorial two under
update updates up us use used using version versions very via want was way we
week were what when where which while who why will with within work works world
would year you your
""".split())

# 归一化：key 去掉空格/下划线/连字符（qwen4-max ≡ Qwen4 Max），小写。
def _norm_key(text: str) -> str:
    return re.sub(r'[\s_\-]+', '', str(text).lower())


def _is_generic(word: str) -> bool:
    """泛词？stop 词表里的一律不当实体（编译期过滤别名与族名）。"""
    return str(word).strip().lower() in _ENTITY_STOP


# 模型/产品族：必须带版本号才算实体；裸族名是弱实体，同族版本冲突时还不作数。
_MODEL_FAMILIES = (
    'claude code', 'stable diffusion', 'chatgpt', 'claude', 'gemini', 'gemma',
    'gpt', 'qwen', 'llama', 'mistral', 'mixtral', 'deepseek', 'grok', 'kimi',
    'glm', 'minimax', 'hunyuan', 'ernie', 'doubao', 'seedream', 'seedance',
    'sora', 'veo', 'imagen', 'midjourney', 'kling', 'hailuo', 'vidu', 'pika',
    'nemotron', 'jamba', 'olmo', 'step',
)
# 族名和版本号之间、版本号之后允许出现的档位词（Claude Opus 4.5 / Gemini 3.8 Flash）。
_MODEL_QUALIFIERS = ('opus|sonnet|haiku|thinking|reasoner|preview|instruct|omni|'
                     'ultra|turbo|premier|flash|nano|lite|mini|plus|max|air|pro|'
                     'chat|high|low')
# 族名太像日常词的，要求上下文里有模型语境才认（「Step 3: 装依赖」不是 Step 5 模型）。
_MODEL_CONTEXT = {
    'step': re.compile(r'模型|旗舰|发布|预览|参数|开源|性能|model|release|preview|benchmark',
                       re.I),
}
_MODEL_CONTEXT_WINDOW = 24
# 短且像日常词的英文别名只在原样大写时才算（Meta / Apple / Runway）。
_CASE_SENSITIVE_ALIASES = frozenset({'meta', 'apple', 'tesla', 'intel', 'arm', 'runway'})

_MODEL_TAIL_RE = re.compile(
    r'[-_.\s]*'
    r'(?:(' + _MODEL_QUALIFIERS + r')[-_.\s]+)?'
    r'(?:(' + _MODEL_QUALIFIERS + r')[-_.\s]+)?'
    r'v?[-_.\s]*(?-i:([A-Z]))?'
    r'(\d{1,2}(?:\.\d{1,2}){0,2})(?![\d.])'
    r'(?:[-\s]*(' + _MODEL_QUALIFIERS + r'))?',
    re.I)


class Entity(NamedTuple):
    """一条实体：key 用于交集，label 是表里的写法（reason 直接读它）。"""

    key: str
    label: str
    kind: str
    family: str = ''      # 仅 model：族名，用于「同族不同版本」冲突判断
    version: str = ''     # 仅 model：归一化版本号（4.0 → 4、K2 → k2）

    @property
    def specific(self) -> bool:
        """能不能单独撑起一条 related：带版本模型名 / 数据集 / 人名。"""
        return (self.kind in ('dataset', 'person')
                or (self.kind == 'model' and bool(self.version)))

    @property
    def rank(self) -> int:
        """reason 取 rank 最高的一条，排序也用它：人名 > 数据集 > 带版本模型 > 裸族名 > 公司。"""
        if self.kind == 'person':
            return 4
        if self.kind == 'dataset':
            return 3
        if self.kind == 'model':
            return 2 if self.version else 1
        return 0


def _alias_regex(alias: str) -> re.Pattern:
    """别名 → 正则：ASCII 两端加词边界（不被更长的词/数字吞掉），中文按原文匹配。"""
    body = r'\s+'.join(re.escape(part) for part in alias.split())
    head = r'(?<![A-Za-z0-9])' if alias[0].isascii() and alias[0].isalnum() else ''
    tail = r'(?![A-Za-z0-9])' if alias[-1].isascii() and alias[-1].isalnum() else ''
    flags = 0 if alias.lower() in _CASE_SENSITIVE_ALIASES else re.IGNORECASE
    return re.compile(head + body + tail, flags)


# (key, kind, aliases)：同一家的中英文名共用一个 key，否则「Google（谷歌）」会被
# 算成两个实体，两家公司就能凑够「≥2 个实体」的门槛。
_COMPANY_ROWS = (
    ('google', 'company', ('Google', '谷歌')),
    ('deepmind', 'company', ('Google DeepMind', 'DeepMind')),
    ('openai', 'company', ('OpenAI',)),
    ('anthropic', 'company', ('Anthropic',)),
    ('microsoft', 'company', ('Microsoft', '微软')),
    ('meta', 'company', ('Meta',)),
    ('nvidia', 'company', ('NVIDIA', 'Nvidia', '英伟达')),
    ('apple', 'company', ('Apple', '苹果')),
    ('amazon', 'company', ('Amazon', '亚马逊')),
    ('tesla', 'company', ('Tesla', '特斯拉')),
    ('xai', 'company', ('xAI',)),
    ('bytedance', 'company', ('ByteDance', '字节跳动', '字节')),
    ('alibaba', 'company', ('Alibaba', '阿里巴巴', '阿里')),
    ('tencent', 'company', ('Tencent', '腾讯')),
    ('baidu', 'company', ('Baidu', '百度')),
    ('ant', 'company', ('Ant Group', '蚂蚁集团', '蚂蚁')),
    ('huawei', 'company', ('Huawei', '华为')),
    ('xiaomi', 'company', ('Xiaomi', '小米')),
    ('samsung', 'company', ('Samsung', '三星')),
    ('qualcomm', 'company', ('Qualcomm', '高通')),
    ('intel', 'company', ('Intel', '英特尔')),
    ('huggingface', 'company', ('Hugging Face', 'HuggingFace')),
    ('github', 'company', ('GitHub',)),
    ('figma', 'company', ('Figma',)),
    ('vercel', 'company', ('Vercel',)),
    ('databricks', 'company', ('Databricks',)),
    ('palantir', 'company', ('Palantir',)),
    ('scaleai', 'company', ('Scale AI',)),
    ('midjourney', 'company', ('Midjourney',)),
    ('stability', 'company', ('Stability AI',)),
    ('runway', 'company', ('Runway',)),
    ('elevenlabs', 'company', ('ElevenLabs',)),
    ('moonshot', 'company', ('Moonshot AI', '月之暗面')),
    ('minimax', 'company', ('MiniMax', '稀宇科技')),
    ('zhipu', 'company', ('智谱AI', '智谱')),
    ('stepfun', 'company', ('StepFun', '阶跃星辰')),
    ('sensetime', 'company', ('SenseTime', '商汤')),
    ('megvii', 'company', ('Megvii', '旷视')),
    ('baichuan', 'company', ('百川智能', '百川')),
    ('zeroone', 'company', ('零一万物',)),
    ('deepseek', 'company', ('DeepSeek', '深度求索')),
    ('openbmb', 'company', ('面壁智能', '面壁', 'OpenBMB')),
    ('shanghailab', 'company', ('上海人工智能实验室',)),
)
# 数据集/基准/命名问题：Hadwiger 是数学猜想的名字，和 SWE-bench 同类——专名，不是泛词。
_DATASET_ROWS = (
    ('swe-bench', 'dataset', ('SWE-bench', 'SWE-Bench', 'swebench')),
    ('swe-gym', 'dataset', ('SWE-Gym',)),
    ('swe-lancer', 'dataset', ('SWE-Lancer',)),
    ('mmlu', 'dataset', ('MMLU',)),
    ('gsm8k', 'dataset', ('GSM8K', 'GSM-8K')),
    ('hellaswag', 'dataset', ('HellaSwag',)),
    ('arc-agi', 'dataset', ('ARC-AGI', 'ARC AGI')),
    ('gpqa', 'dataset', ('GPQA',)),
    ('mmmu', 'dataset', ('MMMU',)),
    ('humaneval', 'dataset', ('HumanEval', 'Human-Eval')),
    ('mbpp', 'dataset', ('MBPP',)),
    ('livecodebench', 'dataset', ('LiveCodeBench',)),
    ('bigbench', 'dataset', ('BIG-bench', 'BIG bench')),
    ('tau-bench', 'dataset', ('TAU-bench', 'tau2-bench')),
    ('webarena', 'dataset', ('WebArena',)),
    ('osworld', 'dataset', ('OSWorld', 'OS-World')),
    ('terminal-bench', 'dataset', ('Terminal-Bench',)),
    ('lmarena', 'dataset', ('LMArena', 'Chatbot Arena')),
    ('math-500', 'dataset', ('MATH-500',)),
    ('olympiadbench', 'dataset', ('OlympiadBench',)),
    ('browsecomp', 'dataset', ('BrowseComp',)),
    ('mle-bench', 'dataset', ('MLE-bench',)),
    ('bfcl', 'dataset', ('BFCL',)),
    ('simplebench', 'dataset', ('SimpleBench',)),
    ('agieval', 'dataset', ('AGIEval',)),
    ('cmmlu', 'dataset', ('CMMLU',)),
    ('ceval', 'dataset', ('C-Eval',)),
    ('superclue', 'dataset', ('SuperCLUE',)),
    ('mteb', 'dataset', ('MTEB',)),
    ('hadwiger', 'dataset', ('Hadwiger',)),
)
_PERSON_ROWS = (
    ('amodei', 'person', ('Amodei',)),
    ('altman', 'person', ('Altman', '奥尔特曼', '奥特曼')),
    ('brockman', 'person', ('Brockman', '布罗克曼')),
    ('musk', 'person', ('Musk', '马斯克')),
    ('huang', 'person', ('黄仁勋', 'Jensen Huang')),
    ('hassabis', 'person', ('Hassabis', '哈萨比斯')),
    ('sutskever', 'person', ('Sutskever', '苏茨克维', '伊利亚')),
    ('karpathy', 'person', ('Karpathy', '卡帕西')),
    ('lecun', 'person', ('LeCun', '杨立昆')),
    ('hinton', 'person', ('Hinton', '辛顿')),
    ('nadella', 'person', ('Nadella', '纳德拉')),
    ('pichai', 'person', ('Pichai', '皮查伊')),
    ('zuckerberg', 'person', ('Zuckerberg', '扎克伯格')),
    ('tim-cook', 'person', ('Tim Cook',)),
    ('fei-fei-li', 'person', ('Fei-Fei Li', '李飞飞')),
    ('andrew-ng', 'person', ('Andrew Ng', '吴恩达')),
    ('yang-zhilin', 'person', ('杨植麟',)),
    ('liang-wenfeng', 'person', ('梁文锋',)),
    ('kai-fu-lee', 'person', ('李开复',)),
)
_ENTITY_ALIASES = tuple(
    (alias, _alias_regex(alias), Entity(f'{kind}:{_norm_key(key)}', alias, kind))
    for rows in (_COMPANY_ROWS, _DATASET_ROWS, _PERSON_ROWS)
    for key, kind, aliases in rows
    for alias in aliases
    if not _is_generic(alias)
)

_BENCH_TOKEN_RE = re.compile(
    r'(?<![A-Za-z0-9])([A-Za-z][A-Za-z0-9]*(?:-[A-Za-z0-9]+)*[-\s]?[Bb]ench)(?![A-Za-z0-9])')


def _normalize_version(raw: str) -> str:
    """4.0 → 4、2.0.0 → 2；3.8 / 4.5 / K2 原样保留（版本不相交才算两张皮）。"""
    parts = str(raw).split('.')
    while len(parts) > 1 and parts[-1] in ('0', ''):
        parts.pop()
    return '.'.join(parts).lower()


def _pick_non_overlapping(hits: list[tuple[int, int, Entity]]) -> list[Entity]:
    """长别名优先：被更长命中盖住的位置不再单算一条（阿里巴巴 ≠ 阿里 + 阿里巴巴）。"""
    spans: list[tuple[int, int]] = []
    picked: list[Entity] = []
    for start, end, entity in sorted(hits, key=lambda hit: (-(hit[1] - hit[0]), hit[0])):
        if any(start < other_end and other_start < end for other_start, other_end in spans):
            continue
        spans.append((start, end))
        picked.append(entity)
    return picked


def _model_entities(text: str) -> list[Entity]:
    """带版本号的模型/产品名；同族裸名单独一条（弱实体，见 _related_shared）。"""
    versioned: list[tuple[int, int, Entity]] = []
    bare: list[tuple[int, int, Entity]] = []
    for family in _MODEL_FAMILIES:
        if _is_generic(family):
            continue
        # 结尾只挡字母不挡数字：qwen4 / GPT-5 / llama3 的族名与版本是连着的。
        pattern = (r'(?<![A-Za-z0-9])'
                   + r'[\s-]+'.join(re.escape(word) for word in family.split())
                   + r'(?![A-Za-z])')
        family_key = _norm_key(family)
        guard = _MODEL_CONTEXT.get(family)
        for match in re.finditer(pattern, text, re.IGNORECASE):
            if guard and not guard.search(
                    text[max(0, match.start() - _MODEL_CONTEXT_WINDOW):
                         match.end() + _MODEL_CONTEXT_WINDOW]):
                continue                               # 「Step 3: 装依赖」不是模型
            bare.append((match.start(), match.end(),
                         Entity(f'model:{family_key}',
                                re.sub(r'\s+', ' ', text[match.start():match.end()]).strip(),
                                'model', family_key)))
            tail = _MODEL_TAIL_RE.match(text, match.end())
            if not tail:
                continue
            label = re.sub(r'\s+', ' ', text[match.start():tail.end()]).strip()
            versioned.append((match.start(), tail.end(),
                              Entity(f'model:{_norm_key(label)}', label, 'model',
                                     family_key,
                                     _normalize_version((tail.group(3) or '') + tail.group(4)))))
    return _pick_non_overlapping(versioned) + _pick_non_overlapping(bare)


def _table_entities(text: str) -> list[Entity]:
    """公司/机构、数据集/基准、人名：表驱动的专名。"""
    hits = [(match.start(), match.end(), entity)
            for alias, pattern, entity in _ENTITY_ALIASES
            for match in pattern.finditer(text)]
    return _pick_non_overlapping(hits)


def _bench_entities(text: str) -> list[Entity]:
    """兜底：没进表但长成 X-bench 的基准名（Vending-Bench 这种）。"""
    hits = []
    for match in _BENCH_TOKEN_RE.finditer(text):
        label = re.sub(r'\s+', ' ', match.group(1)).strip()
        hits.append((match.start(), match.end(),
                     Entity(f'dataset:{_norm_key(label)}', label, 'dataset')))
    return _pick_non_overlapping(hits)


def extract_entities(text: str) -> dict[str, Entity]:
    """抽实体：{key: Entity}。只认四类，泛词在编译期已被 stop 表挡掉。"""
    raw = str(text or '')
    found: dict[str, Entity] = {}
    if not raw:
        return found
    for entity in _model_entities(raw) + _table_entities(raw) + _bench_entities(raw):
        found.setdefault(entity.key, entity)
    return found


def _related_text(item: dict) -> str:
    """参与实体匹配的文本：标题 + 摘要前 160 字（与旧实现同口径）。"""
    return f"{item.get('title') or ''} {str(item.get('summary') or '')[:160]}"


def _related_shared(anchor_entities: dict[str, Entity],
                    candidate_entities: dict[str, Entity]) -> list[Entity]:
    """两条内容共享的实体；同族但版本完全不相交时，裸族名不算命中。

    Gemini 4 的报道 vs Gemini 3.8 的报道：族名相同、版本互斥，不是同题，
    所以连「裸 Gemini」这条弱实体也不认——线上那三条泛词命中就是这么掉的。
    """
    anchor_versions: dict[str, set[str]] = {}
    candidate_versions: dict[str, set[str]] = {}
    for entities, bucket in ((anchor_entities, anchor_versions),
                             (candidate_entities, candidate_versions)):
        for entity in entities.values():
            if entity.kind == 'model' and entity.version:
                bucket.setdefault(entity.family, set()).add(entity.version)
    conflicts = {family for family, versions in candidate_versions.items()
                 if anchor_versions.get(family)
                 and not (anchor_versions[family] & versions)}
    shared = []
    for key, entity in anchor_entities.items():
        if key not in candidate_entities:
            continue
        if entity.kind == 'model' and not entity.version and entity.family in conflicts:
            continue
        shared.append(entity)
    return sorted(shared, key=lambda entity: (-entity.rank, entity.label))


def _related_qualifies(shared: list[Entity]) -> bool:
    """命中门槛：≥1 个具体实体，或 ≥2 个共享实体；只共享一个公司名不算。"""
    return any(entity.specific for entity in shared) or len(shared) >= 2


def _related_reason(shared: list[Entity]) -> str:
    """reason 直接由命中的实体生成，不写「都提到 x、y」。"""
    best = shared[0]
    if best.kind == 'person':
        return f'同一作者 {best.label} 的另一篇'
    if best.kind == 'dataset':
        return f'同一数据集 {best.label}'
    if best.kind == 'model':
        return f'同为 {best.label} 的报道' if best.version else f'同一模型族：{best.label}'
    partners = [entity.label for entity in shared
                if entity.kind == 'company' and entity.key != best.key][:1]
    if partners:
        return f'同一赛道：{best.label}、{partners[0]}'
    return f'同一机构：{best.label}'


def related_tier(item: dict, cfg: dict) -> int:
    """来源档位：official/paper=3、media=2、social=1；未登记源按 default 当 media。"""
    kind = source_kind(str(item.get('source') or ''), cfg)
    return DETAIL_TIER.get(kind or '', DETAIL_TIER['media'])


def build_related(anchor: dict, pool: list[dict], cfg: dict | None = None,
                  limit: int | None = None) -> list[dict]:
    """给一条原文挑延伸阅读：同 id 排除、档位 ≥ 原文、实体按 D5.1-D5.4 命中。

    命中门槛：共享 ≥1 个具体实体（带版本模型名/数据集/人名），或 ≥2 个共享实体；
    只共享一个公司名不算。排序：具体实体多 → 命中实体多 → 档位高 → 新者优先。
    凑不够就返回短的（0 条也行），宁缺毋滥。
    """
    cfg = cfg or {}
    spec = detail_config(cfg)
    limit = spec['related_max'] if limit is None else max(0, int(limit))
    if limit <= 0:
        return []
    anchor_id = str(anchor.get('id') or '')
    anchor_tier = related_tier(anchor, cfg)
    anchor_entities = extract_entities(_related_text(anchor))
    if not anchor_entities:
        return []
    picked: dict[str, dict] = {}
    for candidate in pool:
        if not isinstance(candidate, dict):
            continue
        candidate_id = str(candidate.get('id') or '')
        if not candidate_id or candidate_id == anchor_id:
            continue
        title = str(candidate.get('title') or '').strip()
        url = str(candidate.get('url') or '').strip()
        if not title or not url or title == str(anchor.get('title') or '').strip():
            continue
        if url in picked:
            continue
        tier = related_tier(candidate, cfg)
        if tier < anchor_tier:
            continue                                   # 来源档位不得低于原文
        shared = _related_shared(anchor_entities,
                                 extract_entities(_related_text(candidate)))
        if not _related_qualifies(shared):
            continue
        stamp = _parse_stamp(candidate.get('publishedAt'))
        picked[url] = {
            'title': title[:120],
            'url': url,
            'source': str(candidate.get('source') or ''),
            'publishedAt': str(candidate.get('publishedAt') or ''),
            'reason': _related_reason(shared),
            '_specific': sum(1 for entity in shared if entity.specific),
            '_shared': len(shared),
            '_tier': tier,
            '_stamp': stamp.timestamp() if stamp else 0.0,
        }
    ordered = sorted(picked.values(),
                     key=lambda e: (-e['_specific'], -e['_shared'], -e['_tier'],
                                    -e['_stamp'], e['title']))
    return [{key: value for key, value in entry.items() if not key.startswith('_')}
            for entry in ordered[:limit]]


def history_items(limit: int = DETAIL_RELATED_BATCHES) -> list[dict]:
    """最近 limit 批 history 的全部条目（最新批次在前）；坏文件跳过、不报错。"""
    root = history_dir()
    if not root or not os.path.isdir(root):
        return []
    files = sorted((path for path in glob.glob(os.path.join(root, '*.json'))
                    if os.path.basename(path) != 'index.json'), reverse=True)
    out: list[dict] = []
    read_batches = 0
    for path in files:
        if read_batches >= limit:
            break
        try:
            with open(path, encoding='utf-8') as handle:
                batch = json.load(handle)
        except (OSError, json.JSONDecodeError, UnicodeDecodeError):
            continue
        read_batches += 1
        for entry in (batch.get('items') if isinstance(batch, dict) else None) or []:
            if isinstance(entry, dict):
                out.append(entry)
    return out


def related_pool(items: list[dict], cfg: dict | None = None) -> list[dict]:
    """延伸阅读候选池：本批条目 + 最近 30 批 history；当日 arXiv 已在本轮候选里。"""
    seen: set[str] = set()
    pool: list[dict] = []

    def add(entry) -> None:
        if not isinstance(entry, dict):
            return
        key = str(entry.get('id') or '') or str(entry.get('url') or '')
        if not key or key in seen:
            return
        seen.add(key)
        pool.append(entry)

    for item in items:
        add(item)
    for entry in history_items(DETAIL_RELATED_BATCHES):
        add(entry)
    return pool


def attach_related(items: list[dict], cfg: dict | None = None,
                   pool: list[dict] | None = None) -> dict:
    """给每条入选条目写 related（没有合格候选就不写这个字段，不凑数）。"""
    spec = detail_config(cfg)
    stats = {'candidates': 0, 'written': 0, 'links': 0}
    if not spec['enabled'] or spec['related_max'] <= 0:
        return stats
    candidates = pool if pool is not None else related_pool(items, cfg)
    stats['candidates'] = len(candidates)
    for item in items:
        related = build_related(item, candidates, cfg)
        if related:
            item['related'] = related
            stats['written'] += 1
            stats['links'] += len(related)
    print(f"[related] 写入 {stats['written']} 条 / 关联 {stats['links']} / "
          f"候选 {stats['candidates']} 条", file=sys.stderr)
    return stats


def _detail_from_ai_fields(summary: dict) -> dict | None:
    """模型两次都没给出合格 detail 时的保底：用已校验的中文摘要字段拼 3 段。

    用户口径（2026-12-15）：AI 摘要和 AI 全文提炼都要有、都要中文。字段本身已由
    parse_summary_answer/validate_summary 校验过中文，这里只重排，不生成英文。
    basis 写 summary，App 会如实提示「只基于摘要」。
    """
    if not isinstance(summary, dict):
        return None
    points = [str(point).strip() for point in (summary.get('points') or []) if str(point).strip()]
    sections = [
        {'h': '结论', 'p': str(summary.get('tldr') or '').strip()},
        {'h': '核心要点', 'p': '；'.join(points)},
        {'h': '为什么重要', 'p': str(summary.get('why') or '').strip()},
    ]
    sections = [section for section in sections if section['p']]
    if not sections:
        return None
    return {'sections': sections, 'chars': sum(len(section['p']) for section in sections),
            'basis': 'summary'}


def _salvage_detail(raw: str, basis: str) -> dict | None:
    """模型返回的 detail 只是长度/段数不合规时，保留其中真正的中文分段。

    不放松模型侧的语言与来源校验：英文段落一律丢；只有非空的中文 h/p 才留下，
    最多 6 段。App 的阅读器按 sections 数组逐段渲染，少几段也比整块消失强。
    """
    try:
        value = _extract_json_object(raw)
    except SummaryPayloadError:
        return None
    if not isinstance(value, dict):
        return None
    detail = value.get('detail')
    if not isinstance(detail, dict):
        return None
    sections = []
    entries = detail.get('sections')
    if not isinstance(entries, list):
        return None
    for entry in entries:
        if not isinstance(entry, dict):
            continue
        heading = _plain_text(entry.get('h'))[:DETAIL_HEADING_MAX]
        body = _plain_text(entry.get('p'))
        if not heading or not body:
            continue
        if not is_chinese(heading) or not is_chinese(body):
            continue
        if len(body) > DETAIL_SECTION_MAX:
            body = _clip_plain(body, DETAIL_SECTION_MAX)
        sections.append({'h': heading, 'p': body})
        if len(sections) >= 6:
            break
    if not sections:
        return None
    return {'sections': sections, 'chars': sum(len(section['p']) for section in sections),
            'basis': basis if basis in ('fullText', 'summary') else 'summary'}


def generate_summaries(items: list[dict], cfg: dict | None = None, client: SummaryChannel | None = None,
                       dry_run: bool = False) -> dict:
    """给最终入选的条目补 aiSummary 与 aiDetail；失败只影响该条，返回统计给日志/测试用。

    统计字段：enabled / limit / generated（本次真的调模型成功的条数）/
    cached（命中缓存）/ failed（调用或校验失败）/ skipped（空正文、预算用尽）/
    elapsed（秒）/ model；detail_* 与 fetch_* 是全文提炼那一层自己的计数。
    """
    spec = summary_config(cfg)
    limit = min(len(items), spec['max_items']) if spec['max_items'] > 0 else len(items)
    dspec = detail_config(cfg)
    stats = {'enabled': spec['enabled'], 'limit': limit, 'generated': 0, 'cached': 0,
             'failed': 0, 'skipped': 0, 'elapsed': 0.0, 'model': spec['model'],
             'model_calls': 0, 'fetch_ok': 0, 'fetch_total': 0, 'detail_generated': 0,
             'detail_cached': 0, 'detail_failed': 0}
    if not spec['enabled']:
        print('[summary] 未启用（interests.json summary.enabled=false）', file=sys.stderr)
        return stats
    if limit == 0:
        print('[summary] 没有可摘要的条目（summary.max_items=0 或本轮 0 条）', file=sys.stderr)
        return stats
    if dry_run:
        print(f'[summary] 将生成 {limit} 条摘要，dry-run 跳过（不调用模型）', file=sys.stderr)
        if dspec['enabled']:
            print(f'[detail] dry-run：{limit} 条将抓原文并提炼（跳过，不联网）', file=sys.stderr)
        return stats

    started = time.time()
    cache = prune_summary_cache(_summary_cache_entries())
    channel = client
    model = spec['model']
    if channel is None:
        bridge = SummaryChannel()
        try:
            model = _bridge_info(bridge, spec['model'])
            channel = bridge
        except SummaryError as exc:
            print(f'[warn] [summary] 主机模型桥不可用：{exc}；改走本机 gw 网关', file=sys.stderr)
            direct = DirectSummaryChannel(model=spec['model'])
            try:
                info = direct.info()
                if info.get('available') is not True:
                    raise SummaryError(str(info.get('reason') or 'gw 网关不可用'))
                channel = direct
            except SummaryError as gateway_exc:
                print(f'[warn] [summary] 本轮跳过摘要：{gateway_exc}', file=sys.stderr)
                stats['failed'] = limit
                stats['elapsed'] = time.time() - started
                return stats
    else:
        try:
            model = _bridge_info(channel, spec['model'])
        except SummaryError as exc:
            print(f'[warn] [summary] 本轮跳过摘要：{exc}', file=sys.stderr)
            stats['failed'] = limit
            stats['elapsed'] = time.time() - started
            return stats

    for index, item in enumerate(items[:limit]):
        if time.time() - started > SUMMARY_BUDGET:
            stats['skipped'] += limit - index
            print(f'[warn] [summary] 时间预算 {SUMMARY_BUDGET}s 用尽，剩余 {limit - index} 条跳过', file=sys.stderr)
            break
        title = str(item.get('title') or '')
        text = str(item.get('summary') or '')
        if not text.strip():
            stats['skipped'] += 1
            continue
        body = None
        if dspec['enabled']:
            url = str(item.get('url') or '').strip()
            if url:
                stats['fetch_total'] += 1
                body = fetch_article(url, max_chars=dspec['max_chars'],
                                     timeout=dspec['fetch_timeout'])
                if body:
                    stats['fetch_ok'] += 1
        basis = 'fullText' if body else 'summary'
        key = summary_cache_key(title, text, spec['prompt_version'], body or '')
        cached = cache.get(key)
        if isinstance(cached, dict):
            summary = validate_summary(cached.get('summary'))
            if summary is not None:
                item['aiSummary'] = ai_summary_payload(summary, str(cached.get('model') or model),
                                                       str(cached.get('at') or now().isoformat()))
                if dspec['enabled']:
                    detail = validate_detail(cached.get('detail'), cfg, basis=basis)
                    if detail is None:
                        detail = _detail_from_ai_fields(summary)
                    if detail is not None:
                        item['aiDetail'] = detail
                        stats['detail_cached'] += 1
                stats['cached'] += 1
                continue
        # 一次模型调用 → 本文件解析；失败时最多再调一次（第二次带修复指令）。
        system = build_summary_system_prompt()
        parsed = None
        parse_rounds = 0
        last_error = None
        last_raw = ''
        for _call_round in range(2):
            user_text = _clip_prompt(build_summary_messages(title, text, body or '', repair=parse_rounds > 0))
            messages = [{'role': 'user', 'content': [{'type': 'text', 'text': user_text}]}]
            stats['model_calls'] += 1
            try:
                value = channel.complete(system, messages)
            except SummaryError as exc:
                print(f'[warn] [summary] 调用失败 id={item.get("id")}：{exc}'
                      f'{"（重试一次）" if _call_round == 0 else ""}', file=sys.stderr)
                continue
            raw = value.get('text') if isinstance(value, dict) else None
            last_raw = raw if isinstance(raw, str) else ''
            if not isinstance(raw, str) or not raw.strip():
                last_error = '返回值不是可用摘要（空回答）'
                print(f'[warn] [summary] 返回值不可用 id={item.get("id")}（重试一次）',
                      file=sys.stderr)
                parse_rounds += 1
                continue
            try:
                parsed = parse_summary_answer(raw, cfg, basis=basis,
                                              strict=(parse_rounds == 0),
                                              require_detail=(parse_rounds == 0 and dspec['enabled']))
                break
            except SummaryPayloadError as exc:
                last_error = exc
                if parse_rounds == 0:
                    print(f'[warn] [summary] 返回值不可用 id={item.get("id")}（重试一次）：{exc}',
                          file=sys.stderr)
                parse_rounds += 1
        if parsed is None:
            stats['failed'] += 1
            reason = (f'返回值不是可用摘要（{last_error}）'
                      if isinstance(last_error, SummaryPayloadError) else '模型调用失败或返回空')
            print(f'[warn] [summary] 生成失败 id={item.get("id")}：{reason}', file=sys.stderr)
            continue
        stamp = now().isoformat()
        item['aiSummary'] = ai_summary_payload(
            {'tldr': parsed['tldr'], 'points': parsed['points'], 'why': parsed['why']}, model, stamp)
        cache[key] = {'at': stamp, 'model': model, 'summary': {
            'tldr': parsed['tldr'], 'points': parsed['points'], 'why': parsed['why']}}
        if dspec['enabled']:
            detail = parsed.get('detail')
            if detail is None:
                detail = _salvage_detail(last_raw, basis)
            if detail is None:
                detail = _detail_from_ai_fields(parsed)
            item['aiDetail'] = detail
            cache[key]['detail'] = detail
            stats['detail_generated'] += 1
        stats['generated'] += 1

    stats['elapsed'] = time.time() - started
    if stats['generated'] or stats['cached']:
        try:
            save_summary_cache(cache)
        except OSError as exc:
            print(f'[warn] [summary] 缓存写入失败：{type(exc).__name__}', file=sys.stderr)
    print(f"[summary] 生成 {stats['generated']} 条 / 命中缓存 {stats['cached']} 条 / "
          f"失败 {stats['failed']} 条 / 模型调用 {stats['model_calls']} 次 / "
          f"耗时 {stats['elapsed']:.1f} s", file=sys.stderr)
    if dspec['enabled']:
        print(f"[detail] 抓取 ok/fail {stats['fetch_ok']}/{stats['fetch_total']} · "
              f"生成 {stats['detail_generated']} · 缓存 {stats['detail_cached']} · "
              f"失败 {stats['detail_failed']} · 耗时 {stats['elapsed']:.1f} s", file=sys.stderr)
    return stats


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description='生成兴趣摘要 digest.json')
    parser.add_argument('--dry-run', action='store_true',
                        help='只抓取、打分、打印排序；不写 digest.json / history / state')
    parser.add_argument('--evaluate', action='store_true',
                        help='对比 baseline 与 MMR 多样性重排的指标；不写任何文件')
    parser.add_argument('--evaluate-history', type=int, default=0, metavar='N',
                        help='回放最近 N 批已发布内容，打印多样性指标')
    args = parser.parse_args(argv)

    cfg = load_config()
    cfg = apply_source_overrides(cfg, load_source_overrides())
    if args.evaluate_history:
        return evaluate_history(args.evaluate_history, cfg)
    items, sources = collect_items(cfg)

    # R3：抓取时算的 score 只用于第一道过滤（0 分不入候选）；这里用「历史 + 本批」
    # 语料补 IDF、扣负向词，重算最终相关性。扣到 0 的条目等同不相关，先剔掉再排序。
    hist_titles = history_titles()
    score_stats = rescore_items(items, cfg, hist_titles)
    items, negative_dropped = drop_irrelevant(items)
    _log_idf(score_stats)
    _log_negative(score_stats)
    if negative_dropped:
        dropped_ids = ', '.join(str(it.get('id')) for it in negative_dropped[:5])
        print(f'[neg] 相关性扣到 0，剔出候选 {len(negative_dropped)} 条：{dropped_ids}'
              f'{" …" if len(negative_dropped) > 5 else ""}', file=sys.stderr)

    # 源权重、新鲜度、三项归一化与加权 rank；stats 只用于日志。
    rank_stats: dict = {}
    rank_items(items, cfg, stats=rank_stats)
    _log_rank(rank_stats)
    engagement = apply_engagement(items, cfg)
    if engagement.get('shown'):
        print(f"[engage] 曝光 {engagement['shown']} 条 / 已读 {engagement['reads']} 条；"
              f"来源系数 {len(engagement.get('source') or {})} 个、方向系数 {len(engagement.get('topic') or {})} 个",
              file=sys.stderr)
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
    # R4：比例阈值按语言/来源类型分档，所以要把 cfg 传下去（dedup_threshold）。
    unique, groups = dedup_titles(unique, cfg)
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

    # 第八批：内容驱动的节奏。state['pending'] 存上一轮没发出去的候选，
    # 本轮按「高分 / 攒够 / 超时」决定发不发；不发就继续排队。
    pending = [it for it in (state.get('pending') or []) if isinstance(it, dict)]
    max_items = int(cfg['quotas']['max_items'])
    combined = merge_pending(pending, picked, max_items)
    baseline = combined
    combined = diversify_slate(combined, unique, cfg)
    assign_tiers(combined, cfg)
    if args.evaluate:
        _print_metrics('baseline', baseline, cfg)
        _print_metrics('mmr', combined, cfg)
        _print_preview(combined)
        print('[eval] --evaluate：不写 digest.json / history / state')
        return 0
    go, why = publish_decision(combined, state)
    if not args.dry_run:
        if not go:
            state['pending'] = [slim_item(it) for it in combined][:PENDING_MAX]
            save_state(state)
            print(f'[hold] {why}；累计 {len(combined)} 条待发', file=sys.stderr)
            return 0
        picked = combined
        state.pop('pending', None)
        print(f'[publish] {why}', file=sys.stderr)
    else:
        picked = combined
        print(f'[dry-run] 推送决策：{"发" if go else "等"}（{why}）')

    if args.dry_run:
        generate_summaries(picked, cfg, dry_run=True)
        _print_sources(sources)
        print(f'[dry-run] 候选 {len(items)} 条 → id 去重后 {merged_total} 条'
              f' → 同事件合并后 {merged_count} 条（跨批次再剔 {len(cross_hits)} 条）'
              f' → 按已推送/配额两轮筛后 {len(picked)} 条；'
              f'未写 digest.json / history / state')
        print('[info] ' + _dist_line('入选新鲜度', [float(it.get('freshness') or 0) for it in picked]))
        _print_preview(picked)
        _print_distribution(picked, cfg)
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

    # AI 中文摘要：只给最终入选的条目补 aiSummary；任何一条失败都不影响整批。
    # 这里再兜一层：摘要阶段自己出意外（配置/通道/未知异常）也不能拖垮发布。
    try:
        generate_summaries(picked, cfg)
    except Exception as exc:  # noqa: BLE001 - 摘要永远不是发布的必要条件
        print(f'[warn] [summary] 摘要阶段异常，本轮按无摘要发布：{type(exc).__name__}: {exc}',
              file=sys.stderr)

    # 延伸阅读：不调外部搜索，只在本批 + 最近 30 批 history 里按实体交集挑；
    # 出意外就当没有 related，不影响 aiSummary/aiDetail 与整批发布。
    try:
        attach_related(picked, cfg)
    except Exception as exc:  # noqa: BLE001 - 同上，related 不是发布的必要条件
        print(f'[warn] [related] 延伸阅读异常，本轮不写 related：{type(exc).__name__}: {exc}',
              file=sys.stderr)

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
    state['last_publish'] = stamped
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
    path = _secret_path()
    if path:
        return path
    path = ''.join(random.choice(string.ascii_lowercase + string.digits) for _ in range(20))
    cfg_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'publish.json')
    with open(cfg_path, 'w', encoding='utf-8') as f:
        json.dump({'path': path}, f)
    os.chmod(cfg_path, 0o600)
    return path


if __name__ == '__main__':
    sys.exit(main())
