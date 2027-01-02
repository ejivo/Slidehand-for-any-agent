param([ValidateSet('Edge','Electron','Code')][string]$Engine='Edge',[switch]$ReadOnly,[switch]$ReuseFixture,[switch]$Managed,[switch]$TreeOnly)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. "$PSScriptRoot/lab-rpc.ps1"
$folder="$root/native/target/web-$([guid]::NewGuid().ToString('N'))"
if ($TreeOnly -and ($Managed -or $ReuseFixture -or $Engine -ne 'Edge')) {throw 'TreeOnly requires an isolated Edge fixture'}
if (!$TreeOnly) {& "$PSScriptRoot/addon.ps1" -Destination $folder}
[void][IO.Directory]::CreateDirectory($folder)
$profileDir=Join-Path $folder 'profile'
if ($ReuseFixture -and $Engine -eq 'Edge') { $profileDir=Join-Path $root 'native/target/edge-fixture-profile' }
[void][IO.Directory]::CreateDirectory($profileDir)
$old=$env:ACU_HOME
$task=$null
try {
    $env:ACU_HOME=$folder
    if ($Managed) {
        $candidate=(& "$folder/cu.exe" host status | ConvertFrom-Json).host.task
        if (!$candidate -or (Get-ScheduledTask -TaskName $candidate -ErrorAction SilentlyContinue)){throw 'Invalid or existing task'}
        $task=$candidate
        $provision=& "$folder/cu.ps1" host provision | ConvertFrom-Json
        if (!$provision.ok){throw $provision.error.message}
    }
    $exe=if ($Engine -eq 'Edge') {"${env:ProgramFiles(x86)}\Microsoft\Edge\Application\msedge.exe"} else {"$root/native/target/web-runtime/node_modules/electron/dist/electron.exe"}
    if ($Engine -eq 'Code') {$exe="$env:LOCALAPPDATA/Programs/Microsoft VS Code/Code.exe"}
    $web=[Diagnostics.ProcessStartInfo]::new((Resolve-Path $exe).Path)
    $web.WorkingDirectory=$profileDir
    $web.UseShellExecute=$false
    $web.CreateNoWindow=$true
    $web.ArgumentList.Add('--force-renderer-accessibility')
    $web.Environment['TEMP']=$profileDir
    $web.Environment['TMP']=$profileDir
    $web.Environment['APPDATA']=$profileDir
    $web.Environment['LOCALAPPDATA']=$profileDir
    if ($Engine -eq 'Code'){
        @('LabOpen','LabAddress','LabNext') | Set-Content "$folder/SlidehandWebFixture.txt"
        [void][IO.Directory]::CreateDirectory("$profileDir/User")
        '{"workbench.startupEditor":"none","workbench.welcomePage.walkthroughs.openOnInstall":false,"workbench.startupEditorWelcomeExperience":"none","editor.fontSize":22}' | Set-Content "$profileDir/User/settings.json"
        foreach ($arg in '--disable-extensions','--new-window','--skip-welcome','--skip-release-notes',"--user-data-dir=$profileDir","$folder/SlidehandWebFixture.txt") {$web.ArgumentList.Add($arg)}
    } elseif ($Engine -eq 'Edge'){
        $url=([uri](Resolve-Path "$PSScriptRoot/web-fixture.html").Path).AbsoluteUri
        foreach ($arg in '--no-first-run','--no-default-browser-check',"--user-data-dir=$profileDir","--app=$url") {$web.ArgumentList.Add($arg)}
    } else {
        $web.RedirectStandardError=$true
        $web.ArgumentList.Add('--enable-logging=file')
        $web.ArgumentList.Add("--log-file=$profileDir\electron.log")
        $web.ArgumentList.Add("--user-data-dir=$profileDir")
        $web.ArgumentList.Add("$PSScriptRoot\web-fixture.cjs")
        $web.ArgumentList.Add($profileDir)
    }
    $proc=[Diagnostics.Process]::Start($web)
    if ($Engine -eq 'Electron') {$errors=$proc.StandardError.ReadToEndAsync()}
    for($i=0;$i -lt 120;$i++){
        Start-Sleep -Milliseconds 100
        $proc.Refresh()
        if ($proc.HasExited){
            if ($Engine -eq 'Electron'){throw "Electron $($proc.ExitCode) $($errors.Result) $profileDir"}
            $child=Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" | Where-Object {$_.CommandLine.Contains($profileDir) -and $_.CommandLine.Contains('--app=') -and !$_.CommandLine.Contains('--type=')} | Select-Object -First 1
            if (!$child){continue}
            $proc=Get-Process -Id $child.ProcessId
        }
        if ($proc.MainWindowTitle -like '*SlidehandWebFixture*'){break}
    }
    if ($proc.MainWindowTitle -notlike '*SlidehandWebFixture*'){throw "Fixture not ready $($proc.HasExited) $($proc.ExitCode) $($proc.MainWindowHandle) $($proc.MainWindowTitle)"}
    Start-Sleep -Milliseconds 1300
    $proc.Refresh()
    $window=$proc.MainWindowHandle.ToInt64()
    "$Engine window $window $($proc.MainWindowTitle)"
    $env:SLIDEHAND_WEB_HWND="$window"
    $env:SLIDEHAND_WEB_ENGINE=$Engine
    $report=& cargo test --release --locked --manifest-path "$root/native/Cargo.toml" web_tree -- --ignored --nocapture
    $report | Select-String 'nodes=|WEB_SPARSE'
    if ($LASTEXITCODE){throw 'UIA fixture failed'}
    $sparse=$report -match 'WEB_SPARSE'
    if ($TreeOnly) {
        if (!$sparse) {Write-Host 'Rust tree verified';return}
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $node=[Windows.Automation.AutomationElement]::FromHandle([IntPtr]$window)
        if ($node.Current.ProcessId -ne $proc.Id) {throw 'fixture_changed'}
        foreach ($label in 'LabOpen','LabAddress','LabDuplicate') {
            $filter=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$label)
            $matchesUi=$node.FindAll([Windows.Automation.TreeScope]::Descendants,$filter)
            $count=if ($label -eq 'LabDuplicate') {2} else {1}
            if ($matchesUi.Count -ne $count) {throw "Rust tree sparse and PowerShell UIA missing $label"}
        }
        Write-Warning 'Rust tree sparse. PowerShell UIA verified the same Edge window.'
        return
    }
    if (!$sparse -and ($ReadOnly -or $Engine -eq 'Code')){return}
    $info=[Diagnostics.ProcessStartInfo]::new("$folder/cu.exe",'mcp')
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$true
    $info.RedirectStandardOutput=$true
    $client=[Diagnostics.Process]::Start($info)
    Invoke-LabRpc initialize @{protocolVersion='2025-06-18';capabilities=@{}}
    $start=Invoke-LabTool acu_session @{action='start'}
    if (!$start.ok){throw 'Session start failed'}
    if ($sparse) {
        for ($j=0;$j -lt 4;$j++) {
            $snap=Invoke-LabTool acu_snapshot @{window=$window;controls=$true;activate=$true;find='LabOpen'}
            if ($snap.error.code -ne 'activation_failed'){break}
            Start-Sleep -Milliseconds 500
        }
        if (!$snap.ok){throw $snap.error.code}
        $rows=@($snap.state.text)+@($snap.state.buttons) | ConvertTo-Json -Depth 4 -Compress
        if ($rows -notmatch 'LabOpen|LabDuplicate|LabNext|LabRow|LabAddress'){throw "No fixture content in report $rows"}
        "Verified $Engine OCR lookup"
        if (!$ReadOnly -and $Engine -eq 'Edge') {
            $steps=@(
                @('click-label','--window',"$window",'--text','LabOpen','--foreground-only'),
                @('expect-text','--window',"$window",'--text','Verified','--wait-ms','3000')
            )
            $done=Invoke-LabTool acu_batch @{steps=$steps}
            if (!$done.ok -or $done.batch.completed -ne 2){throw ($done.error|ConvertTo-Json)}
            'Verified OCR click and delayed page update'
        }
        return
    }
    for($i=0;$i -lt 3;$i++){
        $snap=Invoke-LabTool acu_snapshot @{window=$window;controls=$true;activate=($i -gt 0);find='LabOpen'}
        if ($i -eq 0) { $snap | ConvertTo-Json -Depth 5 -Compress }
        if (!$snap.ok -and $snap.error.code -eq 'activation_failed' -and $i -lt 2){Start-Sleep -Milliseconds 450;continue}
        if (!$snap.ok){throw ($snap.error|ConvertTo-Json)}
        if (($snap.state.controls|ConvertTo-Json -Compress) -match 'LabOpen'){break}
        Start-Sleep -Milliseconds 300
    }
    if ($i -eq 3){throw 'Missing LabOpen'}
    $field=Invoke-LabTool acu_snapshot @{window=$window;controls=$true;find='LabAddress'}
    if (($field.state.controls|ConvertTo-Json -Compress) -notmatch 'LabAddress'){throw 'Missing editor'}
    $step=@('invoke-button','--window',"$window",'--text','LabDuplicate','--expect-name','LabDone')
    $dup=Invoke-LabTool acu_batch @{steps=(,$step)}
    if ($dup.error.code -ne 'ambiguous_label'){throw ($dup|ConvertTo-Json -Depth 6)}
    $steps=@(
        @('invoke-button','--window',"$window",'--text','LabOpen','--expect-ready','LabNext','--wait-ms','3500'),
        @('invoke-button','--window',"$window",'--text','LabNext','--expect-name','LabDone')
    )
    $time=[Diagnostics.Stopwatch]::StartNew()
    $result=Invoke-LabTool acu_batch @{steps=$steps}
    if (!$result.ok -or $result.batch.completed -ne 2){throw ($result|ConvertTo-Json -Depth 6)}
    "$Engine UIA, editor, duplicate guard, two actions $($time.ElapsedMilliseconds) ms"
} finally {
    if ($client -and !$client.HasExited){$client.StandardInput.Close();if (!$client.WaitForExit(5000)){$client.Kill()}}
    if ($proc -and !$proc.HasExited){[void]$proc.CloseMainWindow();if (!$proc.WaitForExit(3000)){$proc.Kill($true)}}
    $env:ACU_HOME=$old
    if ($TreeOnly -and (Test-Path -LiteralPath $folder)) {
        $dir=Get-Item -LiteralPath $folder
        $base=(Resolve-Path -LiteralPath "$root/native/target").Path
        if ($dir.Parent.FullName -eq $base -and !$dir.LinkType -and $dir.Name -cmatch '^web-[0-9a-f]{32}$') {
            try {Remove-Item -LiteralPath $dir.FullName -Recurse -Force}
            catch {Write-Warning "Fixture in use: $folder"}
        }
    }
    if ($task -and (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)){Unregister-ScheduledTask -TaskName $task -Confirm:$false}
}
