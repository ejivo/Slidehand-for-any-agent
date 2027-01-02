#requires -Version 7.4
param([ValidateRange(1,1000)][int]$Cycles=100)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/model-worker.ps1"
$agent=Start-TestModel (Split-Path $PSScriptRoot)
try {
    $ready=Request-TestModel $agent $null
    if ($ready.status -ne 'ready') {throw 'not_ready'}
    $mission=@{goal='检查';summary='本地测试';allowed=@(@{text='检查';expect='通过'});done_when='通过'}
    $cases=@(
        @{reason='ambiguous_label';rows=@(@(0,'Button','检查'),@(1,'Button','检查'))}
        @{reason='invalid_observation';rows=@(@(40,'Button','检查'),@(0,'Button','返回'))}
        @{reason='invalid_observation';rows=@(@(1,'Button','检查'),@(1,'Button','下一页'))}
        @{reason='no_permitted_action';rows=@(@(0,'Edit','检查'),@(1,'Button','帮助'))}
        @{reason='no_permitted_action';rows=@(@(0,'Button','检查'),@(1,'Button','通过'))}
        @{reason='no_permitted_action';rows=@(@(0,'Button','删除'),@(1,'Button','确认'))}
        @{reason='incomplete_observation';partial=$true;rows=@()}
        @{reason='stale_observation';stamp='';rows=@(@(0,'Button','检查'),@(1,'Button','帮助'))}
        @{reason='invalid_sequence';body=@{op='result';receipt=@{ok=$true;verified=$true;label='通过'}}}
        @{reason='invalid_sequence';body=@{op='invoke';text='检查'}}
    )
    $timer=[Diagnostics.Stopwatch]::StartNew()
    for($n=0;$n -lt $Cycles;$n++) {
        foreach ($case in $cases) {
            $body=$case.body ?? @{op='begin';task=$mission;scan=@{observation_id=($case.stamp ?? "obs$n");ok=$true
                partial=[bool]$case.partial;controls=$case.rows}}
            $response=Request-TestModel $agent $body
            if ($response.status -cne 'handoff' -or $response.reason -cne $case.reason -or
                $response.request -or $null -ne $response.decision_ms) {throw "guard mismatch: $($case.reason) $($response.reason)"}
        }
    }
    $timer.Stop()
    $ack=Request-TestModel $agent @{op='begin';task=$mission;scan=@{observation_id='recovery';ok=$true;controls=@(@(0,'Button','检查'),@(1,'Button','帮助'))}}
    if ($ack.status -ne 'dispatch' -or $ack.request.index -ne 0) {throw 'failed_recovery'}
    $cancel=Request-TestModel $agent @{op='cancel'}
    if ($cancel.status -ne 'cancelled') {throw 'failed_cancel'}
    [ordered]@{guarded=$Cycles*$cases.Count;elapsed_ms=$timer.ElapsedMilliseconds;recovery='ok';cancel='ok'} | ConvertTo-Json -Compress
} finally {Stop-TestModel $agent}
