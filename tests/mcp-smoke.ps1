param([switch]$Managed,[switch]$Escape,[switch]$Disconnect,[switch]$Terminate,[switch]$NoInput,[string]$Candidate)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$version=(Get-Content -LiteralPath "$root/plugin.json" -Raw | ConvertFrom-Json).version
$dir=Join-Path $root "native/target/mcp-$([guid]::NewGuid().ToString('N'))"
Expand-Archive -LiteralPath "$root/slidehand-$version-win-x64.zip" -DestinationPath $dir
$server=(Get-Content -LiteralPath "$dir/mcp.json" -Raw | ConvertFrom-Json).mcpServers.'slidehand'
$exe=Join-Path $dir $server.command
if ($Candidate) {Copy-Item -LiteralPath $Candidate -Destination $exe -Force}
$before=$env:ACU_HOME
$env:ACU_HOME=Join-Path $dir '.acu-state'
$session=Join-Path $env:ACU_HOME 'rust-session'
$clients=[Collections.Generic.List[Diagnostics.Process]]::new()
$task=$null
$fixtures=@()
function Send-AcuRequest($client,$method,$params) {
    $id=[guid]::NewGuid().ToString('N')
    $line=ConvertTo-Json -InputObject @{jsonrpc='2.0';id=$id;method=$method;params=$params} -Compress -Depth 10
    $client.StandardInput.WriteLine($line)
    $response=$client.StandardOutput.ReadLineAsync()
    if (!$response.Wait(15000)) {throw "Timeout $method"}
    $v=$response.Result | ConvertFrom-Json
    if ($v.id -ne $id -or $v.error){throw "Unexpected reply $($response.Result)"}
    $v.result
}
function Open-AcuClient {
    $info=[Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$true
    $info.RedirectStandardOutput=$true
    $info.StandardInputEncoding=[Text.UTF8Encoding]::new($false)
    $info.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
    $info.ArgumentList.Add($server.args[0])
    $c=[Diagnostics.Process]::Start($info)
    $clients.Add($c)
    $intro=Send-AcuRequest $c initialize @{protocolVersion='2025-06-18';capabilities=@{};clientInfo=@{name='test';version='1'}}
    if ($intro.serverInfo.version -ne $version){throw 'version mismatch'}
    if ($intro.serverInfo.name -cne 'slidehand'){throw 'MCP server name mismatch'}
    $c.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
    if ((Send-AcuRequest $c 'tools/list' @{}).tools.Count -ne 4){throw 'tools missing'}
    $c
}
function Invoke-AcuTool($client,$name,$arguments) {
    $reply=Send-AcuRequest $client 'tools/call' @{name=$name;arguments=$arguments}
    $reply.content[0].text | ConvertFrom-Json
}
function Read-AcuEvent($client) {
    $pending=$client.StandardOutput.ReadLineAsync()
    if (!$pending.Wait(2000) -or !$pending.Result) {throw 'No cancellation event'}
    $pending.Result | ConvertFrom-Json
}
try {
    if ($Managed) {
        $candidate=(& $exe host status | ConvertFrom-Json).host.task
        if (Get-ScheduledTask -TaskName $candidate -ErrorAction SilentlyContinue){ throw 'existing task' }
        $task=$candidate
        $provision=& "$dir/cu.ps1" host provision | ConvertFrom-Json
        if (!$provision.ok){throw $provision.error.message}
        $verified=& "$dir/cu.ps1" host status | ConvertFrom-Json
        if (!$verified.host.task_valid){throw "Task mismatch $task"}
        Write-Output "Verified $task"
        $warm=& "$dir/cu.ps1" host start | ConvertFrom-Json
        if (!$warm.host.active){throw 'Host warmup failed'}
    }
    $a=Open-AcuClient
    $b=Open-AcuClient
    if (Test-Path -LiteralPath $session){throw 'Handshake activated desktop'}
    if ((Invoke-AcuTool $a acu_windows @{}).error.code -ne 'no_active_session'){throw 'Session guard failed'}
    $start=Invoke-AcuTool $a acu_session @{action='start'}
    if (!$start.session.active){throw ($start | ConvertTo-Json)}
    if ($Managed) {$worker=Get-Process -Id (Get-Content -LiteralPath "$env:ACU_HOME/rust-host.json" -Raw|ConvertFrom-Json).pid}
    if ((Invoke-AcuTool $b acu_session @{action='start'}).error.code -ne 'session_in_use'){throw 'Second client took over'}
    $null=Invoke-AcuTool $b acu_session @{action='stop'}
    $windowsReply=Invoke-AcuTool $a acu_windows @{}
    if (!$windowsReply.ok){throw "Window list failed: $($windowsReply.error.code)"}
    if ($Disconnect -or $Terminate) {
        $overlay=Get-Process -Id $start.session.overlay_pid
        $step=@('key','--window','0','--key','right','--action-gap-ms','5000')
        $req=@{jsonrpc='2.0';id=123;method='tools/call';params=@{name='acu_batch';arguments=@{steps=(,$step)}}}
        [IO.File]::WriteAllText("$session/last-action",[string][Diagnostics.Stopwatch]::GetTimestamp())
        $a.StandardInput.WriteLine((ConvertTo-Json -InputObject $req -Depth 10 -Compress))
        Start-Sleep -Milliseconds 200
        $timer=[Diagnostics.Stopwatch]::StartNew()
        if ($Terminate) {$a.Kill()} else {$a.StandardInput.Close()}
        if (!$overlay.WaitForExit(2000)) {throw 'Overlay survived agent exit'}
        if (!$a.WaitForExit(2000)) {throw 'MCP survived disconnect'}
        if ($Managed -and !$worker.WaitForExit(3000)) {throw 'Host survived agent exit'}
        if (!$Terminate -and (Test-Path $session)) {throw 'Session files survived EOF'}
        if (Test-Path "$env:ACU_HOME/esc-paused") {throw 'Disconnect reported as Esc'}
        "Owner exit verified in $($timer.ElapsedMilliseconds) ms"
        if ($Terminate -and !$Managed) {
            $again=Invoke-AcuTool $b acu_session @{action='start'}
            if (!$again.session.active -or $again.session.session_id -eq $start.session.session_id) {throw 'Stale session blocked recovery'}
            $null=Invoke-AcuTool $b acu_session @{action='stop'}
            if (Test-Path $session) {throw 'Recovered session did not clean up'}
            'Fresh client recovered after forced exit'
        }
        return
    }
    if ($Escape) {
        foreach ($mode in 'busy','idle') {
            if ($mode -eq 'busy') {
                $step=@('key','--window','0','--key','right','--action-gap-ms','5000')
                $req=@{jsonrpc='2.0';id=123;method='tools/call';params=@{name='acu_batch';arguments=@{steps=(,$step)}}}
                [IO.File]::WriteAllText("$session/last-action",[string][Diagnostics.Stopwatch]::GetTimestamp())
                $a.StandardInput.WriteLine((ConvertTo-Json -InputObject $req -Depth 10 -Compress))
                Start-Sleep -Milliseconds 200
            }
            $timer=[Diagnostics.Stopwatch]::StartNew()
            [IO.File]::WriteAllText("$session/cancel",'esc')
            $events=@(Read-AcuEvent $a)
            if ($mode -eq 'busy') {
                $events+=Read-AcuEvent $a
                $result=($events | Where-Object id -eq 123).result.content[0].text | ConvertFrom-Json
                if ($result.error.code -ne 'user_cancelled' -or $result.batch.step -ne 1) {throw "Lost cancellation $($result | ConvertTo-Json -Depth 5)"}
            }
            $notice=@($events | Where-Object method -eq 'notifications/message')
            if ($notice.Count -ne 1 -or $notice[0].params.data.code -ne 'user_cancelled') {throw 'Missing Esc notification'}
            "$mode notification and pending replies in $($timer.ElapsedMilliseconds) ms"
            Start-Sleep -Milliseconds 450
            if (!(Invoke-AcuTool $a acu_session @{action='status'}).session.paused) {throw 'Pause lost after cleanup'}
            if ((Invoke-AcuTool $b acu_session @{action='start'}).error.code -ne 'user_cancelled') {throw 'Second client bypassed pause'}
            if ((& $exe session start | ConvertFrom-Json).error.code -ne 'user_cancelled') {throw 'CLI bypassed pause'}
            if (!(Invoke-AcuTool $a acu_session @{action='resume'}).ok) {throw 'Resume failed'}
            if (!(Invoke-AcuTool $a acu_session @{action='start'}).session.active) {throw 'Fresh start failed'}
        }
        'Esc pause and explicit recovery verified.'
        return
    }
    $step=@('key','--window','0','--key','right','--action-gap-ms','5000')
    $req=@{jsonrpc='2.0';id='abort-test';method='tools/call';params=@{name='acu_batch';arguments=@{steps=(,$step)}}}
    [IO.File]::WriteAllText("$session/last-action",[string][Diagnostics.Stopwatch]::GetTimestamp())
    $a.StandardInput.WriteLine((ConvertTo-Json -InputObject $req -Depth 10 -Compress))
    Start-Sleep -Milliseconds 180
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $a.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"abort-test"}}')
    $reply=Read-AcuEvent $a
    $value=$reply.result.content[0].text | ConvertFrom-Json
    if ($reply.id -ne 'abort-test' -or $value.error.code -ne 'request_cancelled') {throw "Request cancel failed $($reply | ConvertTo-Json -Compress -Depth 6)"}
    "Request cancellation in $($timer.ElapsedMilliseconds) ms"
    if (!(Invoke-AcuTool $a acu_session @{action='status'}).session.active) {throw 'Cancellation destroyed session'}
    $compiler=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
    $fixture=Join-Path $dir 'fixture.exe'
    & $compiler /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$fixture" "$PSScriptRoot\NativeInputFixture.cs"
    if($LASTEXITCODE){throw 'Fixture build failed'}
    foreach($n in 0,1) {
        $log=Join-Path $dir "test-$n.log"
        $launched=& $exe launch --path $fixture "--arg=$log" | ConvertFrom-Json
        $fixtures+=Get-Process -Id $launched.launched.pid
        for($i=0;$i -lt 150;$i++){
            if ($fixtures[-1].HasExited) {throw "Fixture exited $($fixtures[-1].ExitCode)"}
            if ((Test-Path -LiteralPath $log) -and (Select-String -LiteralPath $log -Quiet -Pattern '^ready$')) {break}
            Start-Sleep -Milliseconds 40
        }
        if ($i -eq 150) {throw "Fixture not ready $($fixtures[-1].Id)"}
    }
    foreach($proc in $fixtures){
        $win=@((Invoke-AcuTool $a acu_windows @{}).windows | Where-Object {$_.pid -eq $proc.Id -and $_.title -eq 'ACU Input Test'})
        if($win.Count -ne 1){throw 'Fixture not found'}
        if ($NoInput) {
            $read=@('snapshot','--window',"$($win[0].id)",'--no-screenshot','--llm')
            $brief=Invoke-AcuTool $a acu_batch @{steps=(,$read);summary=$true}
            if (!$brief.ok -or $brief.batch.completed -ne 1 -or $brief.batch.PSObject.Properties['final']) {throw "Compact read failed $($brief | ConvertTo-Json)"}
            $badCheck=$read+@('--verify-text','MissingLabelQX3','--verify-ms','0')
            $failed=Invoke-AcuTool $a acu_batch @{steps=@($badCheck,$read);summary=$true}
            if ($failed.batch.phase -ne 'verify' -or $failed.batch.step -ne 1 -or $failed.error.retryable -ne $false) {throw "Bad verification $($failed | ConvertTo-Json)"}
            Write-Output "Compact UIA read and verification guard passed ($($failed.error.code))"
            continue
        }
        $snapshot=Invoke-AcuTool $a acu_snapshot @{window=$win[0].id;activate=$true}
        if(!$snapshot.ok -or $snapshot.state.window.id -ne $win[0].id){throw "MCP activation failed $($snapshot.error.code)"}
        Write-Output "Snapshot activation $($snapshot.state.activation)"
    }
    if ($NoInput) {return}
    $tap=@('key','--window',"$($win[0].id)",'--foreground-only','--key','right')
    $check=@('snapshot','--window',"$($win[0].id)",'--fast','--llm','--verify-text','Verify')
    $brief=Invoke-AcuTool $a acu_batch @{steps=(,$check);summary=$true}
    if (!$brief.ok -or $brief.batch.verified[0] -ne 1 -or $brief.batch.PSObject.Properties['final']) {throw "Summary failed $($brief | ConvertTo-Json -Depth 5)"}
    $check[-1]='MissingLabelQX3'
    $fail=Invoke-AcuTool $a acu_batch @{steps=@(($check+@('--verify-ms','0')),$tap);summary=$true}
    if ($fail.ok -or $fail.batch.phase -ne 'verify' -or $fail.batch.step -ne 1 -or $fail.error.retryable -ne $false) {throw 'Verification guard failed'}
    'Verified compact response and failed-check stop'
    $wid="$($win[0].id)"
    $tree=Invoke-AcuTool $a acu_batch @{steps=(,@('snapshot','--window',$wid,'--no-screenshot'))}
    $editor=$tree.batch.final.state.uia.elements | Where-Object control_type -eq 'Edit' | Select-Object -First 1
    if (!$editor) {throw 'Test editor missing'}
    $click=Invoke-AcuTool $a acu_batch @{steps=(,@('click','--window',$wid,'--element',"$($editor.index)",'--foreground-only'))}
    if (!$click.ok) {throw "Click failed $($click.error.code)"}
    $stamp=Join-Path $session 'last-action'
    $begin=[long](Get-Content -LiteralPath $stamp -Raw)
    $typed=Invoke-AcuTool $a acu_batch @{steps=(,@('type','--window',$wid,'--text','Slidehand','--foreground-only'))}
    $gap=([long](Get-Content -LiteralPath $stamp -Raw)-$begin)*1000/[Diagnostics.Stopwatch]::Frequency
    Start-Sleep -Milliseconds 150
    if (!$typed.ok -or $gap -ge 1000 -or !(Select-String -LiteralPath $log -Quiet -Pattern '^text=Slidehand$')) {throw "Editor fast path failed $gap ms $($typed.error.code)"}
    "Click to typing {0:F1} ms" -f $gap
    Add-Type -Namespace AcuTest -Name Keys -MemberDefinition '[System.Runtime.InteropServices.DllImport("user32.dll")] public static extern short GetAsyncKeyState(int k);'
    if ([AcuTest.Keys]::GetAsyncKeyState(17) -lt 0) {throw 'Ctrl already held'}
    $down=@('key-down','--window',$wid,'--foreground-only','--key','ctrl')
    $delay=$tap+@('--action-gap-ms','5000')
    $req=@{jsonrpc='2.0';id=409;method='tools/call';params=@{name='acu_batch';arguments=@{steps=@($down,$delay)}}}
    $a.StandardInput.WriteLine((ConvertTo-Json -InputObject $req -Depth 10 -Compress))
    $timer.Restart()
    while ([AcuTest.Keys]::GetAsyncKeyState(17) -ge 0) {
        if ($timer.ElapsedMilliseconds -gt 3500) {throw 'Ctrl not pressed'}
        Start-Sleep -Milliseconds 10
    }
    $a.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":409}}')
    $r=(Read-AcuEvent $a).result.content[0].text | ConvertFrom-Json
    if ($r.error.code -ne 'request_cancelled' -or $r.batch.step -ne 2 -or $r.batch.release_failed.Count -or
        (Test-Path "$session/held-key-017") -or [AcuTest.Keys]::GetAsyncKeyState(17) -lt 0) {throw "Held key cleanup failure $($r | ConvertTo-Json)"}
    'Request cancellation released Ctrl'
    $first=Invoke-AcuTool $a acu_batch @{steps=(,$tap)}
    if (!$first.ok) {throw "MCP key failed $($first.error.code)"}
    $stamp=Join-Path $session 'last-action'
    $tick=[long](Get-Content -LiteralPath $stamp -Raw)
    $second=Invoke-AcuTool $a acu_batch @{steps=(,($tap + @('--action-gap-ms','5000')))}
    if (!$second.ok) {throw "MCP delayed key failed $($second.error.code)"}
    $elapsed=([long](Get-Content -LiteralPath $stamp -Raw) - $tick) / [Diagnostics.Stopwatch]::Frequency
    if ($elapsed -lt 5) {throw "MCP input gap too short: $elapsed"}
    "MCP cross-call input gap {0:F3} s" -f $elapsed
    $bad=Invoke-AcuTool $a acu_batch @{steps=(,@('key','--window','0','--key','right'))}
    if ($bad.batch.step -ne 1 -or $bad.error.code -ne 'invalid_window'){throw 'Batch guard failed'}
    $times=foreach ($i in 1..30){
        $sw=[Diagnostics.Stopwatch]::StartNew()
        $v=Invoke-AcuTool $a acu_session @{action='status'}
        if ($v.session.overlay_pid -ne $start.session.overlay_pid){throw 'Session lost'}
        $sw.Elapsed.TotalMilliseconds
    }
    $times=$times|Sort-Object
    "MCP status median {0:F2} ms, P95 {1:F2} ms" -f (($times[14]+$times[15])/2),$times[28]
    $a.StandardInput.Close()
    if (!$a.WaitForExit(6000) -or (Test-Path -LiteralPath $session)){throw 'EOF cleanup failed'}
    if ($Managed -and !$worker.WaitForExit(5000)){throw 'Host still active'}
    'Handshake, session ownership, batch guards and EOF cleanup passed.'
}finally{
    foreach($fixtureProcess in $fixtures){if(!$fixtureProcess.HasExited){$fixtureProcess.Kill();[void]$fixtureProcess.WaitForExit(2000)}}
    foreach($proc in $clients){
        if (!$proc.HasExited){$proc.StandardInput.Close()}
        if (!$proc.WaitForExit(6000)){ $proc.Kill() }
        $proc.Dispose()
    }
    if (Test-Path -LiteralPath $session){& $exe session stop}
    if ($task -and (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)){Unregister-ScheduledTask -TaskName $task -Confirm:$false}
    $env:ACU_HOME=$before
}
