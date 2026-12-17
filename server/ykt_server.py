"""雨课堂云端助手（单文件版，零第三方依赖）。

功能：
  --serve   启动 HTTP 接口 + 自动签到轮询（App 里填地址和口令）
  --check   只看连通性：DNS/TCP/TLS/接口/签到演练
  --once    跑一段时间后退出（GitHub Actions 用）

示例：
  python ykt_cloud.py --serve --port 8765 --token 123456
  python ykt_cloud.py --check
  python ykt_cloud.py --config config.json      # 不开放接口，纯轮询
"""

from __future__ import annotations

import argparse
import json
import os
import socket
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
from dataclasses import dataclass, field
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

DEFAULT_UA = (
    "Mozilla/5.0 (Linux; Android 14; Pixel 6) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36 "
    "RainClassroom/6.6.0"
)
ON_LESSON_PATH = "/api/v3/classroom/on-lesson-upcoming-exam"


def log(message: str) -> None:
    print(f"[{datetime.now():%H:%M:%S}] {message}", flush=True)


# ---------------------------------------------------------------------------
# 账号与请求
# ---------------------------------------------------------------------------


@dataclass
class Account:
    name: str
    cookie: str
    user_agent: str = DEFAULT_UA
    domain: str = "www.yuketang.cn"
    signed: set[str] = field(default_factory=set)

    def headers(self, auth: str = "") -> dict[str, str]:
        head = {
            "User-Agent": self.user_agent,
            "Cookie": self.cookie,
            "Content-Type": "application/json",
            "Accept": "application/json",
            "X-Requested-With": "XMLHttpRequest",
            "Referer": f"https://{self.domain}/",
        }
        if auth:
            head["Authorization"] = f"Bearer {auth}"
        return head


def request(method: str, url: str, *, headers: dict[str, str], body: dict | None = None,
            timeout: int = 15) -> tuple[int, dict[str, str], bytes]:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            return resp.status, dict(resp.headers), resp.read()
    except urllib.error.HTTPError as exc:
        return exc.code, dict(exc.headers), exc.read()


def _parse(raw: bytes) -> dict:
    try:
        return json.loads(raw)
    except Exception:  # noqa: BLE001
        return {}


def fetch_active_lessons(acc: Account) -> list[dict]:
    status, _h, raw = request("GET", f"https://{acc.domain}{ON_LESSON_PATH}", headers=acc.headers())
    if status != 200:
        return []
    payload = _parse(raw)
    if payload.get("code") not in (0, None):
        return []
    return (payload.get("data") or {}).get("onLessonClassrooms") or []


def checkin(acc: Account, lesson_id: str, name: str) -> bool:
    def post(source: int):
        return request(
            "POST",
            f"https://{acc.domain}/api/v3/lesson/checkin",
            headers=acc.headers(),
            body={"source": source, "lessonId": lesson_id, "joinIfNotIn": True},
        )

    # 先用 21（来源显示正常）；动态码课堂 50070 时退回 91（免扫码）
    status, headers, raw = post(21)
    payload = _parse(raw) if status == 200 else {}
    if payload.get("code") == 50070:
        status, headers, raw = post(91)
        payload = _parse(raw) if status == 200 else {}
    if status != 200:
        return False
    token = str((payload.get("data") or {}).get("lessonToken") or "")
    if not token:
        return False
    log(f"[{acc.name}] 已签到：{name}")
    return True


def poll_once(acc: Account) -> int:
    new = 0
    for lesson in fetch_active_lessons(acc):
        lesson_id = str(lesson.get("lessonId") or lesson.get("id") or "")
        if not lesson_id or lesson_id in acc.signed:
            continue
        name = str(lesson.get("courseName") or lesson.get("name") or lesson_id)
        if checkin(acc, lesson_id, name):
            acc.signed.add(lesson_id)
            new += 1
    return new


# ---------------------------------------------------------------------------
# 自检
# ---------------------------------------------------------------------------


@dataclass
class CheckResult:
    name: str
    ok: bool
    detail: str
    elapsed_ms: int = 0


def _timed(func):
    start = time.perf_counter()
    try:
        value = func()
        return value, int((time.perf_counter() - start) * 1000), None
    except Exception as exc:  # noqa: BLE001
        return None, int((time.perf_counter() - start) * 1000), exc


def check_dns(domain: str) -> CheckResult:
    info, ms, err = _timed(lambda: socket.getaddrinfo(domain, 443, proto=socket.IPPROTO_TCP))
    if err is not None:
        return CheckResult("DNS 解析", False, f"{type(err).__name__}: {err}", ms)
    return CheckResult("DNS 解析", True, ", ".join(sorted({i[4][0] for i in info})[:3]), ms)


