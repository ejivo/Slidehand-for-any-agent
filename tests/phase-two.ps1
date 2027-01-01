$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
foreach($project in 'native','overlay-src'){
    & cargo build --release --locked --manifest-path "$root/$project/Cargo.toml"
    if ($LASTEXITCODE) {throw 'Rust build failed'}
}
$base=Join-Path $root "native/target/chain-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path "$base/bin" | Out-Null
Copy-Item "$root/native/target/release/cu.exe" $base
Copy-Item "$root/overlay-src/target/release/cu-overlay.exe" "$base/bin"
$exe="$base\fixture.exe"
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$exe" "$PSScriptRoot\UiaLab.cs"
if ($LASTEXITCODE) {throw 'Fixture build failed'}
. "$PSScriptRoot/lab-rpc.ps1"
$old=$env:ACU_HOME
$oldChain=$env:SLIDEHAND_CHAIN
foreach ($case in 'editor','success','replace','ambiguous','ready','move','timeout','invalid','cancel'){
    $folder=Join-Path $base $case
    New-Item -ItemType Directory -Path $folder | Out-Null
    $env:ACU_HOME=$folder
    $env:SLIDEHAND_CHAIN=$case
    $client=$null
    $fixture=$null
    try{
        $info=[Diagnostics.ProcessStartInfo]::new("$base/cu.exe",'mcp')
        $info.RedirectStandardInput=$true
        $info.RedirectStandardOutput=$true
        $info.UseShellExecute=$false
        $info.CreateNoWindow=$true
        $info.StandardInputEncoding=[Text.UTF8Encoding]::new($false)
        $client=[Diagnostics.Process]::Start($info)
        Invoke-LabRpc initialize @{protocolVersion='2025-06-18';capabilities=@{}}
        $client.StandardInput.WriteLine('{"jsonrpc":"2.0","method":"notifications/initialized"}')
        $start=Invoke-LabTool acu_session @{action='start'}
        if (!$start.ok) {throw $start.error.message}
        $fixture=[Diagnostics.Process]::Start($exe)
        for($i=0;$i -lt 80 -and !(Test-Path "$folder/hwnd");$i++){Start-Sleep -Milliseconds 40}
        $window=[long](Get-Content "$folder/hwnd" -Raw)
        $warm=Invoke-LabTool acu_snapshot @{window=$window;controls=$true;activate=$true;find='Address'}
        if (!$warm.ok) {throw $warm.error.message}

        $steps=@(
            @('invoke-button','--window',"$window",'--text','Open','--expect-ready','Next'),
            @('invoke-button','--window',"$window",'--text','Next','--expect-ready','Finish','--wait-ms','700'),
            @('invoke-button','--window',"$window",'--text','Finish','--expect-name','Done')
        )
        if ($case -eq 'invalid') {$steps[2][4]='Other'}
        if ($case -in 'move','cancel') {$steps[1]+=@('--action-gap-ms','1000')}
        if ($case -eq 'editor'){
            $field=$warm.state.controls[0][0]
            $steps=@(
                @('click','--window',"$window",'--element',"$field"),
                @('type','--window',"$window",'--text','example.test'),
                @('key','--window',"$window",'--key','enter','--expect-ready','Next'),
                @('invoke-button','--window',"$window",'--text','Next','--expect-ready','Finish')
            )
        }
        $sw=[Diagnostics.Stopwatch]::StartNew()
        if ($case -eq 'cancel'){
            $req=@{jsonrpc='2.0';id=2;method='tools/call';params=@{name='acu_batch';arguments=@{steps=$steps}}}
            $client.StandardInput.WriteLine(($req|ConvertTo-Json -Depth 10 -Compress))
            $messages=foreach($i in 1..2){
                $read=$client.StandardOutput.ReadLineAsync()
                if (!$read.Wait(5000)){throw 'Missing cancellation signal'}
                $read.Result | ConvertFrom-Json
            }
            $notice=$messages|Where-Object method -eq 'notifications/message'
            if ($notice.params.data.code -ne 'user_cancelled'){throw 'Missing cancellation notification'}
            $result=($messages|Where-Object id -eq 2).result.content[0].text | ConvertFrom-Json
        } else {
            $result=Invoke-LabTool acu_batch @{steps=$steps}
        }
        $elapsed=$sw.ElapsedMilliseconds
        if ($case -eq 'success' -and $elapsed -ge 1800){throw 'Unexpected fixed delays'}
        if ($case -eq 'editor'){
            if (!$result.ok){throw ($result|ConvertTo-Json -Depth 6)}
            $times=[long[]](Get-Content "$folder/times")
            $gaps=foreach($i in 1..3){$times[$i]-$times[$i-1]}
            if ($times.Count -ne 4 -or $gaps[0] -ge 900 -or $gaps[1] -ge 900 -or $gaps[2] -lt 1300){throw "Editor timing $times"}
            "Click to input, input to Enter, Enter to next (ms): $gaps"
            continue
        }
        Start-Sleep -Milliseconds 120
        $log=[string](Get-Content "$folder/received" -Raw -ErrorAction SilentlyContinue)
        $actual="$log|$($result.error.code)|$($result.batch.verified -join ',')"
        $expected=@{success='ABC||1,2,3';ready='|already_ready|';move='A|stale_observation|1';timeout='AB|outcome_unknown|1';invalid='|invalid_chain|';cancel='A|user_cancelled|1'}
        $expected.replace='ABC||1,2,3'
        $expected.ambiguous='A|outcome_unknown|'
        if ($actual -cne $expected[$case]){throw "$case $actual $($result|ConvertTo-Json -Depth 6)"}
        if ($case -eq 'timeout' -and $result.error.retryable -ne $false){throw 'Retry must be blocked'}
        "$case $actual ${elapsed}ms"
    } finally {
        if ($fixture -and !$fixture.HasExited){$fixture.Kill()}
        if ($client -and !$client.HasExited){$client.StandardInput.Close();if (!$client.WaitForExit(5000)){$client.Kill()}}
        $env:ACU_HOME=$old
        $env:SLIDEHAND_CHAIN=$oldChain
    }
}
