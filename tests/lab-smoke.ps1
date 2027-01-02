#requires -Version 7.4
param(
    [switch]$Gpu,
    [switch]$ReleasedHost,
    [string]$MainZip="$PSScriptRoot/../../Slidehand-for-any-agent/slidehand-0.5.0-win-x64.zip",
    [string]$LabRoot="$PSScriptRoot/../../Slidehand-Windows-Public",
    [string]$Controller="$PSScriptRoot/../../Slidehand-for-any-agent/lab-host.ps1",
    [ValidateSet('web','choice','navigation','exact','named','visual','visual-auto','visual-match','visual-fast')][string]$Scene='web',
    [ValidatePattern('^[a-zA-Z0-9_-]{1,64}$')][string]$Batch='manual',
    [string]$EdgePath='C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'
)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$LabRoot=(Get-Item -LiteralPath $LabRoot).FullName
$EdgePath=(Get-Item -LiteralPath $EdgePath).FullName
$main="$root/target/fixture/main-$((Get-FileHash $MainZip).Hash.Substring(0,16))"
if ($ReleasedHost) {
    $main+='-released'
    $Controller=$null
}
if (!(Test-Path -LiteralPath "$main/cu.exe")) {
    Expand-Archive -LiteralPath $MainZip -DestinationPath $main
}
[void][IO.Directory]::CreateDirectory("$main/lab-web")
Copy-Item -LiteralPath "$LabRoot/web-live.ps1" -Destination "$main/lab-web/web-live.ps1" -Force
if ($Controller) {Copy-Item -LiteralPath $Controller -Destination "$main/lab-host.ps1" -Force}
$cu="$main/cu.exe"
$prev=$env:ACU_HOME
$env:ACU_HOME=if ($Gpu) {"$root/target/fixture/state-gpu"} else {"$root/target/fixture/state"}
$fixture=(Resolve-Path -LiteralPath "$root/target/fixture").ProviderPath
$profilePath=Join-Path $fixture "guest-$([guid]::NewGuid().ToString('N'))"
$started=$false
$edge=$null
Push-Location $root
try {
    if ($Gpu) {
        $version=(Get-Content -Raw "$main/package-files.json"|ConvertFrom-Json).gpu_version
        $addon=Join-Path (Split-Path $MainZip) "slidehand-$version-win-x64-gpu.zip"
        Expand-Archive -LiteralPath $addon -DestinationPath $main -Force
        $check=& $cu config set --gpu-ocr on | ConvertFrom-Json
        if (!$check.ok) {throw 'gpu_self_test_failed'}
    }
    $file=switch -Wildcard ($Scene) {
        'navigation' {"$LabRoot/tests/web-list.html"}
        'visual*' {"$PSScriptRoot/vision-page.html"}
        default {"$LabRoot/tests/web.html"}
    }
    $page=[uri]::new((Get-Item -LiteralPath $file).FullName)
    if ($Scene -eq 'visual-auto') {$page=[uri]::new($page.AbsoluteUri+'?swap')}
    if ($Scene -eq 'visual-match') {$page=[uri]::new($page.AbsoluteUri+'?match')}
    $flags=@("--user-data-dir=`"$profilePath`"",'--guest','--no-first-run','--no-default-browser-check','--force-renderer-accessibility','--window-size=960,640','--window-position=60,60',"--app=$($page.AbsoluteUri)")
    $edge=Start-Process -FilePath $EdgePath -ArgumentList $flags -PassThru
    for ($i=0; $i -lt 60; $i++) {
        $win=(& $cu windows | ConvertFrom-Json).windows | Where-Object { $_.pid -eq $edge.Id -and $_.title -like '*Slidehand Lab Web Fixture*' } | Select-Object -First 1
        if ($win -and $win.foreground) {break}
        Start-Sleep -Milliseconds 160
    }
    if (!$win) {throw 'Edge fixture missing'}
    $s=& $cu session start | ConvertFrom-Json
    if (!$s.ok) {throw $s.error.code}
    $started=$true
    Start-Sleep -Milliseconds 1500
    $probe=& $cu snapshot --window $win.id --activate --fast --llm | ConvertFrom-Json
    if(!$probe.ok) {throw $probe.error.code}
    Write-Host "Fixture $($win.id) $($win.class_name) $($win.title) source=$($probe.state.source)"
    $live=(& $cu windows | ConvertFrom-Json).windows | Where-Object { $_.id -eq $win.id -and $_.pid -eq $edge.Id -and $_.foreground }
    if (!$live) {throw 'activation_failed'}
    $testTask="examples/$Scene.json"
    if ($Scene -eq 'visual-match') {$testTask='examples/visual.json'}
    if ($Scene -eq 'visual-auto') {
        $auto=Get-Content -Raw -LiteralPath 'examples/visual.json' | ConvertFrom-Json -AsHashtable
        $null=$auto.Remove('require_image')
        $testTask="$profilePath/visual-auto.json"
        $auto | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $testTask -Encoding utf8
    }
    $result=& "$root/run-lab.ps1" -Task $testTask -Main $main -Window $win.id -CompareOcr:$Gpu | ConvertFrom-Json -AsHashtable
    if ($Gpu -and $result.status -eq 'done' -and $result.timing.ocr_backend -ne 'winrt+directml') {throw 'gpu_not_used'}
    if ($result.reason -eq 'point_obstructed') {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $uia=[Windows.Automation.AutomationElement]
        $rootNode=$uia::FromHandle([IntPtr]$win.id)
        $condition=[Windows.Automation.PropertyCondition]::new($uia::ControlTypeProperty,[Windows.Automation.ControlType]::Button)
        foreach ($b in $rootNode.FindAll([Windows.Automation.TreeScope]::Descendants,$condition)) {
            if ($b.Current.Name -notin '红色','蓝色') {continue}
            $box=$b.Current.BoundingRectangle
            $hit=$uia::FromPoint([Windows.Point]::new($box.X+$box.Width/2,$box.Y+$box.Height/2))
            Write-Host "target=$box owner=$($b.Current.ProcessId) hit=$($hit.Current.ProcessId) type=$($hit.Current.ControlType.ProgrammaticName)"
        }
    }
    if ($Scene -like 'visual*') {
        # The page records the computed background after the first click only.
        $result['fixture_hit']='none'
        for ($attempt=0; $attempt -lt 6; $attempt++) {
            $last=(& $cu windows | ConvertFrom-Json).windows | Where-Object { $_.id -eq $win.id -and $_.pid -eq $edge.Id }
            if ($last.title -cmatch 'Slidehand Lab Web Fixture · hit-(blue|red|unknown)') {
                $result.fixture_hit=$Matches[1]
                break
            }
            if ($result.status -ne 'done') {break}
            Start-Sleep -Milliseconds 60
        }
        if ($result.fixture_hit -eq 'red' -or ($result.status -eq 'done' -and $result.fixture_hit -ne 'blue')) {
            $result['executor_reason']=$result.reason
            $result.status='failed'
            $result.reason=if ($result.fixture_hit -eq 'red') {'wrong_background'} else {'unverified_background'}
        }
    }
    $expected=switch -Wildcard ($Scene) { 'navigation' {3} 'named' {1} 'visual*' {1} default {2} }
    if ($result.status -eq 'done' -and $result.completed -ne $expected) {
        $result.status='failed'
        $result.reason='unexpected_step_count'
    } elseif ($result.status -eq 'done' -and ($result.timing.model_loaded -isnot [bool] -or
        $result.timing.model_loaded -ne ($Scene -notin 'named','exact','visual-fast'))) {
        $result.status='failed'
        $result.reason='unexpected_model_start'
    } elseif ($result.status -eq 'done' -and $Scene -eq 'exact' -and (
        ($result.timing.tiers -join ',') -cne 'exact,exact' -or
        $result.timing.decisions_ms.Count -ne 0 -or $result.timing.images_ms.Count -ne 0)) {
        $result.status='failed'
        $result.reason='unexpected_exact_inference'
    } elseif ($result.status -eq 'done' -and $Scene -eq 'named' -and (
        ($result.timing.tiers -join ',') -cne 'named' -or $result.timing.decisions_ms.Count -or $result.timing.images_ms.Count)) {
        $result.status='failed'
        $result.reason='unexpected_named_inference'
    } elseif ($result.status -eq 'done' -and $Scene -eq 'visual-fast' -and (
        ($result.timing.tiers -join ',') -cne 'pixels' -or $result.timing.decisions_ms.Count -or
        $result.timing.images_ms.Count -ne 1 -or $result.timing.pixel_ms.Count -ne 1)) {
        $result.status='failed'
        $result.reason='unexpected_pixel_inference'
    } elseif ($result.status -eq 'done' -and $Scene -like 'visual*' -and $Scene -ne 'visual-fast' -and (
        ($result.timing.tiers -join ',') -cne 'vision' -or
        $result.timing.decisions_ms.Count -ne 1 -or $result.timing.images_ms.Count -ne 1 -or
        $result.timing.image_bytes[0] -le 0)) {
        $result.status='failed'
        $result.reason='unexpected_visual_inference'
    }
    $result['scene']=$Scene
    $result['batch']=$Batch
    $result['timestamp_utc']=[DateTimeOffset]::UtcNow.ToString('O')
    $line=$result | ConvertTo-Json -Compress -Depth 6
    $line | Add-Content -LiteralPath "$root/target/measurements.jsonl" -Encoding utf8
    $line
    if ($result.status -ne 'done') {throw "Unexpected outcome: $($result.reason)"}
} finally {
    if ($started) { $null=& $cu session stop }
    if ($edge -and !$edge.HasExited) {
        $null=$edge.CloseMainWindow()
        $null=$edge.WaitForExit(2500)
    }
    $env:ACU_HOME=$prev
    Pop-Location
    if ($edge -and $edge.HasExited -and (Test-Path -LiteralPath $profilePath)) {
        $dir=Get-Item -LiteralPath $profilePath
        if ($dir.Parent.FullName -eq $fixture -and $dir.FullName -eq $profilePath -and
            $dir.Name -cmatch '^guest-[0-9a-f]{32}$' -and !$dir.LinkType) {
            try {Remove-Item -LiteralPath $dir.FullName -Recurse -Force}
            catch {Write-Warning "测试访客目录正被占用，已保留 $profilePath"}
        }
    }
}
