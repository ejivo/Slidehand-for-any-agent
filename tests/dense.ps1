# This mode consumes generated labels only. It must never send desktop actions.
function Invoke-DenseRound([int]$Number) {
    & $guard
    $scene=Read-TestScene
    if ($scene.round -ne $Number -or $scene.controls.Count -lt 40) {throw 'dense_fixture_changed'}
    if ($scene.hits -ne $initialHits) {throw 'unexpected_input'}
    $controls=[Collections.Generic.List[object]]::new()
    $rules=@()
    $filler='这里只预览本轮目录，编号和文字需要一起核对。界面中可能有相同的英文名称，请按指定的完整标签选取。'
    $long=($Number-1)%4 -ge 2
    $summary=if ($long) {($filler*30).Substring(0,1024)} else {$filler}
    $rare='龘靐麤齉翊玺焱魑魅魍魉淼犇曌囍燚'
    for ($i=0;$i -lt 40;$i++) {
        $item=$scene.controls[$i]
        $label=('{0:D2} {1}' -f $item.id,$item.text)
        if ($long) { $label="复核记录 $($rare[$i%16]) $label" }
        $controls.Add(@($i,'Button',$label))
    }
    for ($i=0;$i -lt 16;$i++) {
        $index=($i*13+$Number*7)%40
        $rules+=@{text=$controls[$index][2];expect='复核结束'}
    }
    $slot=(($Number-1)*11+[math]::Floor(($Number-1)/16))%16
    $target=$rules[$slot].text
    $mission=@{goal="从本轮候选中选择完整文字为「$target」的一项，必须同时匹配编号和文字。"
        summary=$summary;allowed=$rules;done_when='复核结束';max_steps=1}
    $begin=@{op='begin';task=$mission;scan=@{ok=$true;observation_id="bench-$Number";controls=$controls}}
    $clock=[Diagnostics.Stopwatch]::StartNew()
    $choice=Request-TestModel $agent $begin $guard
    $outcome=$choice.reason
    if ($choice.status -eq 'dispatch') {
        if ($choice.request.text -ceq $target -and $choice.request.index -eq (($slot*13+$Number*7)%40) -and
            $choice.request.observation_id -ceq "bench-$Number") {
            $verified=Request-TestModel $agent @{op='result';receipt=@{ok=$true;verified=$true;label='复核结束'}} $guard
            if ($verified.status -ne 'done') {throw 'wrong_completion'}
            $outcome='verified'
        } else {
            $outcome='wrong_choice_blocked'
            $null=Request-TestModel $agent @{op='cancel'} $guard
        }
    }
    $clock.Stop()
    $agent.Refresh()
    $backend.Refresh()
    $row=[ordered]@{round=$Number;mode='labels_only';long=$long;summary_chars=$summary.Length;controls=$controls.Count;options=$rules.Count
        slot=$slot+1;expected=$target;selected=$choice.request.text;status=$outcome;active_ms=$clock.ElapsedMilliseconds
        decision_ms=$choice.decision_ms;tokens=$choice.completion_tokens;prompt_ms=$choice.prompt_ms;generation_ms=$choice.generation_ms
        model_mb=[math]::Round($backend.WorkingSet64/1MB,1);host_mb=[math]::Round($agent.WorkingSet64/1MB,1)}
    $json=$row | ConvertTo-Json -Compress
    $json | Add-Content -LiteralPath $log -Encoding utf8
    if ($Number%8 -eq 0 -or $outcome -ne 'verified' -or $Number -eq 1) {$json}
}
