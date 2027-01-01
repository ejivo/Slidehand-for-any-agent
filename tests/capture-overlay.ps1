param([string]$Archive)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$version = (Get-Content "$root/plugin.json" -Raw | ConvertFrom-Json).version
if (!$Archive) { $Archive = "$root/slidehand-lab-$version-win-x64.zip" }
$dir = "$root/native/target/overlay-test-$([guid]::NewGuid().ToString('N'))"
Expand-Archive -LiteralPath $Archive -DestinationPath $dir
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class CaptureTest {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)]
    public static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);
    [DllImport("user32.dll")]
    public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")]
    public static extern bool GetWindowDisplayAffinity(IntPtr hwnd, out uint affinity);
}
'@
$old = $env:ACU_HOME
$env:ACU_HOME = "$dir/state"
$exe = "$dir/cu.exe"
try {
    $invalid = & $exe config set --capture-overlay invalid | ConvertFrom-Json
    if ($invalid.error.code -ne 'invalid_argument') { throw 'Invalid setting accepted' }
    foreach ($mode in 'default','on','off') {
        if ($mode -ne 'default') { $null = & $exe config set --capture-overlay $mode }
        $cfg = (& $exe config show | ConvertFrom-Json).config
        if ($cfg.capture_overlay -ne ($mode -eq 'on')) { throw "Invalid config: $mode" }
        $start = & $exe session start | ConvertFrom-Json
        if (!$start.session.active) { throw ($start | ConvertTo-Json) }
        $handle = [IntPtr]::Zero
        $count = 0
        $expected = if ($mode -eq 'on') { 0 } else { 17 }
        do {
            $handle = [CaptureTest]::FindWindowEx([IntPtr]::Zero,$handle,'AgentComputerUseOverlay','AgentComputerUseOverlay')
            if ($handle -eq [IntPtr]::Zero) { break }
            [uint32]$owner = 0
            [uint32]$value = 0
            $null = [CaptureTest]::GetWindowThreadProcessId($handle,[ref]$owner)
            if ($owner -ne $start.session.overlay_pid) { continue }
            if (![CaptureTest]::GetWindowDisplayAffinity($handle,[ref]$value) -or $value -ne $expected) {
                throw "Unexpected display affinity $value for $mode"
            }
            $count++
        } while ($true)
        if ($count -ne 2) { throw "Expected two overlay windows, got $count" }
        if (!(& $exe session stop | ConvertFrom-Json).ok) { throw 'Stop failed' }
        "$mode confirmed for both windows: $expected"
    }
} finally {
    $null = & $exe session stop
    $env:ACU_HOME = $old
}
