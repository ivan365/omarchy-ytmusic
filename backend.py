#!/usr/bin/env python3
"""
Standalone YouTube Music backend daemon for the Omarchy YouTube Music plugin.
Communicates over stdin/stdout using newline-delimited JSON (NDJSON).
Uses mpv (JSON IPC) for playback and YouTube Music InnerTube API + yt-dlp
browser cookie extraction for search, radio queue, and user account playlists.
"""

from __future__ import annotations

import atexit
import hashlib
import http.cookiejar
import json
import os
import platform
import random
import re
import shutil
import signal
import socket
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

# Support yt-dlp packaged either as a zipapp (/usr/bin/yt-dlp) or a Python module.
YTDLP_BIN = shutil.which("yt-dlp") or "/usr/bin/yt-dlp"
if os.path.exists(YTDLP_BIN) and YTDLP_BIN not in sys.path:
    sys.path.append(YTDLP_BIN)

PLUGIN_DIR = Path(__file__).resolve().parent
PLUGIN_ID = "io.github.ivan365.ytmusic"
STATE_DIR = Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / PLUGIN_ID
COVER_DIR = Path("/tmp") / f"omarchy-ytmusic-covers-{os.getuid()}"
SOCK_PATH = Path(os.environ.get("XDG_RUNTIME_DIR", "/tmp")) / f"omarchy-ytmusic-mpv-{os.getpid()}.sock"
COOKIES_TXT = PLUGIN_DIR / "cookies.txt"
STATE_FILE = STATE_DIR / "state.json"

INNERTUBE_BASE = "https://music.youtube.com/youtubei/v1"
YTM_ORIGIN = "https://music.youtube.com"
ARCH = platform.machine() or "x86_64"
USER_AGENT = (
    f"Mozilla/5.0 (X11; Linux {ARCH}) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
)
CLIENT_CONTEXT = {
    "client": {
        "clientName": "WEB_REMIX",
        "clientVersion": "1.20260101.01.00",
        "hl": "en",
        "gl": "US",
    }
}

VIDEO_ID_RE = re.compile(r"^[A-Za-z0-9_-]{6,20}$")
BROWSE_ID_RE = re.compile(r"^[A-Za-z0-9_-]{2,120}$")
ALLOWED_COVER_HOSTS = (
    "lh3.googleusercontent.com",
    "yt3.googleusercontent.com",
    "i.ytimg.com",
    "i9.ytimg.com",
)
SUPPORTED_BROWSERS = ("zen", "chromium", "brave", "chrome", "firefox", "vivaldi", "edge")
MAX_RESPONSE_BYTES = 4 * 1024 * 1024
MAX_COVER_BYTES = 2 * 1024 * 1024
MAX_SEARCH_ITEMS = 25
MAX_PLAYLIST_ITEMS = 150
MAX_PLAYLISTS = 80


def clean_str(val: Any, limit: int = 200) -> str:
    if val is None:
        return ""
    s = str(val).replace("\r", " ").replace("\n", " ").strip()
    return s[:limit]


def extract_runs_text(obj: Any) -> str:
    if not isinstance(obj, dict):
        return ""
    if "simpleText" in obj:
        return clean_str(obj["simpleText"])
    runs = obj.get("runs")
    if isinstance(runs, list):
        return clean_str("".join(str(r.get("text", "")) for r in runs if isinstance(r, dict)))
    return ""


def best_thumbnail(obj: Any) -> str:
    thumbs = None
    if isinstance(obj, dict):
        if "thumbnails" in obj:
            thumbs = obj["thumbnails"]
        elif "musicThumbnailRenderer" in obj:
            thumbs = obj["musicThumbnailRenderer"].get("thumbnail", {}).get("thumbnails")
        elif "thumbnail" in obj and isinstance(obj["thumbnail"], dict):
            thumbs = obj["thumbnail"].get("thumbnails")
    if not isinstance(thumbs, list) or not thumbs:
        return ""
    best = thumbs[-1]
    for t in thumbs:
        if isinstance(t, dict) and t.get("width", 0) >= 220:
            best = t
            break
    url = str(best.get("url", "")) if isinstance(best, dict) else ""
    if url.startswith("//"):
        url = "https:" + url
    return url


def parse_duration_text(text: str) -> int:
    text = text.strip()
    if not text or not re.match(r"^\d+:\d{2}(:\d{2})?$", text):
        return 0
    parts = [int(p) for p in text.split(":")]
    if len(parts) == 2:
        return parts[0] * 60 + parts[1]
    if len(parts) == 3:
        return parts[0] * 3600 + parts[1] * 60 + parts[2]
    return 0


