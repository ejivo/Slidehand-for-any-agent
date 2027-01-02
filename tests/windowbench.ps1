#requires -Version 7.4
using namespace System.Windows.Automation
param(
    [string]$Bench="$PSScriptRoot/../../Slidehand-for-any-agent/tests/WindowBench/bin/Release/net10.0-windows/Slidehand.WindowBench.exe",
    [string]$Video="$HOME/Desktop/badapple.mp4",
    [string]$Main="$PSScriptRoot/../target/fixture/main",
    [ValidateRange(1,500)][int]$Rounds=16,
    [switch]$Probe,
    [switch]$FullReport,
    [switch]$Dense
)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/model-worker.ps1"
. "$PSScriptRoot/dense.ps1"
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
public static class BenchFocus {
    [DllImport("user32.dll")] public static extern System.IntPtr GetForegroundWindow();
}
'@
$base=Split-Path $PSScriptRoot
$cu=(Get-Item -LiteralPath "$Main/cu.exe").FullName
$original=$env:ACU_HOME
$env:ACU_HOME="$base/target/fixture/state"
$app=$agent=$null
$started=$false
$guard={
    if ($app.HasExited -or [BenchFocus]::GetForegroundWindow().ToInt64() -ne $wid) {throw 'focus_changed'}
    if ([IO.File]::Exists("$env:ACU_HOME/esc-paused") -or [IO.File]::Exists("$env:ACU_HOME/rust-session/cancel")) {throw 'user_cancelled'}
    if ([IO.File]::Exists("$env:ACU_HOME/rust-session/stop") -or
        ([IO.File]::ReadAllText("$env:ACU_HOME/rust-session/session.json") | ConvertFrom-Json).session_id -cne $sid) {throw 'session_changed'}
}
function Read-TestScene {
    $scene=Invoke-RestMethod -Uri "http://127.0.0.1:$port/state" -NoProxy -TimeoutSec 3
    if ($app.HasExited -or $scene.pid -ne $app.Id -or $scene.seed -ne 72) {throw 'fixture_changed'}
    $scene
}
function Invoke-Slidehand {
    $reply=& $cu @args | ConvertFrom-Json -AsHashtable
    if (!$reply.ok) {throw ($reply.error.code ?? 'cu_failure')}
    $reply
}
function Test-BenchVisibility($item) {
    if (!$item.visible) {return $false}
    if ($null -ne $item.fullyVisible) {return $item.fullyVisible}
    $r=$item.rect
    $bounds=$ui.Current.BoundingRectangle
    $r[0] -gt $bounds.Left -and $r[1] -gt $bounds.Top -and
        $r[0]+$r[2] -lt $bounds.Right -and $r[1]+$r[3] -lt $bounds.Bottom
}
function Read-Buttons($frame,$scene) {
    $origin=$frame.screenshot
    foreach ($b in $frame.vision.buttons) {
        $x=$origin.origin_x+$b.center[0]
        $y=$origin.origin_y+$b.center[1]
        foreach ($item in $scene.controls) {
            $r=$item.rect
            if ($x -gt $r[0] -and $y -gt $r[1] -and $x -lt $r[0]+$r[2] -and $y -lt $r[1]+$r[3] -and (Test-BenchVisibility $item)) {
                [pscustomobject]@{id=$item.id;point=$b.center;text=$b.text;match=($item.text -ceq $b.text)}
                break
            }
        }
    }
}
function Invoke-BenchRound($number) {
    & $guard
    $scene=Read-TestScene
    if ($scene.round -ne $number) {throw 'wrong_round'}
    $targets=@($scene.controls | Where-Object {$item=$_; (Test-BenchVisibility $item) -and @($scene.controls | Where-Object text -CEQ $item.text).Count -eq 1})
    if (!$targets.Count) {throw 'no_unique_target'}
    $goal=$targets[($number*7+5)%$targets.Count]
    $active=[Diagnostics.Stopwatch]::StartNew()
    $frame=(Invoke-Slidehand snapshot --window $wid --fast).state
    if ($frame.window.pid -ne $app.Id -or !$frame.window.foreground) {throw 'wrong_target'}
    $buttons=@(Read-Buttons $frame $scene)
    $short=@($buttons | Where-Object match | Select-Object -ExpandProperty id -Unique)
    if ($FullReport) {
        $dir="$env:ACU_HOME/rust-session"
        $cached=[IO.File]::ReadAllText("$dir/window-$wid.json") | ConvertFrom-Json -AsHashtable
        $identity=[IO.File]::ReadAllText("$dir/observation-$wid.json") | ConvertFrom-Json -AsHashtable
        if (!$identity.digest -or $cached.digest -ne $identity.digest -or
            $identity.observation_id -cne $frame.observation_id -or !$cached.vision -or $cached.vision.partial) {throw 'frame_mismatch'}
        $frame.vision=$cached.vision
        $buttons=@(Read-Buttons $frame $scene)
    }
    $unique=@($buttons | Where-Object match | Select-Object -ExpandProperty id -Unique)
    $row=[ordered]@{round=$number;target=$goal.text;target_id=$goal.id;buttons=$scene.controls.Count;ocr_correct=$unique.Count
        short_correct=$short.Count;short_target=($goal.id -in $short);full_report=[bool]$FullReport
        scan_ms=$active.ElapsedMilliseconds;status='ocr_missing';decision_ms=$null;invoke_ms=$null;active_ms=$null}
    try {
        if (!($buttons | Where-Object {$_.id -eq $goal.id -and $_.match})) {return}
        if ($FullReport) {
            $all=$buttons
            $buttons=@($all | Where-Object { $label=$_.text; @($all | Where-Object text -ceq $label).Count -eq 1 })
            if ($goal.text -cnotin $buttons.text) {$row.status='ambiguous_label';return}
        }
        $rules=@()
        $controls=[Collections.Generic.List[object]]::new()
        foreach ($b in $buttons) {
            if ($b.text -cnotin $rules.text) {$rules+=@{text=$b.text;expect='已命中'}}
            $controls.Add(@($controls.Count,'Button',$b.text))
        }
        $task=@{goal="点击文字恰好是「$($goal.text)」的按钮。";summary='中英文交替测试，仅按完整文字选择。';allowed=$rules;done_when='已命中';max_steps=1}
        $request=@{op='begin';task=$task;scan=@{ok=$true;observation_id=$frame.observation_id;controls=$controls}}
        $choice=Request-TestModel $agent $request $guard
        $row.decision_ms=$choice.decision_ms
        $row.prompt_ms=$choice.prompt_ms
        $row.generation_ms=$choice.generation_ms
        $row.choices=$rules.Count
        $row.tokens=$choice.completion_tokens
        $row.selected=$choice.request.text
        if ($choice.status -ne 'dispatch') {$row.status=$choice.reason;return}
        $cmd=$choice.request
        $b=$buttons[$cmd.index]
        if ($cmd.text -cne $goal.text -or $b.id -ne $goal.id -or !$b.match -or $cmd.observation_id -cne $frame.observation_id) {
            $row.status='wrong_choice_blocked'
            $null=Request-TestModel $agent @{op='cancel'} $guard
            return
        }
        $live=Read-TestScene
        if ($live.round -ne $number -or $live.hits -ne $scene.hits -or
            (($live.controls | Where-Object id -eq $goal.id).rect -join ',') -cne ($goal.rect -join ',')) {throw 'scene_changed'}
        & $guard
        $action=[Diagnostics.Stopwatch]::StartNew()
        $send=& "$Main/cu.ps1" click --window $wid --x $b.point[0] --y $b.point[1] --observation-id $frame.observation_id --no-refresh | ConvertFrom-Json -AsHashtable
        $after=Read-TestScene
        $row.invoke_ms=$action.ElapsedMilliseconds
        $row.hits_delta=$after.hits-$scene.hits
        $row.method=$send.method
        if (!$send.ok) {throw ($send.error.code ?? 'click_failed')}
        $label=$status.Current.Name
        if ($after.hits -ne $scene.hits+1 -or $after.round -ne $number -or $label -notmatch '#(\d+)\s+' -or
            [int]$Matches[1] -ne $goal.id -or !$label.Contains($goal.text)) {throw "unverified_hit $label"}
        $ack=Request-TestModel $agent @{op='result';receipt=@{ok=$true;verified=$true;label='已命中'}} $guard
        if ($ack.status -ne 'done') {throw 'completion_rejected'}
        $row.status='verified'
    } catch {
        $row.status=$_.Exception.Message
        throw
    } finally {
        $row.active_ms=$active.ElapsedMilliseconds
        $json=$row | ConvertTo-Json -Compress
        $json | Add-Content -Encoding utf8 -LiteralPath $log
        $json
    }
}
try {
    $videoFile=(Get-Item -LiteralPath $Video).FullName
    $app=Start-Process -FilePath (Get-Item -LiteralPath $Bench).FullName -ArgumentList @('--visual-test',"`"$videoFile`"") -PassThru
    for($attempt=0;$attempt -lt 65;$attempt++) {
        $app.Refresh()
        if ($app.HasExited) {throw 'bench_exited'}
        $wid=$app.MainWindowHandle.ToInt64()
        if ($wid) {
            $ui=[AutomationElement]::FromHandle([IntPtr]$wid)
            $access=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,'Access'))
            if ($access -and $access.Current.Name -match 'API (\d+)') {$port=[int]$Matches[1];break}
        }
        Start-Sleep -Milliseconds 150
    }
    if (!$port) {throw 'bench_unavailable'}
    $state=Read-TestScene
    $null=Invoke-Slidehand session start
    $started=$true
    Start-Sleep -Milliseconds 1100
    $snapshot=Invoke-Slidehand snapshot --window $wid --activate --fast
    $status=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,'Status'))
    if($Probe) {
        [ordered]@{control=$state.controls[0];bounds=$ui.Current.BoundingRectangle.ToString();status=$status.Current.Name;snapshot=$snapshot.state} | ConvertTo-Json -Depth 10 -Compress
        return
    }
    $sid=([IO.File]::ReadAllText("$env:ACU_HOME/rust-session/session.json") | ConvertFrom-Json).session_id
    if (!$sid -or $status.Current.Name -notlike '*视频已加载*') {throw 'fixture_not_ready'}
    $next=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::NameProperty,'下一轮'))
    $advance=$next.GetCurrentPattern([InvokePattern]::Pattern)
    $agent=Start-TestModel $base
    $hello=Request-TestModel $agent $null $guard
    if ($hello.status -ne 'ready') {throw $hello.error}
    $log="$base/target/windowbench-$($app.Id).jsonl"
    if ($Dense) {
        & $guard
        $level=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,'Level'))
        $level.GetCurrentPattern([RangeValuePattern]::Pattern).SetValue(7)
        $initialHits=(Read-TestScene).hits
        $child=Get-CimInstance Win32_Process -Filter "ParentProcessId=$($agent.Id) AND Name='llama-server.exe'"
        $backend=Get-Process -Id $child.ProcessId
        $log="$base/target/dense-$($app.Id).jsonl"
    }
    Write-Host "WindowBench $log"
    for ($n=1;$n -le $Rounds;$n++) {
        if ($n -gt 1) {
            & $guard
            $advance.Invoke()
            Start-Sleep -Milliseconds 120
        }
        if ($Dense) { Invoke-DenseRound $n } else { Invoke-BenchRound $n }
    }
} finally {
    if ($started) { $null=& $cu session stop }
    Stop-TestModel $agent
    if ($app -and !$app.HasExited) {
        $null=$app.CloseMainWindow()
        $null=$app.WaitForExit(3000)
    }
    $env:ACU_HOME=$original
}
