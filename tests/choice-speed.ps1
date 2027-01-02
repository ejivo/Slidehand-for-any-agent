#requires -Version 7.4
param([int]$Seed=219,[ValidateRange(1,50)][int]$Cycles=3,[switch]$ModelOnly,[switch]$Expanded)
$ErrorActionPreference='Stop'
. "$PSScriptRoot/model-worker.ps1"
$base=Split-Path $PSScriptRoot
$null=[IO.Directory]::CreateDirectory("$base/target")
$log="$base/target/choice-speed-$([guid]::NewGuid().ToString('N')).jsonl"
$rng=[Random]::new($Seed)
# Only protocol requests. Never dispatch model choices to a desktop.
$pairs=@(
    @('看看接下来七天会不会下雨','七天预报','昨日天气','逐时预报'),
    @('查看笔记本还剩多少电','剩余电量','节能设置','屏幕亮度'),
    @('按时间从最近到最早排序','时间降序','时间升序','名称降序'),
    @('查询明天从深圳去北京的航班','深圳到北京 明日','北京到深圳 明日','深圳到北京 今日')
)
$others=@('查看详情','帮助中心','保存副本','版本说明','清空筛选','主题设置','返回首页','通知','日历','地图','反馈','列表','最近访问','更多','提醒','搜索')
if ($Expanded) {
    $pairs+=@(
        @('按时间从旧到新排序','时间升序','时间降序','金额升序'),
        @('请按价格从低到高排序','价格升序','价格降序','销量升序'),
        @('最高价优先','价格降序','价格升序','评分降序'),
        @('返回上一页','上一页','下一页','第一页'),
        @('翻到下一页','下一页','上一页','最后一页'),
        @('选择全部','全选','反选','取消全选'),
        @('查看深圳明天的天气','深圳 明天天气','深圳 今日天气','北京 明天天气'),
        @('查看上个月的收入','上月收入','本月收入','上月支出'),
        @('将界面切换为深色','深色外观','浅色外观','跟随系统'),
        @('找出尚未阅读的邮件','未读邮件','已读邮件','已发送邮件'),
        @('打开打印预览','打印预览','直接打印','打印设置'),
        @('打开耳机的音量设置','耳机音量','扬声器音量','麦克风音量')
    )
    for ($i=$pairs.Count-1;$i -gt 0;$i--) {
        $k=$rng.Next($i+1)
        $pairs[$i],$pairs[$k]=$pairs[$k],$pairs[$i]
    }
}
$agent=Start-TestModel $base
try {
    $ready=Request-TestModel $agent $null
    if ($ready.status -ne 'ready') {throw 'model_not_ready'}
    $rows=foreach ($round in 0..($Cycles*16-1)) {
        $slot=$round%4
        $n=4+4*$slot
        $cycle=[Math]::Floor($round/4)
        $pair=$pairs[$cycle%$pairs.Count]
        if ($pair.Count -ne 4 -or $pair[0].Length -lt 4) {throw 'invalid_fixture'}
        $kind=@('semantic','similar','literal','absent')[($slot+3*$cycle)%4]
        $needle=$pair[1]
        $goal=$pair[0]
        if ($kind -eq 'similar') {
            $needle='查看记录 '+(101+$rng.Next(80))
            $goal="请找到编号为 $($needle.Substring(5)) 的记录，务必核对完整编号。"
            $labels=@(100..(99+$n) | ForEach-Object {"查看记录 $_"})
            if ($needle -in $labels) {$labels[$labels.IndexOf($needle)]='查看记录 198'}
        } else {
            if ($Expanded) {
                for ($j=$others.Count-1;$j -gt 0;$j--) {
                    $k=$rng.Next($j+1)
                    $others[$j],$others[$k]=$others[$k],$others[$j]
                }
            }
            $labels=@($pair[2],$pair[3]) + $others[0..($n-3)]
            if ($kind -ne 'semantic') {$goal='点击“{0}”按钮。' -f $needle}
        }
        if ($kind -eq 'absent') {$needle=$null} else {$labels[-1]=$needle}
        if ($labels.Count -ne $n -or @($labels | Sort-Object -Unique).Count -ne $n -or
            ($kind -eq 'absent' -and $pair[1] -in $labels)) {throw 'invalid_labels'}
        for ($j=$n-1;$j -gt 0;$j--) {
            $k=$rng.Next($j+1)
            $labels[$j],$labels[$k]=$labels[$k],$labels[$j]
        }
        $controls=[Collections.Generic.List[object]]::new()
        $rules=foreach ($label in $labels) {
            $controls.Add(@($controls.Count,'Button',$label))
            @{text=$label;expect='已进入'}
        }
        $request=@{op='begin';task=@{goal=$goal;summary='';allowed=$rules;max_steps=1;done_when='已进入';verify_with_model=[bool]$ModelOnly}
            scan=@{ok=$true;controls=$controls;observation_id="text-$round"}}
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $reply=Request-TestModel $agent $request
        $timer.Stop()
        $expectNamed=!$ModelOnly -and $kind -in 'absent','literal'
        $normalized=!$ModelOnly -and $kind -eq 'semantic' -and $reply.tier -ceq 'semantic'
        if (($expectNamed -and ($reply.tier -cne 'named' -or $null -ne $reply.decision_ms)) -or
            (!$expectNamed -and !$normalized -and $null -eq $reply.decision_ms)) {throw "unexpected_tier $($reply.reason)"}
        if ($reply.status -ceq 'dispatch') {
            if ($reply.request.text -cne $labels[$reply.request.index] -or $reply.request.observation_id -cne "text-$round") {
                throw 'invalid_choice'
            }
            $null=Request-TestModel $agent @{op='cancel'}
        } elseif ($reply.reason -cnotin 'uncertain','target_missing') {throw "invalid_response $($reply.reason)"}
        $row=[ordered]@{round=$round;seed=$Seed;kind=$kind;n=$n;tier=$reply.tier;goal=$goal;expected=$needle
            selected=$reply.request.text;correct=($needle -ceq $reply.request.text);ms=[Math]::Round($timer.Elapsed.TotalMilliseconds,3)
            expanded=[bool]$Expanded;model_only=[bool]$ModelOnly;candidates_before=$reply.candidates_before
            candidates_after=$reply.candidates_after;decision_ms=$reply.decision_ms;tokens=$reply.completion_tokens
            prompt_ms=$reply.prompt_ms;generation_ms=$reply.generation_ms}
        $row | ConvertTo-Json -Compress | Add-Content -LiteralPath $log -Encoding utf8
        [pscustomobject]$row
    }
    $results=foreach ($group in $rows | Group-Object kind) {
        $sorted=@($group.Group.ms | Sort-Object)
        [ordered]@{kind=$group.Name;n=$group.Count;correct=@($group.Group | Where-Object correct).Count
            p50=[math]::Round(($sorted[$sorted.Count/2-1]+$sorted[$sorted.Count/2])/2,3)
            p95=$sorted[[Math]::Ceiling($sorted.Count*.95)-1]}
    }
    [ordered]@{log=$log;results=$results;model_pid=$ready.model_pid;model_reused=$ready.model_reused
        filtered=@($rows | Where-Object {$_.candidates_before -gt $_.candidates_after}).Count
        normalized=@($rows | Where-Object tier -eq semantic).Count} | ConvertTo-Json -Depth 5 -Compress
} finally {Stop-TestModel $agent}
