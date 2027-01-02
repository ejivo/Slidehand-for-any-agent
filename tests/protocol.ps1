#requires -Version 7.4
param([ValidateRange(1,50)][int]$Rounds=3)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$psi=[Diagnostics.ProcessStartInfo]::new("$root/bin/Release/net10.0-windows/slidehand-ai.exe")
$psi.WorkingDirectory=$root
$psi.UseShellExecute=$false
$psi.CreateNoWindow=$true
$psi.RedirectStandardInput=$psi.RedirectStandardOutput=$true
$psi.StandardInputEncoding=$psi.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
$psi.ArgumentList.Add('serve')
$agent=[Diagnostics.Process]::Start($psi)
function Read-Answer([string]$Status) {
    $line=$agent.StandardOutput.ReadLineAsync()
    if (!$line.Wait(185000) -or !$line.Result) {throw 'missing_response'}
    $answer=$line.Result | ConvertFrom-Json -AsHashtable
    if ($answer.status -cne $Status) {throw "expected $Status, got $($line.Result)"}
    $answer
}
function Send-Request($body,[string]$Status) {
    $agent.StandardInput.WriteLine(($body | ConvertTo-Json -Depth 10 -Compress))
    Read-Answer $Status
}
$first=@{op='begin';task=Get-Content -Raw "$root/examples/choice.json" | ConvertFrom-Json -AsHashtable
    scan=@{ok=$true;observation_id='a';controls=@(@(0,'Button','Run test'),@(1,'Hyperlink','Check link'))}}
$second=@{op='result';receipt=@{ok=$true;verified=$true;label='Complete'}
    scan=@{ok=$true;observation_id='b';controls=@(@(0,'Button','Complete'),@(1,'Hyperlink','Check link'))}}
$last=@{op='result';receipt=@{ok=$true;verified=$true;label='Visited'}}
try {
    $hello=Read-Answer ready
    if ($null -eq $hello.warmup_ms -or $hello.decision_ms) {throw 'missing_warmup'}
    $null=Send-Request $last handoff
    $null=Send-Request $first dispatch
    $null=Send-Request @{op='cancel'} cancelled
    $null=Send-Request $second handoff
    $null=Send-Request $first dispatch
    $rejected=Send-Request $last handoff
    if ($rejected.reason -cne 'outcome_unknown' -or $null -ne $rejected.decision_ms) {throw 'wrong_receipt_accepted'}
    $times=@()
    for ($i=0; $i -lt $Rounds; $i++) {
        $one=Send-Request $first dispatch
        $two=Send-Request $second dispatch
        $done=Send-Request $last done
        if ($one.request.index -ne 0 -or $two.request.index -ne 1 -or $done.completed -ne 2 -or
            $one.decision_ms -le 0 -or $two.decision_ms -le 0 -or $null -ne $done.decision_ms) {throw 'invalid_sequence_or_timing'}
        $times+=@($one.decision_ms,$two.decision_ms)
    }
    $agent.StandardInput.Close()
    if (!$agent.WaitForExit(5000) -or $agent.ExitCode -ne 0) {throw 'disconnect_failed'}
    [ordered]@{ok=$true;rounds=$Rounds;decisions_ms=$times} | ConvertTo-Json -Compress
} finally {
    if (!$agent.HasExited) {$agent.Kill($true)}
    $agent.Dispose()
}
