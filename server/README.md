# 云端助手（单文件版）

把"上课时自动签到"从手机搬到常开的地方。整个服务器就是**一个 Python 文件**，零第三方依赖。

## 文件

```
server/
  ykt_server.py    ← 服务器本体（单文件）
  启动.bat          ← Windows 双击启动
  Dockerfile       ← 可选，用 Docker 跑
```

## 最简做法（Windows）

1. 装 Python：<https://www.python.org/downloads/>（安装时勾 **Add Python to PATH**）
2. 双击 **启动.bat**
3. 记下窗口里显示的地址和口令

默认：端口 `8765`，口令 `123456`（可在 `启动.bat` 里改）。
首次运行 Windows 会弹防火墙提示，选**允许访问**。

## 手机连上

App → 设置 → 其他 → **云端签到**：

- 服务器地址：`http://电脑局域网IP:8765`（电脑上 `ipconfig` 查）
- 口令：`123456`
- 点「连接并自检」→ 全部通过 → 点「上传凭据」

之后关掉 App 也没关系，服务器会一直替你签到。

## 命令行的几种用法

```bash
python ykt_server.py --serve --port 8765 --token 123456   # 开接口 + 轮询
python ykt_server.py --check                              # 只看连通性
python ykt_server.py --config config.json                  # 纯轮询，不开接口
python ykt_server.py --once --duration 290                 # 跑一段时间退出（Actions 用）
```

## 多账号

服务器按**账号名合并**：同名覆盖、新名字追加，互不影响。
App 里点「上传凭据」时，若登录了多个账号会先让你选一个。

## 电脑要一直开着吗

**要。** 这个服务器跑在你自己的机器上，机器关机/睡眠就停了。

如果不想开电脑，两个选择：

| 方式 | 说明 |
|---|---|
| 云服务器（10 元/月） | 把 `ykt_server.py` 传上去，`--serve` 常驻，手机连它的公网地址 |
| GitHub Actions | 不用电脑，但**没有 HTTP 接口**，配置写在仓库 secret 里，只能自动签到 |

## 安全

- 账号存在 `data/accounts.json`，文件权限 600，已在 `.gitignore`
- 所有接口都要 `X-Token`，口令错了直接 401
- 只在你自己机器上跑；不要把它暴露到公网又不设口令
