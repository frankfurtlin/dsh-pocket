#!/usr/bin/env python3
"""App 操作日志的接收端：127.0.0.1:8791，只对 Caddy 的 /pocket/log 暴露。

设计（贴合这台机器的约定）：
- 只监听回环，公网只能经 Caddy 进来；Caddy 侧再限制方法与大小。
- **第一件事就是鉴权**：Authorization: Bearer <token>，token 在
  /root/.secrets/pocket-log.env（0600），空则整个服务拒绝启动。
- 写入 /root/logs/pocket/app/<device>-<YYYYMMDD>.jsonl（一行一个事件），
  由 cron 定期打包上传到 COS（pocket/logs/…），本机保留 30 天。

请求体（应用侧决定，服务端只做校验与落盘）：
    {"device":"<id>","app":"<version>","events":[{"ts":"…","event":"…", …}, …]}
"""
from __future__ import annotations

import base64
import ipaddress
import json
import os
import re
import socket
import sys
import threading
import xml.etree.ElementTree as ET
from urllib.parse import parse_qs, urlparse
from urllib.request import Request, urlopen
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = '127.0.0.1'
PORT = int(os.environ.get('POCKET_LOG_PORT', '8791'))
OUT_DIR = os.environ.get('POCKET_LOG_DIR', '/root/logs/pocket/app')
FEEDBACK_DIR = os.environ.get('POCKET_FEEDBACK_DIR', '/root/logs/pocket/feedback')
PUBLISH_ROOT = os.environ.get('POCKET_PUBLISH_ROOT', '/srv/hermes/pocket')
FEEDBACK_PATH = re.compile(r'^/pocket/([a-z0-9]+)/feedback$')
SOURCES_PATH = re.compile(r'^/pocket/([a-z0-9]+)/sources$')
TIMELINE_PATH = re.compile(r'^/pocket/([a-z0-9]+)/timeline$')
SEARCH_PATH = re.compile(r'^/pocket/([a-z0-9]+)/search$')
TIMELINE_PAGE = 20
TIMELINE_MAX = 40
INTERESTS_FILE = os.environ.get('POCKET_INTERESTS_FILE', '/root/workspace/dsh-pocket/tools/pocket/interests.json')
MAX_FEEDS = 20
SECRET_FILE = os.environ.get('POCKET_LOG_ENV', '/root/.secrets/pocket-log.env')
MAX_BODY = 256 * 1024          # 一次最多 256 KB
MAX_EVENTS = 500
TZ = timezone(timedelta(hours=8))

_lock = threading.Lock()


def load_token() -> str:
    token = os.environ.get('POCKET_LOG_TOKEN', '')
    if token:
        return token
    try:
        with open(SECRET_FILE, encoding='utf-8') as f:
            for line in f:
                line = line.strip()
                if line.startswith('POCKET_LOG_TOKEN='):
                    return line.split('=', 1)[1].strip()
    except FileNotFoundError:
        pass
    return ''


TOKEN = load_token()


