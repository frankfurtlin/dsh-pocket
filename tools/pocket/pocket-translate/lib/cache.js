/**
 * Bounded in-memory cache for generated answers.
 *
 * The caller supplies the exact identity (the summary cache keys on
 * `sha256(title + text + bodyHash + promptVersion)`), so a cached answer can
 * never answer a different request. Eviction is LRU by insertion order; a
 * character budget bounds memory even when every entry is short, and a TTL
 * bounds staleness.
 * @module dsh-pocket-translate/cache
 */

/** @typedef {{hits: number, misses: number, evictions: number, expired: number}} CacheCounters */

export class BoundedCache {
  /** @type {Map<string, {value: string, expiresAt: number, chars: number}>} */
  #entries = new Map()
  #chars = 0
  /** @type {CacheCounters} */
  counters = { hits: 0, misses: 0, evictions: 0, expired: 0 }

  /**
   * @param {{maxEntries: number, maxChars: number, ttlMs: number}} limits - bounds and lifetime.
   */
  constructor({ maxEntries, maxChars, ttlMs }) {
    this.maxEntries = maxEntries
    this.maxChars = maxChars
    this.ttlMs = ttlMs
  }

  /** @returns {boolean} whether caching is enabled at all. */
  get enabled() {
    return this.maxEntries > 0 && this.maxChars > 0 && this.ttlMs > 0
  }

  /**
   * @param {string} key - exact identity chosen by the caller.
   * @returns {string | undefined} the cached answer.
   */
  get(key) {
    if (!this.enabled) return undefined
    const entry = this.#entries.get(key)
    if (entry === undefined) {
      this.counters.misses++
      return undefined
    }
    if (entry.expiresAt <= Date.now()) {
      this.#entries.delete(key)
      this.#chars -= entry.chars
      this.counters.expired++
      this.counters.misses++
      return undefined
    }
    // Refresh LRU order: re-inserting moves the key to the tail.
    this.#entries.delete(key)
    this.#entries.set(key, entry)
    this.counters.hits++
    return entry.value
  }

  /**
   * @param {string} key - exact identity chosen by the caller.
   * @param {string} value - the answer to cache.
   * @returns {void}
   */
  set(key, value) {
    if (!this.enabled) return
    const chars = key.length + value.length
    if (chars > this.maxChars) return
    const previous = this.#entries.get(key)
    if (previous !== undefined) {
      this.#chars -= previous.chars
      this.#entries.delete(key)
    }
    this.#entries.set(key, { value, expiresAt: Date.now() + this.ttlMs, chars })
    this.#chars += chars
    while (this.#entries.size > this.maxEntries || this.#chars > this.maxChars) {
      const oldest = this.#entries.keys().next()
      if (oldest.done === true) break
      const evicted = this.#entries.get(oldest.value)
      this.#entries.delete(oldest.value)
      if (evicted !== undefined) this.#chars -= evicted.chars
      this.counters.evictions++
    }
  }

  /** @returns {{entries: number, chars: number, maxEntries: number, maxChars: number, ttlMs: number} & CacheCounters} */
  stats() {
    return {
      entries: this.#entries.size,
      chars: this.#chars,
      maxEntries: this.maxEntries,
      maxChars: this.maxChars,
      ttlMs: this.ttlMs,
      ...this.counters,
    }
  }

  /** @returns {void} */
  clear() {
    this.#entries.clear()
    this.#chars = 0
  }
}

