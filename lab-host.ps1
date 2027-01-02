#requires -Version 7.4
using namespace System.Windows.Automation
param([Parameter(Mandatory)][long]$Window,[int]$ReadOnlyPid,[string]$LegacyMain)
$ErrorActionPreference='Stop'
$mainRoot=$PSScriptRoot
$providerPath=Join-Path $PSScriptRoot 'lab-web/web-live.ps1'
if ($PSBoundParameters.ContainsKey('LegacyMain')) {
    $mainRoot=(Get-Item -LiteralPath $LegacyMain).FullName
    $legacy=Get-Content -Raw -LiteralPath "$mainRoot/plugin.json" | ConvertFrom-Json
    if ($legacy.name -ne 'slidehand' -or $legacy.version -cne '0.4.4') {throw 'incompatible_main'}
    $providerPath=Join-Path $PSScriptRoot 'web-live.ps1'
}
if (![IO.File]::Exists($providerPath)) {throw 'lab_not_installed'}
$providerSource=[IO.File]::ReadAllText($providerPath).Replace([string][char]13,'')
$digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($providerSource)))
$trustedProviderHashes=@(
    'CFEA38260C7CA8CEEC73F59B58C5EEC9525E36E7B92701D96978DC4A1BAA4CE1'
    '7C08B2E3EC9D95EF5BCC39A2D4C337FD07E04C788D571A384C594BC87A401049'
    '8D8688FEA5804AC9C5CCE895DA3FC8678E60380CED2C9CCC7D5184491EC1CF7D'
)
if ($digest -cnotin $trustedProviderHashes) {throw 'lab_incompatible'}
$settings=@{Main=$mainRoot;Window=$Window;ProviderOnly=$true}
if ($ReadOnlyPid) {$settings.ReadOnlyPid=$ReadOnlyPid}
# Load exactly the bytes checked above. The provider does not start a separate session.
. ([scriptblock]::Create($providerSource)) @settings
if ($session.permission -eq 'low') {throw 'read_only'}
if ($session.permission -eq 'turbo' -and ![Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {throw 'admin_required'}
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class MainInput {
    [StructLayout(LayoutKind.Sequential)] struct Rect { public int l,t,r,b; }
    [StructLayout(LayoutKind.Explicit,Size=40)] struct Input {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public ushort vk;
        [FieldOffset(10)] public ushort scan;
        [FieldOffset(12)] public uint flags;
    }
    [DllImport("user32.dll")] static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] static extern uint MapVirtualKey(uint code,uint type);
    [DllImport("user32.dll")] static extern uint SendInput(uint n,Input[] keys,int size);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h,out Rect r);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h,out uint pid);
    [DllImport("user32.dll")] static extern IntPtr SetThreadDpiAwarenessContext(IntPtr ctx);
    public static int[] Bounds(IntPtr h) {
        var prev=SetThreadDpiAwarenessContext((IntPtr)(-4));
        if(prev==IntPtr.Zero)throw new Exception("dpi_unavailable");
        try {
            Rect r;
            if(!GetWindowRect(h,out r)) throw new Exception("invalid_window");
            return new int[]{r.l,r.t,r.r-r.l,r.b-r.t};
        } finally {SetThreadDpiAwarenessContext(prev);}
    }
    public static uint Owner(IntPtr h) {
        uint pid;
        if(GetWindowThreadProcessId(h,out pid)==0) throw new Exception("invalid_window");
        return pid;
    }
    public static bool Busy() {
        foreach(int key in new int[]{1,2,4,13,16,17,18,27,32,91,92})
            if(GetAsyncKeyState(key)<0)return true;
        return false;
    }
    public static uint Tap(ushort vk) {
        var scan=(ushort)MapVirtualKey(vk,0);
        var up=new Input{type=1,vk=vk,scan=scan,flags=2};
        uint n=SendInput(2,new Input[]{new Input{type=1,vk=vk,scan=scan},up},40);
        if(n==1)SendInput(1,new Input[]{up},40);
        return n;
    }
}
'@
function Invoke-MainControl($mode,$node,$target) {
    if ($ReadOnlyPid) {throw 'read_only'}
    if ($mode -eq 'auto') {
        $mode=if ($node.GetCurrentPropertyValue([AutomationElement]::IsInvokePatternAvailableProperty)) {'uia'} else {'mouse'}
    }
    switch ($mode) {
        'uia' {$pattern=$node.GetCurrentPattern([InvokePattern]::Pattern)}
        'mouse' {
            if (!('AcuDesktopInput' -as [type])) {Add-Type -Path "$Main/bin/desktop-input.dll"}
            $bounds=[MainInput]::Bounds([IntPtr]$Window)
            $owner=[MainInput]::Owner([IntPtr]$Window)
            $record="$dir/session.json"
            $stamp=[IO.File]::GetLastWriteTimeUtc($record)
        }
        {$_ -in 'enter','space'} {
            if (![Environment]::Is64BitProcess) {throw 'x64_required'}
            if ($mode -eq 'space' -and $target.role -ne 'Button') {throw 'invalid_input'}
            if (!$node.Current.HasKeyboardFocus -or (Get-Identity ([AutomationElement]::FocusedElement)) -ne $target.key) {throw 'focus_changed'}
            $vk=if ($mode -eq 'enter') {13} else {32}
        }
        default {throw 'invalid_input'}
    }
    if ($mode -ne 'uia' -and [MainInput]::Busy()) {throw 'input_busy'}
    Assert-Session
    $script:dispatched=$true
    switch ($mode) {
        'uia' {$pattern.Invoke()}
        'mouse' {
            [AcuDesktopInput]::Perform('click',$Window,$owner,$bounds,$target.x,$target.y,0,0,2,4,1,$dir,$session.pid,$record,$stamp,$stamp,$true,0)
        }
        default {
            $sent=[MainInput]::Tap($vk)
            if (!$sent) {
                $script:dispatched=$false
                throw 'input_blocked'
            }
            if ($sent -ne 2) {throw 'outcome_unknown'}
        }
    }
    $mode
}
function Invoke-MainChain($request) {
    if ($request.steps -isnot [array] -or $request.steps.Count -lt 2 -or $request.steps.Count -gt 12 -or
        $request.index -isnot [long] -or $request.observation_id -isnot [string]) {throw 'invalid_chain'}
    foreach ($field in $request.psbase.Keys) {
        if ($field -cnotin 'op','steps','index','observation_id') {throw 'invalid_chain'}
    }
    if (!$prior -or $request.observation_id -cne $prior.stamp) {throw 'stale_observation'}
    $nextName=$null
    $currentTitle=$prior.title
    foreach ($step in $request.steps) {
        if ($step -isnot [Collections.IDictionary]) {throw 'invalid_chain'}
        foreach ($field in $step.psbase.Keys) {
            if ($field -cnotin 'text','expect','expect_title','input') {throw 'invalid_chain'}
        }
        if ($step.ContainsKey('input')) { Assert-InputMode $step.input }
        foreach ($label in $step.text,$step.expect) {
            if ($label -isnot [string] -or [string]::IsNullOrWhiteSpace($label) -or $label.Length -gt 160) {throw 'invalid_chain'}
        }
        if ($null -ne $nextName -and ![string]::Equals($step.text,$nextName,[StringComparison]::Ordinal)) {throw 'invalid_chain'}
        if ($step.ContainsKey('expect_title')) {
            $title=$step.expect_title
            if ($title -isnot [string] -or [string]::IsNullOrWhiteSpace($title) -or $title.Length -gt 512 -or $title -ceq $currentTitle) {throw 'invalid_destination'}
            $currentTitle=$title
        } elseif ($step.text -ceq $step.expect) {throw 'invalid_chain'}
        $nextName=$step.expect
    }
    $routes=[Collections.Generic.List[string]]::new()
    $script:pending=[WebWindow]::ReadRequest()
    $script:chainClock=[Diagnostics.Stopwatch]::StartNew()
    $script:progress=@{completed=0;step=1}
    $stamp=$request.observation_id
    $index=$request.index
    try {
        foreach ($step in $request.steps) {
            $script:dispatched=$false
            $script:progress.step=$script:progress.completed+1
            $action=@{op='invoke';observation_id=$stamp;index=$index;text=$step.text;expect=$step.expect}
            if ($step.ContainsKey('expect_title')) {$action.expect_title=$step.expect_title}
            if ($step.ContainsKey('input')) {$action.input=$step.input}
            $result=Invoke-LiveRequest $action
            $routes.Add($result.input)
            if (!$result.verified) {throw 'outcome_unknown'}
            $script:progress.completed++
            $script:dispatched=$false
            if ($script:progress.completed -lt $request.steps.Count) {
                # Carry the verified target forward only inside this request.
                $stamp=[guid]::NewGuid().ToString('N')
                $index=[long]0
                $proof=$script:verified
                if (!$proof) {
                    # Earlier trusted providers returned these three fields separately.
                    $proof=@{doc=$script:verifiedDoc;title=$script:verifiedTitle;target=$script:verifiedTarget}
                }
                if (!$proof.target -or $proof.target.name -cne $result.label) {throw 'outcome_unknown'}
                $script:prior=@{stamp=$stamp;doc=$proof.doc;title=$proof.title;keys=@($proof.target);partial=$false}
            }
        }
        return @{ok=$true;verified=$true;inputs=$routes;completed=$script:progress.completed;label=$result.label;elapsed_ms=$script:chainClock.ElapsedMilliseconds}
    } finally {
        $script:prior=$null
        $script:verified=$null
        $script:verifiedTarget=$null
        $script:chainClock=$null
    }
}
function Invoke-MainRequest($request) {
    if ($request -isnot [Collections.IDictionary] -or $request.op -isnot [string]) {throw 'invalid_operation'}
    if ($ReadOnlyPid -and ($request.op -cne 'read' -or $request.pin -isnot [bool] -or !$request.pin)) {throw 'read_only'}
    if ($request.op -ceq 'chain') {
        Assert-Session
        return Invoke-MainChain $request
    }
    Invoke-LiveRequest $request
}
Start-LabWorker -Dispatch ${function:Invoke-MainRequest}