class Handler(BaseHTTPRequestHandler):
    server_version = 'pocket-log/1'

    def log_message(self, fmt: str, *args) -> None:      # 不把每条请求写进 journal
        pass

    def _deny(self, code: int, message: str) -> None:
        body = json.dumps({'ok': False, 'error': message}).encode()
        self.send_response(code)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:                             # noqa: N802
        path = self.path.split('?')[0]
        match = SOURCES_PATH.match(path)
        if match:
            self._sources_get(match.group(1))
            return
        match = TIMELINE_PATH.match(path)
        if match:
            try:
                cursor, limit = _query_int(self.path, 'cursor', 'limit')
                body = _timeline_payload(match.group(1), cursor, limit, _query_date(self.path))
            except ValueError as exc:
                self._deny(400, str(exc))
                return
            if body is None:
                self._deny(404, 'unknown feed')
                return
            self._json(body)
            return
        match = SEARCH_PATH.match(path)
        if match:
            try:
                body = _search_payload(match.group(1), *_query_search(self.path))
            except ValueError as exc:
                self._deny(400, str(exc))
                return
            if body is None:
                self._deny(404, 'unknown feed')
                return
            self._json(body)
            return
        self._deny(404, 'not found')

    def do_POST(self) -> None:                            # noqa: N802
        path = self.path.split('?')[0]
        match = FEEDBACK_PATH.match(path)
        if match:
            self._feedback(match.group(1))
            return
        match = SOURCES_PATH.match(path)
        if match:
            self._sources_post(match.group(1))
            return
        if path != '/pocket/log':
            self._deny(404, 'not found')
            return
        if TOKEN and self.headers.get('Authorization', '') != f'Bearer {TOKEN}':
            self._deny(401, 'unauthorized')
            return
        try:
            length = int(self.headers.get('Content-Length', '0'))
        except ValueError:
            self._deny(400, 'bad length')
            return
        if length <= 0 or length > MAX_BODY:
            self._deny(413, 'body too large')
            return

        raw = self.rfile.read(length)
        try:
            payload = json.loads(raw)
        except json.JSONDecodeError:
            self._deny(400, 'bad json')
            return
        if not isinstance(payload, dict):
            self._deny(400, 'bad payload')
            return
        events = payload.get('events')
        if not isinstance(events, list) or not events:
            self._deny(400, 'no events')
            return
        if len(events) > MAX_EVENTS:
            self._deny(413, 'too many events')
            return

        device = ''.join(ch for ch in str(payload.get('device', 'unknown')) if ch.isalnum() or ch in '-_')[:48] or 'unknown'
        app = str(payload.get('app', ''))[:32]
        now = datetime.now(TZ)
        path = os.path.join(OUT_DIR, f'{device}-{now:%Y%m%d}.jsonl')
        os.makedirs(OUT_DIR, exist_ok=True)

        with _lock, open(path, 'a', encoding='utf-8') as f:
            for event in events:
                if not isinstance(event, dict):
                    continue
                event = dict(event)
                event['device'] = device
                event['app'] = app
                event['receivedAt'] = now.isoformat()
                f.write(json.dumps(event, ensure_ascii=False) + '\n')

        self._ok(len(events))

    def _sources_file(self, secret: str) -> str:
        return os.path.join(PUBLISH_ROOT, secret, 'sources.json')

    def _sources_get(self, secret: str) -> None:
        if not os.path.isdir(os.path.join(PUBLISH_ROOT, secret)):
            self._deny(404, 'unknown feed')
            return
        try:
            with open(self._sources_file(secret), encoding='utf-8') as f:
                saved = json.load(f)
        except (OSError, json.JSONDecodeError):
            saved = {}
        topics: list[dict] = []
        defaults: list[dict] = []
        try:
            with open(INTERESTS_FILE, encoding='utf-8') as f:
                interests = json.load(f)
            topics = [{'id': t.get('id'), 'label': t.get('label')}
                      for t in (interests.get('topics') or []) if isinstance(t, dict) and t.get('label')]
            for feed in interests.get('feeds') or []:
                if isinstance(feed, dict) and feed.get('name'):
                    defaults.append({'name': feed.get('name'), 'topic': feed.get('topic') or '',
                                     'url': feed.get('url') or ''})
        except (OSError, json.JSONDecodeError):
            pass
        body = json.dumps({'ok': True, 'disabled': saved.get('disabled') or [],
                           'feeds': saved.get('feeds') or [], 'defaultFeeds': defaults,
                           'topics': topics,
                           'builtin': ['AI HOT', 'GitHub Trending', 'Product Hunt', 'Hacker News',
                                       '知乎日报', 'arXiv', '市场报告', '中国高层会议']},
                          ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _sources_post(self, secret: str) -> None:
        if not os.path.isdir(os.path.join(PUBLISH_ROOT, secret)):
            self._deny(404, 'unknown feed')
            return
        try:
            length = int(self.headers.get('Content-Length', '0'))
        except ValueError:
            self._deny(400, 'bad length')
            return
        if length <= 0 or length > 16 * 1024:
            self._deny(413, 'body too large')
            return
        try:
            payload = json.loads(self.rfile.read(length))
        except json.JSONDecodeError:
            self._deny(400, 'bad json')
            return
        if not isinstance(payload, dict):
            self._deny(400, 'bad payload')
            return
        disabled = [n for n in (payload.get('disabled') or []) if isinstance(n, str)][:100]
        feeds_in = payload.get('feeds') or []
        if not isinstance(feeds_in, list) or len(feeds_in) > MAX_FEEDS:
            self._deny(400, f'最多 {MAX_FEEDS} 个自定义源')
            return
        try:
            with open(self._sources_file(secret), encoding='utf-8') as f:
                old = json.load(f)
        except (OSError, json.JSONDecodeError):
            old = {}
        old_by_name = {str(f.get('name')): f for f in old.get('feeds') or [] if isinstance(f, dict)}
        feeds = []
        seen: set[str] = set()
        for feed in feeds_in:
            if not isinstance(feed, dict):
                self._deny(400, 'bad feed')
                return
            name = str(feed.get('name') or '').strip()
            url = str(feed.get('url') or '').strip()
            topic = str(feed.get('topic') or '').strip()
            if not name or len(name) > 40 or not url or not topic:
                self._deny(400, '名称、地址、方向都要填（名称最多 40 字）')
                return
            if name in seen:
                self._deny(400, f'来源重名：{name}')
                return
            seen.add(name)
            if not _public_url(url):
                self._deny(400, f'{name}：只允许公网 http/https 地址')
                return
            unchanged = old_by_name.get(name)
            if not (unchanged and unchanged.get('url') == url):
                test = _test_feed(url)
                if test is None:
                    self._deny(400, f'{name}：抓取失败或不是 RSS/Atom')
                    return
            feeds.append({'name': name, 'url': url, 'topic': topic,
                          'base': 5, 'max': 10})
        path = self._sources_file(secret)
        tmp = path + '.tmp'
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump({'disabled': disabled, 'feeds': feeds, 'updatedAt': datetime.now(TZ).isoformat()}, f, ensure_ascii=False)
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
        self._ok(len(feeds))

    def _json(self, payload: dict) -> None:
        body = json.dumps(payload, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _ok(self, accepted: int) -> None:
        body = json.dumps({'ok': True, 'accepted': accepted}).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _feedback(self, secret: str) -> None:
        """兴趣推送的阅读回执：路径里的 secret 就是凭据（和 digest.json 同一个）。

        只收 `{events:[{event, id, source, tags, ts}]}`，落 /root/logs/pocket/feedback/；
        digest.py 下一轮据此算来源/方向点击率，不读正文、不读用户身份。
        """
        if not os.path.isdir(os.path.join(PUBLISH_ROOT, secret)):
            self._deny(404, 'unknown feed')
            return
        try:
            length = int(self.headers.get('Content-Length', '0'))
        except ValueError:
            self._deny(400, 'bad length')
            return
        if length <= 0 or length > 64 * 1024:
            self._deny(413, 'body too large')
            return
        try:
            payload = json.loads(self.rfile.read(length))
        except json.JSONDecodeError:
            self._deny(400, 'bad json')
            return
        events = payload.get('events') if isinstance(payload, dict) else None
        if not isinstance(events, list) or not events or len(events) > 100:
            self._deny(400, 'no events')
            return
        now = datetime.now(TZ)
        os.makedirs(FEEDBACK_DIR, exist_ok=True)
        path = os.path.join(FEEDBACK_DIR, f'{secret}-{now:%Y%m%d}.jsonl')
        with _lock, open(path, 'a', encoding='utf-8') as f:
            for event in events:
                if not isinstance(event, dict):
                    continue
                row = {k: event.get(k) for k in ('event', 'id', 'source', 'tags', 'ts')}
                row['receivedAt'] = now.isoformat()
                f.write(json.dumps(row, ensure_ascii=False) + '\n')
        self._ok(len(events))


def _public_url(url: str) -> bool:
    """http(s) 且解析到的每个地址都是公网地址（防 SSRF / 内网探测）。"""
    try:
        parsed = urlparse(url)
        if parsed.scheme not in ('http', 'https') or not parsed.hostname:
            return False
        infos = socket.getaddrinfo(parsed.hostname, None)
    except (OSError, ValueError):
        return False
    if not infos:
        return False
    for info in infos:
        try:
            ip = ipaddress.ip_address(info[4][0])
        except ValueError:
            return False
        if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved or ip.is_multicast or ip.is_unspecified:
            return False
    return True


def _test_feed(url: str) -> int | None:
    """抓一次并确认是 RSS/Atom；返回条目数，失败返回 None。"""
    try:
        request = Request(url, headers={'User-Agent': 'dsh-pocket-sources/1.0'})
        with urlopen(request, timeout=12) as response:
            raw = response.read(2 * 1024 * 1024 + 1)
        if len(raw) > 2 * 1024 * 1024:
            return None
        root = ET.fromstring(raw)
    except Exception:                                  # noqa: BLE001 - 任何解析/网络问题都算失败
        return None
    if root.tag == '{http://www.w3.org/2005/Atom}feed':
        return len(root.findall('{http://www.w3.org/2005/Atom}entry'))
    # RSS 1.0（RDF）的 item 带 {http://purl.org/rss/1.0/} 命名空间，按本地名找兼容 1.0/2.0。
    items = [el for el in root.iter() if el.tag.rsplit('}', 1)[-1] == 'item']
    if items:
        return len(items)
    root_name = root.tag.rsplit('}', 1)[-1]
    return 0 if root_name.lower() in ('rss', 'rdf') else None


def _query_int(path: str, cursor_key: str, limit_key: str) -> tuple[str | None, int]:
    query = parse_qs(urlparse(path).query)
    cursor = (query.get(cursor_key) or [None])[0]
    try:
        limit = int((query.get(limit_key) or [str(TIMELINE_PAGE)])[0])
    except (TypeError, ValueError):
        limit = TIMELINE_PAGE
    return cursor, max(1, min(TIMELINE_MAX, limit))


def _query_date(path: str) -> str | None:
    """Optional `date=YYYY-MM-DD` filter; the day is Asia/Shanghai, like the UI."""
    query = parse_qs(urlparse(path).query)
    raw = str((query.get('date') or [''])[0]).strip()
    if not raw:
        return None
    try:
        datetime.strptime(raw, '%Y-%m-%d')
    except ValueError:
        raise ValueError('invalid date') from None
    return raw


def _query_search(path: str) -> tuple[str, int, int]:
    query = parse_qs(urlparse(path).query)
    text = str((query.get('q') or [''])[0]).strip()[:80]
    try:
        offset = int((query.get('offset') or ['0'])[0])
    except (TypeError, ValueError):
        offset = 0
    try:
        limit = int((query.get('limit') or [str(TIMELINE_PAGE)])[0])
    except (TypeError, ValueError):
        limit = TIMELINE_PAGE
    return text, max(0, offset), max(1, min(TIMELINE_MAX, limit))


def _read_json(path: str):
    try:
        with open(path, encoding='utf-8') as handle:
            return json.load(handle)
    except (OSError, json.JSONDecodeError):
        return None


def _encode_cursor(value: dict) -> str:
    raw = json.dumps(value, separators=(',', ':')).encode()
    return base64.urlsafe_b64encode(raw).decode().rstrip('=')


def _decode_cursor(value: str) -> dict:
    try:
        padded = value + '=' * (-len(value) % 4)
        decoded = json.loads(base64.urlsafe_b64decode(padded.encode()).decode())
    except (ValueError, json.JSONDecodeError, UnicodeDecodeError):
        raise ValueError('invalid cursor') from None
    if not isinstance(decoded, dict) or not isinstance(decoded.get('k'), str):
        raise ValueError('invalid cursor')
    try:
        offset = int(decoded.get('o', 0))
    except (TypeError, ValueError):
        raise ValueError('invalid cursor') from None
    if offset < 0:
        raise ValueError('invalid cursor')
    return {'k': decoded['k'], 'o': offset}


def _feed_refs(secret: str) -> list[dict] | None:
    root = os.path.join(PUBLISH_ROOT, secret)
    if not os.path.isdir(root):
        return None
    refs: list[dict] = []
    current_path = os.path.join(root, 'digest.json')
    current = _read_json(current_path) or {}
    current_at = current.get('generatedAt') if isinstance(current, dict) else None
    if isinstance(current, dict) and current.get('items'):
        refs.append({'key': 'current', 'at': current_at or '', 'path': current_path})
    index = _read_json(os.path.join(root, 'history', 'index.json')) or {}
    for batch in (index.get('batches') or []) if isinstance(index, dict) else []:
        if not isinstance(batch, dict) or not batch.get('id'):
            continue
        if isinstance(current, dict) and current.get('items') and batch.get('at') == current_at:
            continue
        path = os.path.join(root, 'history', f"{batch['id']}.json")
        if os.path.exists(path):
            refs.append({'key': str(batch['id']), 'at': batch.get('at') or '', 'path': path})
    return refs


def _feed_day(at: str) -> str:
    try:
        when = datetime.fromisoformat(str(at).replace('Z', '+00:00'))
    except ValueError:
        return ''
    if when.tzinfo is None:
        when = when.replace(tzinfo=TZ)
    return when.astimezone(TZ).strftime('%Y-%m-%d')


def _timeline_payload(secret: str, cursor: str | None, limit: int, date: str | None = None) -> dict | None:
    refs = _feed_refs(secret)
    if refs is None:
        return None
    if date:
        try:
            datetime.strptime(date, '%Y-%m-%d')
        except ValueError:
            raise ValueError('invalid date') from None
        refs = [ref for ref in refs if _feed_day(ref['at']) == date]
    start_ridx, start_off = 0, 0
    if cursor:
        decoded = _decode_cursor(cursor)
        for index, ref in enumerate(refs):
            if ref['key'] == decoded['k']:
                start_ridx, start_off = index, decoded['o']
                break
        else:
            raise ValueError('stale cursor')
    page: list[dict] = []
    seen: set[str] = set()
    for ridx in range(start_ridx, len(refs)):
        ref = refs[ridx]
        batch = _read_json(ref['path']) or {}
        items = batch.get('items') if isinstance(batch, dict) else None
        if not isinstance(items, list):
            items = []
        offset = start_off if ridx == start_ridx else 0
        for pos in range(offset, len(items)):
            item = items[pos]
            if not isinstance(item, dict):
                continue
            item_id = str(item.get('id') or '')
            if item_id and item_id in seen:
                continue
            if item_id:
                seen.add(item_id)
            copy = dict(item)
            copy['feedAt'] = ref['at']
            copy['feedBatch'] = ref['key']
            page.append(copy)
            if len(page) >= limit:
                next_off = pos + 1
                has_more = next_off < len(items) or ridx + 1 < len(refs)
                next_cursor = _encode_cursor({'k': ref['key'], 'o': next_off}) if has_more else None
                return {'ok': True, 'items': page, 'nextCursor': next_cursor, 'hasMore': has_more}
    return {'ok': True, 'items': page, 'nextCursor': None, 'hasMore': False}


def _search_text(item: dict) -> str:
    parts = [str(item.get('title') or ''), str(item.get('summary') or ''),
             str(item.get('source') or ''), ' '.join(str(tag) for tag in (item.get('tags') or []))]
    summary = item.get('aiSummary') if isinstance(item.get('aiSummary'), dict) else {}
    parts.extend([str(summary.get('tldr') or ''), ' '.join(str(p) for p in (summary.get('points') or [])),
                  str(summary.get('why') or '')])
    detail = item.get('aiDetail') if isinstance(item.get('aiDetail'), dict) else {}
    for section in (detail.get('sections') or []):
        if isinstance(section, dict):
            parts.extend([str(section.get('h') or ''), str(section.get('p') or '')])
    return ' '.join(parts).lower()


def _search_payload(secret: str, query: str, offset: int, limit: int) -> dict | None:
    refs = _feed_refs(secret)
    if refs is None:
        return None
    needle = query.strip().lower()
    if not needle:
        return {'ok': True, 'items': [], 'nextOffset': None, 'hasMore': False}
    matches: list[dict] = []
    seen: set[str] = set()
    stop_at = offset + limit + 1
    for ref in refs:
        batch = _read_json(ref['path']) or {}
        items = batch.get('items') if isinstance(batch, dict) else None
        if not isinstance(items, list):
            continue
        for item in items:
            if not isinstance(item, dict):
                continue
            item_id = str(item.get('id') or '')
            if item_id in seen:
                continue
            if needle not in _search_text(item):
                continue
            if item_id:
                seen.add(item_id)
            copy = dict(item)
            copy['feedAt'] = ref['at']
            copy['feedBatch'] = ref['key']
            matches.append(copy)
            if len(matches) >= stop_at:
                break
        if len(matches) >= stop_at:
            break
    page = matches[offset:offset + limit]
    has_more = len(matches) > offset + limit
    return {'ok': True, 'items': page, 'nextOffset': offset + len(page) if has_more else None,
            'hasMore': has_more}


def main() -> int:
    if not TOKEN:
        print(f'拒绝启动：{SECRET_FILE} 里没有 POCKET_LOG_TOKEN', file=sys.stderr)
        return 1
    os.makedirs(OUT_DIR, exist_ok=True)
    server = ThreadingHTTPServer((HOST, PORT), Handler)
    print(f'pocket log 接收端 {HOST}:{PORT} → {OUT_DIR}')
    server.serve_forever()
    return 0


if __name__ == '__main__':
    sys.exit(main())
