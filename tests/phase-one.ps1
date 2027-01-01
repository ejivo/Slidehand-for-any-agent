param([string]$Archive,[int]$Count=20)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
if (!$Archive) {$Archive="$root/../Slidehand-for-any-agent/slidehand-0.4.3-win-x64.zip"}
if ($Count -lt 1 -or $Count -gt 40) {throw 'Count must be 1..40'}
$base="$root/native/target/phase-$([guid]::NewGuid().ToString('N'))"
New-Item -ItemType Directory -Path $base | Out-Null
Write-Output $base
$exe="$base\fixture.exe"
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$exe" "$PSScriptRoot\UiaLab.cs"
if ($LASTEXITCODE) {throw 'fixture build failed'}
function Invoke-LabModel($prompt) {
    $body=@{model='deepseek-r1:8b';prompt=$prompt;raw=$true;stream=$false;format=@{type='object';properties=@{number=@{type='integer'}};required=@('number')};options=@{temperature=0;seed=42;num_ctx=2048;num_predict=20}} | ConvertTo-Json -Depth 8
    $r=Invoke-RestMethod http://127.0.0.1:11434/api/generate -Method Post -Body $body -ContentType application/json -TimeoutSec 150
    $script:turns++
    $script:tokens+=$r.prompt_eval_count
    ($r.response | ConvertFrom-Json).number
}
. "$PSScriptRoot/lab-rpc.ps1"
$old=$env:ACU_HOME
& cargo build --release --locked --manifest-path "$root/native/Cargo.toml"
if ($LASTEXITCODE) { throw 'Lab build failed' }
foreach($mode in 'stable','lab') {
    $folder="$base/$mode"
    Expand-Archive -LiteralPath $Archive -DestinationPath $folder
    if ($mode -eq 'lab') {Copy-Item -LiteralPath "$root/native/target/release/cu.exe" -Destination "$folder/cu.exe" -Force}
    $env:ACU_HOME=$folder
    $fixture=$null
    $client=$null
    try {
        $info=[Diagnostics.ProcessStartInfo]::new("$folder/cu.exe",'mcp')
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
        $warm=Invoke-LabTool acu_snapshot @{window=$window;controls=$true;activate=$true;find='LabButton99'}
        if (!$warm.ok) {throw $warm.error.message}
        foreach($n in 1..$Count){
            $id=10+(($n*17)%80)
            $before=@(Get-Content "$folder/received" -ErrorAction SilentlyContinue)
            $script:turns=0
            $script:tokens=0
            $treeTokens=0
            $sw=[Diagnostics.Stopwatch]::StartNew()
            $chosen=Invoke-LabModel "Extract the digits after LabButton as JSON number. Example LabButton41 -> {`"number`":41}. Task: activate LabButton$id once. Answer:"
            if ($chosen -ne $id) {throw "Model target mismatch $chosen vs $id"}
            $label="LabButton$chosen"
            $expected="Done$chosen"
            if ($mode -eq 'stable'){
                $shot=Invoke-LabTool acu_snapshot @{window=$window;controls=$true;find=$label}
                $rows=ConvertTo-Json -InputObject $shot.state.controls -Depth 5 -Compress
                $prior=$script:tokens
                $index=Invoke-LabModel "Return the FIRST field of the matching UIA row as JSON number. Example [[37,`"Button`",`"LabButton16`"]] -> {`"number`":37}. Find $label. Rows: $rows. Answer:"
                $treeTokens=$script:tokens-$prior
                $steps=@(@('perform','--window',"$window",'--foreground-only','--element',"$index",'--action','invoke','--observation-id',$shot.state.observation_id),@('snapshot','--window',"$window",'--no-screenshot','--find',$expected))
                $result=Invoke-LabTool acu_batch @{steps=$steps}
                $verified=$result.ok -and $result.batch.final.state.controls[0][2] -ceq $expected
            }else{
                $steps=(,@('invoke-button','--window',"$window",'--text',$label,'--expect-name',$expected))
                $result=Invoke-LabTool acu_batch @{steps=$steps}
                $verified=$result.ok -and $result.batch.final.verified
            }
            $elapsed=$sw.ElapsedMilliseconds
            $received=@(Get-Content "$folder/received" -ErrorAction SilentlyContinue | Select-Object -Skip $before.Count)
            $wrong=@($received|Where-Object {$_ -ne "$id"}).Count + [math]::Max(0,$received.Count-1)
            $row=[pscustomobject]@{mode=$mode;id=$id;success=($verified -and $received.Count -eq 1 -and !$wrong);wrong=$wrong;received=($received -join ',');turns=$script:turns;inputTokens=$script:tokens;treeRoundTokens=$treeTokens;ms=$elapsed;error=$result.error.code}
            $row | Export-Csv -Path "$base/results.csv" -Append
            $row|ConvertTo-Json -Compress
            if (!$row.success -and $Count -le 3){throw ($result|ConvertTo-Json -Depth 6)}
        }
        if ($mode -eq 'lab'){
            foreach($case in @(
                @('duplicate','98','ambiguous_label'),
                @('reset','999','element_not_found'),
                @('disable','99','element_not_targetable'),
                @('enable','99','outcome_unknown')
            )){
                $request=Join-Path $folder 'request'
                [IO.File]::WriteAllText($request,$case[0])
                for ($j=0;$j -lt 100 -and (Test-Path $request);$j++){ Start-Sleep -Milliseconds 20 }
                if (Test-Path $request){throw 'Fixture timed out'}
                $priorCount=@(Get-Content "$folder/received").Count
                $steps=(,@('invoke-button','--window',"$window",'--text',"LabButton$($case[1])",'--expect-name','Never','--wait-ms','150'))
                $result=Invoke-LabTool acu_batch @{steps=$steps}
                $added=@(Get-Content "$folder/received" | Select-Object -Skip $priorCount)
                if ($result.error.code -ne $case[2] -or ($added -join ',') -ne $(if ($case[0] -eq 'enable') {'99'}else{''})) {
                    throw "Guard failed $case $added $($result.error.code)"
                }
                "Verified $($case[2]) clicks=$($added.Count)"
            }
        }
    } finally {
        if ($fixture -and !$fixture.HasExited){$fixture.Kill()}
        if ($client -and !$client.HasExited){$client.StandardInput.Close();if (!$client.WaitForExit(5000)){$client.Kill()}}
        $env:ACU_HOME=$old
    }
}
& "$PSScriptRoot/phase-summary.ps1" -Csv "$base/results.csv"