class CookieManager:
    """Loads YouTube Music cookies from cookies.txt or an installed browser via yt-dlp."""

    def __init__(self, preferred_browser: str = "auto") -> None:
        self.preferred_browser = preferred_browser
        self.active_source: str = ""
        self.active_profile: str = ""
        self.cookie_header: str = ""
        self.sapisid: str = ""
        self.authenticated: bool = False
        self.last_error: str = ""

    def refresh(self, preferred_browser: str | None = None) -> bool:
        if preferred_browser is not None:
            self.preferred_browser = preferred_browser

        self.active_source = ""
        self.active_profile = ""
        self.cookie_header = ""
        self.sapisid = ""
        self.authenticated = False
        self.last_error = ""

        if COOKIES_TXT.is_file() and self.preferred_browser in ("auto", "cookies.txt"):
            jar = http.cookiejar.MozillaCookieJar()
            try:
                jar.load(str(COOKIES_TXT), ignore_discard=True, ignore_expires=True)
                if self._apply_jar(jar, "cookies.txt"):
                    return True
            except Exception as exc:
                self.last_error = f"cookies.txt: {exc}"

        try:
            from yt_dlp.cookies import extract_cookies_from_browser
        except Exception as exc:
            self.last_error = f"yt-dlp cookies unavailable: {exc}"
            return False

        candidates = (
            [self.preferred_browser]
            if self.preferred_browser in SUPPORTED_BROWSERS
            else list(SUPPORTED_BROWSERS)
        )
        for browser in candidates:
            profile_path = self._browser_profile_path(browser)
            if not profile_path:
                continue
            try:
                if browser == "zen":
                    jar = extract_cookies_from_browser("firefox", profile=str(profile_path))
                else:
                    jar = extract_cookies_from_browser(browser)
                if self._apply_jar(jar, browser):
                    self.active_profile = str(profile_path)
                    return True
            except Exception as exc:
                self.last_error = f"{browser}: {exc}"
                continue

        return False

    @staticmethod
    def _browser_profile_path(browser: str) -> Path | None:
        home = Path.home()
        if browser == "zen":
            for cand in (home / ".config/zen", home / ".zen"):
                if cand.exists():
                    return cand
            return None
        mapping = {
            "chromium": home / ".config/chromium",
            "chrome": home / ".config/google-chrome",
            "brave": home / ".config/BraveSoftware/Brave-Browser",
            "vivaldi": home / ".config/vivaldi",
            "edge": home / ".config/microsoft-edge",
            "firefox": home / ".mozilla/firefox",
        }
        p = mapping.get(browser)
        return p if (p and p.exists()) else None

    def ytdl_cookie_option(self) -> str:
        if self.active_source == "cookies.txt" and COOKIES_TXT.is_file():
            return f"cookies={COOKIES_TXT}"
        if self.active_source == "zen" and self.active_profile:
            return f"cookies-from-browser=firefox:{self.active_profile}"
        if self.active_source in SUPPORTED_BROWSERS:
            return f"cookies-from-browser={self.active_source}"
        return ""

    def _apply_jar(self, jar: http.cookiejar.CookieJar, source: str) -> bool:
        pairs: dict[str, str] = {}
        for c in jar:
            dom = (c.domain or "").lstrip(".").lower()
            if dom == "youtube.com" or dom.endswith(".youtube.com"):
                pairs[c.name] = c.value

        sapisid = pairs.get("SAPISID") or pairs.get("__Secure-3PAPISID") or ""
        if not sapisid:
            return False

        self.active_source = source
        self.sapisid = sapisid
        self.cookie_header = "; ".join(f"{k}={v}" for k, v in pairs.items())
        self.authenticated = True
        self.last_error = ""
        return True

    def auth_headers(self) -> dict[str, str]:
        headers = {
            "User-Agent": USER_AGENT,
            "Content-Type": "application/json",
            "Origin": YTM_ORIGIN,
            "Referer": YTM_ORIGIN + "/",
            "X-Goog-AuthUser": "0",
            "X-Origin": YTM_ORIGIN,
        }
        if self.authenticated and self.sapisid and self.cookie_header:
            ts = str(int(time.time()))
            digest = hashlib.sha1(f"{ts} {self.sapisid} {YTM_ORIGIN}".encode("utf-8")).hexdigest()
            headers["Cookie"] = self.cookie_header
            headers["Authorization"] = f"SAPISIDHASH {ts}_{digest}"
        return headers


