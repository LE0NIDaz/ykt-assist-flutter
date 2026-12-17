#!/usr/bin/env python3
"""把 ykt_flutter 推到 GitHub、触发 Actions、把产物下载到 dist/。

用法（在本目录执行）：

    python tools/publish.py --token ghp_xxx
    python tools/publish.py --token ghp_xxx --repo ykt-ios --private
    python tools/publish.py --token ghp_xxx --skip-push      # 只重新触发并取包

token 需要 repo + workflow 权限（classic PAT）或 Contents/Workflows 读写（fine-grained）。
配置放在 %APPDATA%\\..\\.publish.json 里可以省略 --token（不推荐，仅方便本机重复执行）。

为什么用 Python 而不是 curl/Invoke-WebRequest：
这台机器的 .NET TLS 栈访问 github.com 会报 SEC_E_NO_CREDENTIALS，Python 正常。
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DIST = ROOT / "dist"
API = "https://api.github.com"
UA = "ykt-assist-publish"


def _opener():
    """产物下载会 302 到 blob 存储，那里不接受我们的 Authorization 头，必须去掉。"""

    class _NoAuthRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            new_req = super().redirect_request(req, fp, code, msg, headers, newurl)
            if new_req is not None:
                new_req.remove_header("Authorization")
            return new_req

    return urllib.request.build_opener(_NoAuthRedirect)


OPENER = _opener()


def api(path: str, token: str, method: str = "GET", payload=None, raw=False):
    url = path if path.startswith("http") else f"{API}{path}"
    data = None
    headers = {
        "User-Agent": UA,
        "Accept": "application/vnd.github+json",
        "Authorization": f"Bearer {token}",
    }
    if payload is not None:
        data = json.dumps(payload).encode()
        headers["Content-Type"] = "application/json"
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with OPENER.open(req, timeout=60) as resp:
            body = resp.read()
            if raw:
                return resp.status, body, dict(resp.headers)
            return resp.status, json.loads(body or b"{}"), {}
    except urllib.error.HTTPError as e:
        body = e.read()
        try:
            parsed = json.loads(body or b"{}")
        except json.JSONDecodeError:
            parsed = {"message": body.decode(errors="replace")}
        return e.code, parsed, {}


def run(cmd: list[str], cwd: Path, token: str) -> None:
    env = dict(os.environ)
    env["GIT_TERMINAL_PROMPT"] = "0"
    # 这台机器 schannel 有问题，强制 openssl 后端。
    cmd = ["git", "-c", "http.sslBackend=openssl", *cmd]
    print("+", " ".join(c for c in cmd if token not in c))
    result = subprocess.run(cmd, cwd=cwd, env=env, text=True, capture_output=True)
    if result.stdout.strip():
        print(result.stdout.strip())
    if result.returncode != 0:
        print(result.stderr.strip(), file=sys.stderr)
        raise SystemExit(f"命令失败：{cmd[3] if len(cmd) > 3 else cmd}")


def ensure_repo(owner: str, repo: str, token: str, private: bool) -> None:
    status, body, _ = api(f"/repos/{owner}/{repo}", token)
    if status == 200:
        print(f"仓库已存在：{owner}/{repo}（private={body.get('private')}）")
        return
    print(f"创建仓库 {owner}/{repo} …")
    status, body, _ = api(
        "/user/repos",
        token,
        method="POST",
        payload={
            "name": repo,
            "private": private,
            "description": "雨课堂助手 Flutter 移植（iOS/Android），由 ykt_assistant 移植，去掉学习通",
            "has_issues": True,
            "has_wiki": False,
        },
    )
    if status not in (200, 201):
        raise SystemExit(f"创建仓库失败 {status}: {body.get('message')}")
    print("创建成功，默认分支：", body.get("default_branch"))


def push(owner: str, repo: str, token: str, tag: str | None) -> None:
    url = f"https://x-access-token:{token}@github.com/{owner}/{repo}.git"
    # 先确保分支名是 main。
    run(["branch", "-M", "main"], ROOT, token)
    remotes = subprocess.run(
        ["git", "remote"], cwd=ROOT, text=True, capture_output=True
    ).stdout.split()
    if "origin" in remotes:
        run(["remote", "set-url", "origin", url], ROOT, token)
    else:
        run(["remote", "add", "origin", url], ROOT, token)
    run(["push", "-u", "origin", "main", "--force"], ROOT, token)
    if tag:
        run(["tag", "-f", tag], ROOT, token)
        run(["push", "origin", tag, "--force"], ROOT, token)
    # 推完把带 token 的地址换掉，避免留在 .git/config 里。
    run(["remote", "set-url", "origin", f"https://github.com/{owner}/{repo}.git"], ROOT, token)


def latest_run(owner: str, repo: str, token: str):
    status, body, _ = api(f"/repos/{owner}/{repo}/actions/runs?per_page=1", token)
    if status != 200:
        raise SystemExit(f"读取 workflow 失败 {status}: {body.get('message')}")
    runs = body.get("workflow_runs") or []
    if not runs:
        return None
    return runs[0]


def wait_run(owner: str, repo: str, token: str, timeout_min: int = 45) -> dict:
    deadline = time.time() + timeout_min * 60
    last = None
    while time.time() < deadline:
        run_info = latest_run(owner, repo, token)
        if run_info is None:
            print("还没有 workflow 运行记录，等待 Actions 启动…")
        else:
            key = (run_info["id"], run_info["status"], run_info.get("conclusion"))
            if key != last:
                print(
                    f"run #{run_info['run_number']} {run_info['status']}"
                    f"{'/' + str(run_info.get('conclusion')) if run_info.get('conclusion') else ''}"
                    f"  {run_info['html_url']}"
                )
                last = key
            if run_info["status"] == "completed":
                return run_info
        time.sleep(15)
    raise SystemExit("等待构建超时，去 Actions 页面看日志")


def download_artifacts(owner: str, repo: str, token: str, run_id: int) -> list[Path]:
    DIST.mkdir(exist_ok=True)
    status, body, _ = api(f"/repos/{owner}/{repo}/actions/runs/{run_id}/artifacts", token)
    if status != 200:
        raise SystemExit(f"读取产物列表失败 {status}: {body.get('message')}")
    saved: list[Path] = []
    for artifact in body.get("artifacts", []):
        name = artifact["name"]
        print(f"下载产物 {name} …")
        status, data, _ = api(artifact["archive_download_url"], token, raw=True)
        if status != 200:
            print(f"  下载失败 {status}")
            continue
        zip_path = DIST / f"{name}.zip"
        zip_path.write_bytes(data)
        out_dir = DIST / name
        out_dir.mkdir(exist_ok=True)
        with zipfile.ZipFile(zip_path) as zf:
            zf.extractall(out_dir)
        saved.append(out_dir)
        for item in sorted(out_dir.iterdir()):
            print(f"  {item.name}  {item.stat().st_size / 1024 / 1024:.1f} MB")
    return saved


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--token", default=os.environ.get("GH_TOKEN", ""))
    parser.add_argument("--owner", default="")
    parser.add_argument("--repo", default="ykt-ios")
    parser.add_argument("--tag", default="")
    parser.add_argument("--private", action="store_true")
    parser.add_argument("--skip-push", action="store_true")
    args = parser.parse_args()

    if not args.token:
        raise SystemExit("需要 --token（或设置环境变量 GH_TOKEN）")

    status, me, _ = api("/user", args.token)
    if status != 200:
        raise SystemExit(f"token 无效（{status}）：{me.get('message')}")
    owner = args.owner or me["login"]
    print(f"账号：{me['login']}  目标仓库：{owner}/{args.repo}")

    ensure_repo(owner, args.repo, args.token, args.private)
    if not args.skip_push:
        push(owner, args.repo, args.token, args.tag or None)

    run_info = wait_run(owner, args.repo, args.token)
    print("构建结论：", run_info.get("conclusion"))
    saved = download_artifacts(owner, args.repo, args.token, run_info["id"])
    if not saved:
        print("没有拿到产物，检查 Actions 日志")
    else:
        print("产物目录：", DIST)


if __name__ == "__main__":
    main()
