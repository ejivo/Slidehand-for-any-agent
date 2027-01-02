#requires -Version 7.4
using namespace System.Management.Automation.Language
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
# Load only bridge functions, without starting a worker or touching the desktop.
$parseErrors=$null
$ast=[Parser]::ParseFile((Resolve-Path "$PSScriptRoot/../run-lab.ps1").Path,[ref]$null,[ref]$parseErrors)
if ($parseErrors) {throw $parseErrors[0].Message}
foreach ($fn in $ast.FindAll({param($node) $node -is [FunctionDefinitionAst]},$false)) {
    . ([scriptblock]::Create($fn.Extent.Text))
}
function Expect-Stop([scriptblock]$Action,[string]$Reason) {
    try { $null=& $Action } catch {
        if ($_.Exception.Message -ceq $Reason) {return}
        throw
    }
    throw "expected_$Reason"
}
if (!(Resolve-VisionMode @{} auto @{vision=$true}) -or (Resolve-VisionMode @{} auto @{}) -or
    (Resolve-VisionMode @{} off @{vision=$true}) -or (Resolve-VisionMode @{} auto @{vision='true'})) {throw 'vision_auto'}
$task=@{}
if (!(Resolve-VisionMode $task required @{vision=$true}) -or !$task.require_image) {throw 'vision_required'}
Expect-Stop {Resolve-VisionMode @{} required @{vision=$false}} vision_unavailable
Expect-Stop {Resolve-VisionMode $task off @{vision=$true}} vision_unavailable
Expect-Stop {Resolve-VisionMode @{require_image='yes'} auto @{vision=$true}} invalid_task