def check_tcp(domain: str) -> CheckResult:
    def connect():
        with socket.create_connection((domain, 443), timeout=8):
            return True

    _v, ms, err = _timed(connect)
    return CheckResult("TCP 443", err is None, "连接成功" if err is None else f"{type(err).__name__}: {err}", ms)


def check_tls(domain: str) -> CheckResult:
    def handshake():
        ctx = ssl.create_default_context()
        with socket.create_connection((domain, 443), timeout=8) as raw:
            with ctx.wrap_socket(raw, server_hostname=domain) as tls:
                return tls.version()

    version, ms, err = _timed(handshake)
    return CheckResult("TLS 握手", err is None, str(version) if err is None else f"{type(err).__name__}: {err}", ms)


def check_api(acc: Account) -> tuple[list[CheckResult], list[dict]]:
    def call():
        return request("GET", f"https://{acc.domain}{ON_LESSON_PATH}", headers=acc.headers())

    result, ms, err = _timed(call)
    if err is not None:
        return [CheckResult("课程接口", False, f"{type(err).__name__}: {err}", ms)], []

    status, _h, raw = result
    text = raw[:200].decode("utf-8", "replace")
    if status in (401, 403):
        return [CheckResult("课程接口", False, f"HTTP {status}，登录态无效或触发风控", ms)], []
    if status != 200:
        return [CheckResult("课程接口", False, f"HTTP {status}：{text}", ms)], []

    payload = _parse(raw)
    code = payload.get("code")
    if code not in (0, None):
        hints = {50000: "登录态无效（cookie 过期或不是这份账号的）", 50030: "当前没有进行中的课堂", 50046: "需要验证码"}
        hint = hints.get(code)
        return [CheckResult("课程接口", False, f"code={code} {payload.get('msg', '')}" + (f" —— {hint}" if hint else ""), ms)], []

    lessons = (payload.get("data") or {}).get("onLessonClassrooms") or []
    results = [CheckResult("课程接口", True, f"正常，正在上课 {len(lessons)} 门", ms)]
    for lesson in lessons[:5]:
        lid = lesson.get("lessonId") or lesson.get("id") or "?"
        results.append(CheckResult(f"  进行中：{(lesson.get('courseName') or '')[:24]}", True, f"lessonId={lid}"))
    return results, lessons


def check_checkin(acc: Account, lesson: dict) -> CheckResult:
    lesson_id = str(lesson.get("lessonId") or lesson.get("id") or "")
    name = str(lesson.get("courseName") or lesson.get("name") or lesson_id)[:24]
    if not lesson_id:
        return CheckResult("签到演练", False, "课堂 ID 为空")

    status, headers, raw = request(
        "POST",
        f"https://{acc.domain}/api/v3/lesson/checkin",
        headers=acc.headers(),
        body={"source": 91, "lessonId": lesson_id, "joinIfNotIn": True},
    )
    payload = _parse(raw)
    if status != 200 or payload.get("code") not in (0, None):
        return CheckResult(f"签到演练：{name}", False, f"code={payload.get('code')} {payload.get('msg', '')}")
    token = str((payload.get("data") or {}).get("lessonToken") or "")
    bearer = headers.get("Set-Auth") or headers.get("set-auth") or ""
    missing = [w for w, v in (("lessonToken", token), ("Set-Auth", bearer)) if not v]
    if missing:
        return CheckResult(f"签到演练：{name}", False, "缺少 " + "、".join(missing))
    return CheckResult(f"签到演练：{name}", True, "成功（凭证已下发）")


def check_checkin_dry(acc: Account, probe: str = "1") -> CheckResult:
    status, _h, raw = request(
        "POST",
        f"https://{acc.domain}/api/v3/lesson/checkin",
        headers=acc.headers(),
        body={"source": 21, "lessonId": probe, "joinIfNotIn": True},
    )
    if status in (401, 403):
        return CheckResult("签到链路演练", False, f"HTTP {status}，登录态无效")
    if status != 200:
        return CheckResult("签到链路演练", False, f"HTTP {status}，接口异常")
    payload = _parse(raw)
    code = payload.get("code")
    if code == 50000:
        return CheckResult("签到链路演练", False, "code=50000，cookie 无效")
    return CheckResult(
        "签到链路演练",
        True,
        f"链路正常（服务端已受理，返回业务提示 code={code} {payload.get('msg', '')}）",
    )


def check_all(acc: Account) -> list[CheckResult]:
    checks = [check_dns(acc.domain), check_tcp(acc.domain), check_tls(acc.domain)]
    api_checks, lessons = check_api(acc)
    checks.extend(api_checks)
    if lessons:
        checks.append(check_checkin(acc, lessons[0]))
    else:
        checks.append(check_checkin_dry(acc))
    return checks


