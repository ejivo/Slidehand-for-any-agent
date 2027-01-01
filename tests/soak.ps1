param([ValidateRange(10,86400)][int]$Count=300,[switch]$CheckPulse,[switch]$CaptureOverlay)
if ($CheckPulse) {
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class PulseCheck {
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent,IntPtr after,string cls,string title);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
    [DllImport("user32.dll")] static extern bool GetWindowDisplayAffinity(IntPtr h,out uint affinity);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool GetCursorPos(out long point);
    public static long Cursor(){long p;if(!GetCursorPos(out p))throw new Exception();return p;}
    public static int Visible(uint owner, uint expected){
        IntPtr h=IntPtr.Zero;
        int n=0;
        while((h=FindWindowEx(IntPtr.Zero,h,"AgentComputerUseOverlay",null))!=IntPtr.Zero){
            uint pid,mask;
            GetWindowThreadProcessId(h,out pid);
            if(pid!=owner || !IsWindowVisible(h)) continue;
            if(!GetWindowDisplayAffinity(h,out mask)||mask!=expected)throw new Exception("Unexpected capture affinity");
            n++;
        }
        return n;
    }
}
'@
}
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
. "$PSScriptRoot/lab-rpc.ps1"
$folder="$root/native/target/soak-$([guid]::NewGuid().ToString('N'))"
& "$PSScriptRoot/addon.ps1" -Destination $folder
& "$env:SystemRoot/Microsoft.NET/Framework64/v4.0.30319/csc.exe" /nologo /target:winexe /reference:System.Windows.Forms.dll /reference:System.Drawing.dll "/out:$folder\fixture.exe" "$PSScriptRoot\UiaLab.cs"
if ($LASTEXITCODE){throw 'Fixture build failed'}
$old=$env:ACU_HOME
$chain=$env:SLIDEHAND_CHAIN
try {
    $env:ACU_HOME=$folder
    $env:SLIDEHAND_CHAIN='soak'
    $expected=17
    if ($CaptureOverlay) {
        $config=& "$folder/cu.exe" config set --capture-overlay on | ConvertFrom-Json
        if (!$config.ok){throw 'Could not enable capture'}
        $expected=0
    }
    $info=[Diagnostics.ProcessStartInfo]::new("$folder/cu.exe",'mcp')
    $info.UseShellExecute=$false
    $info.CreateNoWindow=$true
    $info.RedirectStandardInput=$true
    $info.RedirectStandardOutput=$true
    $client=[Diagnostics.Process]::Start($info)
    Invoke-LabRpc initialize @{protocolVersion='2025-06-18';capabilities=@{}}
    $start=Invoke-LabTool acu_session @{action='start'}
    if (!$start.ok){throw 'Session start failed'}
    $fixture=[Diagnostics.Process]::Start("$folder/fixture.exe")
    for($i=0;$i -lt 100 -and !(Test-Path "$folder/hwnd");$i++){Start-Sleep -Milliseconds 40}
    $window=[long](Get-Content "$folder/hwnd" -Raw)
    $sw=[Diagnostics.Stopwatch]::StartNew()
    for($i=1;$i -le $Count;$i++){
        $names='Open','Again'
        if ($i%20 -eq 1){
            $snap=Invoke-LabTool acu_snapshot @{window=$window;controls=$true;activate=($i -eq 1)}
            if (!$snap.ok){throw "Snapshot $i failed"}
        }
        $step=@('invoke-button','--window',"$window",'--text',$names[($i-1)%2],'--expect-name',$names[$i%2])
        if ($CheckPulse -and $i -eq 1){
            $owner=$start.session.overlay_pid
            $layers=[PulseCheck]::Visible($owner,$expected)
            if ($layers -ne 2) {throw "Unexpected initial layers: $layers"}
        }
        if ($CheckPulse){
            $cursor=[PulseCheck]::Cursor()
        }
        $result=Invoke-LabTool acu_batch @{steps=(,$step)}
        if (!$result.ok -or $result.batch.completed -ne 1){throw "Step $i $($result|ConvertTo-Json -Depth 6)"}
        if ($CheckPulse){
            Start-Sleep -Milliseconds 85
            if ([PulseCheck]::Visible($owner,$expected) -ne ($layers+1)){throw "Pulse $i not visible"}
            Start-Sleep -Milliseconds 550
            if ([PulseCheck]::Visible($owner,$expected) -ne $layers){throw "Pulse $i not hidden"}
            if ([PulseCheck]::Cursor() -ne $cursor){throw "Cursor position changed during step $i"}
            if ($i -eq $Count) {"Verified $i pulses, affinity=$expected, cursor unchanged"}
        }
        if ($i%30 -eq 0 -or $i -eq 1 -or $i -eq $Count) {
            $client.Refresh()
            $lines=@(Get-Content "$folder/received")
            if (($lines -join ',') -ne ((1..$i) -join ',')){throw "Sequence mismatch $i"}
            "$i calls $($sw.ElapsedMilliseconds)ms handles=$($client.HandleCount) private=$($client.PrivateMemorySize64)"
        }
    }
} finally {
    if ($client -and !$client.HasExited){$client.StandardInput.Close();if (!$client.WaitForExit(5000)){$client.Kill()}}
    if ($fixture -and !$fixture.HasExited){$fixture.Kill()}
    $env:ACU_HOME=$old
    $env:SLIDEHAND_CHAIN=$chain
}
if(Test-Path "$folder/rust-session"){throw 'Session left behind'}