$fixture=[IO.Directory]::CreateTempSubdirectory('slidehand-frame-')
$state=$sessionDir=$fixture.FullName
$Window=1234
$windowOwner=@{Id=2345}
$meta=@{path="$sessionDir/window-$Window.png";width=1920;height=1080}
$snapshot=@{window=@{id=$Window;pid=2345;foreground=$true};observation_id='native-1';screenshot=$meta}
$f="$sessionDir/observation-$Window.json"
try {
    $bitmap=[Drawing.Bitmap]::new($meta.width,$meta.height)
    try { $bitmap.Save($meta.path,[Drawing.Imaging.ImageFormat]::Png) }
    finally { $bitmap.Dispose() }
    [IO.File]::WriteAllText($f,($snapshot | ConvertTo-Json))
    $frame=Get-BoundFrame $snapshot 'lab-1'
    if ($frame.Count -ne 3 -or $frame.mime -ne 'image/jpeg' -or $frame.observation_id -cne 'lab-1') {throw 'invalid_envelope'}
    $bytes=[Convert]::FromBase64String($frame.data)
    if ($bytes.Length -gt 1MB) {throw 'oversized'}
    $ms=[IO.MemoryStream]::new($bytes)
    $check=[Drawing.Image]::FromStream($ms)
    try {
        if ($check.Width -ne 1280 -or $check.Height -ne 720) {throw 'bad_scaling'}
    } finally { $check.Dispose(); $ms.Dispose() }
    $meta.origin_x=-1920
    $meta.origin_y=90
    $controls=@(@(7,'Button','甲'),@(1,'Hyperlink','乙'))
    $a=@{name='甲';role='Button';enabled=$true;left=-1770;top=120;right=-1470;bottom=270}
    $b=@{name='乙';role='Hyperlink';enabled=$true;left=-300;top=180;right=0;bottom=1170}
    $matched=Get-BoundFrame $snapshot 'lab-1' $controls @($b,$a)
    & {
        $mission=@{pixel_only=$true;allowed=@('甲')}
        $cropped=Get-BoundFrame $snapshot 'lab-1' $controls @($a)
        $region=$cropped.regions[0]
        if ($region.index -ne 7 -or $region.x -ne 0 -or $region.y -ne 0 -or
            $region.width -ne 300 -or $region.height -ne 150) {throw 'crop_projection'}
        $timing=@{scan_retries=0}
        $queue=[Collections.Queue]::new()
        function Assert-CurrentSession {}
        function Send-LocalRequest($worker,$body,$timeout) {
            if ($body.op -ne 'scan') {throw 'unexpected_dispatch'}
            $queue.Dequeue()
        }
        $queue.Enqueue(@{ok=$false;error='document_unavailable'})
        $queue.Enqueue(@{ok=$true})
        if (!(Read-LiveScan $null).ok -or $timing.scan_retries -ne 1) {throw 'retry_missing'}
        $queue.Enqueue(@{ok=$false;error='stale_observation'})
        if ((Read-LiveScan $null).error -ne 'stale_observation' -or $timing.scan_retries -ne 1) {throw 'unsafe_retry'}
    }
    $first=$matched.regions[0]
    $second=$matched.regions[1]
    if ($matched.regions.Count -ne 2 -or $first.Count -ne 5 -or $first.index -ne 7 -or
        $first.x -ne 100 -or $first.y -ne 20 -or $first.width -ne 200 -or $first.height -ne 100 -or
        $second.index -ne 1 -or $second.x -ne 1080 -or $second.y -ne 60 -or
        $second.width -ne 200 -or $second.height -ne 660) {throw 'bad_projection'}
    $duplicates=@(@(7,'Button','甲'),@(8,'Hyperlink','甲'))
    if (@(Convert-ControlRegions $duplicates @($a) $meta 1280 720).Count -or
        @(Convert-ControlRegions $controls @($a,$a) $meta 1280 720).Count) {throw 'duplicate_regions'}
    $outside=$b.Clone()
    $outside.right=1
    $disabled=$a.Clone()
    $disabled.enabled=$false
    if (@(Convert-ControlRegions $controls @($outside,$disabled) $meta 1280 720).Count) {throw 'unsafe_regions'}
    & {
        $mockFrame=$snapshot
        function Assert-CurrentSession {}
        function Read-WindowSnapshot { $mockFrame }
        $scan=@{ok=$true;observation_id='lab-2'}
        $timing=@{vision=$true;images_ms=@();image_bytes=@()}
        Add-ScanImage $scan
        if ($scan.image.observation_id -cne 'lab-2' -or $timing.image_bytes[0] -ne $bytes.Length -or
            $timing.images_ms.Count -ne 1) {throw 'missing_image_timing'}
        $reader=Open-LocalWorker 'pwsh' @('-NoProfile','-Command','[Console]::WriteLine([Console]::ReadLine())')
        try {
            $response=Send-LocalRequest $reader $scan 4000
            if ($response.image.data -cne $scan.image.data -or $response.image.observation_id -cne 'lab-2') {throw 'bad_pipe'}
        } finally {
            if (!$reader.WaitForExit(1000)) {$reader.Kill($true)}
            $reader.Dispose()
        }
        $idle=Open-LocalWorker 'pwsh' @('-NoProfile','-Command','[void][Threading.ManualResetEvent]::new($false).WaitOne(3000)')
        try {
            $elapsed=[Diagnostics.Stopwatch]::StartNew()
            Expect-Stop {Send-LocalRequest $idle @{body=('A'*1048576)} 150} worker_timeout
            $elapsed.Stop()
            if ($elapsed.ElapsedMilliseconds -gt 1800) {throw "blocked_write_$($elapsed.ElapsedMilliseconds)"}
            Write-Verbose "Write cancelled after $($elapsed.ElapsedMilliseconds) ms" -Verbose
        } finally {
            if (!$idle.HasExited) {$idle.Kill($true)}
            $idle.Dispose()
        }
        $mission=@{}
        $timing=@{vision=$true;images_ms=@();image_bytes=@();tiers=@();decisions_ms=@();tokens=@();prompt_ms=@();generation_ms=@()}
        $calls=[Collections.Generic.List[object]]::new()
        $answers=[Collections.Generic.Queue[object]]::new()
        function Send-LocalRequest($worker,$body,$timeout) {
            $calls.Add(($body | ConvertTo-Json -Depth 8 -Compress | ConvertFrom-Json -AsHashtable))
            $answers.Dequeue()
        }
        function New-Request([string]$op='begin') {@{op=$op;scan=@{ok=$true;observation_id='lab-3'}}}
        $need=@{status='need_image';observation_id='lab-3';tier='text';decision_ms=77}
        $answer=@{status='dispatch';tier='vision';decision_ms=161}
        $answers.Enqueue(@{status='dispatch';tier='exact';decision_ms=0})
        $null=Send-StagedRequest $null (New-Request)
        if ($calls.Count -ne 1 -or !$calls[0].scan.can_image -or $calls[0].scan.image -or
            $timing.images_ms.Count -or $timing.decisions_ms.Count) {throw 'unexpected_initial_inference'}
        $answers.Enqueue($need)
        $answers.Enqueue($answer)
        $choice=Send-StagedRequest $null (New-Request result)
        if ($choice.status -ne 'dispatch' -or $calls.Count -ne 3 -or !$calls[1].scan.can_image -or $calls[1].scan.image -or
            $calls[2].op -cne 'image' -or $calls[2].Count -ne 2 -or $calls[2].image.observation_id -cne 'lab-3' -or
            $timing.images_ms.Count -ne 1 -or ($timing.tiers -join ',') -cne 'exact,text,vision' -or
            ($timing.decisions_ms -join ',') -cne '77,161') {throw 'bad_staged_image'}
        $answers.Enqueue(@{status='need_image';observation_id='LAB-3'})
        Expect-Stop {Send-StagedRequest $null (New-Request)} stale_observation
        if ($timing.images_ms.Count -ne 1) {throw 'stale_frame_captured'}
        $answers.Enqueue($need)
        $answers.Enqueue($need)
        Expect-Stop {Send-StagedRequest $null (New-Request)} duplicate_image_request
        if ($timing.images_ms.Count -ne 2) {throw 'duplicate_frame_captured'}
        $mission.require_image=$true
        $answers.Enqueue($answer)
        $null=Send-StagedRequest $null (New-Request)
        if (!$calls[-1].scan.image -or $timing.images_ms.Count -ne 3) {throw 'missing_required_frame'}
        $mission.require_image=$false
        $timing.vision=$false
        $answers.Enqueue($need)
        Expect-Stop {Send-StagedRequest $null (New-Request)} vision_unavailable
        if ($calls[-1].scan.can_image -or $timing.images_ms.Count -ne 3) {throw 'unwanted_capture'}
        $timing.vision=$true
        $mission.goal='识别按钮的背景颜色。'
        $layouts=[Collections.Generic.Queue[object]]::new()
        function Read-FrameLayout($scan) {$layouts.Dequeue()}
        $visual=@{ok=$true;observation_id='lab-4';controls=$controls}
        $layouts.Enqueue(@{targets=@($a,$b)})
        $layouts.Enqueue(@{targets=@($a,$b)})
        Add-ScanImage $visual
        if ($visual.image.regions.Count -ne 2) {throw 'missing_visual_regions'}
        $layouts.Enqueue(@{targets=@($a,$b)})
        $layouts.Enqueue(@{targets=@($a,$outside)})
        Expect-Stop {Add-ScanImage $visual} stale_frame
        $mission.goal='检查文字。'
        Add-ScanImage $visual
        if ($visual.image.Contains('regions')) {throw 'unexpected_regions'}
    }
    $snapshot.observation_id='native-2'
    Expect-Stop {Get-BoundFrame $snapshot 'lab-1'} stale_frame
    $snapshot.window.pid=9999
    Expect-Stop {Get-BoundFrame $snapshot 'lab-1'} window_changed
    $snapshot.window.pid=2345
    $meta.path="$sessionDir/other.png"
    Expect-Stop {Get-BoundFrame $snapshot 'lab-1'} invalid_frame_path
    $timing=@{vision=$false}
    $scan=@{ok=$true;observation_id='lab-1'}
    Add-ScanImage $scan
    if ($scan.image) {throw 'unexpected_image'}
    [IO.File]::WriteAllText("$sessionDir/cancel",'')
    Expect-Stop {Assert-CurrentSession} user_cancelled
    [ordered]@{ok=$true;size=$bytes.Length;scaled='1280x720'} | ConvertTo-Json -Compress
} finally {
    [IO.File]::Delete("$sessionDir/window-$Window.png")
    [IO.File]::Delete($f)
    [IO.File]::Delete("$sessionDir/cancel")
    $fixture.Delete()
}
