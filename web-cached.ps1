#requires -Version 7.4
using namespace System.Windows.Automation
param([Parameter(Mandatory)][string]$Main,[Parameter(Mandatory)][long]$Window,[switch]$TimerOnly)

# Import the existing session, worker and live verification without starting a second loop.
. "$PSScriptRoot/web-live.ps1" -Main $Main -Window $Window -ProviderOnly
# Standalone mode allows UIA Invoke only. No main-controller keyboard or mouse routes.
$ProviderOnly=$false
if ($session.permission -ne 'standard') {throw 'standard_session_required'}

$scanCache=[CacheRequest]::new()
$scanCache.TreeScope=[TreeScope]::Element
$scanCache.AutomationElementMode=[AutomationElementMode]::None
foreach ($property in @(
    [AutomationElement]::RuntimeIdProperty, [AutomationElement]::ControlTypeProperty,
    [AutomationElement]::NameProperty, [AutomationElement]::IsOffscreenProperty,
    [AutomationElement]::IsEnabledProperty, [AutomationElement]::IsPasswordProperty,
    [AutomationElement]::BoundingRectangleProperty, [AutomationElement]::IsInvokePatternAvailableProperty
)) { $scanCache.Add($property) }

function Read-CachedControls($doc,$filter,[string]$target) {
    $docKey=Get-Identity $doc
    $title=$doc.Current.Name
    $scope=$scanCache.Activate()
    try { $nodes=$doc.FindAll($desc,$filter) }
    finally { $scope.Dispose() }

    $keys=[Collections.Generic.List[object]]::new()
    $rows=[Collections.Generic.List[object]]::new()
    for ($i=0;$i -lt $nodes.Count -and $i -lt 160 -and $rows.Count -lt 40;$i++) {
        if ($i%8 -eq 0) {Assert-Session}
        $node=$nodes[$i]
        $info=$node.Cached
        if ($info.IsOffscreen -or !$info.IsEnabled -or $info.IsPassword -or
            !$node.GetCachedPropertyValue([AutomationElement]::IsInvokePatternAvailableProperty)) {continue}
        $name=$info.Name
        if ($target -and ![string]::Equals($name,$target,[StringComparison]::Ordinal)) {continue}
        $r=$info.BoundingRectangle
        if ([string]::IsNullOrWhiteSpace($name) -or $name.Length -gt 160 -or
            $r.IsEmpty -or $r.Width -le 0 -or $r.Height -le 0) {continue}
        $key=$node.GetCachedPropertyValue([AutomationElement]::RuntimeIdProperty) -join ','
        if (!$key) {continue}
        $role=$info.ControlType.ProgrammaticName.Split('.')[-1]
        $rows.Add(@($keys.Count,$role,$name))
        $keys.Add(@{key=$key;name=$name;role=$role;rect=$r;x=[int]($r.X+$r.Width/2);y=[int]($r.Y+$r.Height/2)})
    }
    Assert-Session
    if ($target -and ($rows.Count -gt 1 -or $i -lt $nodes.Count)) {throw 'ambiguous_label'}
    if (!$rows.Count) {
        if ($target) {return}
        throw 'no_web_controls'
    }
    if (!$docKey -or $docKey -ne (Get-Identity $doc) -or $title -cne $doc.Current.Name) {throw 'stale_observation'}
    $script:prior=@{stamp=[guid]::NewGuid().ToString('N');doc=$docKey;keys=$keys;title=$title;partial=([bool]$target -or $i -lt $nodes.Count)}
    return @{ok=$true;observation_id=$prior.stamp;controls=$rows;partial=$prior.partial}
}

function New-WebSignal {
    if (!('WebChangeSignal' -as [type])) {
        $refs=@([AutomationElement].Assembly.Location,[AutomationProperty].Assembly.Location,[Windows.Rect].Assembly.Location,'System.Threading')
        Add-Type -Path "$PSScriptRoot/WebChangeSignal.cs" -ReferencedAssemblies $refs
    }
    [WebChangeSignal]::new([AutomationElement]::FromHandle([IntPtr]$Window))
}

function Wait-WebTarget([string]$target,[int]$limit) {
    $filter=[AndCondition]::new($controlFilter,[PropertyCondition]::new([AutomationElement]::NameProperty,$target))
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $signal=$null
    $checks=0
    $events=0
    $wake='initial'
    try {
        while ($true) {
            Assert-Session
            $checks++
            $reply=$null
            try {
                $doc=Find-Document
                if ($doc) { $reply=Read-CachedControls $doc $filter $target }
            } catch [ElementNotAvailableException] {
                # A navigation can replace the document while the cache is built.
            }
            if ($reply) {
                $reply.wait=@{checks=$checks;events=$events;wake=$wake;ms=$clock.ElapsedMilliseconds}
                return $reply
            }
            if ($clock.ElapsedMilliseconds -ge $limit) {throw 'target_timeout'}
            if ($checks -eq 1 -and !$TimerOnly) {
                try { $signal=New-WebSignal } catch { $signal=$null }
                # Close the gap between the first query and registration.
                if ($signal) {
                    $wake='recheck'
                    continue
                }
            }
            $since=$clock.ElapsedMilliseconds
            $next=[Math]::Min([long]$limit,$since+150)
            $wake='timer'
            while ($clock.ElapsedMilliseconds -lt $next) {
                Assert-Session
                $slice=[int][Math]::Clamp($next-$clock.ElapsedMilliseconds,1L,20L)
                if ($null -eq $signal) {Start-Sleep -Milliseconds $slice}
                elseif ($signal.Wait($slice)) {
                    $events++
                    $wake='event'
                    $quiet=[Math]::Min([long]$limit,$since+15)-$clock.ElapsedMilliseconds
                    if ($quiet -gt 0) {Start-Sleep -Milliseconds $quiet}
                    break
                }
            }
        }
    } finally {
        if ($signal) { $signal.Dispose() }
    }
}

function Invoke-CachedRequest($request) {
    if ($request.op -cne 'scan') {
        if ($request.ContainsKey('wait_for') -or $request.ContainsKey('timeout_ms')) {throw 'invalid_wait'}
        return Invoke-LiveRequest $request
    }
    $script:prior=$null
    Assert-Session
    if ([IO.File]::Exists("$homePath/config.json") -and (Read-Record "$homePath/config.json").uia_enabled -eq $false) {
        throw 'uia_unavailable'
    }
    if ($request.ContainsKey('wait_for') -or $request.ContainsKey('timeout_ms')) {
        $label=$request.wait_for
        $limit=$request.timeout_ms ?? 1500L
        if ($label -isnot [string] -or [string]::IsNullOrWhiteSpace($label) -or $label.Length -gt 160 -or
            $limit -isnot [long] -or $limit -lt 0 -or $limit -gt 5000) {throw 'invalid_wait'}
        return Wait-WebTarget $label $limit
    }
    for ($n=0;$n -lt 10;$n++) {
        $doc=Find-Document
        if ($doc) {return Read-CachedControls $doc $controlFilter ''}
        Start-Sleep -Milliseconds 50
    }
    throw 'document_unavailable'
}

Start-LabWorker -Dispatch ${function:Invoke-CachedRequest}