def run_check(accounts: list[Account]) -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:  # noqa: BLE001
        pass
    if not accounts:
        print("没有可用账号")
        return 1
    failures = 0
    for acc in accounts:
        print(f"\n=== {acc.name} @ {acc.domain} ===")
        for item in check_all(acc):
            mark = "[OK]" if item.ok else "[!!]"
            cost = f" {item.elapsed_ms}ms" if item.elapsed_ms else ""
            print(f"  {mark} {item.name}：{item.detail}{cost}")
            if not item.ok:
                failures += 1
    print("\n全部正常" if failures == 0 else f"\n有 {failures} 项失败")
    return failures


# ---------------------------------------------------------------------------
# 运行态：账号表 + 事件
# ---------------------------------------------------------------------------


class Registry:
    def __init__(self, accounts_path: Path, token: str, poll_seconds: int = 15):
        self._path = accounts_path
        self._token = token
        self.poll_seconds = poll_seconds
        self._accounts: list[Account] = []
        self._lock = threading.Lock()
        self._events: list[dict] = []
        self._thread: threading.Thread | None = None
        self._stop = threading.Event()

    def load(self) -> None:
        if not self._path.exists():
            return
        data = _parse(self._path.read_bytes())
        accounts = []
        for item in data.get("accounts", []):
            cookie = (item.get("cookie") or "").strip()
            if not cookie:
                continue
            accounts.append(Account(
                name=item.get("name") or "account",
                cookie=cookie,
                domain=item.get("domain") or data.get("domain") or "www.yuketang.cn",
                user_agent=item.get("user_agent") or DEFAULT_UA,
            ))
        with self._lock:
            self._accounts = accounts

    def upsert(self, incoming: list[Account]) -> int:
        """按账号名合并：同名覆盖，新名字追加，不动的账号保留。"""
        with self._lock:
            by_name = {a.name: a for a in self._accounts}
            for acc in incoming:
                old = by_name.get(acc.name)
                if old is not None:
                    acc.signed = old.signed
                by_name[acc.name] = acc
            self._accounts = list(by_name.values())
            total = len(self._accounts)
        self._persist()
        return total

    def snapshot(self) -> list[Account]:
        with self._lock:
            return list(self._accounts)

    def _persist(self) -> None:
        payload = {"domain": "www.yuketang.cn", "accounts": [
            {"name": a.name, "cookie": a.cookie, "domain": a.domain, "user_agent": a.user_agent}
            for a in self.snapshot()
        ]}
        self._path.parent.mkdir(parents=True, exist_ok=True)
        self._path.write_text(json.dumps(payload, ensure_ascii=False, indent=2), encoding="utf-8")
        try:
            self._path.chmod(0o600)
        except Exception:  # noqa: BLE001
            pass

    def record(self, kind: str, detail: str) -> None:
        self._events.insert(0, {"kind": kind, "detail": detail, "time": time.strftime("%Y-%m-%d %H:%M:%S")})
        del self._events[50:]

    def events(self) -> list[dict]:
        return list(self._events)

    def start_polling(self) -> None:
        if self._thread is not None:
            return
        self._thread = threading.Thread(target=self._loop, daemon=True)
        self._thread.start()

    def _loop(self) -> None:
        while not self._stop.is_set():
            for acc in self.snapshot():
                try:
                    poll_once(acc)
                except Exception as exc:  # noqa: BLE001
                    self.record("error", f"[{acc.name}] {exc}")
            self._stop.wait(self.poll_seconds)

    def stop(self) -> None:
        self._stop.set()


