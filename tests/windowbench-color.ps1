#requires -Version 7.4
using namespace System.Windows.Automation
using namespace System.Management.Automation.Language
param(
    [ValidateRange(1,500)][int]$Rounds=16,
    [ValidateRange(0,2147483647)][int]$Seed=72,
    [ValidatePattern('^(?:[2-9]|1[0-6])(?:,(?:[2-9]|1[0-6]))*$')][string]$Counts='4,8,12,16',
    [ValidateSet('mixed','congruent','conflict','absent','ambiguous')][string]$Pattern='mixed',
    [ValidateSet('vision','pixels','auto','focus')][string]$Route='vision',
    [switch]$GridHint,
    [switch]$ClickProposal,
    [switch]$Jitter,
    [switch]$ProbeChanges,
    [switch]$ProbeReuse,
    [ValidateRange(0,5000)][int]$HoldMs=0,
    [string]$Video,
    [string]$Bench="$PSScriptRoot/../../Slidehand-for-any-agent/tests/WindowBench/bin/Release/net10.0-windows/Slidehand.WindowBench.exe",
    [string]$Main="$PSScriptRoot/../target/fixture/main"
)
$ErrorActionPreference='Stop'
$Route=$Route.ToLowerInvariant()
$Pattern=$Pattern.ToLowerInvariant()
if ($GridHint -and $Route -ne 'vision') {throw 'grid_hint_requires_vision'}
if ($GridHint -and $Jitter) {throw 'grid_hint_requires_aligned_rows'}
if ($ClickProposal -and $Route -ne 'vision') {throw 'proposal_requires_vision'}
if ($ProbeReuse -and $Route -notin 'auto','pixels') {throw 'reuse_requires_pixel_route'}
if ($ClickProposal -and !$PSBoundParameters.ContainsKey('HoldMs')) {$HoldMs=1000}
. "$PSScriptRoot/model-worker.ps1"
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Drawing
$base=Split-Path $PSScriptRoot
# Import only the bridge helpers. Running the complete script would start a second controller.
$parseErrors=$null
$ast=[Parser]::ParseFile((Resolve-Path "$base/run-lab.ps1").Path,[ref]$null,[ref]$parseErrors)
if ($parseErrors) {throw $parseErrors[0]}
$helpers=@('Protect-ForegroundWindow','Assert-CurrentSession','Open-LocalWorker','Send-LocalRequest',
    'Read-WindowSnapshot','Get-BoundFrame','Convert-WindowFrame','Convert-ControlRegions')
