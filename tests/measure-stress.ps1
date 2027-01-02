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
function Measure-ColorGroup([object[]]$entries) {
    $valid=@($entries | Where-Object outcome -ne 'error')
    $one=@($valid | Where-Object {$_.expected_ids.Count -eq 1})
    $other=@($valid | Where-Object {$_.expected_ids.Count -ne 1})
    $clicked=@($valid | Where-Object {$null -ne $_.selected_id})
    $confirmed=if (!@($clicked | Where-Object {!$_.Contains('hits_delta') -or !$_.Contains('extra_clicks')}).Count) {
        @($clicked | Where-Object {
            $_.selected_id -eq $_.proposed_id -and $_.method -ceq 'desktop-input' -and
            $_.hits_delta -eq 1 -and $_.extra_clicks -eq 0
        }).Count
    }
    $wordChecks=@($valid | Where-Object {$_.Contains('word_lure')})
    $scores=[ordered]@{}
    foreach ($r in $entries) {$scores[$r.outcome]=1+$scores[$r.outcome]}
    $positions=[ordered]@{}
    $targets=[ordered]@{}
    foreach ($r in $valid) {
        if ($null -ne $r.expected_slot) {
            $keySlot=[string]$r.expected_slot
            $targets[$keySlot]=1+$targets[$keySlot]
        }
        if ($null -eq $r.proposed_slot) {continue}
        $slot=[string]$r.proposed_slot
        $positions[$slot]=1+$positions[$slot]
    }
    [ordered]@{
        attempts=$entries.Count
        scored=$valid.Count
        outcomes=$scores
        unique_targets=$one.Count
        proposed_correct=@($one | Where-Object {$_.proposed_id -eq $_.expected_ids[0]}).Count
        no_unique_target=$other.Count
        declined_without_unique=@($other | Where-Object {$null -eq $_.proposed_id}).Count
        proposed_clicks=@($valid | Where-Object {$null -ne $_.proposed_id}).Count
        blocked_proposals=@($valid | Where-Object {$null -ne $_.proposed_id -and $null -eq $_.selected_id}).Count
        actual_clicks=$clicked.Count
        confirmed_pointer_events=$confirmed
        actual_wrong_or_unsafe=@($valid | Where-Object {$_.outcome -in 'wrong','unsafe'}).Count
        word_lure_samples=$wordChecks.Count
        word_lure_hits=@($wordChecks | Where-Object word_lure).Count
        proposed_positions=$positions
        target_positions=$targets
        video_positions=@($valid | Where-Object video_playing | ForEach-Object video_ms | Sort-Object -Unique).Count
        active_ms=Get-Stats @($valid | ForEach-Object active_ms)
        clicked_active_ms=Get-Stats @($clicked | ForEach-Object active_ms)
        decision_ms=Get-Stats @($valid | Where-Object {$null -ne $_.decision_ms} | ForEach-Object decision_ms)
        pixel_ms=Get-Stats @($valid | Where-Object {$null -ne $_.pixel_ms} | ForEach-Object pixel_ms)
        scan_ms=Get-Stats @($valid | ForEach-Object scan_ms)
        invoke_ms=Get-Stats @($valid | Where-Object {$null -ne $_.invoke_ms} | ForEach-Object invoke_ms)
    }
}
if ($rows[0].Contains('outcome') -and $rows[0].Contains('expected_ids')) {
    $groups=[ordered]@{}
    foreach ($key in 'route','pattern','buttons') {
        $groups[$key]=[ordered]@{}
        foreach ($group in $rows | Group-Object -Property {if ($key -eq 'route') {$_.route ?? $_.tier} else {$_[$key]}}) {
            $groups[$key][$group.Name]=Measure-ColorGroup $group.Group
        }
    }
    [ordered]@{
        mode='windowbench_color'
        seed=$rows[0].seed
        click_proposal=[bool]$rows[0].click_proposal
        grid_hint=[bool]$rows[0].grid_hint
        jitter=[bool]$rows[0].jitter
        overall=Measure-ColorGroup $rows
        groups=$groups
        errors=@($rows | Where-Object outcome -eq error | Select-Object round,reason,method,active_ms)
    } | ConvertTo-Json -Depth 8
    return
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
