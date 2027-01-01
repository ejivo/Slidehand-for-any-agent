#requires -Version 7.4
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$worker = Join-Path $root 'turbo-cu.exe'
if ($env:ACU_HOME) { throw 'Custom ACU_HOME is unsupported for Turbo MCP.' }
if ((& "$root/cu.exe" config show | ConvertFrom-Json).config.permission -cne 'turbo') { throw 'turbo_not_selected' }
if (!(Test-Path -LiteralPath $worker -PathType Leaf)) { throw 'missing_turbo_worker' }
Add-Type -TypeDefinition @'
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
public static class SlidehandPeer {
    [DllImport("kernel32.dll")] public static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe, out uint pid);
    [DllImport("kernel32.dll")] public static extern bool GetNamedPipeServerProcessId(System.IntPtr pipe, out uint pid);
    [DllImport("kernel32.dll")] public static extern System.IntPtr GetStdHandle(int kind);
}
'@
$ownerId = 0u
if (![SlidehandPeer]::GetNamedPipeServerProcessId([SlidehandPeer]::GetStdHandle(-10), [ref]$ownerId) -or !$ownerId -or $ownerId -eq $PID) {
    throw 'MCP requires a platform-owned stdin pipe.'
}
$owner = [Diagnostics.Process]::GetProcessById($ownerId)
$closed = $owner.WaitForExitAsync()
$nonce = [Guid]::NewGuid().ToString('N')
$flags = [IO.Pipes.PipeOptions]::Asynchronous -bor [IO.Pipes.PipeOptions]::CurrentUserOnly
$requests = [IO.Pipes.NamedPipeServerStream]::new("Slidehand-$nonce-in",'Out',1,'Byte',$flags)
$replies = [IO.Pipes.NamedPipeServerStream]::new("Slidehand-$nonce-out",'In',1,'Byte',$flags)
$child = $null
try {
    $start = [Diagnostics.ProcessStartInfo]::new($worker)
    $start.UseShellExecute = $true
    $start.Verb = 'runas'
    $start.WorkingDirectory = $root
    $start.ArgumentList.Add([string]$PID)
    $start.ArgumentList.Add($nonce)
    $child = [Diagnostics.Process]::Start($start)
    $exit = $child.WaitForExitAsync()
    $connect = [Threading.Tasks.Task]::WhenAll([Threading.Tasks.Task[]]@($requests.WaitForConnectionAsync(),$replies.WaitForConnectionAsync()))
    if ([Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($connect,$exit,$closed),15000) -ne 0) {throw 'turbo_disconnected'}
    $connect.GetAwaiter().GetResult() | Out-Null
    foreach ($stream in $requests,$replies) {
        $peer = 0u
        if (![SlidehandPeer]::GetNamedPipeClientProcessId($stream.SafePipeHandle,[ref]$peer) -or $peer -ne $child.Id) {throw 'wrong_owner'}
    }
    $send = [Console]::OpenStandardInput().CopyToAsync($requests)
    $receive = $replies.CopyToAsync([Console]::OpenStandardOutput())
    $ended = [Threading.Tasks.Task]::WaitAny([Threading.Tasks.Task[]]@($send,$receive,$closed,$exit))
    $requests.Dispose()
    if ($ended -ne 2) { $null = $receive.Wait(3000) }
} finally {
    $requests.Dispose()
    $replies.Dispose()
    $owner.Dispose()
    if ($child) { $null = $child.WaitForExit(3000); $child.Dispose() }
}
