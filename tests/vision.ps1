#requires -Version 7.4
$ErrorActionPreference='Stop'
. "$PSScriptRoot/model-worker.ps1"
Add-Type -AssemblyName System.Drawing

function New-SwatchImage([string]$Observation,[int]$Blue,[string]$Mime,[int]$Width=512) {
    $bitmap=[Drawing.Bitmap]::new($Width,256)
    $buffer=[IO.MemoryStream]::new()
    try {
        $canvas=[Drawing.Graphics]::FromImage($bitmap)
        try {
            $canvas.Clear([Drawing.Color]::White)
            $canvas.FillRectangle([Drawing.Brushes]::Blue,16+256*$Blue,16,224,224)
            $canvas.FillRectangle([Drawing.Brushes]::Red,16+256*(1-$Blue),16,224,224)
        } finally {$canvas.Dispose()}
        $format=if ($Mime -eq 'image/jpeg') {[Drawing.Imaging.ImageFormat]::Jpeg} else {[Drawing.Imaging.ImageFormat]::Png}
        $bitmap.Save($buffer,$format)
        @{observation_id=$Observation;mime=$Mime;data=[Convert]::ToBase64String($buffer.ToArray())}
    } finally {
        $bitmap.Dispose()
        $buffer.Dispose()
    }
}

$labels=@('左侧','右侧')
$task=@{goal='请选择蓝色色块所在的左侧或右侧按钮';summary='画面左右各有一个按钮。'
    allowed=@(@{text='左侧';expect='已选择'},@{text='右侧';expect='已选择'})
    done_when='已选择';require_image=$true;max_steps=1}
function New-TestRequest([string]$Observation) {
    @{op='begin';task=$task;scan=@{ok=$true;observation_id=$Observation
        controls=@(@(0,'Button','左侧'),@(1,'Button','右侧'))}}
}

$agent=Start-TestModel (Split-Path $PSScriptRoot)
try {
    $ready=Request-TestModel $agent $null
    if ($ready.status -cne 'ready' -or !$ready.vision) {throw ($ready.error ?? 'vision_unavailable')}
    $cases=@(
        @{blue=0;mime='image/png';defer=$false}
        @{blue=1;mime='image/jpeg';defer=$false}
        @{blue=1;mime='image/png';defer=$true}
        @{blue=0;mime='image/jpeg';defer=$true}
    )
    $results=foreach ($case in $cases) {
        $id=[guid]::NewGuid().ToString('N')
        $image=New-SwatchImage $id $case.blue $case.mime
        $begin=New-TestRequest $id
        $timer=[Diagnostics.Stopwatch]::StartNew()
        if ($case.defer) {
            $begin.scan.can_image=$true
            $pending=Request-TestModel $agent $begin
            if ($pending.status -cne 'need_image' -or $pending.observation_id -cne $id -or $pending.request) {
                throw "invalid_image_request $($pending.status) $($pending.reason)"
            }
            $choice=Request-TestModel $agent @{op='image';image=$image}
        } else {
            $begin.scan.image=$image
            $choice=Request-TestModel $agent $begin
        }
        if ($choice.status -cne 'dispatch' -or !$choice.image_used -or $choice.request.observation_id -cne $id -or
            $choice.request.index -ne $case.blue -or $choice.request.text -cne $labels[$case.blue] -or
            $choice.request.expect -cne '已选择' -or $choice.decision_ms -le 0) {
            throw "vision_mismatch expected=$($labels[$case.blue]) response=$($choice | ConvertTo-Json -Compress -Depth 5)"
        }
        $done=Request-TestModel $agent @{op='result';receipt=@{ok=$true;verified=$true;label='已选择'}}
        $timer.Stop()
        if ($done.status -cne 'done' -or $done.completed -ne 1 -or $done.request) {throw 'invalid_completion'}
        [ordered]@{mime=$case.mime;deferred=$case.defer;selected=$choice.request.text
            decision_ms=$choice.decision_ms;active_ms=$timer.ElapsedMilliseconds}
    }
    $invalid=New-TestRequest 'new'
    $invalid.scan.image=New-SwatchImage 'old' 0 'image/png'
    $invalidSize=New-TestRequest 'wide'
    $invalidSize.scan.image=New-SwatchImage 'wide' 1 'image/png' 1281
    $badCases=@{stale_image=$invalid;invalid_image_dimensions=$invalidSize}
    foreach ($key in $badCases.Keys) {
        $refused=Request-TestModel $agent $badCases[$key]
        if ($refused.status -cne 'handoff' -or $refused.reason -cne $key -or $refused.request -or
            $null -ne $refused.decision_ms) {throw "invalid_image_not_rejected $key"}
    }
    [ordered]@{ok=$true;rounds=$results.Count;rejected=$badCases.Count;results=$results} | ConvertTo-Json -Depth 5 -Compress
} finally {Stop-TestModel $agent}
