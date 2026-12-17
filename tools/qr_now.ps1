param(
    [string]$Qr,
    [string]$Base = "https://ykt-cloud-deploy.ykt-tasks.workers.dev",
    [string]$Token = "ykt2026token"
)

if (-not $Qr) {
    $Qr = (Get-Clipboard -Raw).Trim()
}
if (-not $Qr) {
    Write-Host "剪贴板里没有内容，请先复制二维码链接或原文"
    exit 1
}

$headers = @{
    "X-Token"      = $Token
    "User-Agent"   = "Dart/3.9 (dart:io)"
    "Content-Type" = "application/json"
}
$body = @{ qrContent = $Qr } | ConvertTo-Json -Compress

$watch = [System.Diagnostics.Stopwatch]::StartNew()
try {
    $r = Invoke-RestMethod -Method POST -Uri "$Base/api/qr" -Headers $headers -Body $body -TimeoutSec 40
} catch {
    Write-Host "请求失败：$($_.Exception.Message)"
    exit 1
}
$watch.Stop()

Write-Host ("用时 {0} ms" -f $watch.ElapsedMilliseconds)
Write-Host ("二维码：{0}" -f $Qr.Substring(0, [Math]::Min(90, $Qr.Length)))
Write-Host ""
foreach ($item in $r.results) {
    $state = if ($item.ok) { "成功" } else { "失败" }
    Write-Host ("{0}  [{1}]  {2}" -f $item.name, $state, $item.detail)
}
