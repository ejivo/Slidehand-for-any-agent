#requires -Version 7.4
using namespace System.Windows.Automation
param([Parameter(Mandatory)][string]$Main,[Parameter(Mandatory)][long]$Window,[ValidateRange(1,2147483647)][int]$ReadOnlyPid,[switch]$ProviderOnly)
$ErrorActionPreference='Stop'
[Console]::InputEncoding=[Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
$homePath=if ($env:ACU_HOME) {$env:ACU_HOME} else {Join-Path $Main '.acu-state'}
$dir=Join-Path $homePath 'rust-session'
function Read-Record([string]$path) {
    [IO.File]::ReadAllText($path) | ConvertFrom-Json -AsHashtable
}
$manifest=Read-Record "$Main/plugin.json"
if ($manifest.name -ne 'slidehand' -or [version]$manifest.version -lt [version]'0.4.4' -or !(Test-Path "$Main/cu.exe") -or (Read-Record "$Main/package-files.json").version -ne $manifest.version) {throw 'incompatible_main'}
$session=Read-Record "$dir/session.json"
if ($session.mcp_owner) {throw 'session_in_use'}
$overlay=Get-Process -Id $session.pid
if ($overlay.StartTime.ToFileTimeUtc() -ne $session.created){throw 'no_active_session'}
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class WebWindow {
    // Console.In can block synchronously even when ReadLineAsync is used.
    public static System.Threading.Tasks.Task<string> ReadRequest() {
        return System.Threading.Tasks.Task.Run(() => Console.ReadLine());
    }
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern IntPtr OpenInputDesktop(uint flags,bool inherit,uint access);
    [DllImport("user32.dll")] public static extern bool CloseDesktop(IntPtr desktop);
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern bool GetUserObjectInformation(IntPtr h,int index,System.Text.StringBuilder name,int size,out int needed);
    public static bool Unlocked() {
        var d=OpenInputDesktop(0,false,1);
        if(d==IntPtr.Zero)return false;
        try {
            var name=new System.Text.StringBuilder(128);
            int needed;
            return GetUserObjectInformation(d,2,name,256,out needed) && name.ToString()=="Default";
        } finally { CloseDesktop(d); }
    }
    [DllImport("user32.dll",CharSet=CharSet.Unicode)] static extern IntPtr FindWindow(string cls,string title);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd,out uint pid);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr hwnd);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    public static bool Matches(IntPtr hwnd,uint expected) {
        uint pid;
        return GetWindowThreadProcessId(hwnd,out pid)!=0 && pid==expected && IsWindowVisible(hwnd) && !IsIconic(hwnd);
    }
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr hwnd,uint msg,IntPtr x,IntPtr y);
    public static void Pulse(uint pid,int x,int y) {
        IntPtr hwnd=FindWindow("AgentComputerUseOverlay",null);
        uint owner;
        if(hwnd!=IntPtr.Zero && GetWindowThreadProcessId(hwnd,out owner)!=0 && owner==pid)
            PostMessage(hwnd,0x8011,(IntPtr)x,(IntPtr)y);
    }
}
'@
if ($ReadOnlyPid) {$browserProcess=Get-Process -Id $ReadOnlyPid}
function Assert-Session {
    if ([IO.File]::Exists("$dir/cancel") -or [IO.File]::Exists("$homePath/esc-paused")) {throw 'user_cancelled'}
    if ($overlay.HasExited -or [IO.File]::Exists("$dir/stop") -or (Read-Record "$dir/session.json").session_id -ne $session.session_id) {throw 'no_active_session'}
    if ($ReadOnlyPid) {
        if ($browserProcess.HasExited -or ![WebWindow]::Matches([IntPtr]$Window,$ReadOnlyPid)) {throw 'window_changed'}
    } elseif ([WebWindow]::GetForegroundWindow().ToInt64() -ne $Window) {throw 'activation_failed'}
    if (![WebWindow]::Unlocked()) {throw 'desktop_locked'}
    if ($script:chainClock) {
        if ($script:pending.IsCompleted -and ($script:pending.IsFaulted -or $null -eq $script:pending.Result)) {throw 'client_disconnected'}
        if ($script:chainClock.ElapsedMilliseconds -ge 30000) {throw 'chain_timeout'}
    }
}
function Get-Identity($node) { $node.GetRuntimeId() -join ',' }
$desc=[TreeScope]::Descendants
function New-RoleFilter($type) { [PropertyCondition]::new([AutomationElement]::ControlTypeProperty,$type) }
$docFilter=New-RoleFilter ([ControlType]::Document)
$controlFilter=[OrCondition]::new((New-RoleFilter ([ControlType]::Button)),(New-RoleFilter ([ControlType]::Hyperlink)))
function Find-Document([switch]$Outer) {
    Assert-Session
    $root=[AutomationElement]::FromHandle([IntPtr]$Window)
    if ($root.Current.ClassName -notlike 'Chrome_WidgetWin_*') {throw 'unsupported_browser'}
    $docs=@($root.FindAll($desc,$docFilter) | Where-Object {!$_.Current.IsOffscreen})
    if (!$docs.Count) {return}
    if ($docs.Count -gt 1 -and $Outer) {
        $walker=[TreeWalker]::new($docFilter)
        $docs=@($docs | Where-Object {!$walker.GetParent($_)})
        if ($docs.Count -gt 1) {
            $names=@($docs | Where-Object {$_.Current.Name -and $root.Current.Name.StartsWith($_.Current.Name+' - ')})
            if ($names.Count -eq 1) {$docs=$names}
        }
    }
    if ($docs.Count -ne 1) {throw 'ambiguous_document'}
    $docs[0]
}
function Get-Target($node) {
    $info=$node.Current
    if ($info.IsOffscreen -or !$info.IsEnabled -or $info.IsPassword -or (!$ProviderOnly -and !$node.GetCurrentPropertyValue([AutomationElement]::IsInvokePatternAvailableProperty))) {return}
    $label=$info.Name
    if ([string]::IsNullOrWhiteSpace($label) -or $label.Length -gt 160) {return}
    $r=$info.BoundingRectangle
    if ($r.IsEmpty -or $r.Width -le 0 -or $r.Height -le 0) {return}
    @{key=(Get-Identity $node);name=$label;role=$info.ControlType.ProgrammaticName.Split('.')[-1];rect=$r;x=[int]($r.X+$r.Width/2);y=[int]($r.Y+$r.Height/2)}
}
function Find-Label($doc,[string]$label) {
    $names=[PropertyCondition]::new([AutomationElement]::NameProperty,$label)
    $doc.FindAll($desc,[AndCondition]::new($controlFilter,$names))
}
function Assert-InputMode($mode) {
    if ($mode -isnot [string] -or $mode -cnotin 'auto','uia','mouse','enter','space') {throw 'invalid_input'}
    if (!$ProviderOnly -and $mode -notin 'auto','uia') {throw 'main_controller_required'}
}
function Get-ActionTick {
    if ([IO.File]::Exists("$dir/last-action")) {return [long][IO.File]::ReadAllText("$dir/last-action")}
    return 0L
}
function Get-CurrentDocument($prior) {
    $doc=Find-Document
    if (!$doc -or (Get-Identity $doc) -ne $prior.doc -or $doc.Current.Name -cne $prior.title) {throw 'stale_observation'}
    return $doc
}
function Test-VerifiedTransition($last,$gap,$navigation,$prior) {
    $proof=$script:verified
    if (!$proof -or $gap -ne 1000 -or $navigation -or $proof.navigation -or $prior.partial -or
        $last -ne $proof.tick -or $prior.doc -ne $proof.doc -or $prior.title -cne $proof.title) {return $false}
    $expected=$proof.target
    $receipt=@($prior.keys | Where-Object {$_.name -ceq $expected.name})
    if ($receipt.Count -ne 1 -or $receipt[0].key -ne $expected.key -or
        $receipt[0].rect -ne $expected.rect) {return $false}
    while ([Diagnostics.Stopwatch]::GetElapsedTime($last).TotalMilliseconds -lt 100) {
        Assert-Session
        Start-Sleep -Milliseconds 10
    }
    $doc=Get-CurrentDocument $prior
    $items=@(Find-Label $doc $expected.name)
    if ($items.Count -ne 1) {throw 'stale_observation'}
    $live=Get-Target $items[0]
    if (!$live -or $live.key -ne $expected.key -or $live.rect -ne $expected.rect -or
        $live.name -cne $expected.name -or $live.role -ne $expected.role) {throw 'stale_observation'}
    return $true
}
function Wait-ActionGap($last,$gap,$navigation,$prior,$target) {
    if (!$last -or [Diagnostics.Stopwatch]::GetElapsedTime($last).TotalMilliseconds -ge $gap) {return $false}
    if (Test-VerifiedTransition $last $gap $navigation $prior) {return $true}
    if ($prior.partial) {
        $doc=Get-CurrentDocument $prior
        if (@(Find-Label $doc $target.name).Count -gt 1) {throw 'ambiguous_label'}
    }
    while ([Diagnostics.Stopwatch]::GetElapsedTime($last).TotalMilliseconds -lt $gap) {
        Assert-Session
        Start-Sleep -Milliseconds 20
    }
    return $false
}
function Invoke-LiveRequest($request) {
    if ($ReadOnlyPid -and ($request.op -isnot [string] -or $request.op -cne 'read' -or $request.pin -isnot [bool] -or !$request.pin)) {throw 'read_only'}
    Assert-Session
    $cfg=if ([IO.File]::Exists("$homePath/config.json")) {Read-Record "$homePath/config.json"} else {@{}}
    if ($cfg.uia_enabled -eq $false) {throw 'uia_unavailable'}
    if ($request.op -ceq 'chain') {throw 'main_controller_required'}
    if ($request.op -in 'scan','read') {
        $script:prior=$null
        for ($n=0;$n -lt 10;$n++) {
            $doc=Find-Document -Outer:($request.op -eq 'read')
            if ($doc) {break}
            Start-Sleep -Milliseconds 50
        }
        if (!$doc) {throw 'document_unavailable'}
        if ($request.op -eq 'read') {
            if ($request.pin) {
                $key=Get-Identity $doc
                if (!$key -or ($script:pinnedDoc -and ($script:pinnedDoc -ne $key -or $script:pinnedTitle -cne $doc.Current.Name))) {throw 'document_changed'}
                $script:pinnedDoc=$key
                $script:pinnedTitle=$doc.Current.Name
            }
            $pattern=$doc.GetCurrentPattern([TextPattern]::Pattern)
            $body=$pattern.DocumentRange.GetText(12000)
            Assert-Session
            if ($request.pin) {
                $current=Find-Document -Outer
                if (!$current -or (Get-Identity $current) -ne $key -or $current.Current.Name -cne $script:pinnedTitle) {throw 'document_changed'}
            }
            return @{ok=$true;body=$body;title=$doc.Current.Name}
        }
        $nodes=$doc.FindAll($desc,$controlFilter)
        $keys=[Collections.Generic.List[object]]::new()
        $rows=[Collections.Generic.List[object]]::new()
        for ($i=0;$i -lt $nodes.Count -and $i -lt 160 -and $rows.Count -lt 40;$i++){
            if ($i%8 -eq 0) {Assert-Session}
            $target=Get-Target $nodes[$i]
            if (!$target) {continue}
            $rows.Add(@($keys.Count,$target.role,$target.name))
            $keys.Add($target)
        }
        if (!$rows.Count) {throw 'no_web_controls'}
        Assert-Session
        $script:prior=@{stamp=[guid]::NewGuid().ToString('N');doc=(Get-Identity $doc);keys=$keys;title=$doc.Current.Name;partial=($i -lt $nodes.Count)}
        return @{ok=$true;observation_id=$prior.stamp;controls=$rows;partial=($i -lt $nodes.Count)}
    }
    if ($request.op -ne 'invoke') {throw 'invalid_operation'}
    if (!$prior -or $request.observation_id -cne $prior.stamp -or $request.index -isnot [long] -or $request.index -lt 0 -or $request.index -ge $prior.keys.Count) {throw 'stale_observation'}
    if ($request.ContainsKey('input')) { Assert-InputMode $request.input }
    $target=$prior.keys[$request.index]
    if ($request.text -isnot [string] -or ![string]::Equals($target.name,$request.text,[StringComparison]::Ordinal)) {throw 'stale_observation'}
    if (@($prior.keys | Where-Object { $_.name -ceq $target.name }).Count -gt 1) {throw 'ambiguous_label'}
    $expected=$request.expect
    $navigation=$request.ContainsKey('expect_title')
    $title=$request.expect_title
    if ($navigation -and ($title -isnot [string] -or [string]::IsNullOrWhiteSpace($title) -or $title.Length -gt 512 -or $title -ceq $prior.title)) {throw 'invalid_destination'}
    if ($expected -isnot [string] -or [string]::IsNullOrWhiteSpace($expected) -or $expected.Length -gt 160) {throw 'expect_required'}
    $gap=[Math]::Clamp([int]($cfg.action_gap_ms ?? 1000),1000,5000)
    $gapClock=[Diagnostics.Stopwatch]::StartNew()
    $last=Get-ActionTick
    $early=Wait-ActionGap $last $gap $navigation $prior $target
    $gapWait=$gapClock.ElapsedMilliseconds
    $doc=Get-CurrentDocument $prior
    if (!$navigation -and @(Find-Label $doc $expected).Count) {throw 'already_ready'}
    $found=@(Find-Label $doc $target.name)
    if ($found.Count -ne 1) {throw 'ambiguous_label'}
    $node=$found[0]
    $live=Get-Target $node
    if (!$live -or $live.key -ne $target.key -or $live.rect -ne $target.rect -or $live.role -ne $target.role -or $live.name -cne $target.name) {throw 'stale_observation'}

    $point=[Windows.Point]::new($live.x,$live.y)
    $hit=[AutomationElement]::FromPoint($point)
    for ($n=0;$n -lt 12 -and $hit -and (Get-Identity $hit) -ne $live.key;$n++) {
        $hit=[TreeWalker]::RawViewWalker.GetParent($hit)
    }
    if (!$hit -or (Get-Identity $hit) -ne $live.key) {throw 'point_obstructed'}
    Assert-Session
    if ($last -ne (Get-ActionTick)) {throw 'stale_observation'}
    $script:prior=$null
    $script:verified=$null
    try {
        if ($ProviderOnly) {
            $route=Invoke-MainControl ($request.input ?? 'auto') $node $live
        } else {
            $pattern=$node.GetCurrentPattern([InvokePattern]::Pattern)
            $route='uia'
            $script:dispatched=$true
            $pattern.Invoke()
        }
    } finally {
        if ($script:dispatched) {
            $tick=[Diagnostics.Stopwatch]::GetTimestamp()
            [IO.File]::WriteAllText("$dir/last-action","$tick")
        }
    }
    if ($session.overlay_visible) {[WebWindow]::Pulse($session.pid,$live.x,$live.y)}
    $watch=[Diagnostics.Stopwatch]::StartNew()
    $timeout=if ($navigation) {5000} else {1500}
    do {
        Assert-Session
        try {
            if ($navigation) {$doc=Find-Document}
            if ($doc -and (!$navigation -or $doc.Current.Name -ceq $title)) {
                $next=@(Find-Label $doc $expected)
                if ($next.Count -eq 1 -and ($confirmed=Get-Target $next[0]) -and [string]::Equals($confirmed.name,$expected,[StringComparison]::Ordinal)) {
                    Assert-Session
                    $script:verified=@{tick=$tick;doc=(Get-Identity $doc);title=$doc.Current.Name
                        target=$confirmed;navigation=$navigation}
                    return @{ok=$true;verified=$true;label=$expected;input=$route;navigated=$navigation;early_ready=$early;gap_wait_ms=$gapWait}
                }
            }
        } catch [ElementNotAvailableException] {
            if (!$navigation) {throw}
        }
        Start-Sleep -Milliseconds 20
    } while ($watch.ElapsedMilliseconds -lt $timeout)
    throw 'outcome_unknown'
}
function Start-LabWorker([scriptblock]$Dispatch) {
    $script:prior=$null
    $script:verified=$null
    $script:pending=$null
    while (!$overlay.HasExited) {
        $line=$script:pending ?? [WebWindow]::ReadRequest()
        $script:pending=$null
        while (!$line.Wait(25)) {
            if ($overlay.HasExited -or [IO.File]::Exists("$dir/stop") -or [IO.File]::Exists("$dir/cancel")) {exit}
        }
        if ($null -eq $line.Result) {break}
        $script:dispatched=$false
        $script:progress=$null
        $lock=$null
        try {
            $req=$line.Result | ConvertFrom-Json -AsHashtable -Depth 5
            $lock=[IO.File]::Open("$homePath/rust.lock",'OpenOrCreate','ReadWrite','ReadWrite')
            $lock.Lock(0,[long]::MaxValue)
            $result=& $Dispatch $req
        } catch {
            $reason=$_.Exception.Message
            if ($script:dispatched -and $reason -notin 'user_cancelled','client_disconnected') {$reason='outcome_unknown'}
            $result=@{ok=$false;error=$reason;retryable=$false}
            if ($script:progress) {
                $result.completed=$script:progress.completed
                $result.step=$script:progress.step
                $result.dispatched=$script:dispatched
            }
        } finally {if ($lock) {$lock.Dispose()}}
        [Console]::WriteLine(($result | ConvertTo-Json -Depth 6 -Compress))
        if ($result.error -in 'client_disconnected','user_cancelled') {break}
    }
}
if (!$ProviderOnly) {Start-LabWorker -Dispatch ${function:Invoke-LiveRequest}}
