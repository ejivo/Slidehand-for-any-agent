#requires -Version 7.4
using namespace System.Windows.Automation
param([Parameter(Mandatory)][string]$Task,[Parameter(Mandatory)][string]$Main,
      [Parameter(Mandatory)][long]$Window,
      [ValidateSet('auto','required','off')][string]$Vision='auto',[switch]$CompareOcr)
$ErrorActionPreference='Stop'
$total=[Diagnostics.Stopwatch]::StartNew()
$active=$null
$timing=[ordered]@{active_ms=$null;initial_scan_ms=$null;decisions_ms=@();tokens=@();prompt_ms=@();generation_ms=@();invocations_ms=@();rescans_ms=@();vision=$false;images_ms=@();image_bytes=@();tiers=@();pixel_ms=@()}
$result=$null
$timing.early_ready=@()
$timing.gap_wait_ms=@()
$timing.scan_retries=0
$completed=0
$mainRoot=(Get-Item -LiteralPath $Main).FullName
$state=if($env:ACU_HOME){$env:ACU_HOME}else{Join-Path $mainRoot '.acu-state'}
$sessionDir=Join-Path $state 'rust-session'
$mission=Get-Content -Raw -Encoding utf8 -LiteralPath $Task | ConvertFrom-Json -AsHashtable
$ai=Join-Path $PSScriptRoot 'slidehand-ai.exe'
$aiArgs=@('serve-task')
if (!(Test-Path -LiteralPath $ai)) {
    $ai='dotnet'
    $aiArgs=@("$PSScriptRoot/bin/Release/net10.0-windows/slidehand-ai.dll",'serve-task')
}
$sessionId=$null
$windowOwner=$null
function Protect-ForegroundWindow {
    if (!('SlidehandFrameWindow' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class SlidehandFrameWindow {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    public static uint Owner(IntPtr window) {
        if (window == IntPtr.Zero || GetForegroundWindow() != window) return 0;
        uint pid;
        return GetWindowThreadProcessId(window, out pid) == 0 ? 0 : pid;
    }
}
'@
    }
    $ownerId=[SlidehandFrameWindow]::Owner([IntPtr]$Window)
    if (!$ownerId) {throw 'activation_failed'}
    $script:windowOwner=[Diagnostics.Process]::GetProcessById($ownerId)
    $null=$script:windowOwner.Handle
}
function Assert-CurrentSession {
    if ([IO.File]::Exists("$state/esc-paused") -or [IO.File]::Exists("$sessionDir/cancel")) {throw 'user_cancelled'}
    if ([IO.File]::Exists("$sessionDir/stop")) {throw 'session_stopped'}
    $s=[IO.File]::ReadAllText("$sessionDir/session.json") | ConvertFrom-Json
    if (!$s.session_id -or $s.permission -ne 'standard' -or $s.mcp_owner) {throw 'standard_cli_required'}
    if ($script:sessionId -and $s.session_id -cne $script:sessionId) {throw 'session_changed'}
    $script:sessionId=$s.session_id
    if ($windowOwner -and ($windowOwner.HasExited -or [SlidehandFrameWindow]::Owner([IntPtr]$Window) -ne $windowOwner.Id)) {
        throw 'window_changed'
    }
}
function Resolve-VisionMode($mission,[string]$mode,$hello) {
    if ($mission.Contains('require_image') -and $mission.require_image -isnot [bool]) {throw 'invalid_task'}
    if ($mode -eq 'required') {$mission.require_image=$true}
    $enabled=$mode -ne 'off' -and $hello.vision -is [bool] -and $hello.vision
    if (!$enabled -and $mission.require_image) {throw 'vision_unavailable'}
    $enabled
}
function Read-FrameLayout($scan) {
    Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
    $root=[AutomationElement]::FromHandle([IntPtr]$Window)
    if (!$root -or $root.Current.ProcessId -ne $windowOwner.Id -or $root.Current.NativeWindowHandle -ne $Window) {
        throw 'window_changed'
    }
    $type=[AutomationElement]::ControlTypeProperty
    $filter=[PropertyCondition]::new($type,[ControlType]::Document)
    $docs=@($root.FindAll([TreeScope]::Descendants,$filter) | Where-Object {!$_.Current.IsOffscreen})
    if ($docs.Count -ne 1) {return}
    $doc=$docs[0]
    $roles=[OrCondition]::new([PropertyCondition]::new($type,[ControlType]::Button),
        [PropertyCondition]::new($type,[ControlType]::Hyperlink))
    $nodes=$doc.FindAll([TreeScope]::Descendants,$roles)
    if ($nodes.Count -gt 160) {return}
    $names=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach ($row in $scan.controls) { $null=$names.Add($row[2]) }
    $targets=@(foreach ($node in $nodes) {
        $item=$node.Current
        if ($item.IsOffscreen -or $item.IsPassword -or !$names.Contains($item.Name)) {continue}
        $box=$item.BoundingRectangle
        if ($box.IsEmpty -or $box.Width -le 0 -or $box.Height -le 0) {continue}
        [ordered]@{key=($node.GetRuntimeId() -join ',');name=$item.Name;role=$item.ControlType.ProgrammaticName.Split('.')[-1]
            enabled=$item.IsEnabled;left=$box.Left;top=$box.Top;right=$box.Right;bottom=$box.Bottom}
    })
    [ordered]@{window=$root.Current.BoundingRectangle.ToString();doc=($doc.GetRuntimeId() -join ',')
        title=$doc.Current.Name;targets=$targets}
}
function Convert-ControlRegions($controls,$targets,$meta,[int]$w,[int]$h) {
    if (!$targets -or $null -eq $meta.origin_x -or $null -eq $meta.origin_y) {return}
    $seen=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $duplicates=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $byName=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    foreach ($row in $controls) {
        if (!$seen.Add($row[2])) {$null=$duplicates.Add($row[2])}
    }
    foreach ($box in $targets) {
        if (![string]::IsNullOrWhiteSpace($box.name) -and !$byName.TryAdd($box.name,$box)) {
            $null=$duplicates.Add($box.name)
        }
    }
    foreach ($row in $controls) {
        $name=$row[2]
        if ($row[1] -cnotin 'Button','Hyperlink' -or [string]::IsNullOrWhiteSpace($name)) {continue}
        if ($duplicates.Contains($name) -or !$byName.ContainsKey($name)) {continue}
        $box=$byName[$name]
        if (!$box.enabled -or $box.role -cne $row[1]) {continue}
        $left=$box.left-$meta.origin_x
        $top=$box.top-$meta.origin_y
        $right=$box.right-$meta.origin_x
        $bottom=$box.bottom-$meta.origin_y
        if ($left -lt 0 -or $top -lt 0 -or $right -gt $meta.width -or $bottom -gt $meta.height) {continue}
        # Round inward to avoid sampling the page background at either edge.
        $x=[int][Math]::Ceiling($left*$w/$meta.width)
        $y=[int][Math]::Ceiling($top*$h/$meta.height)
        $width=[int][Math]::Floor($right*$w/$meta.width)-$x
        $height=[int][Math]::Floor($bottom*$h/$meta.height)-$y
        if ($width -gt 0 -and $height -gt 0) {
            @{index=$row[0];x=$x;y=$y;width=$width;height=$height}
        }
    }
}
function Convert-WindowFrame([string]$path,$meta,[string]$stamp,$controls,$targets) {
    $original=[Drawing.Image]::FromFile($path)
    try {
        if ($original.Width -ne $meta.width -or $original.Height -ne $meta.height) {throw 'frame_size_changed'}
        $source=[Drawing.Rectangle]::new(0,0,$original.Width,$original.Height)
        if ($targets -and ($mission.pixel_only -or $mission.focus_buttons)) {
            $boxes=@(Convert-ControlRegions $controls $targets $meta $original.Width $original.Height)
            if ($boxes.Count -gt 0 -and $boxes.Count -eq $mission.allowed.Count) {
                $left=$original.Width
                $top=$original.Height
                $right=$bottom=0
                foreach ($box in $boxes) {
                    $left=[Math]::Min($left,[int]$box.x)
                    $top=[Math]::Min($top,[int]$box.y)
                    $right=[Math]::Max($right,[int]($box.x+$box.width))
                    $bottom=[Math]::Max($bottom,[int]($box.y+$box.height))
                }
                $source=[Drawing.Rectangle]::FromLTRB($left,$top,$right,$bottom)
                $meta=@{width=$source.Width;height=$source.Height;origin_x=$meta.origin_x+$left;origin_y=$meta.origin_y+$top}
            }
        }
        if (!$targets -and [Math]::Max($original.Width,$original.Height) -le 1280 -and
            ([IO.FileInfo]$path).Length -le 256KB) {
            return @{observation_id=$stamp;mime='image/png';data=[Convert]::ToBase64String([IO.File]::ReadAllBytes($path))}
        }
        foreach ($edge in 1280,896) {
            $scale=[Math]::Min(1.0,$edge/[Math]::Max($source.Width,$source.Height))
            $w=[Math]::Max(1,[int]($source.Width*$scale))
            $h=[Math]::Max(1,[int]($source.Height*$scale))
            $buffer=[IO.MemoryStream]::new()
            $resized=$graphics=$null
            try {
                $resized=[Drawing.Bitmap]::new($w,$h)
                $graphics=[Drawing.Graphics]::FromImage($resized)
                $graphics.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBilinear
                $graphics.DrawImage($original,[Drawing.Rectangle]::new(0,0,$w,$h),$source,[Drawing.GraphicsUnit]::Pixel)
                $resized.Save($buffer,[Drawing.Imaging.ImageFormat]::Jpeg)
                if ($buffer.Length -le 1MB) {
                    $image=@{observation_id=$stamp;mime='image/jpeg';data=[Convert]::ToBase64String($buffer.GetBuffer(),0,[int]$buffer.Length)}
                    if ($targets) {
                        $regions=@(Convert-ControlRegions $controls $targets $meta $w $h)
                        if ($regions.Count) {$image.regions=$regions}
                    }
                    return $image
                }
            } finally {
                if ($graphics) {$graphics.Dispose()}
                if ($resized) {$resized.Dispose()}
                $buffer.Dispose()
            }
        }
        throw 'frame_too_large'
    } finally { $original.Dispose() }
}
function Get-BoundFrame($snapshot,[string]$stamp,$controls,$targets) {
    $info=$snapshot.window
    if (!$stamp -or !$snapshot.observation_id -or $info.id -ne $Window -or $info.pid -ne $windowOwner.Id -or
        $info.foreground -isnot [bool] -or !$info.foreground) {throw 'window_changed'}
    $path=[IO.Path]::GetFullPath("$sessionDir/window-$Window.png")
    if (!$snapshot.screenshot.path -or [IO.Path]::GetFullPath($snapshot.screenshot.path) -ne $path -or
        ([IO.File]::GetAttributes($path) -band [IO.FileAttributes]::ReparsePoint)) {throw 'invalid_frame_path'}
    $file="$sessionDir/observation-$Window.json"
    $before=[IO.File]::ReadAllText($file)
    $identity=$before | ConvertFrom-Json -AsHashtable
    if ($identity.observation_id -cne $snapshot.observation_id -or $identity.window.pid -ne $windowOwner.Id -or
        $identity.window.id -ne $Window) {throw 'stale_frame'}
    $changed=[IO.File]::GetLastWriteTimeUtc($path)
    $image=Convert-WindowFrame $path $snapshot.screenshot $stamp $controls $targets
    if ([IO.File]::ReadAllText($file) -cne $before -or [IO.File]::GetLastWriteTimeUtc($path) -ne $changed) {throw 'stale_frame'}
    $image
}
function Read-WindowSnapshot {
    # --no-text already bypasses OCR and UIA. The main package rejects --fast with it.
    $flag=if ($CompareOcr) {'--compare'} else {'--no-text'}
    $capture=Open-LocalWorker "$mainRoot/cu.exe" @('snapshot','--window',"$Window",$flag)
    try {
        $reply=Send-LocalRequest $capture $null $(if ($CompareOcr) {30000} else {8000})
        if (!$reply.ok) {throw ($reply.error.code ?? 'frame_unavailable')}
        $reply.state
    } finally {
        if (!$capture.WaitForExit(150)) {$capture.Kill($true)}
        $capture.Dispose()
    }
}
function Confirm-Hit($scan,$cmd) {
    $layout=Read-FrameLayout $scan
    $nodes=@($layout.targets | Where-Object name -CEQ $cmd.text)
    if ($nodes.Count -ne 1 -or !$nodes[0].enabled) {throw 'stale_observation'}
    $box=$nodes[0]
    $point=[Windows.Point]::new([int](($box.left+$box.right)/2),[int](($box.top+$box.bottom)/2))
    # Chromium may return an earlier hit until the renderer answers.
    $stable=0
    foreach ($delay in 0,40,60,80) {
        if ($delay) {Start-Sleep -Milliseconds $delay}
        Assert-CurrentSession
        $hit=[AutomationElement]::FromPoint($point)
        for ($depth=0;$hit -and $depth -lt 12;$depth++) {
            if (($hit.GetRuntimeId() -join ',') -ceq $box.key) {break}
            $hit=[TreeWalker]::RawViewWalker.GetParent($hit)
        }
        if ($hit -and ($hit.GetRuntimeId() -join ',') -ceq $box.key) {
            if (++$stable -ge 2) {return}
        } else {$stable=0}
    }
    throw 'point_obstructed'
}
function Assert-OcrTarget($scan,$cmd) {
    $layout=Read-FrameLayout $scan
    $matchesNow=@($layout.targets | Where-Object name -CEQ $cmd.text)
    if ($matchesNow.Count -ne 1) {throw 'ocr_target_missing'}
    $box=$matchesNow[0]
    if ($script:evidence -and $script:evidence.id -ceq $scan.observation_id -and
        $script:evidence.age.ElapsedMilliseconds -lt 500 -and
        $script:evidence.layout -ceq ($layout|ConvertTo-Json -Depth 5 -Compress)) {
        $snapshot=$script:evidence.snapshot
        $timing.ocr_reused=$true
    } else {
        $snapshot=Read-WindowSnapshot
        $timing.ocr_reused=$false
    }
    $timing.ocr_backend=$snapshot.vision.ocr_backend
    $meta=$snapshot.screenshot
    if ($snapshot.window.id -ne $Window -or $snapshot.window.pid -ne $windowOwner.Id -or
        !$snapshot.window.foreground -or $null -eq $meta.origin_x -or $null -eq $meta.origin_y -or
        $snapshot.vision.ocr -cne 'ok') {throw 'ocr_unavailable'}
    $after=Read-FrameLayout $scan
    if (($layout|ConvertTo-Json -Depth 5 -Compress) -cne ($after|ConvertTo-Json -Depth 5 -Compress)) {throw 'stale_frame'}
    $found=$false
    foreach ($item in @($snapshot.vision.buttons)+@($snapshot.vision.text)) {
        if ($item.center.Count -ne 2) {continue}
        $x=$item.center[0]+$meta.origin_x
        $y=$item.center[1]+$meta.origin_y
        if ($x -lt $box.left -or $x -ge $box.right -or $y -lt $box.top -or $y -ge $box.bottom) {continue}
        if ($item.source -eq 'conflict' -or $item.low_contrast) {throw 'ocr_conflict'}
        if ($item.text -ceq $cmd.text) {$found=$true}
    }
    if (!$found) {throw 'ocr_unverified'}
}
function Add-ScanImage($scan) {
    if (!$timing.vision -or !$scan.ok) {return}
    $watch=[Diagnostics.Stopwatch]::StartNew()
    try {
        Assert-CurrentSession
        $layout=if ($CompareOcr -or $mission.goal -match '背景|底色|颜色|色块|[红橙黄绿青蓝紫粉黑白灰棕]色|\b(background|colou?r|red|green|blue|yellow)\b') {
            Read-FrameLayout $scan
        }
        $snapshot=Read-WindowSnapshot
        if ($CompareOcr -and $layout) {
            $script:evidence=@{id=$scan.observation_id;age=[Diagnostics.Stopwatch]::StartNew()
                snapshot=$snapshot;layout=($layout|ConvertTo-Json -Depth 5 -Compress)}
        }
        Assert-CurrentSession
        if ($layout) {
            $after=Read-FrameLayout $scan
            if (($layout | ConvertTo-Json -Depth 5 -Compress) -cne ($after | ConvertTo-Json -Depth 5 -Compress)) {throw 'stale_frame'}
        }
        $scan.image=Get-BoundFrame $snapshot $scan.observation_id $scan.controls $layout.targets
        if ($snapshot.page.id) {
            $scan.window_scope="$sessionId-$($windowOwner.Id)-$Window-$($snapshot.page.id)"
            $timing.page_known=[bool]$snapshot.page.known
        }
        if ($CompareOcr) {$timing.ocr_backend=$snapshot.vision.ocr_backend}
        Assert-CurrentSession
        $data=$scan.image.data
        $timing.image_bytes+=[int](($data.Length/4)*3-($data.Length-$data.TrimEnd('=').Length))
    } finally { $timing.images_ms+=$watch.ElapsedMilliseconds }
}
function Save-DecisionTiming($choice) {
    if ($choice.tier) {$timing.tiers+=$choice.tier}
    if ($null -ne $choice.pixel_ms) {$timing.pixel_ms+=$choice.pixel_ms}
    if ($choice.tier -cne 'exact' -and $null -ne $choice.decision_ms) {
        $timing.decisions_ms+=$choice.decision_ms
        $timing.tokens+=$choice.completion_tokens
        $timing.prompt_ms+=$choice.prompt_ms
        $timing.generation_ms+=$choice.generation_ms
    }
}
function Send-StagedRequest($worker,$request) {
    $current=$request.scan
    if ($current) {
        if ($current.Contains('image')) {throw 'unexpected_image'}
        $current.can_image=$timing.vision
        if ($windowOwner) {$current.window_scope="$sessionId-$($windowOwner.Id)-$Window"}
        if ($mission.require_image) {Add-ScanImage $current}
    }
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $choice=Send-LocalRequest $worker $request 90000
    Save-DecisionTiming $choice
    if ($choice.status -cne 'need_image') {return $choice}

    # Continue this same decision once. Never resubmit a task, receipt or action.
    if (!$current.ok -or $choice.observation_id -isnot [string] -or !$choice.observation_id -or
        ![string]::Equals($current.observation_id,$choice.observation_id,[StringComparison]::Ordinal)) {throw 'stale_observation'}
    if (!$current.can_image) {throw 'vision_unavailable'}
    if ($current.image) {throw 'duplicate_image_request'}
    Add-ScanImage $current
    $remaining=90000-$watch.ElapsedMilliseconds
    if ($remaining -le 0) {throw 'worker_timeout'}
    $choice=Send-LocalRequest $worker @{op='image';image=$current.image} $remaining
    Save-DecisionTiming $choice
    if ($choice.status -ceq 'need_image') {throw 'duplicate_image_request'}
    $choice
}
function Open-LocalWorker([string]$exe,[string[]]$arguments) {
    $info=[Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$info.RedirectStandardOutput=$true
    $info.StandardInputEncoding=$info.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
    $info.WorkingDirectory=$PSScriptRoot
    foreach ($arg in $arguments) {$info.ArgumentList.Add($arg)}
    [Diagnostics.Process]::Start($info)
}
function Send-LocalRequest($worker,$body,[long]$timeout) {
    Assert-CurrentSession
    $watch=[Diagnostics.Stopwatch]::StartNew()
    if ($body) {
        $pending=$worker.StandardInput.WriteLineAsync(($body | ConvertTo-Json -Depth 12 -Compress))
        while (!$pending.Wait(35)) {
            Assert-CurrentSession
            if ($watch.ElapsedMilliseconds -gt $timeout) {throw 'worker_timeout'}
        }
    }
    $reply=$worker.StandardOutput.ReadLineAsync()
    while (!$reply.Wait(35)) {
        Assert-CurrentSession
        if ($watch.ElapsedMilliseconds -gt $timeout) {throw 'worker_timeout'}
    }
    if (!$reply.Result) {throw 'worker_disconnected'}
    Assert-CurrentSession
    $reply.Result | ConvertFrom-Json -AsHashtable
}
function Read-LiveScan($worker) {
    $read=Send-LocalRequest $worker @{op='scan'} 8000
    if (!$read.ok -and $read.error -ceq 'document_unavailable') {
        Assert-CurrentSession
        Start-Sleep -Milliseconds 60
        Assert-CurrentSession
        $timing.scan_retries++
        $read=Send-LocalRequest $worker @{op='scan'} 8000
    }
    return $read
}
$lab=$null
$agent=$null
$sent=$false
try {
    Assert-CurrentSession
    Protect-ForegroundWindow
    $stage=[Diagnostics.Stopwatch]::StartNew()
    $lab=Open-LocalWorker 'pwsh' @('-NoProfile','-File',"$mainRoot/cu.ps1",'lab','--window',"$Window")
    $timing.lab_launch_ms=$stage.ElapsedMilliseconds
    $stage.Restart()
    if ($mission.Contains('require_image') -and $mission.require_image -isnot [bool]) {throw 'invalid_task'}
    if ($Vision -eq 'required') {$mission.require_image=$true}
    $agent=Open-LocalWorker $ai $aiArgs
    $hello=Send-LocalRequest $agent $mission 185000
    $timing.model_start_ms=$stage.ElapsedMilliseconds
    $timing.model_loaded=$hello.model_loaded
    $timing.model_reused=$hello.model_reused
    $timing.model_pid=$hello.model_pid
    $timing.integrity_sid=$hello.integrity_sid
    $timing.idle_timeout_s=$hello.idle_timeout_s
    $timing.ready_ms=$hello.ready_ms
    $timing.warmup_ms=$hello.warmup_ms
    if ($hello.status -ne 'ready') {throw ($hello.error ?? 'model_unavailable')}
    if ($hello.protocol -ne 1 -or $null -eq $hello.warmup_ms) {throw 'incompatible_model_worker'}
    $timing.vision=Resolve-VisionMode $mission $Vision $hello
    if ($timing.vision) {Add-Type -AssemblyName System.Drawing}
    $active=[Diagnostics.Stopwatch]::StartNew()
    $scan=Read-LiveScan $lab
    $timing.initial_scan_ms=$active.ElapsedMilliseconds
    $timing.lab_start_scan_ms=$timing.lab_launch_ms+$timing.initial_scan_ms
    if (!$scan.ok) {throw $scan.error}
    $request=@{op='begin';scan=$scan}
    for ($i=0; $i -le 24; $i++) {
        $script:evidence=$null
        $choice=Send-StagedRequest $agent $request
        if ($choice.status -ne 'dispatch') {
            $result=$choice
            break
        }
        $cmd=$choice.request
        $rule=@($mission.allowed | Where-Object { $_.text -ceq $cmd.text -and $_.expect -ceq $cmd.expect -and $_.expect_title -ceq $cmd.expect_title })
        if ($cmd.op -cne 'invoke' -or $cmd.input -cne 'uia' -or $cmd.observation_id -cne $scan.observation_id -or
            $rule.Count -ne 1 -or $cmd.index -lt 0 -or $cmd.index -ge $scan.controls.Count -or
            $scan.controls[$cmd.index][2] -cne $cmd.text) {throw 'unapproved_dispatch'}
        if ($CompareOcr) {Assert-OcrTarget $scan $cmd}
        Confirm-Hit $scan $cmd
        $sent=$true
        $stage.Restart()
        try { $receipt=Send-LocalRequest $lab $cmd 12000 }
        finally { $timing.invocations_ms+=$stage.ElapsedMilliseconds }
        $sent=$false
        $timing.early_ready+=[bool]$receipt.early_ready
        $timing.gap_wait_ms+=$receipt.gap_wait_ms
        if ($receipt.ok -and $receipt.verified -and $receipt.label -ceq $cmd.expect) {$completed++}
        $request=@{op='result';receipt=$receipt}
        if ($receipt.ok -and $receipt.verified -and $receipt.label -ceq $cmd.expect -and $receipt.label -cne $mission.done_when) {
            $stage.Restart()
            try { $scan=Read-LiveScan $lab }
            finally { $timing.rescans_ms+=$stage.ElapsedMilliseconds }
            $request.scan=$scan
        }
    }
    if (!$result) {throw 'step_limit'}
} catch {
    $reason=if ($sent -and $_.Exception.Message -ne 'user_cancelled') {'outcome_unknown'} else {$_.Exception.Message}
    $result=@{status='handoff';reason=$reason;completed=$completed}
} finally {
    if ($active) {$timing.active_ms=$active.ElapsedMilliseconds}
    if ($windowOwner) {$windowOwner.Dispose()}
    foreach($worker in @($lab,$agent)) {
        if ($null -ne $worker) {
            try {
                try { $worker.StandardInput.Close() }
                catch { if (!$worker.HasExited) {$worker.Kill($true)} }
                if (!$worker.WaitForExit(1500)) {$worker.Kill($true)}
            } finally { $worker.Dispose() }
        }
    }
}
$timing.total_ms=$total.ElapsedMilliseconds
$result['timing']=$timing
$result | ConvertTo-Json -Compress -Depth 5
