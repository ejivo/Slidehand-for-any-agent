param([switch]$Managed,[int]$Count=8,[string]$Candidate)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$version=(Get-Content -LiteralPath "$root/plugin.json" -Raw|ConvertFrom-Json).version
$dir=Join-Path $root "native/target/focus-$([guid]::NewGuid().ToString('N'))"
Expand-Archive -LiteralPath "$root/slidehand-lab-$version-win-x64.zip" -DestinationPath $dir
$exe=Join-Path $dir 'cu.exe'
if ($Candidate){Copy-Item -LiteralPath $Candidate -Destination $exe -Force}
$previous=$env:ACU_HOME
$env:ACU_HOME=Join-Path $dir 'state'
$task=$null
$apps=@()
$fixture=Join-Path $dir 'fixture.exe'
$compiler=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $compiler /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$fixture" "$PSScriptRoot\NativeInputFixture.cs"
if ($LASTEXITCODE){throw 'Fixture build failed'}
function Get-FixtureWindow($owner) {
    $list=(& $exe windows | ConvertFrom-Json).windows
    $found=@($list|Where-Object {$_.pid -eq $owner -and $_.title -eq 'ACU Input Test'})
    if ($found.Count -ne 1){throw 'Missing test window'}
    $found[0]
}
try {
    if ($Managed){
        $name=(& $exe host status | ConvertFrom-Json).host.task
        if (Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue){throw 'existing task'}
        $task=$name
        $reg=& "$dir/cu.ps1" host provision | ConvertFrom-Json
        if(!$reg.ok){throw $reg.error.message}
    }
    $start=& "$dir/cu.ps1" session start --agent-managed|ConvertFrom-Json
    if(!$start.ok){throw $start.error.message}
    foreach ($n in 0,1){
        $log=Join-Path $dir "test-$n.log"
        $app=(& $exe launch --path $fixture "--arg=$log"|ConvertFrom-Json).launched
        $apps+=Get-Process -Id $app.pid
        for($j=0;$j -lt 40 -and !(Test-Path -LiteralPath $log);$j++){Start-Sleep -Milliseconds 50}
        Start-Sleep -Milliseconds 180
    }
    $passed=0
    $transitions=0
    for($i=0;$i -lt $Count;$i++){
        $owner=$apps[$i%2].Id
        $target=Get-FixtureWindow $owner
        $watch=[Diagnostics.Stopwatch]::StartNew()
        $response=& $exe snapshot --activate --window $target.id --no-screenshot --no-text | ConvertFrom-Json
        $ms=$watch.ElapsedMilliseconds
        Start-Sleep -Milliseconds 50
        $after=Get-FixtureWindow $owner
        if ($response.ok -and $after.foreground -and $response.state.window.pid -eq $owner){
            $passed++
            if (!$target.foreground){$transitions++}
        }
        Write-Output "$($target.id) before=$($target.foreground) after=$($after.foreground) ms=$ms $($response.state.activation) $($response.error.code)"
    }
    Write-Output "Verified $passed/$Count, transitions $transitions"
    if ($passed -ne $Count -or $transitions -lt ($Count-1)){throw 'Focus regression'}
    $other=Get-FixtureWindow $apps[$Count%2].Id
    $plain=& $exe snapshot --window $other.id --no-screenshot --no-text | ConvertFrom-Json
    if(!$plain.ok -or $plain.state.window.foreground){throw 'Plain snapshot changed focus'}
    $guard=& $exe key --window $other.id --key right --foreground-only --no-refresh | ConvertFrom-Json
    if($guard.error.code -ne 'activation_failed' -or (Get-FixtureWindow $other.pid).foreground){throw 'Background input guard failed'}
    $batch=ConvertTo-Json -InputObject (,@('snapshot','--window',"$($other.id)",'--activate','--no-screenshot','--no-text')) -Depth 4 -Compress
    $result=& $exe batch --steps $batch | ConvertFrom-Json
    if(!$result.ok -or !(Get-FixtureWindow $other.pid).foreground){throw 'Batch activation failed'}
    Write-Output 'PASS plain observation, foreground-only guard and batch activation'
} finally {
    foreach ($app in $apps){if(!$app.HasExited){$app.Kill();[void]$app.WaitForExit(2000)}}
    try { & $exe session stop | Out-Null }
    finally {
        if ($task -and (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue)){Unregister-ScheduledTask -TaskName $task -Confirm:$false}
        $env:ACU_HOME=$previous
    }
}
