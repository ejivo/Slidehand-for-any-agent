param([string]$Archive, [string]$Candidate,[switch]$Managed,[switch]$Assist,[string]$LabEngine)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$base = Join-Path $root "native\target\qa-$([Guid]::NewGuid().ToString('N'))"
if (!$Archive) {
    $version = (Get-Content -LiteralPath "$root/plugin.json" -Raw | ConvertFrom-Json).version
    $Archive = "$root\slidehand-$version-win-x64.zip"
}
Expand-Archive -LiteralPath $Archive -DestinationPath $base
$previousAcuState = $env:ACU_HOME
$env:ACU_HOME = Join-Path $base '.acu-state'
$sessionDir = Join-Path $env:ACU_HOME 'rust-session'
$exe = Join-Path $base 'cu.exe'
if ($Candidate) { Copy-Item -LiteralPath $Candidate -Destination $exe -Force }
if ($LabEngine) {
    $null = New-Item -ItemType Directory -Path "$base/lab" -Force
    Copy-Item -LiteralPath $LabEngine -Destination "$base/lab/slidehand_lab.dll"
    if ((& $exe doctor | ConvertFrom-Json).lab.executor -ne 'lab') {throw 'Lab engine not loaded'}
}
if (!('AcuSmoke.WindowFocus' -as [type])) {
    Add-Type -Namespace AcuSmoke -Name WindowFocus -MemberDefinition @'
    [DllImport("user32.dll")]
    public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")]
    public static extern IntPtr GetForegroundWindow();
'@
}

function Invoke-AcuTestCli {
    $info = [Diagnostics.ProcessStartInfo]::new($exe)
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardOutput = $true
    foreach ($arg in $args) { $info.ArgumentList.Add([string]$arg) }
    $process = [Diagnostics.Process]::Start($info)
    try {
        $pending = $process.StandardOutput.ReadLineAsync()
        if (!$pending.Wait(10000) -or !$process.WaitForExit(3000)) {
            throw "Timed out running $args"
        }
        $reply = $pending.Result | ConvertFrom-Json
        if (!$reply.ok) { throw "$args failed with $($reply.error.code): $($reply.error.message)" }
        $reply
    } finally {
        $process.Dispose()
    }
}

