#requires -Version 7.0
param([Parameter(Mandatory)][string]$Main,[switch]$Uninstall)
$ErrorActionPreference='Stop'
$root=(Get-Item -LiteralPath $Main).FullName
$meta=Get-Content -LiteralPath "$PSScriptRoot/addon.json" -Raw | ConvertFrom-Json -AsHashtable
$plugin=Get-Content -LiteralPath "$root/plugin.json" -Raw | ConvertFrom-Json
if ($plugin.name -cne 'slidehand' -or $plugin.version -ne '0.4.3' -or $meta.lab -ne '0.1.1') {throw 'Requires Slidehand 0.4.3 Windows x64'}
foreach ($required in 'bin/cu-host.exe','bin/cu-overlay.exe','cu.ps1','mcp.json','skills/slidehand/SKILL.md') {
    if (!(Test-Path -LiteralPath "$root/$required" -PathType Leaf)) {throw "Incomplete main package: $required"}
}
if (Get-Process -Name cu,cu-host,cu-overlay -ErrorAction SilentlyContinue | Where-Object { $_.Path -in "$root\cu.exe","$root\bin\cu-host.exe","$root\bin\cu-overlay.exe" }) {throw 'Close Slidehand sessions and MCP before changing the add-on'}
$backup="$root/.slidehand-lab-0.1.1"
$files=@('cu.exe','bin/cu-overlay.exe','bin/desktop-input.dll','skills/slidehand/batch.skill.md','skills/slidehand/keyboard.skill.md')
foreach ($dir in 'bin','skills','skills/slidehand','.slidehand-lab-0.1.1') {
    if ((Test-Path -LiteralPath "$root/$dir") -and ((Get-Item -LiteralPath "$root/$dir" -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {throw "Linked directory: $dir"}
}
function Assert-Hash($path,$hash) {
    if ((Get-FileHash -LiteralPath $path).Hash -ne $hash) {throw "Changed or incompatible file: $path"}
}
if ($Uninstall) {
    $expectedNames = $files | ForEach-Object { Split-Path $_ -Leaf }
    foreach ($entry in Get-ChildItem -LiteralPath $backup -Force) {
        if ($entry.PSIsContainer -or $entry.Name -notin $expectedNames -or
            ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unexpected backup entry. Check before uninstalling: $($entry.FullName)"
        }
    }
}
foreach ($f in $files) {
    $name=Split-Path $f -Leaf
    if ($Uninstall) {
        Assert-Hash "$root/$f" $meta.patch[$f]
        Assert-Hash "$backup/$name" $meta.original[$f]
    } else {
        Assert-Hash "$root/$f" $meta.original[$f]
        Assert-Hash "$PSScriptRoot/payload/$name.lab" $meta.patch[$f]
    }
}
if (!$Uninstall) {New-Item -ItemType Directory -Path $backup -ErrorAction Stop | Out-Null}
$done=[Collections.Generic.Stack[string]]::new()
try {
    foreach ($f in $files) {
        $name=Split-Path $f -Leaf
        if ($Uninstall) {
            [IO.File]::Replace("$backup/$name","$root/$f","$backup/$name.lab")
        } else {
            [IO.File]::Copy("$PSScriptRoot/payload/$name.lab","$backup/$name.lab")
            [IO.File]::Replace("$backup/$name.lab","$root/$f","$backup/$name")
        }
        $done.Push($f)
    }
    foreach ($f in $files) {
        if ($Uninstall) {Assert-Hash "$root/$f" $meta.original[$f]}
        else {Assert-Hash "$root/$f" $meta.patch[$f]}
    }
} catch {
    while ($done.Count) {
        $f=$done.Pop()
        $name=Split-Path $f -Leaf
        if ($Uninstall) {[IO.File]::Replace("$backup/$name.lab","$root/$f","$backup/$name")}
        else {[IO.File]::Move("$backup/$name","$root/$f",$true)}
    }
    if (!$Uninstall) {
        foreach ($f in $files) {[IO.File]::Delete("$backup/$(Split-Path $f -Leaf).lab")}
        [IO.Directory]::Delete($backup)
    }
    throw
}
if ($Uninstall) {
    foreach ($f in $files) {[IO.File]::Delete("$backup/$(Split-Path $f -Leaf).lab")}
    [IO.Directory]::Delete($backup)
    'Restored Slidehand 0.4.3'
} else {'Installed Slidehand Lab 0.1.1 on Slidehand 0.4.3'}
