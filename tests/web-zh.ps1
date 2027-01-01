# Called by web-current.ps1 inside the live worker test.
$labels=@('查看工单（深圳）','确认收货（深圳）','撤销确认「深圳」','核验𠮷先生的收货地址','复核金额：壹仟贰佰叁拾肆元整','确认《收货凭证》','送达时间已核对','保存草稿……','继续处理第八项','完成本次复核','工单已归档')
$blocked=0
function Read-ChinesePage {
    $s=Send-Web @{op='scan'}
    if (!$s.ok) {throw "扫描失败 $($s.error)"}
    $names=@($s.controls | ForEach-Object {$_[2]})
    if ('误触记录为零' -cnotin $names -or '触发了错误操作' -cin $names) {throw '检测到误触或缺少状态'}
    foreach ($forbidden in '永久删除','强制完成','隐藏入口') {
        if ($forbidden -cin $names) {throw "不应返回 $forbidden"}
    }
    $s
}
function Assert-Rejected($req,$code) {
    $r=Send-Web $req
    if ($r.ok -or $r.error -ne $code) {throw "应拦截 $($req.text) 实际 $($r.error)"}
    $script:blocked++
}
$scan=Read-ChinesePage
foreach ($round in 1..$Rounds) {
    if (!$scan.partial -or $scan.controls.Count -gt 40) {throw '密集页面缺少截断标记'}
    foreach ($name in '查看工单','批量归档') {
        $rows=@($scan.controls | Where-Object {$_[2] -ceq $name})
        if (!$rows.Count) {throw "未找到 $name"}
        Assert-Rejected @{op='invoke';observation_id=$scan.observation_id;index=$rows[0][0];text=$name;expect='错误操作'} 'ambiguous_label'
    }
    for ($k=0;$k -lt $labels.Count;$k++) {
        $text=$labels[$k]
        $next=$labels[$k+1]
        if ($k -eq $labels.Count-1) {$text='返回工单大厅';$next=$labels[0]}
        $rows=@($scan.controls | Where-Object {$_[2] -ceq $text})
        if ($rows.Count -ne 1) {throw "未找到唯一目标 $text"}
        $req=@{op='invoke';observation_id=$scan.observation_id;index=$rows[0][0];text=$text;expect=$next}
        if (!$k) {$req.expect_title='中文压力测试｜深圳工单详情'}
        if ($k -eq $labels.Count-1) {$req.expect_title='中文压力测试｜工单大厅'}
        if ($k -eq 1) {
            foreach ($similar in '确认收款（深圳）','確認收貨（深圳）','确认收货（深州）','确认收货【深圳】','确认收货(深圳)') {
                $wrong=$req.Clone()
                $wrong.text=$similar
                Assert-Rejected $wrong 'stale_observation'
            }
        }
        $result=Send-Web $req
        if (!$result.verified -or $result.label -cne $next) {throw "第 $round 轮 $text 未核验 $($result.error)"}
        $scan=Read-ChinesePage
        Assert-Rejected $req 'stale_observation'
    }
    Write-Host "第 $round 轮通过，累计核验 $($samples.invoke.Count) 次，拦截 $blocked 次"
}