foreach ($fn in $ast.FindAll({param($node) $node -is [FunctionDefinitionAst]},$false)) {
    if ($fn.Name -in $helpers) { . ([scriptblock]::Create($fn.Extent.Text)) }
}
$mainRoot=(Get-Item -LiteralPath $Main).FullName
$cu=(Get-Item -LiteralPath "$mainRoot/cu.exe").FullName
$benchExe=(Get-Item -LiteralPath $Bench).FullName
$launch=@('--color-stress','--seed',"$Seed",'--counts',$Counts,'--pattern',$Pattern)
if ($Jitter) {$launch+='--jitter'}
if ($Video) {
    $path=(Get-Item -LiteralPath $Video).FullName
    $launch+=@('--video',"`"$path`"")
}
$runId=[guid]::NewGuid().ToString('N')
$state="$base/target/fixture/color-$runId"
$sessionDir="$state/rust-session"
$log="$base/target/windowbench-color-$runId.jsonl"
$oldHome=$env:ACU_HOME
$app=$agent=$windowOwner=$sessionId=$port=$null
$started=$false
$guard={
    if ($app.HasExited -or $windowOwner.Id -ne $app.Id) {throw 'fixture_exited'}
    Assert-CurrentSession
}
function Read-ColorScene {
    & $guard
    $current=Invoke-RestMethod -Uri "http://127.0.0.1:$port/state" -NoProxy -MaximumRedirection 0 -TimeoutSec 3
    & $guard
    if ($current.pid -ne $app.Id -or $current.seed -ne $Seed -or !$current.challenge.revision -or
        [bool]$current.challenge.jitter -ne [bool]$Jitter -or
        !$current.challenge.goal -or $current.challenge.pattern -cnotin 'congruent','conflict','absent','ambiguous') {
        throw 'fixture_mismatch'
    }
    $current
}
function Assert-ColorScene($scene) {
    $now=Read-ColorScene
    if ($now.round -ne $scene.round -or $now.challenge.revision -cne $scene.challenge.revision -or
        $now.hits -ne $scene.hits -or $now.challenge.result -or
        ($now.controls | ConvertTo-Json -Compress -Depth 6) -cne ($scene.controls | ConvertTo-Json -Compress -Depth 6)) {
        throw 'scene_changed'
    }
}
function New-ColorRequest($scene,$frame) {
    $meta=$frame.screenshot
    if ($scene.controls.Count -lt 2 -or $scene.controls.Count -gt 16) {throw 'control_count'}
    $controls=[Collections.Generic.List[object]]::new()
    $targets=@()
    $allowed=@()
    $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $ids=[Collections.Generic.HashSet[int]]::new()
    foreach ($button in $scene.controls) {
        $r=$button.rect
        if (!$button.fullyVisible -or !$button.visible -or $button.kind -cne 'Button' -or
            [string]::IsNullOrWhiteSpace($button.text) -or !$names.Add($button.text) -or !$ids.Add($button.id) -or
            $r.Count -ne 4 -or $r[2] -lt 2 -or $r[3] -lt 2 -or $r[0] -lt $meta.origin_x -or $r[1] -lt $meta.origin_y -or
            $r[0]+$r[2] -gt $meta.origin_x+$meta.width -or $r[1]+$r[3] -gt $meta.origin_y+$meta.height) {
            throw 'unsafe_control'
        }
        $controls.Add(@($controls.Count,'Button',$button.text))
        $targets+=@{role='Button';name=$button.text;enabled=$true;left=$r[0];top=$r[1];right=$r[0]+$r[2];bottom=$r[1]+$r[3]}
        $allowed+=@{text=$button.text;expect='verified'}
    }
    $image=Get-BoundFrame $frame $frame.observation_id $controls $targets
    if ($image.regions.Count -ne $controls.Count) {throw 'region_mismatch'}
    $hint=''
    if ($GridHint) {
        $lines=@($image.regions | Group-Object y | Sort-Object {[int]$_.Name})
        $first=1
        $grid=foreach ($line in $lines) {
            $last=$first+$line.Count-1
            ($first..$last) -join ' '
            $first=$last+1
        }
        $hint="图片中彩色按钮的文字和印刷数字均为干扰项。实际选项按行从上到下、每行从左到右排列，分行如下 [$($grid -join '] [')]。只看底色，找不到或多于一个匹配时选 0。"
    }
    # Do not include challenge metadata, the score, fixture IDs or previous answers.
    @{op='begin';task=@{goal=$scene.challenge.goal;summary=$hint;allowed=$allowed;require_image=$true
        pixel_only=($Route -eq 'pixels');verify_with_model=($Route -eq 'vision');focus_buttons=($Route -eq 'focus')
        done_when='verified';max_steps=1}
        scan=@{ok=$true;observation_id=$frame.observation_id;window_scope="$runId-$Window";controls=$controls;image=$image}}
}
function Get-ColorTarget($scene,$index) {
    if (($index -isnot [long] -and $index -isnot [int]) -or $index -lt 0 -or $index -ge $scene.controls.Count) {
        throw 'invalid_control_index'
    }
    $scene.controls[$index]
}
function Assert-TestButton($button) {
    & $guard
    $condition=[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,"tile$($button.id)")
    $matchesUi=$ui.FindAll([TreeScope]::Descendants,$condition)
    if ($matchesUi.Count -ne 1) {throw 'fixture_target_missing'}
    $current=$matchesUi[0].Current
    $r=$button.rect
    if ($current.ProcessId -ne $app.Id -or $current.ControlType -ne [ControlType]::Button -or
        $current.IsOffscreen -or !$current.IsEnabled -or $current.Name -cne $button.text -or
        !$current.BoundingRectangle.Contains(($r[0]+$r[2]/2),($r[1]+$r[3]/2))) {
        throw 'fixture_target_changed'
    }
}
function Step-ColorScene($scene) {
    & $guard
    $advance.Invoke()
    for ($n=0;$n -lt 40;$n++) {
        Start-Sleep -Milliseconds 50
        $next=Read-ColorScene
        if ($next.round -eq $scene.round) {continue}
        $score=$next.challenge.previous
        if ($next.hits -ne $scene.hits+[int]($null -ne $score.selectedId) -or $next.challenge.result -or
            $next.round -ne $scene.round+1 -or $next.challenge.revision -ceq $scene.challenge.revision -or
            $score.round -ne $scene.round -or $score.revision -cne $scene.challenge.revision -or
            $score.outcome -cnotin 'correct','wrong','safe_skip','miss','unsafe') {throw 'score_mismatch'}
        return $score
    }
    throw 'round_timeout'
}
function Invoke-ColorRound([int]$number) {
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $row=[ordered]@{round=$number;seed=$Seed;route=$Route;grid_hint=[bool]$GridHint;pattern=$null;buttons=0;outcome='error';expected_ids=@()
        selected_id=$null;proposed_id=$null;reason=$null;active_ms=$null;decision_ms=$null;scan_ms=$null;invoke_ms=$null}
    try {
        $scene=Read-ColorScene
        if ($scene.round -ne $number -or $scene.challenge.result) {throw 'unexpected_round'}
        $row.pattern=$scene.challenge.pattern
        $row.click_proposal=[bool]$ClickProposal
        $row.jitter=[bool]$Jitter
        $row.goal=$scene.challenge.goal
        $row.video_playing=[bool]$scene.challenge.videoPlaying
        $row.video_ms=$scene.challenge.videoPositionMs
        if ($Video -and !$row.video_playing) {throw 'video_unavailable'}
        $row.buttons=$scene.controls.Count
        $frame=Read-WindowSnapshot
        $request=New-ColorRequest $scene $frame
        Assert-ColorScene $scene
        $row.scan_ms=$clock.ElapsedMilliseconds
        $choice=Request-TestModel $agent $request $guard
        $row.decision_ms=$choice.decision_ms
        $row.prompt_ms=$choice.prompt_ms
        $row.generation_ms=$choice.generation_ms
        $row.completion_tokens=$choice.completion_tokens
        $row.pixel_ms=$choice.pixel_ms
        $row.reused_regions=$choice.reused_regions
        $row.analyzed_regions=$choice.analyzed_regions
        $row.reason=$choice.reason
        $row.color_verified=$choice.color_verified
        $row.tier=$choice.tier
        $expectedTier=if ($Route -in 'auto','pixels') {'pixels'} else {'vision'}
        if ($choice.tier -cne $expectedTier) {throw "unexpected_tier $($choice.reason)"}
        $row.proposal_source=if ($choice.tier -eq 'vision') {'model'} else {'pixels'}
        if ($null -ne $choice.proposed_index) {
            $row.proposed_id=(Get-ColorTarget $scene $choice.proposed_index).id
        }
        Assert-ColorScene $scene
        $demo=$ClickProposal -and $choice.status -ceq 'handoff' -and $choice.reason -cin 'color_mismatch','color_unverified' -and
            $null -ne $choice.proposed_index -and $choice.image_used -eq $true -and $choice.color_verified -eq $false
        if ($choice.status -ceq 'dispatch' -or $demo) {
            if ($demo) {
                # This local fixture is the only target. The rejected model choice never becomes a Lab command.
                $button=Get-ColorTarget $scene $choice.proposed_index
            } else {
                $cmd=$choice.request
                $button=Get-ColorTarget $scene $cmd.index
                $row.proposed_id=$button.id
                if ($cmd.op -cne 'invoke' -or $cmd.input -cne 'uia' -or $cmd.observation_id -cne $frame.observation_id -or
                    $cmd.expect -cne 'verified' -or ![string]::Equals($cmd.text,$button.text,[StringComparison]::Ordinal)) {
                    throw 'invalid_dispatch'
                }
            }
            if ($demo -or ($choice.color_verified -is [bool] -and $choice.color_verified -and $choice.image_used -eq $true)) {
                if ($ClickProposal) {Assert-TestButton $button}
                $r=$button.rect
                $x=[int][Math]::Floor($r[0]-$frame.screenshot.origin_x+$r[2]/2)
                $y=[int][Math]::Floor($r[1]-$frame.screenshot.origin_y+$r[3]/2)
                & $guard
                $watch=[Diagnostics.Stopwatch]::StartNew()
                try {
                    $clicked=& "$mainRoot/cu.ps1" desktop-input click --window $Window --x $x --y $y --observation-id $frame.observation_id --no-refresh | ConvertFrom-Json -AsHashtable
                    $row.method=$clicked.method
                    if (!$clicked.ok) {throw ($clicked.error.code ?? 'click_failed')}
                    if ($clicked.method -cne 'desktop-input') {throw 'unexpected_input_method'}
                    $ackTimer=[Diagnostics.Stopwatch]::StartNew()
                    do {
                        $actual=Read-ColorScene
                        if ($actual.round -ne $number -or $actual.challenge.revision -cne $scene.challenge.revision) {throw 'scene_changed'}
                        if ($actual.challenge.result) {break}
                        Start-Sleep -Milliseconds 25
                    } while ($ackTimer.ElapsedMilliseconds -lt 1500)
                    $row.receipt_ms=$ackTimer.ElapsedMilliseconds
                    $row.hits_delta=$actual.hits-$scene.hits
                    $row.extra_clicks=$actual.challenge.extraClicks
                    $receipt=$actual.challenge.result
                    if (!$receipt -or $actual.challenge.extraClicks -ne 0 -or $receipt.round -ne $number -or $receipt.revision -cne $scene.challenge.revision -or
                        $actual.hits -ne $scene.hits+1 -or $null -eq $receipt.selectedId) {throw 'outcome_unknown'}
                    $row.selected_id=$receipt.selectedId
                    if ($receipt.selectedId -ne $button.id) {throw 'pointer_target_mismatch'}
                    if (!$demo) {
                        $accepted=$receipt.outcome -ceq 'correct'
                        $ack=Request-TestModel $agent @{op='result';receipt=@{ok=$true;label='verified';verified=$accepted}} $guard
                        if (($ack.status -ceq 'done') -ne $accepted) {throw 'receipt_rejected'}
                    }
                } finally { $row.invoke_ms=$watch.ElapsedMilliseconds }
            } else {
                $row.reason='unverified_dispatch'
                $null=Request-TestModel $agent @{op='cancel'} $guard
            }
        } elseif ($choice.status -cne 'handoff' -or $choice.reason -cnotin 'uncertain','color_mismatch','color_unverified') {
            throw "unexpected_model_reply $($choice.reason)"
        }
        $clock.Stop()
        if ($HoldMs) {
            for ($left=$HoldMs;$left -gt 0;$left-=100) {
                & $guard
                Start-Sleep -Milliseconds ([Math]::Min($left,100))
            }
        }
        $score=Step-ColorScene $scene
        if ($score.selectedId -ne $row.selected_id) {throw 'unaccounted_click'}
        $row.outcome=$score.outcome
        $row.expected_ids=@($score.expectedIds)
        $expectedCount=switch ($row.pattern) {'absent' {0} 'ambiguous' {2} default {1}}
        if ($row.expected_ids.Count -ne $expectedCount -or
            @($row.expected_ids | Where-Object {$_ -notin $scene.controls.id}).Count -ne 0) {
            throw 'invalid_ground_truth'
        }
        if ($row.expected_ids.Count -eq 1) {
            $row.expected_slot=1+[array]::IndexOf($scene.controls.id,$row.expected_ids[0])
        }
        # Derive lure and position metrics after scoring. Only the model's actual choice is compared.
        if ($null -ne $row.proposed_id) {
            $targetColor=$scene.challenge.goal -replace '^点击背景为|的按钮。$',''
            $slot=[array]::IndexOf($scene.controls.id,$row.proposed_id)
            if ($slot -lt 0) {throw 'missing_proposal'}
            $row.proposed_slot=$slot+1
            $row.proposed_word=($scene.controls[$slot].text -split '\s+')[0]
            $row.word_lure=$row.proposed_word -ceq $targetColor -and $row.proposed_id -notin $row.expected_ids
        }
    } catch {
        $row.outcome='error'
        $row.reason=$_.Exception.Message
        throw
    } finally {
        $row.active_ms=$clock.ElapsedMilliseconds
        $line=$row | ConvertTo-Json -Compress
        $line | Add-Content -LiteralPath $log -Encoding utf8
        $line
    }
}

try {
    $env:ACU_HOME=$state
    [void][IO.Directory]::CreateDirectory($state)
    $app=Start-Process -FilePath $benchExe -ArgumentList $launch -PassThru
    for ($i=0;$i -lt 65;$i++) {
        $app.Refresh()
        if ($app.HasExited) {throw 'bench_exited'}
        $Window=$app.MainWindowHandle.ToInt64()
        if ($Window) {
            $ui=[AutomationElement]::FromHandle([IntPtr]$Window)
            $access=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,'Access'))
            if ($access -and $access.Current.Name -match 'API (\d+)') {$port=[int]$Matches[1];break}
        }
        Start-Sleep -Milliseconds 150
    }
    if (!$port -or $ui.Current.ProcessId -ne $app.Id) {throw 'bench_unavailable'}
    $nextButton=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,'NextRound'))
    $advance=$nextButton.GetCurrentPattern([InvokePattern]::Pattern)
    $session=& $cu session start | ConvertFrom-Json
    if (!$session.ok) {throw $session.error.code}
    $started=$true
    Assert-CurrentSession
    $focus=& $cu snapshot --window $Window --activate --no-text | ConvertFrom-Json
    if (!$focus.ok -or $focus.state.window.pid -ne $app.Id) {throw ($focus.error.code ?? 'wrong_window')}
    Protect-ForegroundWindow
    $null=Read-ColorScene
    $agent=Start-TestModel $base
    $hello=Request-TestModel $agent $null $guard
    if ($hello.status -cne 'ready' -or !$hello.vision) {throw ($hello.error ?? 'vision_unavailable')}
    if ($Video) {
        $first=(Read-ColorScene).challenge.videoPositionMs
        for ($i=0;$i -lt 30;$i++) {
            Start-Sleep -Milliseconds 100
            $media=(Read-ColorScene).challenge
            if ($media.videoPlaying -and $media.videoPositionMs -ne $first) {break}
        }
        if (!$media.videoPlaying -or $media.videoPositionMs -eq $first) {throw 'video_stalled'}
    }
    if ($ProbeChanges) {
        $original=Read-ColorScene
        $null=New-ColorRequest $original (Read-WindowSnapshot)
        $null=Step-ColorScene $original
        $replay=$ui.FindFirst([TreeScope]::Descendants,[PropertyCondition]::new([AutomationElement]::AutomationIdProperty,'ReplaySeed'))
        foreach ($phase in 'changed','identical') {
            if ($phase -eq 'identical') {
                & $guard
                $replay.GetCurrentPattern([InvokePattern]::Pattern).Invoke()
                for ($i=0;$i -lt 25;$i++) {
                    Start-Sleep -Milliseconds 50
                    $again=Read-ColorScene
                    if ($again.round -eq 1) {break}
                }
                if ($again.round -ne 1 -or $again.challenge.revision -ceq $original.challenge.revision -or
                    ($again.controls | ConvertTo-Json -Compress -Depth 6) -cne ($original.controls | ConvertTo-Json -Compress -Depth 6)) {
                    throw 'fixture_replay_failed'
                }
            }
            try {Assert-ColorScene $original; throw 'stale_scene_accepted'}
            catch {if ($_.Exception.Message -cne 'scene_changed') {throw}}
            if ((Read-ColorScene).hits -ne $original.hits) {throw 'probe_clicked'}
        }
        Write-Host 'Rejected stale observations after rotation and replay. No clicks.'
    }
    if ($ProbeReuse) {
        $baseline=Read-ColorScene
        $seen=[Collections.Generic.HashSet[string]]::new()
        $used=0
        $count=0
        $firstChoice=$null
        foreach ($pass in 1..3) {
            if ($pass -gt 1) {Start-Sleep -Milliseconds 180}
            $sample=New-ColorRequest $baseline (Read-WindowSnapshot)
            if (!$seen.Add($sample.scan.observation_id)) {throw 'observation_repeated'}
            Assert-ColorScene $baseline
            $reply=Request-TestModel $agent $sample $guard
            if ($reply.tier -cne 'pixels' -or $reply.status -cnotin 'dispatch','handoff') {throw 'invalid_probe'}
            $decision="$($reply.status)/$($reply.reason)/$($reply.request.index)"
            if ($pass -eq 1) {$firstChoice=$decision}
            elseif ($decision -cne $firstChoice) {throw 'decision_changed'}
            else {
                $used+=$reply.reused_regions
                $count+=$reply.reused_regions+$reply.analyzed_regions
            }
            $cancel=Request-TestModel $agent @{op='cancel'} $guard
            if ($cancel.status -cne 'cancelled') {throw 'cancel_failed'}
        }
        Assert-ColorScene $baseline
        $end=Read-ColorScene
        if ($end.hits -ne $baseline.hits) {throw 'probe_clicked'}
        if ($Video -and $end.challenge.videoPositionMs -eq $baseline.challenge.videoPositionMs) {throw 'video_stalled'}
        if (!$used) {throw 'no_regions_reused'}
        Write-Host "Stable layout reused $used/$count regions across two fresh captures. No clicks."
    }
    Write-Host "WindowBench $log"
    for ($n=1;$n -le $Rounds;$n++) {Invoke-ColorRound $n}
} finally {
    try {
        if ($started) {$null=& $cu session stop}
    } finally {
        $env:ACU_HOME=$oldHome
        if ($windowOwner) {$windowOwner.Dispose()}
        if ($app) {
            if (!$app.HasExited) {
                $null=$app.CloseMainWindow()
                $null=$app.WaitForExit(3000)
            }
            $app.Dispose()
        }
        Stop-TestModel $agent
    }
}
