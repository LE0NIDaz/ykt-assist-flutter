param(
    [string]$LessonId = "",
    [string]$Account = "",
    [string]$Base = "https://ykt-cloud-deploy.ykt-tasks.workers.dev",
    [string]$Token = "ykt2026token"
)

$headers = @{
    "X-Token"      = $Token
    "User-Agent"   = "Dart/3.9 (dart:io)"
    "Content-Type" = "application/json"
}
$body = @{ lessonId = $LessonId; account = $Account } | ConvertTo-Json -Compress

$watch = [System.Diagnostics.Stopwatch]::StartNew()
try {
    $r = Invoke-RestMethod -Method POST -Uri "$Base/api/xprobe" -Headers $headers -Body $body -TimeoutSec 60
} catch {
    Write-Host "请求失败：$($_.Exception.Message)"
    exit 1
}
$watch.Stop()

Write-Host ("用时 {0} ms" -f $watch.ElapsedMilliseconds)
Write-Host ("账号：{0}  课堂：{1}" -f $r.account, $r.lessonId)
Write-Host ""
foreach ($item in $r.results) {
    if ($item.error) {
        Write-Host ("{0}  ERR {1}" -f $item.step, $item.error)
        continue
    }
    Write-Host ("{0}  HTTP {1}  code={2}  {3}" -f $item.step, $item.status, $item.code, $item.msg)
    if ($item.body) { Write-Host ("    {0}" -f $item.body) }
}
