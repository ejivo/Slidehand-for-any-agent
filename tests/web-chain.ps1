$labels=@('查看工单（深圳）','确认收货（深圳）','撤销确认「深圳」','核验𠮷先生的收货地址','复核金额：壹仟贰佰叁拾肆元整','确认《收货凭证》','送达时间已核对','保存草稿……','继续处理第八项','完成本次复核','工单已归档')
$steps=@(for ($i=0;$i -lt $labels.Count-1;$i++) {
    @{text=$labels[$i];expect=$labels[$i+1]}
})
$steps[0].expect_title='中文压力测试｜深圳工单详情'
function Get-ChainRequest {
    $s=Send-Web @{op='scan'}
    $rows=@($s.controls | Where-Object {$_[2] -ceq $labels[0]})
    if (!$s.ok -or $rows.Count -ne 1) {throw "无法定位入口 $($s.error)"}
    @{op='chain';observation_id=$s.observation_id;index=$rows[0][0];steps=$steps}
}
function Assert-ChainError($req,$code) {
    $r=Send-Web $req
    if ($r.ok -or $r.error -ne $code -or $r.dispatched -or $r.completed) {throw "错误拦截失败 $($r | ConvertTo-Json -Compress)"}
}
if ($ChainStop) {
    $req=Get-ChainRequest
    if ($ChainStop -eq 'unknown') {
        $req.steps=@($steps[0],@{text=$labels[1];expect='不存在的结果'},@{text='不存在的结果';expect='错误操作'})
        $r=Send-Web $req
        if ($r.error -ne 'outcome_unknown' -or $r.completed -ne 1 -or $r.step -ne 2 -or !$r.dispatched) {throw "Wrong result $($r | ConvertTo-Json -Compress)"}
        $s=Send-Web @{op='scan'}
        $names=@($s.controls | ForEach-Object {$_[2]})
        if ($labels[2] -cnotin $names -or '误触记录为零' -cnotin $names) {throw 'Unexpected page after timeout'}
        Assert-ChainError $req 'stale_observation'
        Write-Host 'Second action dispatched, verification failed, replay rejected'
        return
    }
    $lastAction="$env:ACU_HOME/rust-session/last-action"
    if (Test-Path -LiteralPath $lastAction) {throw 'Expected fresh session'}
    $worker.StandardInput.WriteLine(($req | ConvertTo-Json -Compress -Depth 6))
    $reply=$worker.StandardOutput.ReadLineAsync()
    $clock=[Diagnostics.Stopwatch]::StartNew()
    while (![IO.File]::Exists($lastAction)) {
        if ($reply.IsCompleted -or $clock.ElapsedMilliseconds -gt 4000) {throw 'No dispatch'}
        Start-Sleep -Milliseconds 5
    }
    $clock.Restart()
    if ($ChainStop -eq 'cancel') {
        [IO.File]::WriteAllText("$env:ACU_HOME/rust-session/cancel",'esc')
        $expected='user_cancelled'
    } else {
        $worker.StandardInput.Close()
        $expected='client_disconnected'
    }
    if (!$reply.Wait(2000)) {throw 'No stop response'}
    $r=$reply.Result | ConvertFrom-Json
    if ($r.error -ne $expected -or $r.completed -ne 0 -or $r.step -ne 1 -or !$r.dispatched -or !$worker.WaitForExit(2000)) {throw "Wrong stop response $($reply.Result)"}
    Write-Host "$expected stopped during first action in $($clock.ElapsedMilliseconds) ms"
    return
}
foreach ($round in 1..$Rounds) {
    $req=Get-ChainRequest
    $bad=$req.Clone()
    $bad.steps=@($steps[0],@{text='确认收款（深圳）';expect='错误操作'})
    Assert-ChainError $bad 'invalid_chain'
    $bad.steps=@($steps[0],@{text=$labels[1];expect=$labels[2];op='invoke'})
    Assert-ChainError $bad 'invalid_chain'
    $bad.steps=$steps+$steps
    Assert-ChainError $bad 'invalid_chain'
    $bad.steps=@(@{text='查看工单（深州）';expect=$labels[1]},$steps[1])
    Assert-ChainError $bad 'stale_observation'
    $req=Get-ChainRequest
    $result=Send-Web $req
    if (!$result.verified -or $result.completed -ne $steps.Count -or $result.label -cne $labels[-1]) {throw "核验失败 $($result | ConvertTo-Json -Compress)"}
    Assert-ChainError $req 'stale_observation'
    $s=Send-Web @{op='scan'}
    $names=@($s.controls | ForEach-Object {$_[2]})
    if ($labels[-1] -cnotin $names -or '误触记录为零' -cnotin $names) {throw '页面状态错误'}
    Write-Host "第 $round 轮本地连续操作 $($result.completed) 步，用时 $($result.elapsed_ms) 毫秒"
    $back=$s.controls | Where-Object {$_[2] -ceq '返回工单大厅'}
    $r=Send-Web @{op='invoke';observation_id=$s.observation_id;index=$back[0];text=$back[2];expect=$labels[0];expect_title='中文压力测试｜工单大厅'}
    if (!$r.verified) {throw '未能返回大厅'}
}
