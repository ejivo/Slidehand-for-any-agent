#requires -Version 7.0
param([string]$LabDir="$PSScriptRoot/../../Slidehand-Windows-Public")
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot
$temp="$root\native\target\pages-$([guid]::NewGuid().ToString('N'))"
$main="$temp/main"
$new="$temp/new"
$before=$env:ACU_HOME
$env:ACU_HOME="$main/.acu-state"
$exe="$main/cu.exe"
try {
    Expand-Archive -LiteralPath "$root/slidehand-0.4.3-win-x64.zip" -DestinationPath $main
    Expand-Archive -LiteralPath "$root/slidehand-0.4.4-win-x64.zip" -DestinationPath $new
    [void][IO.Directory]::CreateDirectory("$env:ACU_HOME/page-memory")
    'sentinel' | Set-Content -LiteralPath "$env:ACU_HOME/page-memory/keep"
    $original=(Get-FileHash $exe).Hash
    'invalid' | Set-Content -LiteralPath "$env:ACU_HOME/config.json"
    try {& "$new/update.ps1" -Main $main
        throw 'Expected rollback'
    } catch {if ($_.Exception.Message -ne 'Verification failed'){throw}}
    if ((Get-FileHash $exe).Hash -ne $original) {throw 'Rollback failed'}
    '{"agent_name":"Fixture"}' | Set-Content -LiteralPath "$env:ACU_HOME/config.json"
    $report=& "$new/update.ps1" -Main $main
    if ($report.version -ne '0.4.4' -or !(Test-Path "$env:ACU_HOME/page-memory/keep") -or (& $exe config show | ConvertFrom-Json).config.agent_name -ne 'Fixture') {throw 'Upgrade failed'}
    foreach ($v in '0.1.0','0.1.1') {
        $report=& "$new/update.ps1" -Main $main -LabZip "$LabDir/slidehand-lab-$v-win-x64-addon.zip"
        if ($report.lab.version -ne $v) {throw 'Lab mismatch'}
    }
    'Upgrade, rollback and Lab installation passed'
    $form=@'
using System;
using System.Windows.Forms;
using System.IO;
class Pages {
    [STAThread] static void Main(string[] args){
        var f=new Form{Text="Slidehand Page Test"};
        var b=new Button{Text="Alpha",Dock=DockStyle.Fill};
        f.Controls.Add(b);
        var t=new Timer{Interval=30};
        t.Tick+=(s,e)=>b.Text=File.Exists(args[0])?"Bravo":"Alpha";
        t.Start();
        Application.Run(f);
    }
}
'@
    $form | Set-Content -LiteralPath "$temp\pages.cs"
    & "$env:SystemRoot/Microsoft.NET/Framework64/v4.0.30319/csc.exe" /nologo /target:winexe /reference:System.Windows.Forms.dll "/out:$temp\pages.exe" "$temp\pages.cs"
    $proc=Start-Process -FilePath "$temp\pages.exe" -ArgumentList ('"'+$temp+'/toggle"') -PassThru
    [void]$proc.WaitForInputIdle(3000)
    Start-Sleep -Milliseconds 350
    $proc.Refresh()
    $id=$proc.MainWindowHandle.ToInt64()
    if (!$id) {throw 'No test window'}
    function Read-Page {
        Start-Sleep -Milliseconds 140
        $r=& $exe snapshot --window $id --activate --delta --no-screenshot @args | ConvertFrom-Json
        if (!$r.ok) {throw ($r | ConvertTo-Json -Depth 5)}
        $r.state
    }
    $null=& $exe session start
    $a=Read-Page
    if ($a.page.known -ne $false) {throw ($a | ConvertTo-Json -Depth 6)}
    $step=@('expect-button','--window',"$id",'--text','Alpha','--observation-id',$a.observation_id)
    $result=& $exe batch --steps (ConvertTo-Json -InputObject (,$step) -Compress) | ConvertFrom-Json
    if (!$result.ok) {throw ($result | ConvertTo-Json -Depth 5)}
    New-Item "$temp/toggle" -ItemType File | Out-Null
    $b=Read-Page
    Remove-Item -LiteralPath "$temp/toggle"
    $back=Read-Page
    if (!$back.page.known -or $back.page.seen_next -notcontains $b.page.id -or $back.base_id -ne $a.observation_id) {throw ($back | ConvertTo-Json -Depth 5)}
    $explicit=Read-Page --base-id $back.observation_id
    if ($explicit.base_id -ne $back.observation_id) {throw 'Wrong explicit baseline'}
    $null=& $exe session stop
    $null=& $exe session start
    $again=Read-Page
    if (!$again.page.known -or !$again.baseline) {throw 'Session isolation failed'}
    $null=& $exe config set --page-memory off
    if ((Read-Page).page) {throw 'Memory disabled'}
    $null=& $exe session stop
    $db=Get-ChildItem -LiteralPath "$env:ACU_HOME/page-memory" -Filter '*.sqlite3'
    'corrupted' | Set-Content -LiteralPath $db.FullName
    $null=& $exe config set --page-memory on
    $null=& $exe session start
    if (!(Read-Page).page.unavailable) {throw 'Missing memory failure fallback'}
    $null=& $exe session stop
    $removed=& "$new/update.ps1" -Main $main -RemoveLab
    if ($removed.lab) {throw 'Lab still installed'}
    'Database fallback and Lab removal passed'
    'Lab live button check, A-B-A, explicit baseline, restart and opt-out passed'
} finally {
    if ($proc) { $proc.Kill() }
    if (Test-Path "$env:ACU_HOME/rust-session") { $null=& $exe session stop }
    $env:ACU_HOME=$before
    if ([IO.Path]::GetDirectoryName($temp) -eq "$root\native\target" -and (Split-Path $temp -Leaf) -match '^pages-[a-f0-9]{32}$') {Remove-Item -LiteralPath $temp -Recurse -Force}
}
