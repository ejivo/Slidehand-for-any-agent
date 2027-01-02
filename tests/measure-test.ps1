#requires -Version 7.4
$ErrorActionPreference='Stop'
$file=[IO.Path]::GetTempFileName()
try {
    $data=@(
        @{batch='a';scene='x';status='done';timing=@{initial_scan_ms=10;decisions_ms=@(60);invocations_ms=@(25);rescans_ms=@();active_ms=100;total_ms=50000;warmup_ms=4000}}
        @{batch='a';scene='x';status='done';timing=@{initial_scan_ms=5;decisions_ms=@(120,60);invocations_ms=@(60,40);rescans_ms=@(5);active_ms=300;total_ms=30000}}
        @{batch='a';scene='x';status='handoff';reason='uncertain';timing=@{decisions_ms=@(1000);active_ms=1001}}
        @{batch='b';scene='z';status='handoff';reason='session_stopped';timing=@{active_ms=$null}}
    )
    $data | ForEach-Object {$_ | ConvertTo-Json -Compress -Depth 5} | Set-Content -LiteralPath $file -Encoding utf8
    $report=& "$PSScriptRoot/../measure.ps1" -Path $file -Batch a | ConvertFrom-Json
    if ($report.attempts -ne 3 -or $report.done -ne 2 -or $report.failures[0].reason -ne 'uncertain' -or
        $report.active_ms -ne 400 -or $report.scenes[0].active.median_ms -ne 200 -or
        $report.decision.median_ms -ne 60 -or $report.decision.p95_ms -ne 120 -or $report.decision.mean_ms -ne 80 -or
        $report.share_pct.decision -ne 60 -or $report.share_pct.scan -ne 5) {throw 'invalid_warm_summary'}
    $report=& "$PSScriptRoot/../measure.ps1" -Path $file -Batch b | ConvertFrom-Json
    if ($report.done -or $report.decision -or $report.share_pct -or $report.active_ms -or
        $report.failures.Count -ne 1) {throw 'failed_run_counted'}
    'measure: ok'
} finally {
    Remove-Item -LiteralPath $file -Force
}
