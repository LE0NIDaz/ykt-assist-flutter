#!/usr/bin/env python3
"""在弱网下完成 GitHub 设备码授权，把 token 写进 .tmp/gh_token.txt。

流程：
1. 反复探测 github.com，直到能连通；
2. 申请设备码（OAuth，scope: repo workflow）；
3. 打开 https://github.com/login/device?user_code=XXXX-XXXX（已登录的浏览器只需点两下）；
4. 轮询换取 token，网络失败自动重试，直到超时。

用法：python tools/authorize.py [--open]
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
TOKEN_FILE = ROOT / ".tmp" / "gh_token.txt"
CLIENT_ID = "Iv1.b507a08c87ecfe98"  # GitHub CLI 的公开 client id
UA = "ykt-assist-authorize"


def post(url: str, data: dict) -> dict:
    body = urllib.parse.urlencode(data).encode()
    req = urllib.request.Request(
        url,
        data=body,
        headers={"Accept": "application/json", "User-Agent": UA},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=25) as resp:
        return json.loads(resp.read() or b"{}")


def post_until_ok(url: str, data: dict, minutes: int = 20) -> dict:
    """github.com 与 api.github.com 的路由不一定同时可用，所以直接对目标端点重试。"""
    deadline = time.time() + minutes * 60
    attempt = 0
    while time.time() < deadline:
        attempt += 1
        try:
            result = post(url, data)
            print(f"目标端点连通（第 {attempt} 次尝试）", flush=True)
            return result
        except Exception as e:  # noqa: BLE001
            print(f"等待 github.com…第 {attempt} 次：{type(e).__name__}", flush=True)
        time.sleep(8)
    raise SystemExit("github.com 一直不可用，放弃")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--open", action="store_true", help="拿到码后自动打开浏览器")
    parser.add_argument("--minutes", type=int, default=15)
    args = parser.parse_args()

    code = post_until_ok(
        "https://github.com/login/device/code",
        {"client_id": CLIENT_ID, "scope": "repo workflow"},
        minutes=args.minutes,
    )
    user_code = code["user_code"]
    device_code = code["device_code"]
    interval = int(code.get("interval", 5))
    url = f"{code['verification_uri']}?user_code={user_code}"
    print(f"USER_CODE={user_code}", flush=True)
    print(f"URL={url}", flush=True)

    if args.open:
        try:
            os.startfile(url)  # noqa: S606  仅在 Windows 下使用
            print("已请求打开浏览器", flush=True)
        except Exception as e:  # noqa: BLE001
            print(f"打不开浏览器：{e}", flush=True)

    deadline = time.time() + int(code.get("expires_in", 900)) - 20
    while time.time() < deadline:
        time.sleep(interval)
        try:
            result = post(
                "https://github.com/login/oauth/access_token",
                {
                    "client_id": CLIENT_ID,
                    "device_code": device_code,
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                },
            )
        except Exception as e:  # noqa: BLE001
            print(f"轮询时网络异常：{type(e).__name__}", flush=True)
            continue

        error = result.get("error")
        if error == "authorization_pending":
            continue
        if error == "slow_down":
            interval += 5
            continue
        if error == "expired_token":
            raise SystemExit("设备码已过期，重新运行脚本")
        if error == "access_denied":
            raise SystemExit("授权被拒绝")
        token = result.get("access_token")
        if token:
            TOKEN_FILE.parent.mkdir(exist_ok=True)
            TOKEN_FILE.write_text(token, encoding="utf-8")
            print("TOKEN_SAVED", flush=True)
            return
        print(f"未知响应：{result}", flush=True)

    raise SystemExit("等待授权超时")


if __name__ == "__main__":
    main()
