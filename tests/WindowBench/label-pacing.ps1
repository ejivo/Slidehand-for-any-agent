#requires -Version 7.4
using namespace System.Windows.Automation
param([ValidateRange(1,10)][int]$Pairs=4)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
$root=(Resolve-Path -LiteralPath "$PSScriptRoot/../..").Path
$target=(Resolve-Path -LiteralPath "$root/native/target").Path
$work=Join-Path $target "qa-label-$([guid]::NewGuid().ToString('N'))"
$bench="$PSScriptRoot/bin/Release/net10.0-windows/Slidehand.WindowBench.exe"
$previous=$env:ACU_HOME
$cu="$work/cu.exe"
$started=$false
$app=$null
function Invoke-LabelStep {
    $reply=& $cu @args | ConvertFrom-Json
    if (!$reply.ok) {throw ($reply.error.code ?? 'command_failed')}
    $reply
}
function Get-TestRound {
    $state=Invoke-RestMethod -Uri $uri -NoProxy -MaximumRedirection 0 -TimeoutSec 2
    if ($app.HasExited -or $state.pid -ne $app.Id -or $state.seed -ne 72) {throw 'fixture_changed'}
    $state.round
}
try {
    [void][IO.Directory]::CreateDirectory("$work/bin")
    Copy-Item -LiteralPath "$target/release/cu.exe" -Destination $work
    Copy-Item -LiteralPath "$root/bin/cu-overlay.exe" -Destination "$work/bin"
    $env:ACU_HOME="$work/state"
    $app=Start-Process -FilePath $bench -ArgumentList @('--color-stress','--seed','72','--counts','4','--pattern','congruent') -PassThru
    for ($i=0;$i -lt 60;$i++) {
        Start-Sleep -Milliseconds 100
        $app.Refresh()
        if ($app.HasExited) {throw 'fixture_exited'}
        $window=$app.MainWindowHandle.ToInt64()
        if (!$window) {continue}
        $ui=[AutomationElement]::FromHandle($app.MainWindowHandle)
        $info=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,'Access'))
        if ($info -and $info.Current.ProcessId -eq $app.Id -and $info.Current.Name -match 'API (\d+)') {
            $uri="http://127.0.0.1:$($Matches[1])/state"
            break
        }
    }
    if (!$uri) {throw 'fixture_unavailable'}
    $null=Invoke-LabelStep session start --agent-managed
    $started=$true
    Start-Sleep -Milliseconds 650
    $snap=Invoke-LabelStep snapshot --window $window --activate --fast
    if ($snap.state.window.pid -ne $app.Id) {throw 'wrong_window'}
    $label='下一轮'
    $initial=Get-TestRound
    $null=Invoke-LabelStep click-label --window $window --text $label --wait-ms 0 --dry-run
    $null=Invoke-LabelStep click-label --window $window --text $label --wait-ms 0
    $expected=$initial+1
    if ((Get-TestRound) -ne $expected) {throw 'warmup_failed'}
    for ($n=1;$n -le $Pairs;$n++) {
        foreach ($explicit in $false,$true) {
            $options=@()
            if ($explicit) {$options=@('--action-gap-ms','1000')}
            $timer=[Diagnostics.Stopwatch]::StartNew()
            $null=Invoke-LabelStep expect-text --window $window --text $label --wait-ms 350
            $expect=$timer.ElapsedMilliseconds
            $hit=Invoke-LabelStep click-label --window $window --text $label --wait-ms 350 @options
            $timer.Stop()
            $expected++
            if (!$hit.clicked -or (Get-TestRound) -ne $expected) {throw 'missed_or_duplicate_action'}
            if ($hit.early_ready -isnot [bool] -or $hit.early_ready -eq $explicit) {throw 'unexpected_pacing'}
            [ordered]@{pair=$n;round=$expected;early_ready=$hit.early_ready;expect_ms=$expect
                elapsed_ms=$timer.ElapsedMilliseconds} | ConvertTo-Json -Compress
        }
    }
} finally {
    try {if ($started) {$null=Invoke-LabelStep session stop}}
    finally {
        $env:ACU_HOME=$previous
        if ($app) {
            if (!$app.HasExited) {
                $null=$app.CloseMainWindow()
                $null=$app.WaitForExit(3000)
            }
            $app.Dispose()
        }
        if (Test-Path -LiteralPath $work) {
            $dir=Get-Item -LiteralPath $work
            if ($dir.FullName -eq $work -and $dir.Parent.FullName -eq $target -and
                $dir.Name -cmatch '^qa-label-[0-9a-f]{32}$' -and !$dir.LinkType) {
                Remove-Item -LiteralPath $dir.FullName -Recurse -Force
            }
        }
    }
}
