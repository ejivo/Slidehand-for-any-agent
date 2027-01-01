$mainTimes=@()
$reads=@()
$hits=0
$net=0
$cached=0
$fare='\d{2}[:：]\d{2}.{0,8}宝安.{0,40}\d{2}[:：]\d{2}.{0,12}(大兴|首都).{0,60}[¥￥]\s*\d{3,5}\s*起'
function Read-FlightPage {
    $r=Send-Web @{op='read';pin=$true}
    if (!$r.ok) {throw "Read stopped: $($r.error)"}
    if ($r.body -match '验证码|安全验证|请登录后|无法访问此页面|访问频繁|请求过于频繁|访问异常|异常访问|访问受限|人机验证|captcha|too many requests') {throw 'Verification or rate limit detected'}
    if ($r.body -notmatch '宝安国际机场' -or $r.body -notmatch '[¥￥]\s*\d+起') {throw 'Flight results unavailable'}
    $r
}
$reply=Read-FlightPage
Write-Host "Attached $id in $($elapsed.ElapsedMilliseconds) ms"
$body=$reply.body -replace '￼','' -replace '\s+',' '
Write-Host ([regex]::Match($body,'出发日期 .{0,20}').Value)
Write-Host ([regex]::Match($body,'通道 .{0,320}').Value)
for ($i=0;$i -lt $Rounds;$i++) {
    $reply=Read-FlightPage
    if ($background) {
        if (($reply.body -replace '\s+',' ') -match $fare) {$net++}
        $reads+=$samples.read[-1]
        continue
    }
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $raw=& $cu snapshot --window $id --fast
    $mainTimes+=$timer.ElapsedMilliseconds
    $parsed=$raw | ConvertFrom-Json
    if (!$parsed.ok) {throw 'snapshot_failed'}
    $vision=$parsed.state.vision
    $raw=(@($vision.text.text)+@($vision.buttons.text)) -join ' '
    $cache=(Get-Content -LiteralPath "$env:ACU_HOME/rust-session/window-$id.json" -Raw | ConvertFrom-Json).vision
    $all=(@($cache.text.text)+@($cache.buttons.text)) -join ' '
    if ($all -match $fare) {$cached++}
    if ($raw -match $fare) {$hits++}
    if (($reply.body -replace '\s+',' ') -match $fare) {$net++}
    if ($reply.ok) {$reads+=$samples.read[-1]}
}
if ($background) {Write-Host "Background read only, no screenshots. Lab $net times $reads"}
else {
    Write-Host "Cached $cached"
    Write-Host "Main $hits times $mainTimes Lab $net times $reads"
}
