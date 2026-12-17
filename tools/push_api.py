#!/usr/bin/env python3
"""不依赖 git push 的上传方式：用 Git Data API 把当前提交的文件写成一次 commit。

适合这台机器 github.com 网页/SSH 不稳、但 api.github.com 正常的情况。

用法：python tools/push_api.py --token ghp_xxx [--repo ykt-assist-flutter] [--private]
"""

from __future__ import annotations

import argparse
import base64
import json
import subprocess
import sys
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
API = "https://api.github.com"
UA = "ykt-assist-push"


def call(token: str, path: str, method: str = "GET", payload=None):
    url = path if path.startswith("http") else f"{API}{path}"
    data = json.dumps(payload).encode() if payload is not None else None
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={
            "Authorization": f"Bearer {token}",
            "User-Agent": UA,
            "Accept": "application/vnd.github+json",
            "Content-Type": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            return resp.status, json.loads(resp.read() or b"{}")
    except urllib.error.HTTPError as e:
        body = e.read()
        try:
            return e.code, json.loads(body or b"{}")
        except json.JSONDecodeError:
            return e.code, {"raw": body.decode(errors="replace")}


def tracked_files() -> list[Path]:
    out = subprocess.run(
        ["git", "ls-files", "-z"], cwd=ROOT, capture_output=True
    ).stdout.decode("utf-8")
    files = [f for f in out.split("\0") if f]
    return [ROOT / f for f in files]


def ensure_repo(token: str, owner: str, repo: str, private: bool) -> None:
    status, body = call(token, f"/repos/{owner}/{repo}")
    if status == 200:
        print(f"仓库已存在：{owner}/{repo}")
        return
    status, body = call(
        token,
        "/user/repos",
        "POST",
        {
            "name": repo,
            "private": private,
            "description": "雨课堂助手 Flutter 移植（iOS/Android），去掉学习通",
        },
    )
    if status not in (200, 201):
        raise SystemExit(f"创建仓库失败 {status}: {body.get('message')}")
    print("仓库已创建：", body.get("full_name"))


def ensure_initialized(token: str, owner: str, repo: str) -> None:
    """Git Data API 在没有任何提交的空仓库上会返回 409，先用 Contents API 建首个提交。"""
    status, _ = call(token, f"/repos/{owner}/{repo}/git/refs/heads/main")
    if status == 200:
        return
    status, body = call(
        token,
        f"/repos/{owner}/{repo}/contents/README.md",
        "PUT",
        {
            "message": "init",
            "content": base64.b64encode("# ykt-assist-flutter\n".encode()).decode(),
        },
    )
    if status not in (200, 201):
        raise SystemExit(f"初始化仓库失败 {status}: {body.get('message')}")
    print("已建立初始提交")


def upload(token: str, owner: str, repo: str) -> None:
    ensure_initialized(token, owner, repo)
    files = tracked_files()
    print(f"共 {len(files)} 个文件")
    entries = []
    for index, path in enumerate(files, 1):
        rel = path.relative_to(ROOT).as_posix()
        content = base64.b64encode(path.read_bytes()).decode()
        status, body = call(token, f"/repos/{owner}/{repo}/git/blobs", "POST", {
            "content": content,
            "encoding": "base64",
        })
        if status not in (200, 201):
            raise SystemExit(f"blob 失败 {rel}: {status} {body.get('message')}")
        entries.append({"path": rel, "mode": "100644", "type": "blob", "sha": body["sha"]})
        if index % 20 == 0:
            print(f"  已上传 {index}/{len(files)}")

    status, tree = call(token, f"/repos/{owner}/{repo}/git/trees", "POST", {"tree": entries})
    if status not in (200, 201):
        raise SystemExit(f"tree 失败 {status} {tree.get('message')}")

    status, commit = call(token, f"/repos/{owner}/{repo}/git/commits", "POST", {
        "message": "雨课堂助手 Flutter 移植：登录/入课/签到/实时课堂/答题/AI/动态/导出，去掉学习通",
        "tree": tree["sha"],
        "parents": [],
    })
    if status not in (200, 201):
        raise SystemExit(f"commit 失败 {status} {commit.get('message')}")

    status, ref = call(token, f"/repos/{owner}/{repo}/git/refs", "POST", {
        "ref": "refs/heads/main",
        "sha": commit["sha"],
    })
    if status == 422:
        status, ref = call(token, f"/repos/{owner}/{repo}/git/refs/heads/main", "PATCH", {
            "sha": commit["sha"],
            "force": True,
        })
    if status not in (200, 201):
        raise SystemExit(f"更新分支失败 {status} {ref.get('message')}")
    print(f"已提交到 {owner}/{repo} main = {commit['sha'][:8]}")


def dispatch(token: str, owner: str, repo: str) -> None:
    status, body = call(
        token,
        f"/repos/{owner}/{repo}/actions/workflows/build.yml/dispatches",
        "POST",
        {"ref": "main"},
    )
    if status not in (204, 200, 201):
        print(f"触发 workflow_dispatch 失败 {status}: {body.get('message')}")
        print("（推送标签同样能触发，可用 publish.py --tag）")
    else:
        print("已触发 workflow_dispatch")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--token", required=True)
    parser.add_argument("--owner", default="")
    parser.add_argument("--repo", default="ykt-assist-flutter")
    parser.add_argument("--private", action="store_true")
    parser.add_argument("--no-dispatch", action="store_true")
    args = parser.parse_args()

    status, me = call(args.token, "/user")
    if status != 200:
        raise SystemExit(f"token 无效 {status}: {me.get('message')}")
    owner = args.owner or me["login"]
    print(f"账号 {me['login']} → {owner}/{args.repo}")

    ensure_repo(args.token, owner, args.repo, args.private)
    upload(args.token, owner, args.repo)
    if not args.no_dispatch:
        dispatch(args.token, owner, args.repo)


if __name__ == "__main__":
    main()
