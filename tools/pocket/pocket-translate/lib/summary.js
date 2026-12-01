/**
 * `summary-v2`: the fixed Chinese summarisation + full-text dig prompt, its
 * parser and the cache identity shared by the Remote method and its callers.
 *
 * One model call now produces both halves of one item:
 *   - `{tldr, points, why}` — the list summary the app already renders;
 *   - `detail: {sections, chars, basis}` — a 3-6 section dig of the original
 *     text when the caller supplied it (`basis: 'fullText'`), or a 3 section dig
 *     of the summary alone when it did not (`basis: 'summary'`).
 *
 * The parser is deliberately strict about the summary itself: an answer that
 * cannot be read as `{tldr, points, why}` is a failed summary, never a
 * half-filled one. The detail is parsed strictly enough to be usable (heading
 * and character budgets are enforced) but an unusable detail on the final
 * attempt only drops `detail`, never the summary that came with it.
 * @module dsh-pocket-translate/summary
 */

import { createHash } from 'node:crypto'
import { CODES, PocketTranslateError } from './errors.js'

/** Prompt revision. Bumping it invalidates every cache key built from it. */
export const PROMPT_VERSION = 'summary-v2'

/** Hard bounds of one summary; the prompt asks for the same numbers. */
export const SUMMARY_TLDR_MAX = 60
export const SUMMARY_POINT_MIN = 20
export const SUMMARY_POINT_MAX = 60
export const SUMMARY_POINTS_MIN = 3
export const SUMMARY_POINTS_MAX = 5

/**
 * Parse ceiling: the prompt asks for 60 characters, and the parser tolerates a
 * complete sentence up to 66 (10% grace) instead of cutting a citation such as
 * `《We Must Pace the Frontier, Part 2》` in half.
 */
export const SUMMARY_POINT_LIMIT = 66

/** Detail budgets; `digest.py` enforces the same numbers on its side. */
export const DETAIL_SECTIONS_MIN = 3
export const DETAIL_SECTIONS_MAX = 6
export const DETAIL_HEADING_MAX = 8
export const DETAIL_SECTION_MIN = 120
export const DETAIL_SECTION_MAX = 300
export const DETAIL_TOTAL_MIN = 700
export const DETAIL_TOTAL_MAX = 1500

/** A summary-only item still has to reach the total budget with 3 sections. */
export const DETAIL_SUMMARY_SECTION_MIN = 240

/** Characters of body forwarded to the model; the digest fetcher caps at 20000. */
export const DETAIL_BODY_MAX = 20000

/** A point shorter than this is a label or a fragment, not information. */
const POINT_JUNK_CHARS = 8

/**
 * Characters a length cut prefers to break at: sentence and clause ends first,
 * then a space. Cutting a number in half is worse than a slightly long point,
 * so the cut never happens mid-sentence unless nothing else is left.
 */
const CUT_SENTENCE = '。！？；…!?;'
const CUT_CLAUSE = '，、,：:'
const CUT_SPACE = ' '

