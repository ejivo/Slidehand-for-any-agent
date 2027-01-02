#requires -Version 7.4
param(
    [string]$MainZip="$PSScriptRoot/../../Slidehand-for-any-agent/slidehand-0.4.8-win-x64.zip",
    [string]$LabRoot="$PSScriptRoot/../../Slidehand-Windows-Public",
    [ValidateSet('web','choice','navigation')][string]$Scene='web',
    [ValidatePattern('^[a-zA-Z0-9_-]{1,64}$')][string]$Batch='manual'
)
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$main="$root/target/fixture/main"
if (!(Test-Path -LiteralPath "$main/cu.exe")) {
    Expand-Archive -LiteralPath $MainZip -DestinationPath $main
}
[void][IO.Directory]::CreateDirectory("$main/lab-web")
Copy-Item -LiteralPath "$LabRoot/web-live.ps1" -Destination "$main/lab-web/web-live.ps1" -Force
$cu="$main/cu.exe"
$prev=$env:ACU_HOME
$env:ACU_HOME="$root/target/fixture/state"
$fixture=(Resolve-Path -LiteralPath "$root/target/fixture").ProviderPath
$profilePath=Join-Path $fixture "guest-$([guid]::NewGuid().ToString('N'))"
$started=$false
$edge=$null
Push-Location $root
try {
    $file=if ($Scene -eq 'navigation') {'web-list.html'} else {'web.html'}
    $page=[uri]::new((Get-Item -LiteralPath "$LabRoot/tests/$file").FullName)
    $flags=@("--user-data-dir=`"$profilePath`"",'--guest','--no-first-run','--no-default-browser-check','--force-renderer-accessibility',"--app=$($page.AbsoluteUri)")
    $edge=Start-Process -FilePath 'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe' -ArgumentList $flags -PassThru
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
    $result=& "$root/run-lab.ps1" -Task "examples/$Scene.json" -Main $main -Window $win.id | ConvertFrom-Json -AsHashtable
    $expected=if($Scene -eq 'navigation'){3}else{2}
    if ($result.status -eq 'done' -and $result.completed -ne $expected) {
        $result.status='failed'
        $result.reason='unexpected_step_count'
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
