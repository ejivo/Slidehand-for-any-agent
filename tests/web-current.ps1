#requires -Version 7.0
param([switch]$TimerOnly,[switch]$EventWait,[switch]$Cached,[switch]$Dense,[switch]$Accessible,[switch]$ReadOnly,[switch]$Managed,[switch]$Compare,[switch]$NetTest,[switch]$Live,[switch]$Escape,[switch]$Tab,[switch]$Navigation,[switch]$Chinese,[switch]$Controller,[switch]$Physical,[switch]$Chain,[ValidateSet('unknown','cancel','disconnect')][string]$ChainStop,[switch]$Rare,[ValidateRange(1,[long]::MaxValue)][long]$FlightWindow,[switch]$LocalFlight,[switch]$Cover,[switch]$CheckBackground,[ValidateRange(1,50)][int]$Rounds=1,[string]$MainZip="$PSScriptRoot/../../Slidehand-for-any-agent/slidehand-0.4.4-win-x64.zip")
$ErrorActionPreference='Stop'
if ($TimerOnly -and !$EventWait) {throw 'TimerOnly requires EventWait'}
if ($EventWait) {
    if ($ReadOnly -or $Escape) {throw 'EventWait uses local input and a dedicated cancellation check'}
    $Cached=$Dense=$true
}
if ($Cached) {
    if ($Controller -or $Physical -or $Chain -or $ChainStop -or $FlightWindow -or $LocalFlight -or $NetTest) {throw 'Cached requires a standalone foreground fixture'}
    $Live=$true
}
if ($Dense) {
    if ($FlightWindow -or $Physical -or $LocalFlight -or $Chinese -or $Rare -or $Chain -or $Navigation -or $NetTest) {throw 'Dense requires the local web fixture'}
    $Live=$true
}
if ($Physical) {
    if ($ReadOnly -or $FlightWindow -or $LocalFlight -or $Chain -or $ChainStop -or $Chinese -or $Rare -or $Navigation -or $NetTest -or $Compare -or $CheckBackground) {throw '物理输入测试只能使用独立的本地键鼠测试页'}
    $Controller=$Tab=$true
}
if ($ChainStop) {$Chain=$true}
if ($Chain) {
    if ($Rare) {throw 'Invalid chain fixture'}
    $Controller=$true
    $Chinese=$true
}
if ($Controller) {
    if ($NetTest) {throw 'Controller requires Live mode'}
    $Live=$true
}
if ($Rare) {$Chinese=$true}
if ($Chinese) {
    if ($Compare -or $NetTest -or $Navigation -or $ReadOnly) {throw '中文压力测试参数冲突'}
    $Live=$Tab=$true
}
if ($Navigation -and (!$Live -or $ReadOnly -or $NetTest)) {throw 'Navigation requires -Live and writable fixture'}
$root=Split-Path $PSScriptRoot
$base="$root\native\target"
$temp=Join-Path $base "web-$([guid]::NewGuid().ToString('N'))"
$lab="$base\release\cu.exe"
if (Test-Path -LiteralPath "$root/lab.exe") {
    $lab="$root/lab.exe"
    $base=[IO.Path]::GetTempPath().TrimEnd('\')
    $temp=Join-Path $base "web-$([guid]::NewGuid().ToString('N'))"
}
$main="$temp\main"
$old=$env:ACU_HOME
$env:ACU_HOME="$temp\state"
if ($LocalFlight -and ($FlightWindow -or $Chinese -or $Navigation)) {throw 'Invalid local flight test'}
$edge=$null
$coverForm=$null
if ($Cover -and !$LocalFlight) {throw 'Cover requires LocalFlight'}
$task=$null
if ($FlightWindow) {
    if ($Chinese -or $Navigation -or $Compare -or $NetTest -or $Escape) {throw 'Invalid flight mode'}
    $Live=$ReadOnly=$true
}
try {
    Expand-Archive -LiteralPath $MainZip -DestinationPath $main
    $cu="$main\cu.exe"
    $version=(Get-Content -LiteralPath "$main/plugin.json" -Raw | ConvertFrom-Json).version
    $legacy=$Controller -and $version -eq '0.4.4'
    if ($legacy) {
        $adapter="$root/host-0.4.4.ps1"
        if (!(Test-Path -LiteralPath "$root/lab.exe")) {
            $adapter="$temp/host-0.4.4.ps1"
            Copy-Item -LiteralPath "$base/release/host-0.4.4.ps1" -Destination $adapter
            Copy-Item -LiteralPath "$root/web-live.ps1" -Destination $temp
        }
        if (!(Test-Path -LiteralPath $adapter -PathType Leaf)) {throw '缺少 0.4.4 兼容入口，请先构建 Lab'}
        Write-Host '使用原版 0.4.4 主包和 Lab 随包兼容入口'
    } elseif ($Controller) {
        if (!(Test-Path -LiteralPath "$main/lab-host.ps1" -PathType Leaf)) {throw '主包缺少控制器'}
        function Assert-LabRejected([string]$reason) {
            try { & "$main/cu.ps1" lab --window 123 }
            catch {
                if ($_.Exception.Message -ne $reason) {throw}
                return
            }
            throw "主包未拦截 $reason"
        }
        Assert-LabRejected 'lab_not_installed'
        [void][IO.Directory]::CreateDirectory("$main/lab-web")
        [IO.File]::WriteAllText("$main/lab-web/web-live.ps1","throw 'unexpected_provider_execution'")
        Assert-LabRejected 'lab_incompatible'
        Copy-Item -LiteralPath "$root/web-live.ps1" -Destination "$main/lab-web/web-live.ps1"
        Write-Host '已验证主包拒绝缺失和不匹配的 Lab 组件'
    }
    if ($Managed) {
        $name=(& $cu host status | ConvertFrom-Json).host.task
        if (!$name -or (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue)){throw 'Existing task'}
        $provision=& "$main/cu.ps1" host provision | ConvertFrom-Json
        if (!$provision.ok){throw $provision.error.message}
        $task=$name
        $started=& "$main/cu.ps1" host start | ConvertFrom-Json
        if (!$started.host.active){throw "No host $($started.error.message)"}
    }
    if ($FlightWindow) {
        $id=$FlightWindow
        $win=(& $cu windows | ConvertFrom-Json).windows | Where-Object {$_.id -eq $id -and !$_.minimized -and $_.class_name -like 'Chrome_WidgetWin_*'}
        if (!$win) {throw 'Expected an existing, non-minimized browser window'}
        $background=!$win.foreground
        $elapsed=[Diagnostics.Stopwatch]::StartNew()
    } else {
        $page=[uri]::new((Get-Item "$PSScriptRoot/web.html").FullName)
        if ($Dense) { $page=[uri]::new($page.AbsoluteUri+'?dense') }
        if ($Navigation) {$page=[uri]::new((Get-Item "$PSScriptRoot/web-list.html").FullName)}
        $titlePattern='*Slidehand Lab Web Fixture*'
        if ($Physical) {$page=[uri]::new((Get-Item "$PSScriptRoot/web-input.html").FullName)}
        if ($Chinese) {
            $page=[uri]::new((Get-Item "$PSScriptRoot/web-zh.html").FullName)
            $titlePattern='*中文压力测试｜工单大厅*'
            if ($Rare) {
                $page=[uri]::new((Get-Item "$PSScriptRoot/web-rare.html").FullName)
                $titlePattern='*中文压力测试｜生僻字核验*'
            }
        }
        if ($LocalFlight) {
            $page=[uri]::new((Get-Item "$PSScriptRoot/flight-local.html").FullName)
            $titlePattern='*本地航班读取测试 1*'
        }
        $flags=@("--user-data-dir=`"$temp\profile`"",'--guest','--no-first-run','--no-default-browser-check',"--app=$($page.AbsoluteUri)")
        if ($Accessible) {$flags+='--force-renderer-accessibility'}
        if ($Tab) {$flags=@($flags | Where-Object {$_ -notlike '--app=*'})+@('--new-window',$page.AbsoluteUri)}
        $edge=Start-Process -FilePath 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe' -ArgumentList $flags -PassThru
        if ($LocalFlight) {Start-Sleep -Milliseconds 2200}
        for ($n=0;$n -lt 50;$n++) {
            if ($edge.HasExited) {
                $restarted=Get-CimInstance Win32_Process -Filter "Name='msedge.exe'" | Where-Object { $_.CommandLine.Contains("$temp\profile") -and $_.CommandLine.Contains($page.AbsoluteUri) -and !$_.CommandLine.Contains('--type=') } | Select-Object -First 1
                if ($restarted) {$edge=Get-Process -Id $restarted.ProcessId}
            }
            $win=(& $cu windows | ConvertFrom-Json).windows | Where-Object {$_.pid -eq $edge.Id -and $_.title -like $titlePattern} | Select-Object -First 1
            if ($win) {break}
            Start-Sleep -Milliseconds 160
        }
        if (!$win) {throw 'Edge fixture missing'}
        $id=$win.id
        if ($LocalFlight) {Write-Host "Selected id=$id pid=$($win.pid) class=$($win.class_name) foreground=$($win.foreground)"}
    }
    if ($LocalFlight) {
        if ($Cover) {
            Add-Type -AssemblyName System.Windows.Forms
            $coverForm=[Windows.Forms.Form]::new()
            $coverForm.Text='Slidehand 后台读取测试'
            $coverForm.Show()
            $coverForm.Activate()
            [Windows.Forms.Application]::DoEvents()
            if (!$coverForm.ContainsFocus) {throw 'Test cover did not receive focus'}
        }
        $options=@()
        if ($Cover) {$options+='-CheckBackground'}
        if ($Controller) {$options+='-Controller'}
        & "$PSHOME/pwsh.exe" -NoProfile -File $PSCommandPath -MainZip $MainZip -FlightWindow $id -Rounds 3 @options
        if ($LASTEXITCODE) {throw 'Attachment failed'}
        $retained=(& $cu windows | ConvertFrom-Json).windows | Where-Object {$_.id -eq $id -and $_.pid -eq $edge.Id -and $_.title -like $titlePattern}
        if (!$retained) {throw 'Window closed or reloaded'}
        if ($Cover -and !$coverForm.ContainsFocus) {throw 'Lost cover focus'}
        Write-Host 'Same window retained with one page load'
        return
    }
    $null=& $cu session start
    if (!$FlightWindow) {
        Start-Sleep -Milliseconds 1500
        for ($i=0;$i -lt 4;$i++) {
            $activation=& $cu snapshot --window $id --activate --fast --llm | ConvertFrom-Json
            if ($activation.ok) {break}
            Start-Sleep -Milliseconds 300
        }
        if (!$activation.ok) {
            (& $cu windows | ConvertFrom-Json).windows | Where-Object {$_.pid -eq $edge.Id} | Select-Object id,foreground,minimized,class_name
            throw "Activation failed $($activation.error.message)"
        }
    }
    if ($Compare) {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        foreach ($trial in 1..3) {
            $timer=[Diagnostics.Stopwatch]::StartNew()
            try {
                $element=[Windows.Automation.AutomationElement]::FromHandle([IntPtr]$id)
                $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'Run test')
                $btn=$element.FindFirst([Windows.Automation.TreeScope]::Descendants,$condition)
                Write-Host "PS UIA $($timer.ElapsedMilliseconds) ms found=$([bool]$btn)"
            } catch {Write-Host $_.Exception.Message}
            $timer.Restart()
            $tree=& $cu snapshot --window $id --no-screenshot | ConvertFrom-Json
            Write-Host "Main UIA managed=$Managed $($timer.ElapsedMilliseconds) ms nodes=$($tree.state.uia.elements.Count) found=$($tree.state.uia.elements.name -contains 'Run test')"
        }
    }
    if ($Live) {
        $samples=@{chain=[Collections.Generic.List[long]]::new();scan=[Collections.Generic.List[long]]::new();invoke=[Collections.Generic.List[long]]::new();read=[Collections.Generic.List[long]]::new()}
        $psi=[Diagnostics.ProcessStartInfo]::new('pwsh')
        $psi.UseShellExecute=$false
        $psi.CreateNoWindow=$true
        $psi.RedirectStandardInput=$psi.RedirectStandardOutput=$true
        $psi.StandardInputEncoding=$psi.StandardOutputEncoding=[Text.UTF8Encoding]::new($false)
        $arguments=if ($legacy) { @('-NoProfile','-File',$adapter,'-LegacyMain',$main,'-Window',"$id") }
            elseif ($Controller) { @('-NoProfile','-File',"$main/cu.ps1",'lab','--window',"$id") }
            elseif ($Cached) { @('-NoProfile','-File',"$root/web-cached.ps1",'-Main',$main,'-Window',"$id") }
            else { @('-NoProfile','-File',"$root/web-live.ps1",'-Main',$main,'-Window',"$id") }
        foreach ($arg in $arguments) {$psi.ArgumentList.Add($arg)}
        if ($TimerOnly) {$psi.ArgumentList.Add('-TimerOnly')}
        if ($FlightWindow -and $background) {
            $psi.ArgumentList.Add($(if ($Controller -and !$legacy) {'--read-only-pid'} else {'-ReadOnlyPid'}))
            $psi.ArgumentList.Add("$($win.pid)")
        }
        function Send-Web($request) {
            $watch=[Diagnostics.Stopwatch]::StartNew()
            $worker.StandardInput.WriteLine(($request | ConvertTo-Json -Compress -Depth 6))
            $reply=$worker.StandardOutput.ReadLineAsync()
            $budget=if ($request.op -eq 'chain') {35000} else {7000}
            if (!$reply.Wait($budget) -or !$reply.Result) {throw 'No live response'}
            $r=$reply.Result | ConvertFrom-Json
            if ($r.ok) {$samples[$request.op].Add($watch.ElapsedMilliseconds)}
            if ($Rounds -eq 1 -or (!$r.ok -and $r.error -ne 'stale_observation')) {Write-Host "$($request.op) $($watch.ElapsedMilliseconds) ms $($r.error) $($r.label)"}
            $r
        }
        $worker=[Diagnostics.Process]::Start($psi)
        try {
            if ($FlightWindow) {
                if ($CheckBackground) {
                    if (!$background) {throw 'Expected background mode'}
                    foreach ($op in 'invoke','scan','read','chain') {
                        if ((Send-Web @{op=$op}).error -ne 'read_only') {throw 'Read-only guard failed'}
                    }
                }
                . "$PSScriptRoot/flight.ps1"
                return
            } elseif ($EventWait) {
                $initial=Send-Web @{op='scan';wait_for='Item 51';timeout_ms=0}
                if (!$initial.ok -or $initial.controls.Count -ne 1 -or $initial.controls[0][2] -cne 'Item 51' -or !$initial.partial) {throw "Target missing $($initial.error)"}
                if ((Send-Web @{op='scan';wait_for='Missing';timeout_ms=180}).error -ne 'target_timeout') {throw 'Timeout failed'}
                if ((Send-Web @{op='invoke';observation_id=$initial.observation_id;index=0;text='Item 51';expect='Unexpected'}).error -ne 'stale_observation') {throw 'Expired scan accepted'}
                if ((Send-Web @{op='scan';wait_for='Item 51';timeout_ms=-1}).error -ne 'invalid_wait') {throw 'Invalid wait accepted'}
                $start=Send-Web @{op='scan';wait_for='Run test'}
                $action=Send-Web @{op='invoke';observation_id=$start.observation_id;index=0;text='Run test';expect='Complete'}
                if (!$action.verified) {throw "Action failed $($action.error)"}
                $result=Send-Web @{op='scan';wait_for='加载完成';timeout_ms=2500}
                if (!$result.ok -or $result.controls[0][2] -cne '加载完成') {throw "Wait failed $($result.error)"}
                Write-Host "Delayed control $($result.wait | ConvertTo-Json -Compress)"
                if ($TimerOnly -and ($result.wait.events -ne 0 -or $result.wait.wake -ne 'timer')) {throw 'Timer fallback failed'}
                if (!$TimerOnly -and $result.wait.events -lt 1) {throw 'No change notifications received'}
                if ((Send-Web @{op='scan';wait_for='Duplicate'}).error -ne 'ambiguous_label') {throw 'Duplicate allowed'}
                $worker.StandardInput.WriteLine('{"op":"scan","wait_for":"Missing","timeout_ms":5000}')
                Start-Sleep -Milliseconds 180
                $timer=[Diagnostics.Stopwatch]::StartNew()
                [IO.File]::WriteAllText("$env:ACU_HOME/rust-session/cancel",'esc')
                if (!$worker.WaitForExit(2000)) {throw 'Cancel failed'}
                Write-Host "Wait cancelled, worker exit $($timer.ElapsedMilliseconds) ms"
                return
            } elseif ($Physical) {
                $s=Send-Web @{op='scan'}
                $row=$s.controls | Where-Object {$_[2] -ceq '开始核验'}
                if (!$row) {throw "Fixture not found $($s.error)"}
                $r=Send-Web @{op='chain';observation_id=$s.observation_id;index=$row[0];steps=@(
                    @{text='开始核验';input='mouse';expect='确认回车'}
                    @{text='确认回车';input='enter';expect='确认空格'}
                    @{text='确认空格';input='space';expect='三步通过'}
                )}
                if (!$r.verified -or ($r.inputs -join ',') -ne 'mouse,enter,space') {
                    $actual=Send-Web @{op='scan'}
                    throw "Input failed $($r | ConvertTo-Json -Compress) $($actual.controls | ConvertTo-Json -Compress)"
                }
                Write-Host 'Mouse, Enter and Space verified'
                return
            } elseif ($Chain) {
                . "$PSScriptRoot/web-chain.ps1"
                if ($ChainStop) {return}
            } elseif ($Rare) {
                . "$PSScriptRoot/web-rare.ps1"
            } elseif ($Chinese) {
                . "$PSScriptRoot/web-zh.ps1"
            } elseif ($Navigation) {
                foreach ($round in 1..$Rounds) {
                    $scan=Send-Web @{op='scan'}
                    $duplicates=@($scan.controls | Where-Object {$_[2] -eq 'Details'})
                    if ($duplicates.Count -ne 2) {throw 'Expected two Details buttons'}
                    $bad=@{op='invoke';observation_id=$scan.observation_id;index=$duplicates[0][0];text='Details';expect='Wrong'}
                    if ((Send-Web $bad).error -ne 'ambiguous_label') {throw 'Duplicate accepted'}
                    foreach ($step in @(@('Open order','Confirm','Order'),@('Confirm','Confirmed',''),@('Return to list','Open order','List'))) {
                        $rows=@($scan.controls | Where-Object {$_[2] -ceq $step[0]})
                        if ($rows.Count -ne 1) {throw "Missing $($step[0])"}
                        $req=@{op='invoke';observation_id=$scan.observation_id;index=$rows[0][0];text=$step[0];expect=$step[1]}
                        if ($step[2]) {$req.expect_title="Slidehand Lab Web Fixture - $($step[2])"}
                        $result=Send-Web $req
                        if (!$result.verified -or $result.navigated -ne [bool]$step[2]) {throw "Unverified $($step[0]) $($result.error)"}
                        $scan=Send-Web @{op='scan'}
                        if ((Send-Web $req).error -ne 'stale_observation') {throw 'Replay accepted'}
                    }
                }
            } else {
            $pairs=[Collections.Generic.List[object]]::new()
            foreach ($labels in @(@('Run test','Complete'),@('Check link','Visited'))) {
                for ($j=0;$j -lt $Rounds;$j++) {
                    $index=if ($ReadOnly) {0} else {$j%2}
                    $pairs.Add(@($labels[$index],$labels[1-$index]))
                }
            }
            foreach ($pair in $pairs) {
                $scan=Send-Web @{op='scan'}
                if (!$scan.ok) {throw $scan.error}
                $row=$scan.controls | Where-Object {$_[2] -eq $pair[0]}
                if (!$row -or $scan.controls.Count -ne $(if ($Dense) {40} else {2})) {throw "Incorrect selection $($scan.controls.Count)"}
                if ($Dense) {
                    if (!$scan.partial) {throw 'Truncation missing'}
                    foreach ($idx in 2..39) {
                        if ($scan.controls[$idx][2] -cne "Item $idx") {throw "Incorrect order at $idx"}
                    }
                }
                $req=@{op='invoke';observation_id=$scan.observation_id;index=$row[0];text='wrong';expect=$pair[1]}
                if ((Send-Web $req).error -ne 'stale_observation') {throw 'Wrong label accepted'}
                if ($ReadOnly) {continue}
                $req.text=$pair[0]
                if (!(Send-Web $req).verified) {throw 'Dispatch failed'}
                if ((Send-Web $req).error -ne 'stale_observation') {throw 'Replay accepted'}
            }
            }
            Write-Host "First scan $($samples.scan[0]) ms"
            $samples.scan.RemoveAt(0)
            foreach ($op in 'scan','invoke','chain') {
                $times=@($samples[$op] | Sort-Object)
                if ($times.Count) {Write-Host "$op n=$($times.Count) median=$($times[[math]::Ceiling($times.Count*0.50)-1]) p95=$($times[[math]::Ceiling($times.Count*0.95)-1]) max=$($times[-1]) ms"}
            }
            if ($Escape) {
                $timer=[Diagnostics.Stopwatch]::StartNew()
                [IO.File]::WriteAllText("$env:ACU_HOME/rust-session/cancel",'esc')
                if (!$worker.WaitForExit(2000)) {throw 'Worker survived cancel'}
                Write-Host "Cancel exit $($timer.ElapsedMilliseconds) ms"
            }
        } finally {
            $worker.StandardInput.Close()
            if (!$worker.WaitForExit(2000)) {$worker.Kill()
                throw 'Worker did not exit'}
        }
        return
    }
    if ($NetTest) {
        Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
        $element=[Windows.Automation.AutomationElement]::FromHandle([IntPtr]$id)
        $condition=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::Document)
        $scope=[Windows.Automation.TreeScope]::Descendants
        for ($i=0;$i -lt 15;$i++){
            $docs=$element.FindAll($scope,$condition)
            if ($docs.Count) {break}
            Start-Sleep -Milliseconds 50
        }
        if ($docs.Count -ne 1) {throw "Documents $($docs.Count)"}
        foreach ($pair in @(@('Run test','Complete'),@('Check link','Visited'))) {
            $timer=[Diagnostics.Stopwatch]::StartNew()
            $find=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$pair[0])
            $btn=$docs[0].FindFirst($scope,$find)
            Write-Host "$($btn.Current.ControlType.ProgrammaticName) $($timer.ElapsedMilliseconds) ms"
            if ($ReadOnly) {continue}
            if (!$btn -or (Test-Path "$env:ACU_HOME/rust-session/cancel")) {throw 'Stopped'}
            $btn.GetCurrentPattern([Windows.Automation.InvokePattern]::Pattern).Invoke()
            $next=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,$pair[1])
            while (!$docs[0].FindFirst($scope,$next)) {
                if ($timer.ElapsedMilliseconds -gt 2000){throw 'Missing result'}
                Start-Sleep -Milliseconds 20
            }
            Write-Host "$($pair[1]) confirmed in $($timer.ElapsedMilliseconds) ms"
        }
        return
    }
    function Read-LabWeb {
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $s=& $lab web scan --main $main --window $id | ConvertFrom-Json
        Write-Host "Scan $($timer.ElapsedMilliseconds) ms $($s.source) $($s.reason) IA2=$($s.ia2_available)"
        if (!$s.ok -or $s.source -notin 'uia','ocr') {
            Write-Host "Fixture visible: $(($s | ConvertTo-Json -Depth 12) -match 'Run test|Check link')"
            $raw=& $cu snapshot --window $id --no-screenshot | ConvertFrom-Json
            $raw.state.uia.elements | Group-Object control_type | Select-Object Name,Count | Out-Host
            $raw.state.uia.elements | Where-Object { $_.control_type -eq 'Document' -or $_.name -eq 'Run test' } | Select-Object control_type,offscreen,rect | Out-Host
            throw "Scan failed $($s.error.message)"
        }
        $s
    }
    $s=Read-LabWeb
    foreach ($pair in @(@('Run test','Complete'),@('Check link','Visited'))) {
        $row=$s.controls | Where-Object {$_[2] -eq $pair[0]}
        if (!$row -or ($s.source -eq 'uia' -and $s.controls.Count -ne 2)) {throw "Unexpected controls $($s.controls | ConvertTo-Json -Compress)"}
        $op=if($s.source -eq 'uia'){'invoke'}else{'click-text'}
        $params=@('web',$op,'--main',$main,'--window',$id,'--observation-id',$s.observation_id,'--index',$row[0],'--text')
        $wrong=& $lab @params 'wrong' | ConvertFrom-Json
        if ($wrong.error.code -ne 'stale_observation') {throw "Wrong target $($wrong.error.message)"}
        if ($ReadOnly) {
            $s=Read-LabWeb
            $expired=& $lab @params $pair[0] --dry-run | ConvertFrom-Json
            if ($expired.error.code -ne 'stale_observation') {throw 'Expired scan accepted'}
            $params[7]=$s.observation_id
            $preview=& $lab @params $pair[0] --dry-run | ConvertFrom-Json
            for ($retry=0;$retry -lt 2 -and $preview.error.code -eq 'frame_changed';$retry++) {
                Start-Sleep -Milliseconds 400
                $s=Read-LabWeb
                $params[7]=$s.observation_id
                $preview=& $lab @params $pair[0] --dry-run | ConvertFrom-Json
            }
            if (!$preview.ready -or $preview.dispatched) {throw "Preflight failed $($preview.error.message)"}
            continue
        }
        $hit=& $lab @params $pair[0] | ConvertFrom-Json
        if ($hit.error.code -eq 'frame_changed') {
            $s=Read-LabWeb
            $params[7]=$s.observation_id
            $hit=& $lab @params $pair[0] | ConvertFrom-Json
        }
        if (!$hit.dispatched) {throw "Invoke failed $($hit.error.message)"}
        $twice=& $lab @params $pair[0] | ConvertFrom-Json
        if ($twice.error.code -ne 'no_observation') {throw 'Replay guard failed'}
        $s=Read-LabWeb
        if (!($s.controls | Where-Object {$_[2] -eq $pair[1]})) {throw 'Missing result'}
    }
    if ($ReadOnly) {'Edge button and link preflight, wrong label and expired observation passed'}
    else {'Edge button, link, wrong label and replay guards passed'}
} finally {
    if ($coverForm) {$coverForm.Dispose()}
    if ($cu -and (Test-Path "$env:ACU_HOME/rust-session")) {$null=& $cu session stop}
    if ($task) {
        $null=& $cu host stop
        Unregister-ScheduledTask -TaskName $task -Confirm:$false
    }
    if (!$FlightWindow -and $edge -and !$edge.HasExited) {
        [void]$edge.CloseMainWindow()
        if (!$edge.WaitForExit(2500)) {$edge.Kill($true)}
        Start-Sleep -Milliseconds 500
    }
    $env:ACU_HOME=$old
    if ([IO.Path]::GetDirectoryName($temp) -eq $base -and (Split-Path $temp -Leaf) -match '^web-[a-f0-9]{32}$') {Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction Continue}
}