def make_handler(registry: Registry):
    class Handler(BaseHTTPRequestHandler):
        server_version = "ykt-cloud/1.0"

        def log_message(self, fmt, *args):
            return

        def _json(self, status: int, payload: dict) -> None:
            body = json.dumps(payload, ensure_ascii=False).encode()
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _authorized(self) -> bool:
            return (self.headers.get("X-Token") or "") == registry._token

        def _body(self) -> dict:
            length = int(self.headers.get("Content-Length") or 0)
            if length <= 0:
                return {}
            return _parse(self.rfile.read(length))

        def do_GET(self):  # noqa: N802
            if not self._authorized():
                self._json(401, {"ok": False, "error": "口令错误"})
                return
            if self.path.startswith("/api/health"):
                items = []
                accounts = registry.snapshot()
                if accounts:
                    for r in check_all(accounts[0]):
                        items.append({"name": r.name, "ok": r.ok, "detail": r.detail, "ms": r.elapsed_ms})
                else:
                    items.append({"name": "账号", "ok": False, "detail": "还没有上传账号"})
                self._json(200, {"ok": all(i["ok"] for i in items), "items": items})
                return
            if self.path.startswith("/api/status"):
                self._json(200, {
                    "ok": True,
                    "running": True,
                    "accounts": [{"name": a.name, "signed": sorted(a.signed)} for a in registry.snapshot()],
                    "events": registry.events()[:20],
                })
                return
            self._json(404, {"ok": False, "error": "未知接口"})

        def do_POST(self):  # noqa: N802
            if not self._authorized():
                self._json(401, {"ok": False, "error": "口令错误"})
                return
            if self.path.startswith("/api/register"):
                data = self._body()
                accounts = []
                for item in data.get("accounts") or []:
                    cookie = (item.get("cookie") or "").strip()
                    if not cookie:
                        continue
                    accounts.append(Account(
                        name=item.get("name") or "account",
                        cookie=cookie,
                        domain=item.get("domain") or "www.yuketang.cn",
                        user_agent=item.get("user_agent") or DEFAULT_UA,
                    ))
                if not accounts:
                    self._json(400, {"ok": False, "error": "没有有效的 cookie"})
                    return
                total = registry.upsert(accounts)
                names = [a.name for a in accounts]
                registry.record("register", f"已更新：{', '.join(names)}（共 {total} 个账号）")
                self._json(200, {"ok": True, "count": total, "names": names})
                return
            self._json(404, {"ok": False, "error": "未知接口"})

    return Handler


def serve(registry: Registry, host: str, port: int) -> None:
    server = ThreadingHTTPServer((host, port), make_handler(registry))
    log(f"HTTP 接口已启动：http://{host}:{port}")
    server.serve_forever()


# ---------------------------------------------------------------------------
# 入口
# ---------------------------------------------------------------------------


def load_accounts(path: Path | None) -> list[Account]:
    if path is None or not path.exists():
        raw = os.environ.get("YKT_CONFIG")
        if not raw:
            return []
        data = json.loads(raw)
    else:
        data = json.loads(path.read_text(encoding="utf-8"))

    domain = data.get("domain", "www.yuketang.cn")
    return [
        Account(
            name=item.get("name", "account"),
            cookie=item.get("cookie", ""),
            user_agent=item.get("user_agent", DEFAULT_UA),
            domain=item.get("domain", domain),
        )
        for item in data.get("accounts", [])
        if item.get("cookie")
    ]


def run_forever(accounts: list[Account], interval: int) -> None:
    log(f"启动：{len(accounts)} 个账号，轮询 {interval}s（Ctrl+C 退出）")
    while True:
        for acc in accounts:
            try:
                poll_once(acc)
            except Exception as exc:  # noqa: BLE001
                log(f"[{acc.name}] 轮询异常：{exc}")
        time.sleep(interval)


def run_once(accounts: list[Account], interval: int, duration: int) -> None:
    deadline = time.time() + duration
    log(f"单次运行 {duration}s，轮询 {interval}s")
    while time.time() < deadline:
        for acc in accounts:
            try:
                poll_once(acc)
            except Exception as exc:  # noqa: BLE001
                log(f"[{acc.name}] 轮询异常：{exc}")
        time.sleep(interval)


def main() -> None:
    parser = argparse.ArgumentParser(description="雨课堂云端助手（单文件）")
    parser.add_argument("--config", type=Path)
    parser.add_argument("--interval", type=int, default=15)
    parser.add_argument("--once", action="store_true")
    parser.add_argument("--duration", type=int, default=300)
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--serve", action="store_true")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--host", default="0.0.0.0")
    parser.add_argument("--token", default="")
    parser.add_argument("--data", default="data", help="账号数据目录")
    args = parser.parse_args()

    data_dir = Path(args.data)
    accounts = load_accounts(args.config)

    if args.serve:
        token = args.token or os.environ.get("YKT_TOKEN", "")
        if not token:
            log("--serve 需要 --token（或环境变量 YKT_TOKEN）")
            sys.exit(1)
        registry = Registry(data_dir / "accounts.json", token, poll_seconds=args.interval)
        registry.load()
        if not registry.snapshot() and accounts:
            registry.upsert(accounts)
        registry.start_polling()
        log(f"可用账号 {len(registry.snapshot())} 个")
        serve(registry, args.host, args.port)
        return

    if args.check:
        # 接口模式优先用已上传的账号
        if not accounts and (data_dir / "accounts.json").exists():
            reg = Registry(data_dir / "accounts.json", "")
            reg.load()
            accounts = reg.snapshot()
        sys.exit(1 if run_check(accounts) else 0)

    if not accounts:
        log("没有可用账号（--config 或 --serve 上传后再试）")
        sys.exit(1)

    if args.once:
        run_once(accounts, args.interval, args.duration)
    else:
        run_forever(accounts, args.interval)


if __name__ == "__main__":
    main()
