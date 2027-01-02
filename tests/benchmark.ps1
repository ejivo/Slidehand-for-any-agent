#requires -Version 7.4
param(
    [ValidateRange(1,30)][int]$Rounds=3,
    [ValidateSet('web','choice','navigation')][string[]]$Scenes=@('web','choice','navigation'),
    [string]$MainZip="$PSScriptRoot/../../Slidehand-for-any-agent/slidehand-0.5.0-win-x64.zip",
    [string]$LabRoot="$PSScriptRoot/../../Slidehand-Windows-Public"
)
$ErrorActionPreference='Stop'
$batch='warm-'+[guid]::NewGuid().ToString('N')
Write-Host "Batch $batch"
for ($i=0; $i -lt $Rounds; $i++) {
    foreach ($scene in $Scenes) {
        $row=& "$PSScriptRoot/lab-smoke.ps1" -Scene $scene -Batch $batch -MainZip $MainZip -LabRoot $LabRoot | ConvertFrom-Json
        Write-Host "[$($i+1)/$Rounds] $scene $($row.status) active_ms=$($row.timing.active_ms)"
    }
}
& "$PSScriptRoot/../measure.ps1" -Batch $batch
