param([string]$Archive,[string]$Destination)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
if (!$Archive) {$Archive=$env:SLIDEHAND_MAIN_ARCHIVE}
if (!$Archive) {$Archive="$root/slidehand-0.4.3-win-x64.zip"}
$work="$root/native/target/addon-$([guid]::NewGuid().ToString('N'))"
$verify=!$Destination
if ($verify) {$Destination="$work/main"}
Expand-Archive -LiteralPath $Archive -DestinationPath $Destination
Expand-Archive -LiteralPath "$root/slidehand-lab-0.1.1-win-x64-addon.zip" -DestinationPath "$work/patch"
$installer="$work/patch/install.ps1"
function Get-Inventory {
    Get-ChildItem -LiteralPath $Destination -File -Recurse -Force | Sort-Object FullName | ForEach-Object { "$($_.FullName) $((Get-FileHash $_.FullName).Hash)" }
}
function Test-LockedReplacement([bool]$Removing) {
    $inventory=Get-Inventory
    $lock=[IO.File]::OpenRead("$Destination/bin/desktop-input.dll")
    try {
        $failed=$false
        try { & $installer -Main $Destination -Uninstall:$Removing } catch {
            if ($_.Exception.GetBaseException() -isnot [IO.IOException]) {throw}
            $failed=$true
        }
        if (!$failed) {throw 'Expected a locked-file failure'}
    } finally { $lock.Dispose() }
    if (Compare-Object $inventory (Get-Inventory)) {throw "Partial replacement, uninstall=$Removing"}
    "Verified locked-file rollback, uninstall=$Removing"
}
if ($verify) {
    $before=Get-Inventory
    Test-LockedReplacement $false
}
& $installer -Main $Destination | Out-Null
$info=& "$Destination/cu.exe" doctor | ConvertFrom-Json
if ($info.version -ne '0.4.3' -or $info.lab_version -ne '0.1.1') {throw 'Wrong version'}
if ($verify) {
    $rejected=$false
    try { & $installer -Main $Destination } catch {$rejected=$true}
    if (!$rejected) {throw 'Reinstall accepted'}
    Test-LockedReplacement $true
    $extra="$Destination/.slidehand-lab-0.1.1/notes.txt"
    [IO.File]::WriteAllText($extra,'preserve')
    $inventory=Get-Inventory
    $failed=$false
    try { & $installer -Main $Destination -Uninstall } catch { $failed=$true }
    if (!$failed -or (Compare-Object $inventory (Get-Inventory))) {throw 'Unexpected backup content caused a partial uninstall'}
    [IO.File]::Delete($extra)
    'Verified unexpected backup file rejected before uninstall'
    & $installer -Main $Destination -Uninstall
    if (Compare-Object $before (Get-Inventory)) {throw 'Restoration mismatch'}
    "Verified install, duplicate rejection and full restoration of $($before.Count) files"
}
