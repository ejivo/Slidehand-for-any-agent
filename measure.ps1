#requires -Version 7.4
param([string]$Path="$PSScriptRoot/target/measurements.jsonl",[string]$Batch)
$ErrorActionPreference='Stop'

function Get-IntervalStats([double[]]$Samples) {
    if (!$Samples.Count) {return $null}
    [Array]::Sort($Samples)
    $n=$Samples.Length
    $median=($Samples[[int][math]::Floor(($n-1)/2)]+$Samples[[int][math]::Floor($n/2)])/2
    [ordered]@{
        n=$n
        mean_ms=[math]::Round(($Samples | Measure-Object -Average).Average,2)
        median_ms=$median
        p95_ms=$Samples[[int][math]::Ceiling(0.95*$n)-1]
    }
}
function Get-Sum($Values) { [double]($Values | Measure-Object -Sum).Sum }

$rows=@(Get-Content -LiteralPath $Path -Encoding utf8 | Where-Object { $_.Trim() } |
    ForEach-Object { ConvertFrom-Json -InputObject $_ -AsHashtable } |
    Where-Object { !$Batch -or $_.batch -ceq $Batch })
if (!$rows.Count) {throw 'no_measurements'}
$completed=@($rows | Where-Object { $_.status -ceq 'done' -and $null -ne $_.timing.active_ms })
$failures=@($rows | Where-Object { $_.status -cne 'done' -or $null -eq $_.timing.active_ms } |
    ForEach-Object { [ordered]@{scene=$_.scene;reason=$_.reason;active_ms=$_.timing.active_ms} })
$scenes=@(foreach ($group in ($completed | Group-Object scene)) {
    $active=@($group.Group | ForEach-Object { $_.timing.active_ms })
    [ordered]@{scene=$group.Name;active=Get-IntervalStats $active}
})
$decisions=@($completed | ForEach-Object { $_.timing.decisions_ms })
$prompts=@($completed | ForEach-Object { $_.timing.prompt_ms } | Where-Object { $null -ne $_ })
$generations=@($completed | ForEach-Object { $_.timing.generation_ms } | Where-Object { $null -ne $_ })
$invocations=@($completed | ForEach-Object { $_.timing.invocations_ms })
$images=@($completed | ForEach-Object { $_.timing.images_ms } | Where-Object { $null -ne $_ })
$capture=Get-Sum $images
$scan=Get-Sum @($completed | ForEach-Object { $_.timing.initial_scan_ms; $_.timing.rescans_ms })
$duration=Get-Sum @($completed | ForEach-Object { $_.timing.active_ms })
$decision=Get-Sum $decisions
$action=Get-Sum $invocations
$percent=if ($duration -gt 0) {
    [ordered]@{decision=[math]::Round(100*$decision/$duration,2)
        invoke_verify=[math]::Round(100*$action/$duration,2)
        scan=[math]::Round(100*$scan/$duration,2)
        image=[math]::Round(100*$capture/$duration,2)
        other=[math]::Round(100*($duration-$decision-$action-$scan-$capture)/$duration,2)}
}
[ordered]@{
    batch=$Batch;attempts=$rows.Count;done=$completed.Count;failures=$failures
    scenes=$scenes;decision=Get-IntervalStats $decisions;invoke_verify=Get-IntervalStats $invocations
    prompt=Get-IntervalStats $prompts;generation=Get-IntervalStats $generations;capture=Get-IntervalStats $images
    active_ms=$duration;share_pct=$percent
} | ConvertTo-Json -Depth 6
