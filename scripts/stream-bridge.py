#!/usr/bin/env python3
"""Seerr approve → Prowlarr (all indexers) → TorrServer, plus Keep.

Keep copies a fully loaded torrent out through TorrServer's local stream
into MEDIA_ROOT. TorrServer's cache is pieces, so this is a local file copy,
not a hardlink and not a second swarm download. Refuses incomplete torrents.

Env:
  PROWLARR_URL, PROWLARR_API_KEY
  TORRSERVER_URL          default http://127.0.0.1:8090
  JELLYFIN_URL, JELLYFIN_API_KEY
  MEDIA_ROOT              default /srv/media
  BRIDGE_BIND             default 127.0.0.1
  BRIDGE_PORT             default 8765
  BRIDGE_TOKEN            optional; require Authorization: Bearer <token>
  STATE_PATH              default /var/lib/stream-bridge/state.json
"""

import json
import os
import re
import threading
import urllib.error
import urllib.parse
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

PROWLARR_URL = os.environ.get("PROWLARR_URL", "http://127.0.0.1:9696").rstrip("/")
PROWLARR_API_KEY = os.environ.get("PROWLARR_API_KEY", "<PROWLARR_API_KEY>")
TORRSERVER_URL = os.environ.get("TORRSERVER_URL", "http://127.0.0.1:8090").rstrip("/")
JELLYFIN_URL = os.environ.get("JELLYFIN_URL", "http://127.0.0.1:8096").rstrip("/")
JELLYFIN_API_KEY = os.environ.get("JELLYFIN_API_KEY", "<JELLYFIN_API_KEY>")
MEDIA_ROOT = Path(os.environ.get("MEDIA_ROOT", "/srv/media"))
BRIDGE_TOKEN = os.environ.get("BRIDGE_TOKEN", "")
STATE_PATH = Path(os.environ.get("STATE_PATH", "/var/lib/stream-bridge/state.json"))
VIDEO_EXT = {".mkv", ".mp4", ".avi", ".m4v"}
APPROVED = {"MEDIA_APPROVED", "MEDIA_AUTO_APPROVED"}

_lock = threading.Lock()


def _request(url, method="GET", body=None, headers=None, timeout=120):
    data = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method=method)
    for key, value in (headers or {}).items():
        req.add_header(key, value)
    if body is not None:
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        raw = resp.read()
        if not raw:
            return None
        ctype = resp.headers.get("Content-Type", "")
        if "json" in ctype or raw[:1] in (b"{", b"["):
            return json.loads(raw.decode())
        return raw


def load_state():
    if not STATE_PATH.exists():
        return {}
    return json.loads(STATE_PATH.read_text())


def save_state(state):
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    tmp = STATE_PATH.with_suffix(".tmp")
    tmp.write_text(json.dumps(state, indent=2))
    tmp.replace(STATE_PATH)


def field(obj, *names, default=None):
    if not isinstance(obj, dict):
        return default
    for name in names:
        if name in obj and obj[name] not in (None, ""):
            return obj[name]
    return default


def title_of(payload):
    media = payload.get("media") or {}
    title = field(media, "title", "name")
    if title:
        return str(title)
    subject = str(payload.get("subject") or "").strip()
    subject = re.sub(r"^(movie|tv|series)\s+", "", subject, flags=re.I)
    return subject or "untitled"


def media_type_of(payload):
    media = payload.get("media") or {}
    kind = str(field(media, "media_type", "mediaType", default="movie")).lower()
    return "tv" if kind in {"tv", "series"} else "movie"


def search_prowlarr(title, kind):
    categories = "5000" if kind == "tv" else "2000"
    query = urllib.parse.urlencode(
        {"query": title, "type": "search", "categories": categories}
    )
    rows = _request(
        f"{PROWLARR_URL}/api/v1/search?{query}",
        headers={"X-Api-Key": PROWLARR_API_KEY},
        timeout=180,
    )
    if not isinstance(rows, list):
        raise RuntimeError("Prowlarr search did not return a list")
    ranked = []
    for row in rows:
        link = field(row, "magnetUrl", "downloadUrl", "guid")
        if not link or not str(link).startswith(("magnet:", "http://", "https://")):
            continue
        ranked.append((int(field(row, "seeders", default=0) or 0), str(link), row.get("title")))
    if not ranked:
        raise RuntimeError(f"no release with a link for {title!r}")
    ranked.sort(key=lambda item: item[0], reverse=True)
    return ranked[0]


def torr_call(action, **extra):
    body = {"action": action}
    body.update(extra)
    return _request(f"{TORRSERVER_URL}/torrents", method="POST", body=body, timeout=180)


def add_torrent(link, title):
    result = torr_call("add", link=link, title=title, save_to_db=True)
    digest = field(result, "hash", "Hash")
    if not digest and isinstance(result, dict):
        digest = field(result.get("torrent") or {}, "hash", "Hash")
    if not digest:
        raise RuntimeError(f"TorrServer add returned no hash: {result!r}")
    return str(digest)


def torrent_status(digest):
    result = torr_call("get", hash=digest)
    if isinstance(result, list):
        result = result[0] if result else {}
    return result or {}


def video_file(status):
    files = field(status, "file_stats", "fileStats", default=[]) or []
    best = None
    for item in files:
        path = str(field(item, "path", "Path", default=""))
        ext = Path(path).suffix.lower()
        if ext not in VIDEO_EXT:
            continue
        length = int(field(item, "length", "Length", default=0) or 0)
        index = field(item, "id", "Id")
        if best is None or length > best[0]:
            best = (length, index, Path(path).name)
    if best is None:
        raise RuntimeError("no video file in the torrent")
    return best[1], best[2]


