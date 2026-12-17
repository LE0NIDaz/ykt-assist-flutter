#!/usr/bin/env python3
"""只下载指定产物，避免每次都拉 74MB 的 APK。

用法：
    python tools/get_artifact.py --match ios
    python tools/get_artifact.py --match android
    python tools/get_artifact.py                # 全部

产物解到 dist/<artifact 名>/ 下。
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"


class NoAuthRedirect(urllib.request.HTTPRedirectHandler):
    """产物下载 302 到 blob 存储，那里不接受 Authorization 头。"""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new_req = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new_req is not None:
            new_req.remove_header("Authorization")
        return new_req


OPENER = urllib.request.build_opener(NoAuthRedirect)


def api(token: str, url: str, raw: bool = False):
    req = urllib.request.Request(
        url,
        headers={
            "Authorization": "Bearer " + token,
            "User-Agent": "ykt-assist",
            "Accept": "application/vnd.github+json",
        },
    )
    data = OPENER.open(req, timeout=180).read()
    return data if raw else json.loads(data)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--token", default=os.environ.get("GH_TOKEN", ""))
    parser.add_argument("--owner", default="LE0NIDaz")
    parser.add_argument("--repo", default="ykt-assist-flutter")
    parser.add_argument("--match", default="", help="只下载名字里包含该字符串的产物，如 ios / android")
    args = parser.parse_args()

    token = args.token or os.environ.get("GH_T", "")
    if not token:
        sys.exit("需要 --token 或 GH_TOKEN/GH_T")

    base = f"https://api.github.com/repos/{args.owner}/{args.repo}"
    runs = api(token, base + "/actions/runs?per_page=1")["workflow_runs"]
    if not runs:
        sys.exit("没有构建记录")
    run = runs[0]
    print("run", run["run_number"], run["status"], run["conclusion"])
    if run["conclusion"] != "success":
        print("最近一次构建不是成功状态，仍尝试取已有产物")

    artifacts = api(token, f"{base}/actions/runs/{run['id']}/artifacts")["artifacts"]
    picked = [a for a in artifacts if args.match in a["name"]]
    if not picked:
        sys.exit(f"没有匹配 {args.match or '(全部)'} 的产物")

    for art in picked:
        print("下载", art["name"], round(art["size_in_bytes"] / 1048576, 1), "MB")
        data = api(token, art["archive_download_url"], raw=True)
        out = DIST / art["name"]
        out.mkdir(parents=True, exist_ok=True)
        zip_path = out / "artifact.zip"
        zip_path.write_bytes(data)
        with zipfile.ZipFile(zip_path) as zf:
            zf.extractall(out)
        for item in sorted(out.iterdir()):
            if item.name == "artifact.zip":
                continue
            print("  ", item.name, round(item.stat().st_size / 1048576, 1), "MB")


if __name__ == "__main__":
    main()
