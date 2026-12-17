#!/usr/bin/env python3
"""一条命令看构建状态，不用等、也不用打开 GitHub。

用法：
    python tools/status.py            # 看最近一次构建
    python tools/status.py --logs     # 失败时顺带打印失败步骤名

会额外把结果写进 dist/latest.json，方便别的脚本或你自己看。
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.request
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
REPO = "LE0NIDaz/ykt-assist-flutter"
BASE = f"https://api.github.com/repos/{REPO}"


def token() -> str:
    for name in ("GH_T", "GH_TOKEN"):
        value = os.environ.get(name, "").strip()
        if value:
            return value
    path = ROOT / ".tmp" / "pat.txt"
    if path.exists():
        return path.read_text(encoding="utf-8").strip()
    sys.exit("没有 token：设置 GH_T/GH_TOKEN，或把 PAT 放到 .tmp/pat.txt")


def api(tok: str, url: str):
    req = urllib.request.Request(
        url,
        headers={
            "Authorization": "Bearer " + tok,
            "User-Agent": "ykt-assist",
            "Accept": "application/vnd.github+json",
        },
    )
    return json.loads(urllib.request.urlopen(req, timeout=40).read())


def fmt_time(value: str) -> str:
    try:
        dt = datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        return dt.astimezone().strftime("%m-%d %H:%M:%S")
    except Exception:  # noqa: BLE001
        return value


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--logs", action="store_true", help="失败时列出发黄的步骤")
    args = parser.parse_args()
    tok = token()

    runs = api(tok, BASE + "/actions/runs?per_page=1")["workflow_runs"]
    if not runs:
        sys.exit("还没有构建记录")
    run = runs[0]

    status = run["status"]
    conclusion = run.get("conclusion") or "-"
    elapsed = ""
    if run.get("created_at"):
        start = datetime.strptime(run["created_at"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        end = datetime.now(timezone.utc)
        if run.get("updated_at") and status == "completed":
            end = datetime.strptime(run["updated_at"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        minutes = (end - start).total_seconds() / 60
        elapsed = f"{minutes:.0f} 分钟"

    print(f"run #{run['run_number']}  {status}  {conclusion}  {elapsed}")
    print(f"开始 {fmt_time(run['created_at'])}   更新 {fmt_time(run['updated_at'])}")
    print(run["html_url"])

    artifacts = api(tok, f"{BASE}/actions/runs/{run['id']}/artifacts")["artifacts"]
    if artifacts:
        print("产物：")
        for art in artifacts:
            print(f"  {art['name']}  {art['size_in_bytes'] / 1048576:.1f} MB  已过期={art['expired']}")
        print("取包：python tools/get_artifact.py --match ios")

    if args.logs and status == "completed" and conclusion != "success":
        jobs = api(tok, f"{BASE}/actions/runs/{run['id']}/jobs")["jobs"]
        for job in jobs:
            if job["conclusion"] == "success":
                continue
            print(f"失败 job：{job['name']}")
            for step in job["steps"]:
                if step["conclusion"] not in ("success", "skipped", None):
                    print(f"  步骤 {step['number']}: {step['name']}")

    DIST.mkdir(exist_ok=True)
    (DIST / "latest.json").write_text(
        json.dumps(
            {
                "run": run["run_number"],
                "status": status,
                "conclusion": conclusion,
                "url": run["html_url"],
                "updated_at": run["updated_at"],
                "artifacts": [a["name"] for a in artifacts],
            },
            ensure_ascii=False,
            indent=2,
        ),
        encoding="utf-8",
    )


if __name__ == "__main__":
    main()