class InnerTubeClient:
    """Minimal, bounded YouTube Music InnerTube API client."""

    def __init__(self, cookies: CookieManager) -> None:
        self.cookies = cookies

    def _post(self, endpoint: str, body: dict[str, Any], timeout: int = 12) -> dict[str, Any]:
        payload = {"context": CLIENT_CONTEXT, **body}
        data = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(
            f"{INNERTUBE_BASE}/{endpoint}?prettyPrint=false",
            data=data,
            headers=self.cookies.auth_headers(),
            method="POST",
        )
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            raw = resp.read(MAX_RESPONSE_BYTES + 1)
            if len(raw) > MAX_RESPONSE_BYTES:
                raise ValueError("Response too large")
            return json.loads(raw.decode("utf-8", errors="replace"))

    def search_songs(self, query: str) -> list[dict[str, Any]]:
        query = clean_str(query, 150)
        if not query:
            return []
        data = self._post(
            "search",
            {"query": query, "params": "EgWKAQIIAWoKEAkQBRAKEAMQBA%3D%3D"},
        )
        items = self._extract_responsive_tracks(data, limit=MAX_SEARCH_ITEMS)
        if not items:
            data = self._post("search", {"query": query})
            items = self._extract_responsive_tracks(data, limit=MAX_SEARCH_ITEMS)
        return items

    def get_library_playlists(self) -> list[dict[str, Any]]:
        if not self.cookies.authenticated:
            return []
        data = self._post("browse", {"browseId": "FEmusic_liked_playlists"})
        playlists: list[dict[str, Any]] = []
        seen: set[str] = set()

        def walk(node: Any) -> None:
            if len(playlists) >= MAX_PLAYLISTS:
                return
            if isinstance(node, dict):
                two = node.get("musicTwoRowItemRenderer")
                if isinstance(two, dict):
                    browse_id = (
                        two.get("navigationEndpoint", {})
                        .get("browseEndpoint", {})
                        .get("browseId", "")
                    )
                    if browse_id and BROWSE_ID_RE.match(browse_id) and browse_id not in seen:
                        title = extract_runs_text(two.get("title"))
                        subtitle = extract_runs_text(two.get("subtitle"))
                        thumb = best_thumbnail(two.get("thumbnailRenderer"))
                        if title:
                            seen.add(browse_id)
                            playlists.append(
                                {
                                    "browseId": browse_id,
                                    "title": title,
                                    "subtitle": subtitle,
                                    "thumb": thumb,
                                }
                            )
                for v in node.values():
                    walk(v)
            elif isinstance(node, list):
                for item in node:
                    walk(item)

        walk(data)
        if "VLLM" not in seen:
            playlists.insert(
                0,
                {
                    "browseId": "VLLM",
                    "title": "Liked Music",
                    "subtitle": "Your liked tracks",
                    "thumb": "",
                },
            )
        return playlists

    def get_playlist_tracks(self, browse_id: str) -> list[dict[str, Any]]:
        if not BROWSE_ID_RE.match(browse_id):
            raise ValueError("Invalid playlist ID")
        data = self._post("browse", {"browseId": browse_id})
        return self._extract_responsive_tracks(data, limit=MAX_PLAYLIST_ITEMS)

    def get_radio_queue(self, video_id: str, limit: int = 18) -> list[dict[str, Any]]:
        if not VIDEO_ID_RE.match(video_id):
            return []
        data = self._post(
            "next",
            {
                "videoId": video_id,
                "playlistId": f"RDAMVM{video_id}",
                "isAudioOnly": True,
            },
        )
        tracks: list[dict[str, Any]] = []
        seen: set[str] = set()

        def walk(node: Any) -> None:
            if len(tracks) >= limit:
                return
            if isinstance(node, dict):
                item = node.get("playlistPanelVideoRenderer")
                if isinstance(item, dict):
                    vid = clean_str(item.get("videoId"), 20)
                    if vid and VIDEO_ID_RE.match(vid) and vid not in seen:
                        title = extract_runs_text(item.get("title"))
                        artist_raw = extract_runs_text(item.get("longBylineText")) or extract_runs_text(
                            item.get("shortBylineText")
                        )
                        artist = clean_str(artist_raw.split("•")[0].strip(), 120) if artist_raw else ""
                        dur_text = extract_runs_text(item.get("lengthText"))
                        thumb = best_thumbnail(item.get("thumbnail"))
                        if title:
                            seen.add(vid)
                            tracks.append(
                                {
                                    "id": vid,
                                    "title": title,
                                    "artist": artist,
                                    "duration": parse_duration_text(dur_text),
                                    "durationText": dur_text,
                                    "thumb": thumb,
                                }
                            )
                for v in node.values():
                    walk(v)
            elif isinstance(node, list):
                for el in node:
                    walk(el)

        walk(data)
        return tracks

    @staticmethod
    def _extract_responsive_tracks(data: Any, limit: int) -> list[dict[str, Any]]:
        tracks: list[dict[str, Any]] = []
        seen: set[str] = set()

        def find_video_id(renderer: dict[str, Any]) -> str:
            pid = renderer.get("playlistItemData", {}).get("videoId")
            if isinstance(pid, str) and VIDEO_ID_RE.match(pid):
                return pid
            overlay_vid = (
                renderer.get("overlay", {})
                .get("musicItemThumbnailOverlayRenderer", {})
                .get("content", {})
                .get("musicPlayButtonRenderer", {})
                .get("playNavigationEndpoint", {})
                .get("watchEndpoint", {})
                .get("videoId")
            )
            if isinstance(overlay_vid, str) and VIDEO_ID_RE.match(overlay_vid):
                return overlay_vid
            for col in renderer.get("flexColumns", []):
                runs = (
                    col.get("musicResponsiveListItemFlexColumnRenderer", {})
                    .get("text", {})
                    .get("runs", [])
                )
                for r in runs:
                    vid = r.get("navigationEndpoint", {}).get("watchEndpoint", {}).get("videoId")
                    if isinstance(vid, str) and VIDEO_ID_RE.match(vid):
                        return vid
            return ""

        def walk(node: Any) -> None:
            if len(tracks) >= limit:
                return
            if isinstance(node, dict):
                r = node.get("musicResponsiveListItemRenderer")
                if isinstance(r, dict):
                    vid = find_video_id(r)
                    if vid and vid not in seen:
                        cols = r.get("flexColumns", [])
                        title = ""
                        artist = ""
                        dur_text = ""
                        if len(cols) >= 1:
                            title = extract_runs_text(
                                cols[0].get("musicResponsiveListItemFlexColumnRenderer", {}).get("text")
                            )
                        if len(cols) >= 2:
                            sub_runs = (
                                cols[1]
                                .get("musicResponsiveListItemFlexColumnRenderer", {})
                                .get("text", {})
                                .get("runs", [])
                            )
                            parts = [
                                clean_str(x.get("text"), 80)
                                for x in sub_runs
                                if isinstance(x, dict) and clean_str(x.get("text"), 80) not in ("", "•")
                            ]
                            filtered = [p for p in parts if p.lower() not in ("song", "video", "single", "ep")]
                            for p in reversed(filtered):
                                if re.match(r"^\d+:\d{2}(:\d{2})?$", p):
                                    dur_text = p
                                    filtered.remove(p)
                                    break
                            if filtered:
                                artist = clean_str(filtered[0], 120)
                        if not dur_text:
                            for fcol in r.get("fixedColumns", []):
                                t = extract_runs_text(
                                    fcol.get("musicResponsiveListItemFixedColumnRenderer", {}).get("text")
                                )
                                if re.match(r"^\d+:\d{2}(:\d{2})?$", t):
                                    dur_text = t
                                    break
                        thumb = best_thumbnail(r.get("thumbnail"))
                        if title:
                            seen.add(vid)
                            tracks.append(
                                {
                                    "id": vid,
                                    "title": title,
                                    "artist": artist,
                                    "duration": parse_duration_text(dur_text),
                                    "durationText": dur_text,
                                    "thumb": thumb,
                                }
                            )
                for v in node.values():
                    walk(v)
            elif isinstance(node, list):
                for el in node:
                    walk(el)

        walk(data)
        return tracks