/** Markdown an instruction-following model still slips into a plain-text field. */
const MARKUP_PATTERNS = [
  /\*\*(.+?)\*\*/gu,
  /__(.+?)__/gu,
  /`([^`]+)`/gu,
  /^\s{0,3}#{1,6}\s+/gmu,
]

/** Emoji and pictographs; the product requires plain text. */
const EMOJI_RE = /[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{FE0F}\u{200D}\u{2B00}-\u{2BFF}]/gu

/**
 * The `summary-v2` system instruction.
 * @param {{targetLanguage: string}} options - resolved target language.
 * @returns {string}
 */
export function buildSummarySystemPrompt({ targetLanguage }) {
  const language = targetLanguage === 'zh' ? '简体中文' : targetLanguage
  return [
    `你是一个资讯精读引擎，为手机端资讯列表生成结构化摘要与全文提炼。输入是一条资讯的标题、摘要，可能还有原文正文（原文可能是英文），用${language}输出严格 JSON。`,
    '要求：',
    '1. 只输出一个 JSON 对象，不要 Markdown 代码块、不要解释、不要任何前后缀。字段固定为：',
    '   {"tldr": string, "points": string[], "why": string, "detail": {"basis": "fullText"|"summary", "sections": [{"h": string, "p": string}]}}',
    `2. tldr：一句话结论，不超过 ${SUMMARY_TLDR_MAX} 个字，直接给事实或结论，不要「本文介绍了」这类套话。`,
    `3. points：${SUMMARY_POINTS_MIN} 到 ${SUMMARY_POINTS_MAX} 条要点，每条 ${SUMMARY_POINT_MIN}-${SUMMARY_POINT_MAX} 个字（含标点），按重要性排序。`,
    '   每条必须是一个写完整的短句：宁可换个更短的表达，也不要写到一半被截断，不要从句套从句。',
    '   必须保留原文里的具体数字、百分比、金额、模型名、公司名、产品名、数据集名、版本号、时间；',
    '   宁可写满 5 条，也不要把多条信息压成一句空话；没有把握的细节不要写，不要编造。',
    '4. why：2-3 句话说明这条为什么值得关心（读者是做 AI 工程、前端与投资的人），不要复述要点。',
    '5. detail：分段提炼，sections 是 3 到 6 段，每段 {"h": 小标题, "p": 正文}。',
    `   有原文正文时 basis 写 "fullText"：按原文写 3-6 段，覆盖背景、核心内容、关键数据、影响或限制等不同侧面；每段 ${DETAIL_SECTION_MIN}-${DETAIL_SECTION_MAX} 个字，全部段落合计 ${DETAIL_TOTAL_MIN}-${DETAIL_TOTAL_MAX} 个字。`,
    `   只有摘要、没有正文时 basis 写 "summary"：恰好 3 段，每段 ${DETAIL_SUMMARY_SECTION_MIN}-${DETAIL_SECTION_MAX} 个字，合计 700-900 个字，只写摘要里已经出现的信息，不要补充背景知识。`,
    `   h 不超过 ${DETAIL_HEADING_MAX} 个字，直接写小标题（如「背景」「核心内容」「关键数据」「影响」「限制」），不要编号、不要冒号。`,
    '   p 是成段的完整句子，段内不要换行、不要列表符号；',
    '   p 要保留原文里的具体数字、百分比、金额、模型名、公司名、数据集名、版本号、日期，一条事实一句；',
    '   信息不够就写短一点、宁可 3 段也不凑数；绝对不要编造输入里没有的数字、结论或引述。',
    '6. 纯文本：不要 Markdown 语法（**、#、-、表格、代码块），不要 emoji，不要客套话和形容词堆砌。',
    '7. 专有名词保留原文写法（如 GPT-5、Claude Code、SWE-bench），其余一律用中文。',
  ].join('\n')
}

/**
 * Build the one user message of one summary request.
 * @param {{title?: string, text: string, body?: string, repair?: boolean}} entry - one source item.
 * @returns {ReadonlyArray<object>}
 */
export function buildSummaryMessages({ title, text, body = '', repair = false }) {
  const cleanTitle = typeof title === 'string' ? title.trim() : ''
  const article = typeof body === 'string' ? body.trim() : ''
  const parts = []
  if (cleanTitle.length > 0) parts.push(`标题：${cleanTitle}`)
  if (article.length > 0) parts.push(`原文：${article}`)
  parts.push(`正文：${text}`)
  const head = parts.join('\n')
  const content = repair ? `${head}\n\n${buildSummaryRepair()}` : head
  return [{ role: 'user', content: [{ type: 'text', text: content }] }]
}

/**
 * The repair instruction appended on the single retry after a parse failure.
 * @param {boolean} [withDetail] - ask for the detail block too (default true).
 * @returns {string}
 */
export function buildSummaryRepair(withDetail = true) {
  const lines = [
    `上一次输出不合格（不是合法 JSON，或 tldr/要点/提炼字段超出规定）。`,
    '这次只输出一个 JSON 对象本身，字段为 tldr（字符串）、points（字符串数组，3-5 条）、why（字符串）',
    withDetail ? `、detail（{basis, sections}，${DETAIL_SECTIONS_MIN}-${DETAIL_SECTIONS_MAX} 段，每段 {h, p}）` : '',
    '，不要代码块与解释。',
    `tldr 和每条要点都必须是不超过 ${SUMMARY_TLDR_MAX} 个字的完整短句，保留原文的具体数字与专有名词。`,
  ]
  if (withDetail) {
    lines.push(`detail.sections 每段 p 是 ${DETAIL_SECTION_MIN}-${DETAIL_SECTION_MAX} 个字的完整段落，h 不超过 ${DETAIL_HEADING_MAX} 个字，全部段落合计 ${DETAIL_TOTAL_MIN}-${DETAIL_TOTAL_MAX} 个字。`)
  }
  return lines.join('')
}

/**
 * Cache identity of one summary request.
 *
 * The article hash is part of the key: the same item re-fetched with a changed
 * body must be regenerated, while an unchanged body must hit the cache and cost
 * no model call.
 * @param {string} title - item title (empty string when unknown).
 * @param {string} text - summary text sent to the model.
 * @param {string} [promptVersion] - prompt revision.
 * @param {string} [body] - original article text, when one was fetched.
 * @returns {string} hex sha256 of `title + text + bodyHash + promptVersion`.
 */
export function summaryCacheKey(title, text, promptVersion = PROMPT_VERSION, body = '') {
  const bodyHash = typeof body === 'string' && body.length > 0
    ? createHash('sha256').update(body).digest('hex')
    : ''
  return createHash('sha256').update(`${title}\u0000${text}\u0000${bodyHash}\u0000${promptVersion}`).digest('hex')
}

/**
 * Remove the Markdown an instruction-following model still slips in.
 * @param {string} value - raw string.
 * @returns {string}
 */
export function stripMarkup(value) {
  let text = String(value)
  for (const pattern of MARKUP_PATTERNS) text = text.replace(pattern, '$1')
  return text.replace(/\s+/gu, ' ').trim()
}

/**
 * Strip Markdown and emoji; the contract for every plain-text product field.
 * @param {string} value - raw string.
 * @returns {string}
 */
export function plainText(value) {
  return stripMarkup(String(value ?? '').replace(EMOJI_RE, '')).replace(EMOJI_RE, '')
}

/**
 * Cut one string at the strongest natural boundary at or before `max`.
 *
 * Tiers are tried in order — sentence end, clause separator, space — and the
 * last mark of the first tier that is long enough wins. A space never beats a
 * comma, which is what keeps a cut from landing in the middle of a number or a
 * word. Only when no boundary exists is the string hard-cut.
 * @param {string} value - source string.
 * @param {number} max - character ceiling.
 * @param {number} [minChars] - shortest acceptable cut.
 * @returns {string}
 */
export function clipAtBoundary(value, max, minChars = SUMMARY_POINT_MIN) {
  const characters = Array.from(value)
  if (characters.length <= max) return value
  const window = characters.slice(0, max).join('')
  for (const marks of [CUT_SENTENCE, CUT_CLAUSE, CUT_SPACE]) {
    let best = -1
    for (const mark of marks) best = Math.max(best, window.lastIndexOf(mark))
    if (best >= minChars - 1) return tidyCut(window.slice(0, best + 1))
  }
  return tidyCut(characters.slice(0, max).join(''))
}

/**
 * Drop a separator left dangling by a cut; keep a sentence end.
 * @param {string} value - cut string.
 * @returns {string}
 */
function tidyCut(value) {
  return value.trim().replace(/[，、,：:；;]+$/u, '').trim()
}

/**
 * Clip one headline to its ceiling, preferring a natural boundary.
 * @param {string} value - source string.
 * @param {number} max - character ceiling.
 * @returns {string}
 */
export function clipChars(value, max) {
  return clipAtBoundary(value, max, Math.floor(max / 3))
}

/**
 * Clip one point to the parse ceiling.
 * @param {string} value - source string.
 * @param {number} max - character ceiling.
 * @returns {string}
 */
export function clipPoint(value, max = SUMMARY_POINT_LIMIT) {
  return clipAtBoundary(value, max, SUMMARY_POINT_MIN)
}

/**
 * Split one over-long point into two complete clauses instead of cutting it.
 * @param {string} value - source point.
 * @param {number} [max] - per-point ceiling.
 * @param {number} [minChars] - shortest acceptable half.
 * @returns {[string, string] | null} the two halves, or null.
 */
export function splitPoint(value, max = SUMMARY_POINT_LIMIT, minChars = SUMMARY_POINT_MIN) {
  const characters = Array.from(value)
  if (characters.length <= max) return null
  for (let at = Math.min(max, characters.length - 2); at >= minChars; at--) {
    if (!CUT_CLAUSE.includes(characters[at])) continue
    const head = characters.slice(0, at).join('').trim()
    const tail = characters.slice(at + 1).join('').trim()
    if (Array.from(head).length >= minChars && Array.from(tail).length >= minChars) return [head, tail]
  }
  return null
}

/**
 * Clean one raw point: strip list markers and markup, drop junk.
 * @param {unknown} value - raw array element.
 * @returns {string} empty string when the element is not usable.
 */
function cleanPoint(value) {
  if (typeof value !== 'string') return ''
  const text = plainText(value).replace(/^\s*(?:[-*•·]|\d{1,2}[.、)])\s*/u, '').trim()
  return Array.from(text).length < POINT_JUNK_CHARS ? '' : text
}

/**
 * Normalize one detail block into the wire shape, or reject it.
 *
 * Character budgets are enforced with the same numbers the prompt asks for:
 * each paragraph is clipped to the ceiling at a natural boundary, paragraphs
 * under the floor are dropped rather than padded (no fabrication), then the
 * section count and the total are checked. Trailing sections are dropped while
 * the total is over budget, as long as the floor is still met.
 * @param {unknown} value - the model's `detail` value.
 * @param {{basis?: string}} [options] - basis decided by the caller.
 * @returns {{sections: Array<{h: string, p: string}>, chars: number, basis: string} | null}
 */
export function normalizeDetail(value, options = {}) {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return null
  const rawSections = Array.isArray(value.sections) ? value.sections : []
  const sections = []
  for (const entry of rawSections) {
    if (entry === null || typeof entry !== 'object' || Array.isArray(entry)) continue
    const heading = Array.from(plainText(entry.h ?? '')).slice(0, DETAIL_HEADING_MAX).join('').trim()
    let paragraph = plainText(entry.p ?? '')
    if (paragraph.length > DETAIL_SECTION_MAX) {
      paragraph = clipAtBoundary(paragraph, DETAIL_SECTION_MAX, DETAIL_SECTION_MIN)
    }
    if (heading.length === 0 || paragraph.length < DETAIL_SECTION_MIN) continue
    sections.push({ h: heading, p: paragraph })
    if (sections.length >= DETAIL_SECTIONS_MAX) break
  }
  const total = list => list.reduce((sum, section) => sum + section.p.length, 0)
  while (sections.length > DETAIL_SECTIONS_MIN && total(sections) > DETAIL_TOTAL_MAX) sections.pop()
  const chars = total(sections)
  if (sections.length < DETAIL_SECTIONS_MIN) return null
  if (chars < DETAIL_TOTAL_MIN || chars > DETAIL_TOTAL_MAX) return null
  return { sections, chars, basis: options.basis === 'summary' ? 'summary' : 'fullText' }
}

/**
 * Parse and normalize one model answer.
 *
 * `strict` is the first attempt: a headline or point that exceeds the ceiling
 * is a parse failure, so the caller can ask the model once more. `requireDetail`
 * makes a missing/unusable detail a parse failure on that same attempt, so the
 * retry can ask for it; the final attempt keeps the summary without a detail
 * instead of losing both.
 * @param {string} raw - the model's visible text.
 * @param {{strict?: boolean, requireDetail?: boolean, basis?: string}} [options] - parse mode.
 * @returns {{tldr: string, points: string[], why: string, detail: object | null}} normalized summary.
 * @throws {PocketTranslateError} `pocket-translate/summary-parse` when the
 * answer is not a usable summary; the caller retries once and then gives up.
 */
export function parseSummary(raw, options = {}) {
  const strict = options.strict ?? true
  const value = extractObject(raw)
  const tldr = stripMarkup(value.tldr ?? '')
  if (tldr.length === 0) throw parseError('summary has no tldr')
  if (strict && Array.from(tldr).length > SUMMARY_POINT_LIMIT) {
    throw parseError(`summary tldr has ${Array.from(tldr).length} characters; the limit is ${SUMMARY_POINT_LIMIT}`, {
      field: 'tldr',
      chars: Array.from(tldr).length,
    })
  }
  const rawPoints = Array.isArray(value.points) ? value.points : []
  /** @type {string[]} */
  const cleaned = []
  for (const entry of rawPoints) {
    const point = cleanPoint(entry)
    if (point.length > 0) cleaned.push(point)
    if (cleaned.length >= SUMMARY_POINTS_MAX) break
  }
  // An over-long point is split into two complete clauses while there is room,
  // so its facts survive; only when the list is already full is it clipped.
  /** @type {string[]} */
  const expanded = []
  for (const point of cleaned) {
    if (Array.from(point).length > SUMMARY_POINT_LIMIT && expanded.length + 2 <= SUMMARY_POINTS_MAX) {
      const split = splitPoint(point)
      if (split !== null) {
        expanded.push(...split)
        continue
      }
    }
    expanded.push(point)
  }
  const points = expanded.slice(0, SUMMARY_POINTS_MAX).map(point => clipPoint(point))
  if (points.length < SUMMARY_POINTS_MIN) {
    throw parseError(`summary has ${points.length} usable point(s); ${SUMMARY_POINTS_MIN} are required`, {
      points: points.length,
    })
  }
  const why = stripMarkup(value.why ?? '')
  if (why.length === 0) throw parseError('summary has no why')
  const detail = normalizeDetail(value.detail, { basis: options.basis })
  if (detail === null && options.requireDetail === true) {
    throw parseError('summary has no usable detail block', { field: 'detail' })
  }
  return { tldr: clipChars(tldr, SUMMARY_TLDR_MAX), points, why, detail }
}

/**
 * Read the JSON object out of a model answer.
 *
 * Models still wrap answers in ```json fences or a sentence of preamble. The
 * whole trimmed answer is tried first; when that fails, the outermost `{…}`
 * span is tried, which covers both fences and prose. Anything else is a parse
 * failure.
 * @param {unknown} raw - the model's visible text.
 * @returns {Record<string, unknown>} the parsed object.
 * @throws {PocketTranslateError} `pocket-translate/summary-parse`.
 */
export function extractObject(raw) {
  const text = typeof raw === 'string' ? raw.trim() : ''
  const start = text.indexOf('{')
  const end = text.lastIndexOf('}')
  if (start < 0 || end <= start) {
    throw parseError('model answer contains no JSON object', { chars: text.length })
  }
  const candidates = [
    text.replace(/^```(?:json)?\s*/iu, '').replace(/```\s*$/u, '').trim(),
    text.slice(start, end + 1),
  ]
  for (const candidate of candidates) {
    try {
      const value = JSON.parse(candidate)
      if (value !== null && typeof value === 'object' && !Array.isArray(value)) return value
    } catch {
      // try the next candidate
    }
  }
  throw parseError('model answer is not valid JSON', { chars: text.length })
}

/**
 * Build the diagnosable parse failure.
 * @param {string} message - diagnostic.
 * @param {Record<string, unknown>} [details] - structured facts.
 * @returns {PocketTranslateError}
 */
function parseError(message, details = {}) {
  return new PocketTranslateError(CODES.SUMMARY_PARSE, message, { stage: 'parse', ...details })
}
