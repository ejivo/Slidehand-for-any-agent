#requires -Version 7.4
param([Parameter(Mandatory)][string]$Task,[Parameter(Mandatory)][string]$Main,
      [Parameter(Mandatory)][long]$Window)
$ErrorActionPreference='Stop'
$total=[Diagnostics.Stopwatch]::StartNew()
$active=$null
$timing=[ordered]@{active_ms=$null;initial_scan_ms=$null;decisions_ms=@();tokens=@();prompt_ms=@();generation_ms=@();invocations_ms=@();rescans_ms=@()}
$result=$null
$completed=0
$mainRoot=(Get-Item -LiteralPath $Main).FullName
$state=if($env:ACU_HOME){$env:ACU_HOME}else{Join-Path $mainRoot '.acu-state'}
$sessionDir=Join-Path $state 'rust-session'
$mission=Get-Content -Raw -Encoding utf8 -LiteralPath $Task | ConvertFrom-Json -AsHashtable
$ai=Join-Path $PSScriptRoot 'slidehand-ai.exe'
if (!(Test-Path -LiteralPath $ai)) {$ai=Join-Path $PSScriptRoot 'bin/Release/net10.0-windows/slidehand-ai.exe'}
$sessionId=$null
function Assert-CurrentSession {
    if ([IO.File]::Exists("$state/esc-paused") -or [IO.File]::Exists("$sessionDir/cancel")) {throw 'user_cancelled'}
    if ([IO.File]::Exists("$sessionDir/stop")) {throw 'session_stopped'}
    $s=[IO.File]::ReadAllText("$sessionDir/session.json") | ConvertFrom-Json
    if (!$s.session_id -or $s.permission -ne 'standard' -or $s.mcp_owner) {throw 'standard_cli_required'}
    if ($script:sessionId -and $s.session_id -cne $script:sessionId) {throw 'session_changed'}
    $script:sessionId=$s.session_id
}
function Open-LocalWorker([string]$exe,[string[]]$arguments) {
    $info=[Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$info.RedirectStandardOutput=$true
    $info.StandardInputEncoding=$info.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
    $info.WorkingDirectory=$PSScriptRoot
    foreach ($arg in $arguments) {$info.ArgumentList.Add($arg)}
    [Diagnostics.Process]::Start($info)
}
function Send-LocalRequest($worker,$body,[long]$timeout) {
    Assert-CurrentSession
    if ($body) {$worker.StandardInput.WriteLine(($body | ConvertTo-Json -Depth 12 -Compress))}
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $reply=$worker.StandardOutput.ReadLineAsync()
    while (!$reply.Wait(35)) {
        Assert-CurrentSession
        if ($watch.ElapsedMilliseconds -gt $timeout) {throw 'worker_timeout'}
    }
    if (!$reply.Result) {throw 'worker_disconnected'}
    Assert-CurrentSession
    $reply.Result | ConvertFrom-Json -AsHashtable
}
$lab=$null
$agent=$null
$sent=$false
try {
    Assert-CurrentSession
    $stage=[Diagnostics.Stopwatch]::StartNew()
    $lab=Open-LocalWorker 'pwsh' @('-NoProfile','-File',"$mainRoot/cu.ps1",'lab','--window',"$Window")
    $scan=Send-LocalRequest $lab @{op='scan'} 8000
    $timing.lab_start_scan_ms=$stage.ElapsedMilliseconds
    if (!$scan.ok) {throw $scan.error}
    $stage.Restart()
    $agent=Open-LocalWorker $ai @('serve')
    $hello=Send-LocalRequest $agent $null 185000
    $timing.model_start_ms=$stage.ElapsedMilliseconds
    $timing.ready_ms=$hello.ready_ms
    $timing.warmup_ms=$hello.warmup_ms
    if ($hello.status -ne 'ready') {throw ($hello.error ?? 'model_unavailable')}
    if ($hello.protocol -ne 1 -or $null -eq $hello.warmup_ms) {throw 'incompatible_model_worker'}
    $active=[Diagnostics.Stopwatch]::StartNew()
    $scan=Send-LocalRequest $lab @{op='scan'} 8000
    $timing.initial_scan_ms=$active.ElapsedMilliseconds
    if (!$scan.ok) {throw $scan.error}
    $request=@{op='begin';task=$mission;scan=$scan}
    for ($i=0; $i -le 24; $i++) {
        $choice=Send-LocalRequest $agent $request 90000
        if ($null -ne $choice.decision_ms) {
            $timing.decisions_ms+=$choice.decision_ms
            $timing.tokens+=$choice.completion_tokens
            $timing.prompt_ms+=$choice.prompt_ms
            $timing.generation_ms+=$choice.generation_ms
        }
        if ($choice.status -ne 'dispatch') {
            $result=$choice
            break
        }
        $cmd=$choice.request
        $rule=@($mission.allowed | Where-Object { $_.text -ceq $cmd.text -and $_.expect -ceq $cmd.expect -and $_.expect_title -ceq $cmd.expect_title })
        if ($cmd.op -cne 'invoke' -or $cmd.input -cne 'uia' -or $cmd.observation_id -cne $scan.observation_id -or
            $rule.Count -ne 1 -or $cmd.index -lt 0 -or $cmd.index -ge $scan.controls.Count -or
            $scan.controls[$cmd.index][2] -cne $cmd.text) {throw 'unapproved_dispatch'}
        $sent=$true
        $stage.Restart()
        try { $receipt=Send-LocalRequest $lab $cmd 12000 }
        finally { $timing.invocations_ms+=$stage.ElapsedMilliseconds }
        $sent=$false
        if ($receipt.ok -and $receipt.verified -and $receipt.label -ceq $cmd.expect) {$completed++}
        $request=@{op='result';receipt=$receipt}
        if ($receipt.ok -and $receipt.verified -and $receipt.label -ceq $cmd.expect -and $receipt.label -cne $mission.done_when) {
            $stage.Restart()
            try { $scan=Send-LocalRequest $lab @{op='scan'} 8000 }
            finally { $timing.rescans_ms+=$stage.ElapsedMilliseconds }
            $request.scan=$scan
        }
    }
    if (!$result) {throw 'step_limit'}
} catch {
    $reason=if ($sent -and $_.Exception.Message -ne 'user_cancelled') {'outcome_unknown'} else {$_.Exception.Message}
    $result=@{status='handoff';reason=$reason;completed=$completed}
} finally {
    if ($active) {$timing.active_ms=$active.ElapsedMilliseconds}
    foreach($worker in @($lab,$agent)) {
        if ($null -ne $worker) {
            $worker.StandardInput.Close()
            if (!$worker.WaitForExit(1500)) {$worker.Kill($true)}
            $worker.Dispose()
        }
    }
}
$timing.total_ms=$total.ElapsedMilliseconds
$result['timing']=$timing
$result | ConvertTo-Json -Compress -Depth 5