class YTMusicDaemon:
    def __init__(self) -> None:
        STATE_DIR.mkdir(parents=True, exist_ok=True)
        COVER_DIR.mkdir(parents=True, exist_ok=True)

        self.emit_lock = threading.Lock()
        self.state_lock = threading.Lock()
        self.mpv_lock = threading.Lock()

        self.cookies = CookieManager("auto")
        self.api = InnerTubeClient(self.cookies)

        self.mpv_proc: subprocess.Popen[bytes] | None = None
        self.mpv_sock: socket.socket | None = None
        self.mpv_reader_thread: threading.Thread | None = None
        self.mpv_req_id = 0
        self.running = True

        self.queue: list[dict[str, Any]] = []
        self.queue_index: int = -1
        self.playing: bool = False
        self.paused: bool = True
        self.loading: bool = False
        self.position: float = 0.0
        self.duration: float = 0.0
        self.volume: int = 80
        self.muted: bool = False
        self.shuffle: bool = False
        self.repeat: str = "off"
        self.cover_path: str = ""
        self.status_message: str = ""
        self.last_error: str = ""
        self._load_generation: int = 0
        self._suppress_eof_until: float = 0.0

        self._load_persisted_state()
        atexit.register(self.cleanup)

    def _load_persisted_state(self) -> None:
        if not STATE_FILE.is_file():
            return
        try:
            data = json.loads(STATE_FILE.read_text(encoding="utf-8"))
            self.volume = max(0, min(100, int(data.get("volume", 80))))
            self.shuffle = bool(data.get("shuffle", False))
            rep = str(data.get("repeat", "off"))
            self.repeat = rep if rep in ("off", "all", "one") else "off"
            pref = str(data.get("browser", "auto"))
            self.cookies.preferred_browser = pref
            q = data.get("queue", [])
            if isinstance(q, list):
                self.queue = [
                    t
                    for t in q[:MAX_PLAYLIST_ITEMS]
                    if isinstance(t, dict) and VIDEO_ID_RE.match(str(t.get("id", "")))
                ]
            idx = int(data.get("queueIndex", -1))
            if 0 <= idx < len(self.queue):
                self.queue_index = idx
        except Exception:
            pass

    def _save_persisted_state(self) -> None:
        try:
            payload = {
                "volume": self.volume,
                "shuffle": self.shuffle,
                "repeat": self.repeat,
                "browser": self.cookies.preferred_browser,
                "queue": self.queue[:MAX_PLAYLIST_ITEMS],
                "queueIndex": self.queue_index,
            }
            tmp = STATE_FILE.with_suffix(".tmp")
            tmp.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
            tmp.replace(STATE_FILE)
        except Exception:
            pass

    def emit(self, payload: dict[str, Any]) -> None:
        line = json.dumps(payload, ensure_ascii=False)
        with self.emit_lock:
            try:
                sys.stdout.write(line + "\n")
                sys.stdout.flush()
            except BrokenPipeError:
                self.running = False

    def emit_state(self) -> None:
        with self.state_lock:
            track = self.queue[self.queue_index] if 0 <= self.queue_index < len(self.queue) else None
            payload = {
                "type": "state",
                "playing": self.playing,
                "paused": self.paused,
                "loading": self.loading,
                "track": track,
                "coverPath": self.cover_path,
                "position": round(self.position, 2),
                "duration": round(self.duration, 2),
                "volume": self.volume,
                "muted": self.muted,
                "shuffle": self.shuffle,
                "repeat": self.repeat,
                "queue": self.queue,
                "queueIndex": self.queue_index,
                "authenticated": self.cookies.authenticated,
                "browser": self.cookies.active_source or self.cookies.preferred_browser,
                "statusMessage": self.status_message,
                "error": self.last_error,
            }
        self.emit(payload)

    def _ensure_mpv(self) -> bool:
        with self.mpv_lock:
            if self.mpv_proc is not None and self.mpv_proc.poll() is None and self.mpv_sock is not None:
                return True
            self._stop_mpv_unlocked()

            if SOCK_PATH.exists():
                try:
                    SOCK_PATH.unlink()
                except OSError:
                    pass

            mpv_bin = shutil.which("mpv") or "/usr/bin/mpv"
            cmd = [
                mpv_bin,
                "--no-video",
                "--no-terminal",
                "--idle=yes",
                "--keep-open=no",
                "--force-window=no",
                "--audio-client-name=YTMusic",
                f"--volume={self.volume}",
                "--ytdl=yes",
                "--ytdl-format=bestaudio[acodec!=none]/bestaudio/best",
                f"--input-ipc-server={SOCK_PATH}",
            ]
            cookie_opt = self.cookies.ytdl_cookie_option()
            if cookie_opt:
                cmd.append(f"--ytdl-raw-options={cookie_opt}")

            try:
                self.mpv_proc = subprocess.Popen(
                    cmd,
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            except Exception as exc:
                self.last_error = f"mpv start failed: {exc}"
                return False

            deadline = time.time() + 3.0
            while time.time() < deadline:
                if SOCK_PATH.exists():
                    try:
                        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                        s.settimeout(2.0)
                        s.connect(str(SOCK_PATH))
                        s.settimeout(None)
                        self.mpv_sock = s
                        break
                    except OSError:
                        pass
                time.sleep(0.05)

            if self.mpv_sock is None:
                self.last_error = "Could not connect to mpv IPC socket"
                self._stop_mpv_unlocked()
                return False

            for idx, prop in enumerate(("time-pos", "duration", "pause", "volume", "mute", "core-idle"), start=1):
                self._mpv_send_unlocked(["observe_property", idx, prop])

            self.mpv_reader_thread = threading.Thread(target=self._mpv_reader_loop, daemon=True)
            self.mpv_reader_thread.start()
            return True

    def _stop_mpv_unlocked(self) -> None:
        if self.mpv_sock is not None:
            try:
                self.mpv_sock.close()
            except OSError:
                pass
            self.mpv_sock = None
        if self.mpv_proc is not None:
            try:
                self.mpv_proc.terminate()
                self.mpv_proc.wait(timeout=1.5)
            except Exception:
                try:
                    self.mpv_proc.kill()
                except Exception:
                    pass
            self.mpv_proc = None
        if SOCK_PATH.exists():
            try:
                SOCK_PATH.unlink()
            except OSError:
                pass

    def _mpv_send_unlocked(self, command: list[Any]) -> None:
        if self.mpv_sock is None:
            return
        self.mpv_req_id += 1
        msg = (json.dumps({"command": command, "request_id": self.mpv_req_id}) + "\n").encode("utf-8")
        try:
            self.mpv_sock.sendall(msg)
        except OSError:
            self._stop_mpv_unlocked()

    def _mpv_command(self, command: list[Any]) -> None:
        if not self._ensure_mpv():
            self.emit_state()
            return
        with self.mpv_lock:
            self._mpv_send_unlocked(command)

    def _mpv_reader_loop(self) -> None:
        sock = self.mpv_sock
        if sock is None:
            return
        buf = b""
        last_pos_emit = 0.0
        while self.running:
            try:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                buf += chunk
            except OSError:
                break

            while b"\n" in buf:
                line, buf = buf.split(b"\n", 1)
                if not line:
                    continue
                try:
                    ev = json.loads(line.decode("utf-8", errors="replace"))
                except Exception:
                    continue

                event_name = ev.get("event")
                if event_name == "property-change":
                    name = ev.get("name")
                    data = ev.get("data")
                    changed = False
                    with self.state_lock:
                        if name == "time-pos" and isinstance(data, (int, float)):
                            self.position = max(0.0, float(data))
                            now = time.time()
                            if now - last_pos_emit >= 0.5:
                                last_pos_emit = now
                                changed = True
                        elif name == "duration" and isinstance(data, (int, float)):
                            self.duration = max(0.0, float(data))
                            changed = True
                        elif name == "pause" and isinstance(data, bool):
                            self.paused = data
                            self.playing = not data and self.queue_index >= 0
                            changed = True
                        elif name == "volume" and isinstance(data, (int, float)):
                            self.volume = max(0, min(100, int(round(data))))
                            changed = True
                        elif name == "mute" and isinstance(data, bool):
                            self.muted = data
                            changed = True
                        elif name == "core-idle" and isinstance(data, bool):
                            if not data:
                                self.loading = False
                                self.playing = not self.paused
                                changed = True
                    if changed:
                        self.emit_state()

                elif event_name == "file-loaded":
                    with self.state_lock:
                        self.loading = False
                        self.last_error = ""
                        self.playing = not self.paused
                    self.emit_state()

                elif event_name == "end-file":
                    reason = ev.get("reason", "")
                    if time.time() < self._suppress_eof_until:
                        continue
                    if reason == "eof":
                        self._handle_track_finished()
                    elif reason == "error":
                        with self.state_lock:
                            self.loading = False
                            self.playing = False
                            self.last_error = "Playback error"
                        self.emit_state()

    def _handle_track_finished(self) -> None:
        with self.state_lock:
            if not self.queue:
                self.playing = False
                self.paused = True
                return
            if self.repeat == "one" and 0 <= self.queue_index < len(self.queue):
                next_idx = self.queue_index
            else:
                next_idx = self._pick_next_index_unlocked(auto=True)
        if next_idx >= 0:
            self.play_index(next_idx)
        else:
            with self.state_lock:
                self.playing = False
                self.paused = True
                self.position = 0.0
            self.emit_state()

    def _pick_next_index_unlocked(self, auto: bool = False) -> int:
        n = len(self.queue)
        if n == 0:
            return -1
        if self.shuffle and n > 1:
            choices = [i for i in range(n) if i != self.queue_index]
            return random.choice(choices)
        nxt = self.queue_index + 1
        if nxt < n:
            return nxt
        if self.repeat == "all" or not auto:
            return 0
        return -1

    def _fetch_cover_async(self, video_id: str, thumb_url: str, gen: int) -> None:
        def worker() -> None:
            path = COVER_DIR / f"{video_id}.jpg"
            if path.is_file() and path.stat().st_size > 100:
                with self.state_lock:
                    if self._load_generation == gen:
                        self.cover_path = str(path)
                self.emit_state()
                return

            urls = []
            if thumb_url:
                urls.append(thumb_url)
            urls.append(f"https://i.ytimg.com/vi/{video_id}/hqdefault.jpg")

            for url in urls:
                try:
                    parsed = urllib.parse.urlparse(url)
                    if parsed.scheme != "https" or parsed.hostname not in ALLOWED_COVER_HOSTS:
                        continue
                    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
                    with urllib.request.urlopen(req, timeout=8) as resp:
                        raw = resp.read(MAX_COVER_BYTES + 1)
                        if 100 < len(raw) <= MAX_COVER_BYTES:
                            tmp = path.with_suffix(".tmp")
                            tmp.write_bytes(raw)
                            tmp.replace(path)
                            self._prune_cover_cache()
                            with self.state_lock:
                                if self._load_generation == gen:
                                    self.cover_path = str(path)
                            self.emit_state()
                            return
                except Exception:
                    continue

        threading.Thread(target=worker, daemon=True).start()

    @staticmethod
    def _prune_cover_cache(max_files: int = 60) -> None:
        try:
            files = sorted(COVER_DIR.glob("*.jpg"), key=lambda p: p.stat().st_mtime)
            for old in files[:-max_files]:
                old.unlink(missing_ok=True)
        except Exception:
            pass

    def play_index(self, index: int) -> None:
        with self.state_lock:
            if not (0 <= index < len(self.queue)):
                return
            self.queue_index = index
            track = self.queue[index]
            vid = track["id"]
            thumb = track.get("thumb", "")
            self._load_generation += 1
            gen = self._load_generation
            self.loading = True
            self.paused = False
            self.playing = True
            self.position = 0.0
            self.duration = float(track.get("duration") or 0)
            self.last_error = ""
            self.cover_path = ""
            self._suppress_eof_until = time.time() + 1.0
        self._save_persisted_state()
        self.emit_state()
        self._fetch_cover_async(vid, thumb, gen)

        url = f"https://music.youtube.com/watch?v={vid}"
        self._mpv_command(["set_property", "pause", False])
        self._mpv_command(["loadfile", url, "replace"])

    def _populate_radio_async(self, video_id: str, gen: int) -> None:
        def worker() -> None:
            try:
                related = self.api.get_radio_queue(video_id, limit=18)
                if not related:
                    return
                with self.state_lock:
                    if self._load_generation != gen:
                        return
                    existing = {t["id"] for t in self.queue}
                    added = [t for t in related if t["id"] not in existing]
                    if added:
                        self.queue.extend(added[:15])
                self._save_persisted_state()
                self.emit_state()
            except Exception:
                pass

        threading.Thread(target=worker, daemon=True).start()

    def handle_command(self, msg: dict[str, Any]) -> None:
        cmd = str(msg.get("cmd", ""))

        if cmd == "state":
            self.emit_state()

        elif cmd == "search":
            query = clean_str(msg.get("query", ""), 150)

            def worker() -> None:
                try:
                    items = self.api.search_songs(query)
                    self.emit({"type": "search_results", "query": query, "items": items, "error": ""})
                except Exception as exc:
                    self.emit({"type": "search_results", "query": query, "items": [], "error": str(exc)})

            threading.Thread(target=worker, daemon=True).start()

        elif cmd == "load_library":
            def worker() -> None:
                self.cookies.refresh()
                if not self.cookies.authenticated:
                    self.emit(
                        {
                            "type": "library",
                            "authenticated": False,
                            "browser": self.cookies.preferred_browser,
                            "playlists": [],
                            "error": self.cookies.last_error,
                        }
                    )
                    self.emit_state()
                    return
                try:
                    pls = self.api.get_library_playlists()
                    self.emit(
                        {
                            "type": "library",
                            "authenticated": True,
                            "browser": self.cookies.active_source,
                            "playlists": pls,
                            "error": "",
                        }
                    )
                    self.emit_state()
                except Exception as exc:
                    self.emit(
                        {
                            "type": "library",
                            "authenticated": self.cookies.authenticated,
                            "browser": self.cookies.active_source,
                            "playlists": [],
                            "error": str(exc),
                        }
                    )

            threading.Thread(target=worker, daemon=True).start()

        elif cmd == "load_playlist":
            browse_id = clean_str(msg.get("browseId", ""), 120)
            title = clean_str(msg.get("title", ""), 120)

            def worker() -> None:
                try:
                    items = self.api.get_playlist_tracks(browse_id)
                    self.emit(
                        {
                            "type": "playlist_tracks",
                            "browseId": browse_id,
                            "title": title,
                            "items": items,
                            "error": "",
                        }
                    )
                except Exception as exc:
                    self.emit(
                        {
                            "type": "playlist_tracks",
                            "browseId": browse_id,
                            "title": title,
                            "items": [],
                            "error": str(exc),
                        }
                    )

            threading.Thread(target=worker, daemon=True).start()

        elif cmd == "play_track":
            raw_queue = msg.get("queue")
            track = msg.get("track")
            index = int(msg.get("index", 0))
            auto_radio = bool(msg.get("radio", False))

            if isinstance(raw_queue, list) and raw_queue:
                valid = [
                    self._sanitize_track(t)
                    for t in raw_queue[:MAX_PLAYLIST_ITEMS]
                    if isinstance(t, dict) and VIDEO_ID_RE.match(str(t.get("id", "")))
                ]
                if not valid:
                    return
                index = max(0, min(index, len(valid) - 1))
                with self.state_lock:
                    self.queue = valid
                self.play_index(index)
                if auto_radio and len(valid) == 1:
                    self._populate_radio_async(valid[0]["id"], self._load_generation)
            elif isinstance(track, dict) and VIDEO_ID_RE.match(str(track.get("id", ""))):
                clean = self._sanitize_track(track)
                with self.state_lock:
                    self.queue = [clean]
                self.play_index(0)
                if auto_radio:
                    self._populate_radio_async(clean["id"], self._load_generation)

        elif cmd == "enqueue":
            track = msg.get("track")
            if not isinstance(track, dict) or not VIDEO_ID_RE.match(str(track.get("id", ""))):
                return
            clean = self._sanitize_track(track)
            start_now = False
            with self.state_lock:
                self.queue.append(clean)
                if self.queue_index < 0:
                    start_now = True
            self._save_persisted_state()
            if start_now:
                self.play_index(0)
            else:
                self.emit_state()

        elif cmd == "play_index":
            idx = int(msg.get("index", -1))
            self.play_index(idx)

        elif cmd == "remove_queue":
            idx = int(msg.get("index", -1))
            replay = False
            with self.state_lock:
                if not (0 <= idx < len(self.queue)):
                    return
                self.queue.pop(idx)
                if not self.queue:
                    self.queue_index = -1
                    self.playing = False
                    self.paused = True
                    self.position = 0.0
                    self.duration = 0.0
                    self.cover_path = ""
                elif idx < self.queue_index:
                    self.queue_index -= 1
                elif idx == self.queue_index:
                    self.queue_index = min(self.queue_index, len(self.queue) - 1)
                    replay = True
            self._save_persisted_state()
            if replay:
                self.play_index(self.queue_index)
            elif self.queue_index < 0:
                self._mpv_command(["stop"])
                self.emit_state()
            else:
                self.emit_state()

        elif cmd == "clear_queue":
            with self.state_lock:
                self.queue = []
                self.queue_index = -1
                self.playing = False
                self.paused = True
                self.loading = False
                self.position = 0.0
                self.duration = 0.0
                self.cover_path = ""
                self._suppress_eof_until = time.time() + 1.0
            self._save_persisted_state()
            self._mpv_command(["stop"])
            self.emit_state()

        elif cmd == "toggle_pause":
            with self.state_lock:
                has_track = 0 <= self.queue_index < len(self.queue)
                was_stopped = not self.playing and self.paused and self.mpv_proc is None
                cur_idx = self.queue_index
            if not has_track:
                return
            if was_stopped:
                self.play_index(cur_idx)
            else:
                self._mpv_command(["cycle", "pause"])

        elif cmd == "next":
            with self.state_lock:
                nxt = self._pick_next_index_unlocked(auto=False)
            if nxt >= 0:
                self.play_index(nxt)

        elif cmd == "prev":
            with self.state_lock:
                pos = self.position
                n = len(self.queue)
                cur = self.queue_index
            if n == 0:
                return
            if pos > 4.0:
                self._mpv_command(["seek", 0, "absolute"])
            else:
                prev_idx = (cur - 1) % n if cur >= 0 else 0
                self.play_index(prev_idx)

        elif cmd == "seek":
            sec = max(0.0, float(msg.get("seconds", 0.0)))
            with self.state_lock:
                self.position = sec
            self._mpv_command(["seek", sec, "absolute"])
            self.emit_state()

        elif cmd == "set_volume":
            vol = max(0, min(100, int(round(float(msg.get("volume", 80))))))
            with self.state_lock:
                self.volume = vol
            self._save_persisted_state()
            if self.mpv_proc is not None:
                self._mpv_command(["set_property", "volume", vol])
            self.emit_state()

        elif cmd == "toggle_mute":
            with self.state_lock:
                self.muted = not self.muted
                muted = self.muted
            if self.mpv_proc is not None:
                self._mpv_command(["set_property", "mute", muted])
            self.emit_state()

        elif cmd == "toggle_shuffle":
            with self.state_lock:
                self.shuffle = not self.shuffle
            self._save_persisted_state()
            self.emit_state()

        elif cmd == "toggle_repeat":
            order = ("off", "all", "one")
            with self.state_lock:
                self.repeat = order[(order.index(self.repeat) + 1) % len(order)]
            self._save_persisted_state()
            self.emit_state()

        elif cmd == "open_login":
            opener = shutil.which("xdg-open") or "/usr/bin/xdg-open"
            try:
                subprocess.Popen(
                    [opener, "https://music.youtube.com"],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                    start_new_session=True,
                )
            except Exception as exc:
                with self.state_lock:
                    self.last_error = f"Could not open browser: {exc}"
                self.emit_state()

        elif cmd == "set_browser":
            browser = clean_str(msg.get("browser", "auto"), 32)
            self.cookies.refresh(browser)
            self._save_persisted_state()
            self.emit_state()

        elif cmd == "quit":
            self.running = False

    @staticmethod
    def _sanitize_track(t: dict[str, Any]) -> dict[str, Any]:
        return {
            "id": clean_str(t.get("id", ""), 20),
            "title": clean_str(t.get("title", "Unknown"), 160),
            "artist": clean_str(t.get("artist", ""), 120),
            "duration": int(t.get("duration") or 0),
            "durationText": clean_str(t.get("durationText", ""), 16),
            "thumb": clean_str(t.get("thumb", ""), 400),
        }

    def cleanup(self) -> None:
        self.running = False
        with self.mpv_lock:
            self._stop_mpv_unlocked()

    def run(self) -> None:
        def init_auth() -> None:
            self.cookies.refresh()
            self.emit_state()

        threading.Thread(target=init_auth, daemon=True).start()
        self.emit_state()

        for raw in sys.stdin:
            if not self.running:
                break
            line = raw.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
                if isinstance(msg, dict):
                    self.handle_command(msg)
            except Exception as exc:
                with self.state_lock:
                    self.last_error = str(exc)
                self.emit_state()

        self.cleanup()


def main() -> None:
    daemon = YTMusicDaemon()

    def handle_signal(_signum: int, _frame: Any) -> None:
        daemon.cleanup()
        sys.exit(0)

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)
    daemon.run()


if __name__ == "__main__":
    main()
