$points=@(0x20bb7,0x9f98,0x9750,0x9f49,0x7228,0x9ea4,0x9c7b,0x7287,0x579a,0x6dfc,0x71da,0x946b,0x20000,0x2a6a5,0x30ede,0x3106c)
$alternates='吉龖雷鼻焚麁鮮奔尧渺炎金一龍面雲'
$labels=@($points | ForEach-Object {"核验「$([char]::ConvertFromUtf32($_))」的姓名"})
$scan=Send-Web @{op='scan'}
$blocked=0
for ($round=0;$round -lt $Rounds;$round++) {
    for ($j=0;$j -lt $points.Count;$j++) {
        $name=$labels[$j]
        $other="核验「$($alternates[$j])」的姓名"
        $next=$labels[($j+1)%$points.Count]
        $side=($j+$round)%2
        if (!$scan.ok -or $scan.controls.Count -ne 2 -or ![string]::Equals($scan.controls[$side][2],$name,[StringComparison]::Ordinal) -or ![string]::Equals($scan.controls[1-$side][2],$other,[StringComparison]::Ordinal)) {throw "控件不匹配 $name $($scan.error)"}
        $req=@{op='invoke';index=$scan.controls[$side][0];observation_id=$scan.observation_id;text=$other;expect=$next}
        if ((Send-Web $req).error -ne 'stale_observation') {throw "干扰项未被拦截 $other"}
        $blocked++
        $req.text=$name
        $result=Send-Web $req
        if (!$result.verified -or ![string]::Equals($result.label,$next,[StringComparison]::Ordinal)) {throw "结果错误 $name $($result.error)"}
        $scan=Send-Web @{op='scan'}
        if (!$scan.ok -or $scan.controls.Count -ne 2) {throw "页面状态错误 $name"}
        if ((Send-Web $req).error -ne 'stale_observation') {throw "旧请求未被拒绝 $name"}
        $blocked++
    }
    Write-Host "第 $($round+1) 轮，成功 $($samples.invoke.Count)，拦截 $blocked"
}
