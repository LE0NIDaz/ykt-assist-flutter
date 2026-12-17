@echo off
chcp 65001 >nul
cd /d "%~dp0"

set TOKEN=123456
set PORT=8765

echo ============================================
echo   雨课堂云端助手
echo   端口：%PORT%    口令：%TOKEN%
echo ============================================
echo.
echo 手机上的地址请填： http://本机局域网IP:%PORT%
echo 口令填： %TOKEN%
echo.
echo 关闭这个窗口就停止服务。首次运行 Windows 可能
echo 弹防火墙提示，请选择“允许访问”。
echo.

where python >nul 2>nul
if errorlevel 1 (
  echo [错误] 没有找到 Python，请先安装： https://www.python.org/downloads/
  echo        安装时记得勾选 "Add Python to PATH"
  pause
  exit /b 1
)

python ykt_server.py --serve --port %PORT% --token %TOKEN%
pause
