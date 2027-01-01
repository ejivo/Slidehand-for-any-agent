param([Parameter(Mandatory)][string]$Csv)
$ErrorActionPreference='Stop'
$rows=Import-Csv -LiteralPath $Csv
$stats=@{}
foreach($mode in 'stable','lab'){
    $runs=@($rows | Where-Object mode -eq $mode)
    if (!$runs.Count) {throw "Missing $mode"}
    $ms=@($runs | ForEach-Object {[double]$_.ms} | Sort-Object)
    $stats[$mode]=[pscustomobject]@{
        mode=$mode
        trials=$runs.Count
        success=@($runs|Where-Object success -eq 'True').Count
        wrong=($runs|Measure-Object wrong -Sum).Sum
        turns=($runs|Measure-Object turns -Sum).Sum
        inputTokens=($runs|Measure-Object inputTokens -Sum).Sum
        treeRoundTokens=($runs|Measure-Object treeRoundTokens -Sum).Sum
        medianMs=($ms[[math]::Floor(($ms.Count-1)/2)]+$ms[[math]::Floor($ms.Count/2)])/2
        p95Ms=$ms[[math]::Ceiling($ms.Count*0.95)-1]
    }
    $stats[$mode]
}
$a=$stats.stable
$b=$stats.lab
if (($rows.Where({$_.mode -eq 'stable'}).id -join ',') -ne ($rows.Where({$_.mode -eq 'lab'}).id -join ',')){throw 'Unpaired tasks'}
if ($b.trials -lt 20) {Write-Warning 'Smoke test only';return}
if ($a.turns -le 0 -or $a.treeRoundTokens -le 0 -or $b.turns -gt $a.turns*0.5 -or
    $b.treeRoundTokens -gt $a.treeRoundTokens*0.3 -or $b.wrong -gt $a.wrong -or
    $b.success -lt $b.trials*0.95){throw 'Task benchmark missed a target'}
'Task thresholds passed. Run uia-lab.ps1 separately for cache latency.'