def is_complete(status):
    total = int(field(status, "torrent_size", "torrentSize", default=0) or 0)
    loaded = int(field(status, "loaded_size", "loadedSize", "download_size", default=0) or 0)
    return total > 0 and loaded >= total


def safe_name(name):
    cleaned = re.sub(r"[^\w.\- ()\[\]]+", "_", name).strip(" .")
    return cleaned or "video"


def keep(digest):
    with _lock:
        state = load_state()
        item = state.get(digest)
    if not item:
        raise RuntimeError("unknown hash")
    if item.get("kept"):
        return item["library_path"]
    status = torrent_status(digest)
    if not is_complete(status):
        raise RuntimeError("torrent is not complete; cache would not hold the whole file")
    index, filename = video_file(status)
    folder = "tv" if item.get("type") == "tv" else "movies"
    dest_dir = MEDIA_ROOT / folder / safe_name(item.get("title") or digest)
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / safe_name(filename)
    url = f"{TORRSERVER_URL}/stream/{digest}?index={index}&play"
    req = urllib.request.Request(url)
    with urllib.request.urlopen(req, timeout=None) as src, dest.open("wb") as out:
        while True:
            chunk = src.read(1024 * 1024)
            if not chunk:
                break
            out.write(chunk)
    try:
        _request(
            f"{JELLYFIN_URL}/Library/Refresh",
            method="POST",
            headers={"Authorization": f'MediaBrowser Token="{JELLYFIN_API_KEY}"'},
        )
    except urllib.error.URLError as exc:
        item["refresh_error"] = str(exc)
    item["kept"] = True
    item["library_path"] = str(dest)
    with _lock:
        state = load_state()
        state[digest] = item
        save_state(state)
    return str(dest)


def handle_hook(payload):
    kind = str(payload.get("notification_type") or payload.get("event") or "")
    kind = kind.upper()
    if kind not in APPROVED and "APPROVED" not in kind:
        return {"ignored": kind or "empty"}
    title = title_of(payload)
    media_type = media_type_of(payload)
    seeders, link, release = search_prowlarr(title, media_type)
    digest = add_torrent(link, title)
    item = {
        "title": title,
        "type": media_type,
        "hash": digest,
        "seeders": seeders,
        "release": release,
        "play": f"{TORRSERVER_URL}/stream/{digest}?index=1&play",
        "kept": False,
    }
    with _lock:
        state = load_state()
        state[digest] = item
        save_state(state)
    return item


class Handler(BaseHTTPRequestHandler):
    def _authorized(self):
        if not BRIDGE_TOKEN:
            return True
        return self.headers.get("Authorization") == f"Bearer {BRIDGE_TOKEN}"

    def _send(self, code, body, content_type="application/json"):
        raw = body if isinstance(body, bytes) else body.encode()
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if not self._authorized():
            self._send(401, {"error": "unauthorized"})
            return
        if self.path.split("?", 1)[0] not in {"/", "/health"}:
            self._send(404, {"error": "not found"})
            return
        if self.path.startswith("/health"):
            self._send(200, {"ok": True})
            return
        with _lock:
            state = load_state()
        rows = []
        for digest, item in state.items():
            title = safe_name(str(item.get("title") or digest))
            play = item.get("play") or ""
            kept = "kept" if item.get("kept") else "temp"
            rows.append(
                "<tr>"
                f"<td>{title}</td><td>{kept}</td>"
                f"<td><a href=\"{play}\">play</a></td>"
                "<td><form method=\"post\" action=\"/keep\">"
                f"<input type=\"hidden\" name=\"hash\" value=\"{digest}\"/>"
                "<button type=\"submit\">Keep</button></form></td>"
                "</tr>"
            )
        html = (
            "<!doctype html><meta charset=utf-8><title>stream</title>"
            "<h1>Stream</h1><p>Keep copies the finished temp file into the library. "
            "It fails once TorrServer has dropped the cache.</p>"
            "<table><tr><th>Title</th><th></th><th></th><th></th></tr>"
            + "".join(rows)
            + "</table>"
        )
        self._send(200, html, "text/html; charset=utf-8")

    def do_POST(self):
        if not self._authorized():
            self._send(401, {"error": "unauthorized"})
            return
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length else b""
        path = self.path.split("?", 1)[0]
        try:
            if path == "/hook":
                payload = json.loads(raw.decode() or "{}")
                self._send(200, handle_hook(payload))
                return
            if path == "/keep":
                ctype = self.headers.get("Content-Type", "")
                if "json" in ctype:
                    digest = str(json.loads(raw.decode() or "{}").get("hash") or "")
                else:
                    form = urllib.parse.parse_qs(raw.decode())
                    digest = (form.get("hash") or [""])[0]
                if not digest:
                    raise RuntimeError("hash required")
                path_out = keep(digest)
                if "json" in ctype:
                    self._send(200, {"kept": path_out})
                else:
                    self.send_response(303)
                    self.send_header("Location", "/")
                    self.end_headers()
                return
        except Exception as exc:  # surface the failure on the page, not a stack
            self._send(400, {"error": str(exc)})
            return
        self._send(404, {"error": "not found"})

    def log_message(self, fmt, *args):
        print("[stream-bridge]", fmt % args)


def main():
    host = os.environ.get("BRIDGE_BIND", "127.0.0.1")
    port = int(os.environ.get("BRIDGE_PORT", "8765"))
    STATE_PATH.parent.mkdir(parents=True, exist_ok=True)
    httpd = ThreadingHTTPServer((host, port), Handler)
    print(f"stream-bridge listening on http://{host}:{port}")
    httpd.serve_forever()


if __name__ == "__main__":
    main()
