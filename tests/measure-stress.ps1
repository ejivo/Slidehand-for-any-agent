#requires -Version 7.4
param([Parameter(Mandatory)][string]$Path,[ValidateRange(1,10000)][int]$First=10000)
$ErrorActionPreference='Stop'
$rows=@(Get-Content -LiteralPath $Path -Encoding utf8 | Select-Object -First $First | ForEach-Object {$_ | ConvertFrom-Json -AsHashtable})
if (!$rows.Count) {throw 'empty_test_log'}
function Get-Stats([double[]]$values) {
    if (!$values.Length) {return $null}
    [Array]::Sort($values)
    $n=$values.Length
    [ordered]@{n=$n;mean=[math]::Round(($values | Measure-Object -Average).Average,1)
        p50=($values[[math]::Floor(($n-1)/2)]+$values[[math]::Floor($n/2)])/2
        p95=$values[[math]::Ceiling($n*0.95)-1];p99=$values[[math]::Ceiling($n*0.99)-1];max=$values[-1]}
}
$counts=[ordered]@{}
foreach ($r in $rows) {$counts[$r.status]=1+$counts[$r.status]}
$ok=@($rows | Where-Object status -eq verified)
$decided=@($rows | Where-Object {$null -ne $_.decision_ms})
$report=[ordered]@{attempts=$rows.Count;outcomes=$counts;decisions_ms=Get-Stats $decided.decision_ms
    verified_active_ms=Get-Stats $ok.active_ms}
if ($rows[0].mode -eq 'labels_only') {
    $report.mode='labels_only'
    $report.short_ms=Get-Stats @($decided | Where-Object {!$_.long} | ForEach-Object decision_ms)
    $report.long_ms=Get-Stats @($decided | Where-Object long | ForEach-Object decision_ms)
    $report.model_mib=[ordered]@{first=$rows[0].model_mb;last=$rows[-1].model_mb;peak=($rows.model_mb | Measure-Object -Maximum).Maximum}
    $report.errors=@($rows | Where-Object status -ne verified | Select-Object round,expected,selected,status)
} else {
    $report.mode='window'
    $report.buttons=($rows.buttons | Measure-Object -Sum).Sum
    $report.ocr_correct=($rows.ocr_correct | Measure-Object -Sum).Sum
    $report.hits=($rows.hits_delta | Measure-Object -Sum).Sum
    $report.scan_ms=Get-Stats $rows.scan_ms
    $report.invoke_ms=Get-Stats $ok.invoke_ms
    if ($rows[0].full_report) {
        $report.same_frame_short_correct=($rows.short_correct | Measure-Object -Sum).Sum
        $report.short_target_count=@($rows | Where-Object short_target).Count
    }
}
$report | ConvertTo-Json -Depth 6
