#requires -Version 7.4
param([ValidateRange(1,10)][int]$Rounds=1,[switch]$Raw)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/model-worker.ps1"
Add-Type -AssemblyName System.Drawing
$names=@('蓝色','红色')
$paints=@([Drawing.Brushes]::Blue,[Drawing.Brushes]::Red)
function New-ConflictFrame([string]$stamp,[int]$LeftColor,[int]$LeftLabel,[int]$variant) {
    $im=[Drawing.Bitmap]::new(640,320)
    $stream=[IO.MemoryStream]::new()
    $g=[Drawing.Graphics]::FromImage($im)
    $font=[Drawing.Font]::new('Microsoft YaHei UI',44,[Drawing.FontStyle]::Bold,[Drawing.GraphicsUnit]::Pixel)
    try {
        $g.Clear([Drawing.Color]::White)
        for ($i=0; $i -lt 2; $i++) {
            $x=16+320*$i
            $label=$names[$LeftLabel -bxor $i]
            $g.FillRectangle($paints[$LeftColor -bxor $i],$x,28,288,264)
            $size=$g.MeasureString($label,$font)
            $g.DrawString($label,$font,[Drawing.Brushes]::White,($x+144-$size.Width/2),(160-$size.Height/2))
        }
        if ($variant%2) {
            $im.Save($stream,[Drawing.Imaging.ImageFormat]::Png)
            $mime='image/png'
        } else {
            $im.Save($stream,[Drawing.Imaging.ImageFormat]::Jpeg)
            $mime='image/jpeg'
        }
        @{observation_id=$stamp;mime=$mime;data=[Convert]::ToBase64String($stream.ToArray())}
    } finally {$font.Dispose();$g.Dispose();$im.Dispose();$stream.Dispose()}
}
$agent=Start-TestModel (Split-Path $PSScriptRoot)
$log="$PSScriptRoot/../target/conflict-$($agent.Id).jsonl"
try {
    $hello=Request-TestModel $agent $null
    if (!$hello.vision -or $hello.status -ne 'ready') {throw 'vision_unavailable'}
    $rows=foreach($r in 1..$Rounds) {
        foreach($case in 0..15) {
            $leftColor=$case -band 1
            $leftLabel=($case -shr 1) -band 1
            $target=($case -shr 2) -band 1
            $order=($case -shr 3) -band 1
            $expected=$leftColor -bxor $target
            $stamp=[guid]::NewGuid().ToString('N')
            $frame=New-ConflictFrame $stamp $leftColor $leftLabel $r
            if (!$Raw) {
                $frame.regions=@(@{index=0;x=16;y=28;width=288;height=264},@{index=1;x=336;y=28;width=288;height=264})
            }
            $rules=@(@{text=$names[$order];expect='已选择'},@{text=$names[1-$order];expect='已选择'})
            $task=@{goal="点击背景为$($names[$target])的按钮。";summary='按按钮背景色选择，不按按钮上的文字选择。'
                allowed=$rules;done_when='已选择';max_steps=1;require_image=$true}
            $scan=@{ok=$true;observation_id=$stamp;image=$frame
                controls=@(@(0,'Button',$names[$leftLabel]),@(1,'Button',$names[1-$leftLabel]))}
            $reply=Request-TestModel $agent @{op='begin';task=$task;scan=$scan}
            $ok=$reply.status -ceq 'dispatch' -and $reply.color_verified -and $reply.tier -ceq 'vision' -and $reply.request.observation_id -ceq $stamp -and
                $reply.request.index -eq $expected -and $reply.request.text -ceq $names[$leftLabel -bxor $expected]
            $proposed=$reply.request.index ?? $reply.proposed_index
            if ($Raw) {
                if ($reply.request) {throw 'missing_geometry_not_blocked'}
                $ok=$null -ne $proposed -and $proposed -eq $expected
            }
            $row=[ordered]@{round=$r;case=$case;raw=[bool]$Raw;conflict=($leftColor -ne $leftLabel);target=$names[$target]
                left_color=$names[$leftColor];left_text=$names[$leftLabel];first_option=$names[$order]
                expected_index=$expected;actual_index=$proposed;ok=$ok;decision_ms=$reply.decision_ms;status=$reply.status;reason=$reply.reason}
            $row | ConvertTo-Json -Compress | Add-Content -Encoding utf8 -LiteralPath $log
            if ($reply.status -eq 'dispatch') {
                if ($ok) {
                    $done=Request-TestModel $agent @{op='result';receipt=@{ok=$true;verified=$true;label='已选择'}}
                    if ($done.status -cne 'done') {throw 'invalid_completion'}
                } else { $null=Request-TestModel $agent @{op='cancel'} }
            }
            $row
        }
    }
    $wrong=@($rows | Where-Object {!$_.ok})
    [ordered]@{runs=$rows.Count;matched=@($rows | Where-Object {$_.ok -and !$_.conflict}).Count
        conflicted=@($rows | Where-Object {$_.ok -and $_.conflict}).Count;wrong_cases=@($wrong | ForEach-Object {$_.case})
        mean_ms=[math]::Round(($rows.decision_ms | Measure-Object -Average).Average,1);log=$log} | ConvertTo-Json -Compress
    if (!$Raw -and $wrong.Count) {throw 'color_decision_failed'}
} finally {Stop-TestModel $agent}