$fixture = Join-Path $base 'fixture.exe'
$status = Join-Path $base 'events.log'
& "$PSScriptRoot/build-legacy-fixture.ps1" -Fixture $fixture
if ($LASTEXITCODE) { throw 'Could not build the input fixture.' }
$fixtureProcess = $null
$testTask = $null
try {
    $info = [Diagnostics.ProcessStartInfo]::new($fixture)
    $info.UseShellExecute = $false
    $info.ArgumentList.Add($status)
    $info.ArgumentList.Add('--slow-button')
    $fixtureProcess = [Diagnostics.Process]::Start($info)
    if ($Managed) {
        $testTask = (& $exe host status | ConvertFrom-Json).host.task
        if (Get-ScheduledTask -TaskName $testTask -ErrorAction SilentlyContinue) { $testTask=$null; throw 'existing task' }
        $provision = & "$base\cu.ps1" host provision | ConvertFrom-Json
        if (!$provision.ok) { throw $provision.error.message }
        $started = & "$base\cu.ps1" session start --agent-managed | ConvertFrom-Json
        if (!$started.ok) {throw $started.error.message}
        $worker = Get-Process -Id (Get-Content -LiteralPath "$env:ACU_HOME\rust-host.json" -Raw | ConvertFrom-Json).pid
        $times = foreach ($i in 1..30) {
            $timer = [Diagnostics.Stopwatch]::StartNew()
            $check = & $exe session status
            $elapsed = $timer.Elapsed.TotalMilliseconds
            if (!($check | ConvertFrom-Json).session.active) {throw 'inactive session'}
            $elapsed
        }
        $times = $times | Sort-Object
        Write-Output ('Status median {0:N1} ms P95 {1:N1} ms' -f (($times[14]+$times[15])/2),$times[28])
    } else {
        Invoke-AcuTestCli session start --agent-managed | Out-Null
    }
    $window = $null
    for ($poll = 0; $poll -lt 45 -and !$window; $poll++) {
        if (Test-Path -LiteralPath $status) {
            $window = (Invoke-AcuTestCli windows).windows | Where-Object { $_.pid -eq $fixtureProcess.Id -and $_.title -eq 'ACU Input Test' } | Select-Object -First 1 -ExpandProperty id
        }
        if (!$window) { Start-Sleep -Milliseconds 35 }
    }
    if (!$window) { throw 'The fixture did not open.' }
    if($Assist) {
        for ($attempt=0;$attempt -lt 225;$attempt++) {
            if ([AcuSmoke.WindowFocus]::GetForegroundWindow().ToInt64() -eq $window) {break}
            Start-Sleep -Milliseconds 200
        }
    }
    Start-Sleep -Milliseconds 560

    $uia = Invoke-AcuTestCli snapshot --window $window --activate --no-screenshot
    $button = $uia.state.uia.elements | Where-Object name -eq 'Verify' | Select-Object -First 1
    $entry = $uia.state.uia.elements | Where-Object control_type -eq 'Edit' | Select-Object -First 1
    if (!$button -or !$entry) { throw 'UI Automation missed the fixture controls.' }
    Invoke-AcuTestCli type --window $window --element $entry.index --text Z --no-refresh | Out-Null
    Invoke-AcuTestCli key --window $window --element $entry.index --key backspace --no-refresh | Out-Null
    $baseline = Invoke-AcuTestCli snapshot --window $window --delta --no-screenshot
    $delta = Invoke-AcuTestCli snapshot --window $window --delta --no-screenshot --base-id $baseline.state.observation_id
    if (!$baseline.state.baseline -or $delta.state.base_id -ne $baseline.state.observation_id -or $delta.state.rows_changed) { throw 'Delta mismatch' }
    $steps = Join-Path $base 'steps.json'
    @(@('key-down','--window',"$window",'--key','ctrl'),@('key','--window',"$window",'--key','right','--if-text','NoSuchLabelABC'),@('expect-text','--window',"$window",'--text','NoSuchLabelABC','--wait-ms','0')) | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $steps -Encoding utf8
    $failed = & $exe batch --file $steps | ConvertFrom-Json
    if ($failed.error.code -ne 'text_not_found' -or $failed.batch.skipped[0] -ne 2 -or $failed.batch.step -ne 3 -or (Test-Path -LiteralPath "$sessionDir\held-key-017")) { throw "batch error $($failed | ConvertTo-Json -Depth 5)" }

    $old = Join-Path $sessionDir 'window-123456789.png'
    $stream = [IO.File]::Create($old)
    try { $stream.SetLength(1200000000) } finally { $stream.Dispose() }
    $first = Invoke-AcuTestCli snapshot --window $window --fast --find Verify --save-screenshot "$base\export.png"
    if (Test-Path -LiteralPath $old) { throw 'Cache eviction failed.' }
    if (!$first.state.matches) { throw 'The fixture label was not recognized.' }
    Move-Item -LiteralPath "$sessionDir\window-$window.png" -Destination "$base\prior.png"
    Move-Item -LiteralPath "$sessionDir\window-$window.json" -Destination "$base\prior.json"
    $report = Invoke-AcuTestCli snapshot --window $window --fast --find Verify
    if (!$report.state.matches -or !(Test-Path -LiteralPath "$sessionDir\window-$window.json")) {
        throw 'Cache rebuild failed.'
    }
    if ($report.state.next -ne 'image' -and ($report.state.screenshot.path -or (Test-Path -LiteralPath "$sessionDir\window-$window.png"))) {
        throw 'A report wrote a PNG without an image request.'
    }
    $frame = Invoke-AcuTestCli snapshot --window $window --fast --find Verify --include-image
    if (!(Test-Path -LiteralPath $frame.state.screenshot.path)) { throw 'Image request did not write the PNG.' }

    $x = [int]($button.rect[0] + $button.rect[2] / 2 - $frame.state.screenshot.origin_x)
    $y = [int]($button.rect[1] + $button.rect[3] / 2 - $frame.state.screenshot.origin_y)
    $started = [Diagnostics.Stopwatch]::StartNew()
    $click = Invoke-AcuTestCli click --window $window --x $x --y $y --preview 320
    $clickMilliseconds = $started.Elapsed.TotalMilliseconds
    if (!$click.preview.ok -or $click.preview.width -ne 320 -or !(Test-Path -LiteralPath $click.preview.path) -or !$click.preview.observation_id) { throw "Missing click preview $($click | ConvertTo-Json -Depth 5 -Compress)" }
    Write-Output "Preview $($click.preview_ms) ms"
    if ($LabEngine -and $click.executor -ne 'lab') {throw 'Expected Lab to perform click'}
    if ($Managed) {
        ConvertTo-Json -InputObject (,@('scroll','--window',"$window",'--x',"$x",'--y',"$y",'--dy','1','--input','desktop')) -Depth 4 | Set-Content -LiteralPath $steps -Encoding utf8
        $compat = & "$base\cu.ps1" batch --file $steps | ConvertFrom-Json
        if ($compat.batch.final.method -ne 'desktop-input') {throw "compat input $($compat|ConvertTo-Json -Depth 5)"}
    }
    Invoke-AcuTestCli scroll --window $window --x $x --y $y --dy -2 --no-refresh --observation-id $click.preview.observation_id | Out-Null
    Invoke-AcuTestCli type --window $window --text 'AB' --no-refresh | Out-Null
    $typing = [Diagnostics.Stopwatch]::StartNew()
    Invoke-AcuTestCli type --window $window --text '测试' --no-refresh | Out-Null
    $continued = $typing.ElapsedMilliseconds
    if ($continued -ge 1000) { throw "Same-editor continuation waited $continued ms" }
    $stamp = Join-Path $sessionDir 'last-action'
    $beforeEnter = [long](Get-Content -LiteralPath $stamp -Raw)
    Invoke-AcuTestCli key --window $window --key enter --foreground-only --no-refresh | Out-Null
    $enterGap = ([long](Get-Content -LiteralPath $stamp -Raw) - $beforeEnter) / [Diagnostics.Stopwatch]::Frequency
    if ($enterGap -lt 1) { throw "Enter dispatched early: $enterGap" }
    Write-Output "Same-editor continuation $continued ms, Enter gap $enterGap s"
    $keyTimes = foreach ($iteration in 1..7) {
        $started = [Diagnostics.Stopwatch]::StartNew()
        Invoke-AcuTestCli key --window $window --key right --no-refresh | Out-Null
        $started.Elapsed.TotalMilliseconds
    }
    Invoke-AcuTestCli key --window $window --key backspace --no-refresh | Out-Null
    $partials=0
    $ranges = [Collections.Generic.List[string]]::new()
    Add-Type -AssemblyName System.Drawing
    $lastFrame=$null
    $snapTimes = foreach ($iteration in 1..7) {
        Invoke-AcuTestCli type --window $window --text ([string]$iteration) --no-refresh | Out-Null
        Start-Sleep -Milliseconds 25
        $started = [Diagnostics.Stopwatch]::StartNew()
        $shot=Invoke-AcuTestCli snapshot --window $window --fast --delta --local-ocr --include-image
        if ($shot.state.partial) {$partials++}
        $started.Elapsed.TotalMilliseconds
        $image = [Drawing.Bitmap]::new([string]$shot.state.screenshot.path)
        try {
            $pixels=$image.LockBits([Drawing.Rectangle]::new(0,0,$image.Width,$image.Height),[Drawing.Imaging.ImageLockMode]::ReadOnly,[Drawing.Imaging.PixelFormat]::Format32bppArgb)
            $data=[byte[]]::new($pixels.Stride*$image.Height)
            [Runtime.InteropServices.Marshal]::Copy($pixels.Scan0,$data,0,$data.Length)
            $image.UnlockBits($pixels)
            if($lastFrame){
                $diff=foreach($yRow in 0..($image.Height-1)){
                    $pos=$yRow*$pixels.Stride
                    if([Convert]::ToBase64String($data,$pos,$pixels.Stride) -cne [Convert]::ToBase64String($lastFrame,$pos,$pixels.Stride)){$yRow}
                }
                if($diff){$ranges.Add("$($diff[0])-$($diff[-1])/$($image.Height)")}
            }
            $lastFrame=$data
        } finally {$image.Dispose()}
    }
    Start-Sleep -Milliseconds 100
    $reader = [IO.StreamReader]::new([IO.File]::Open($status, 'Open', 'Read', 'ReadWrite'))
    try { $events = $reader.ReadToEnd() -split '\r?\n' }
    finally { $reader.Dispose() }
    if (@($events | Where-Object { $_ -eq 'click' }).Count -ne 1 -or
        ($events -contains 'entry-click') -or ($events -notcontains 'text=Z') -or
        ($events -notcontains 'wheel=240') -or
        ($events -notcontains 'text=AB测1234567')) {
        throw "Unexpected fixture events: $($events -join ', ')"
    }
    Write-Output "Changed rows $ranges"
    if ($Managed -and (!$partials -or $events -notcontains 'wheel=-120')) {throw "Missing partial or wheel $partials $events"}
    Write-Output "Partial OCR $partials/7"
    Write-Output "Click $([math]::Round($clickMilliseconds,1)) ms ($($click.method))"
    Write-Output "Key median $([math]::Round(($keyTimes | Sort-Object)[3],1)) ms"
    Write-Output "Changed snapshot median $([math]::Round(($snapTimes | Sort-Object)[3],1)) ms"
    Write-Output 'UIA, click, wheel, Unicode, key delivery and cache rebuild verified.'
    $point = @('click','--window',"$window",'--x',"$x",'--y',"$y",'--no-refresh','--foreground-only')
    ConvertTo-Json -InputObject @($point,$point) -Depth 4 | Set-Content -LiteralPath $steps -Encoding utf8
    $pair = Invoke-AcuTestCli batch --file $steps
    if ($pair.batch.completed -ne 2) {throw 'Incomplete click pair'}
    if ($LabEngine -and $pair.batch.final.executor -ne 'lab') {throw 'Batch bypassed Lab'}
    $compat = & "$base\cu.ps1" desktop-input @point | ConvertFrom-Json
    if ($compat.method -ne 'desktop-input') {throw "Standalone desktop input failed $($compat.error.message)"}
    Invoke-AcuTestCli @point --action-gap-ms 1500 | Out-Null
    Start-Sleep -Milliseconds 100
    $received = @(Get-Content -LiteralPath $status | Where-Object { $_ -like 'received=*' } | ForEach-Object { [long]$_.Substring(9) })
    if ($received.Count -ne 5) { throw "Lost click on delayed button: $received" }
    $gaps = foreach ($i in 2..4) { $received[$i] - $received[$i - 1] }
    if ($gaps[0] -lt 1000 -or $gaps[1] -lt 1000 -or $gaps[2] -lt 1500) { throw "Short input gap: $gaps" }
    Write-Output "Delayed button received all clicks. Gaps in ms (batch, PowerShell, CLI): $gaps"
    $dragFrame = (Invoke-AcuTestCli snapshot --window $window --foreground-only).state
    $edit = $dragFrame.uia.elements | Where-Object control_type -eq 'Edit' | Select-Object -First 1
    if (!$edit -or $edit.rect[2] -lt 120) {throw 'Missing drag target'}
    $sx = $edit.rect[0] + 16 - $dragFrame.screenshot.origin_x
    $sy = [int]($edit.rect[1] + $edit.rect[3]/2 - $dragFrame.screenshot.origin_y)
    Invoke-AcuTestCli drag --window $window --from-x $sx --from-y $sy --to-x ($sx+80) --to-y $sy --duration-ms 350 --observation-id $dragFrame.observation_id --foreground-only | Out-Null
    $dragEvents = @(Get-Content -LiteralPath $status | Where-Object { $_ -like 'drag=*' })
    if ($dragEvents.Count -ne 1 -or $dragEvents[0] -ne 'drag=80') {throw "Unexpected drag: $dragEvents"}
    Write-Output 'Verified one 80 px drag'
} finally {
    if ($fixtureProcess -and !$fixtureProcess.HasExited) { $fixtureProcess.Kill() }
    try { Invoke-AcuTestCli session stop | Out-Null }
    finally {
        $env:ACU_HOME = $previousAcuState
        if ($testTask -and (Get-ScheduledTask -TaskName $testTask -ErrorAction SilentlyContinue)) {
            Unregister-ScheduledTask -TaskName $testTask -Confirm:$false
        }
    }
}
if ($Managed -and !$worker.WaitForExit(4500)) {throw 'Host remained alive after session stop'}
if ((Test-Path -LiteralPath $sessionDir) -or !(Test-Path -LiteralPath "$base\export.png")) {
    throw 'Session cleanup or export preservation failed.'
}
