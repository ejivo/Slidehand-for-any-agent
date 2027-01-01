param([string]$Archive,[string]$Destination)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
if (!$Archive) {$Archive=$env:SLIDEHAND_MAIN_ARCHIVE}
if (!$Archive) {$Archive="$root/slidehand-0.4.3-win-x64.zip"}
$work="$root/native/target/addon-$([guid]::NewGuid().ToString('N'))"
$verify=!$Destination
if ($verify) {$Destination="$work/main"}
Expand-Archive -LiteralPath $Archive -DestinationPath $Destination
Expand-Archive -LiteralPath "$root/slidehand-lab-0.1.0-win-x64-addon.zip" -DestinationPath "$work/patch"
$installer="$work/patch/install.ps1"
function Get-Inventory {
    Get-ChildItem -LiteralPath $Destination -File -Recurse -Force | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash $_.FullName).Hash)" }
}
if ($verify) {$before=Get-Inventory}
& $installer -Main $Destination | Out-Null
$info=& "$Destination/cu.exe" doctor | ConvertFrom-Json
if ($info.version -ne '0.4.3' -or $info.lab_version -ne '0.1.0') {throw 'Wrong version'}
if ($verify) {
    $rejected=$false
    try { & $installer -Main $Destination } catch {$rejected=$true}
    if (!$rejected) {throw 'Reinstall accepted'}
    & $installer -Main $Destination -Uninstall
    if (Compare-Object $before (Get-Inventory)) {throw 'Restoration mismatch'}
    "Verified install, duplicate rejection and full restoration of $($before.Count) files"
}
