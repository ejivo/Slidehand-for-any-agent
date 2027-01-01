#requires -Version 7.4
param([string]$MainZip="$PSScriptRoot/../../Slidehand-for-any-agent/slidehand-0.4.5-win-x64.zip",[switch]$PointerOnly,[string]$Candidate)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$lab=if (Test-Path "$root/lab.exe") {"$root/lab.exe"} else {"$root/native/target/release/cu.exe"}
$base=if (Test-Path "$root/native/target") {(Resolve-Path "$root/native/target").Path} else {$root}
$dir=Join-Path $base "Slidehand-App-$([guid]::NewGuid().ToString('N'))"
$old=$env:ACU_HOME
$env:ACU_HOME="$dir/state"
$main="$dir/main"
$cu="$main/cu.exe"
$log="$dir/test.log"
$proc=$null
function Submit-Plan($steps,$stamp,$mode='run',$route='',$preview=0){
    $options=if ($route){@('--pointer',$route)}else{@()}
    if ($preview){$options=@($options)+@('--preview',$preview)}
    $req=@{window=[long]$window;observation_id=$stamp;steps=$steps}
    $r=$req | ConvertTo-Json -Compress -Depth 8 | & $lab desktop $mode --main $main @options | ConvertFrom-Json
    if (!$r) {throw 'Missing response'}
    $r
}
function Read-Window {
    $r=& $cu snapshot --window $window --activate --fast --llm | ConvertFrom-Json
    if (!$r.ok) {throw $r.error.code}
    $r.state.observation_id
}
try {
    Expand-Archive -LiteralPath $MainZip -DestinationPath $main
    if ($Candidate) { Copy-Item -LiteralPath $Candidate -Destination $cu -Force }
    & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$dir\test.exe" "$PSScriptRoot\NativeInputFixture.cs"
    if ($LASTEXITCODE) {throw 'Fixture compilation failed'}
    $session=& $cu session start | ConvertFrom-Json
    if (!$session.ok){throw $session.error.code}
    $proc=Start-Process "$dir/test.exe" -ArgumentList @("""$log""",'--desktop') -PassThru -NoNewWindow
    for ($i=0;$i -lt 100;$i++){
        if ((Test-Path $log) -and (Select-String -Path $log -Pattern '^ready$' -Quiet)){break}
        Start-Sleep -Milliseconds 60
    }
    $window=(& $cu windows | ConvertFrom-Json).windows | Where-Object {$_.pid -eq $proc.Id -and $_.title -eq 'ACU Input Test'} | Select-Object -First 1 -ExpandProperty id
    if (!$window){throw 'Window not found'}
    $state=(& $cu snapshot --window $window --activate | ConvertFrom-Json).state
    $field=$state.uia.elements | Where-Object control_type -eq 'Edit' | Select-Object -First 1
    if (!$field) {throw 'Editor not found'}
    $x=[int]($field.rect[0]+$field.rect[2]/2-$state.screenshot.origin_x)
    $y=[int]($field.rect[1]+$field.rect[3]/2-$state.screenshot.origin_y)
    $stamp=$state.observation_id
    $click=@{op='click';x=$x;y=$y}
    $steps=@($click,@{op='type';text='Hello'},@{op='key';key='shift+home'},@{op='type';text='本地操作'})
    $plan=Submit-Plan $steps $stamp plan
    if ($plan.arguments.steps.Count -ne 4 -or $plan.tool -ne 'acu_batch'){throw 'Bad MCP plan'}
    $bad=Submit-Plan @($click,@{op='unknown'}) $stamp
    if ($bad.ok -or (Select-String -Path $log -Pattern 'entry-click' -Quiet)){throw 'Missing preflight'}
    $stale=Submit-Plan $steps 'stale'
    if ($stale.error.code -ne 'stale_observation'){throw ($stale|ConvertTo-Json -Depth 6)}
    $moves=@{op='move';x=($x-60);y=$y}
    $clicks=0
    foreach($route in 'auto','powershell'){
        $r=Submit-Plan @($moves) $stamp run $route
        if (!$r.ok -or $r.final.action -ne 'move') {throw "Move $route $($r|ConvertTo-Json -Depth 5)"}
        if (@(Select-String -Path $log -Pattern '^(entry-click|wheel=)').Count -ne $clicks) {throw 'Unexpected move input'}
        $r=Submit-Plan @($click) $stamp run $route 320
        Start-Sleep -Milliseconds 80
        $clicks++
        if (!$r.ok -or @(Select-String -Path $log -Pattern '^entry-click$').Count -ne $clicks) {throw "Click $route $($r|ConvertTo-Json -Depth 5)"}
        if (!$r.preview.ok -or $r.preview.width -ne 320 -or !$r.preview.observation_id -or !(Test-Path -LiteralPath $r.preview.path)){throw ($r|ConvertTo-Json -Depth 6)}
        $stamp=$r.preview.observation_id
        Write-Host "Click with preview $($r.elapsed_ms) ms (preview $($r.preview_ms) ms)"
        Write-Host "$route move and click delivered once via $($r.final.method)"
    }
    if ($PointerOnly){return}
    $result=Submit-Plan $steps $stamp
    for ($i=0;$i -lt 30 -and !(Select-String -Path $log -Pattern '^text=本地操作$' -Quiet);$i++) {Start-Sleep -Milliseconds 40}
    if (!$result.ok -or $i -eq 30){throw "$($result|ConvertTo-Json -Depth 6) $(Get-Content -LiteralPath $log -Raw)"}
    "Typing, shortcut and preflight passed in $($result.elapsed_ms) ms"
    $seek=@{op='seek';text='Found';x=$x;y=$y;dy=1;limit=2}
    $r=Submit-Plan @($seek) (Read-Window)
    if (!$r.ok -or $r.scrolls -ne 1) {throw ($r|ConvertTo-Json -Depth 6)}
    $r=Submit-Plan @($seek) (Read-Window)
    if (!$r.ok -or $r.scrolls -ne 0) {throw 'Extra wheel input'}
    'Scroll search and early stop passed'
    $btn=$state.uia.elements | Where-Object name -eq 'Verify' | Select-Object -First 1
    $direct=@{op='click';x=[int]($btn.rect[0]+$btn.rect[2]/2-$state.screenshot.origin_x);y=[int]($btn.rect[1]+$btn.rect[3]/2-$state.screenshot.origin_y)}
    $r=Submit-Plan @($direct,@{op='wait';text='MissingXY842';wait_ms=0},@{op='button';text='Found'}) (Read-Window)
    if ($r.plan.step -ne 2 -or $r.error.code -ne 'text_not_found' -or @(Select-String -Path $log -Pattern '^click$').Count -ne 1){throw ($r|ConvertTo-Json -Depth 6)}
    'Button, failed wait and no replay passed'
    $r=Submit-Plan @(@{op='button';text='Found';wait_ms=300}) (Read-Window)
    "OCR button clicked=$($r.ok) error=$($r.error.code)"
    if (!$r.ok -and $r.error.code -notin 'text_not_found','ocr_unconfirmed') {throw 'Unexpected label result'}
    $r=Submit-Plan @(@{op='button';text='Confirm';wait_ms=800}) (Read-Window)
    if (!$r.ok -or !(Select-String -Path $log -Quiet -Pattern '^confirmed$')) {
        & $cu snapshot --window $window --fast --find Confirm
        throw ($r|ConvertTo-Json -Depth 6)
    }
    'Confirmed OCR button delivery'
    $select=@{op='click';modifier='ctrl';x=$x;y=$y}
    $hold=@{op='hold';x=$x;y=$y;ms=220}
    $drag=@{op='drag';from_x=$x;from_y=$y;to_x=$x+50;to_y=$y;ms=250}
    $r=Submit-Plan @($select,$hold,$drag) (Read-Window)
    Start-Sleep -Milliseconds 150
    $events=Get-Content -LiteralPath $log
    if (!$r.ok -or 'button=Left,mod=Control' -notin $events -or
        !($events -match '^delta=0,elapsed=([2-9]\d\d|\d{4,})$') -or !($events -match '^delta=[3-9]\d,')) {throw "Mouse events failed $($r|ConvertTo-Json -Depth 5) $events"}
    'Ctrl click, hold and drag received'
    $second=(& $cu windows|ConvertFrom-Json).windows | Where-Object {$_.pid -eq $proc.Id -and $_.title -eq 'Slidehand second window'} | Select-Object -First 1 -ExpandProperty id
    if (!$second) {throw 'Second window missing'}
    $r=Submit-Plan @(@{op='activate';window=[long]$window;expect='Confirm'},@{op='activate';window=[long]$second;expect='Second'}) 'unused'
    if (!$r.ok -or $r.final.state.window.id -ne $second) {throw "Window verification failed $($r.error.code)"}
    'Two explicit window activations verified'
} finally {
    if ($proc -and !$proc.HasExited){[void]$proc.CloseMainWindow()
        if (!$proc.WaitForExit(2000)){$proc.Kill()}}
    if (Test-Path "$env:ACU_HOME/rust-session") {$null=& $cu session stop}
    $env:ACU_HOME=$old
    if ((Split-Path $dir -Leaf) -match '^Slidehand-App-[a-f0-9]{32}$' -and (Split-Path $dir) -eq $base){Remove-Item -LiteralPath $dir -Recurse -Force}
}
