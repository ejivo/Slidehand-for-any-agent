param(
    [Parameter(Mandatory)][string]$Samples,
    [Parameter(Mandatory)][string]$Exe
)
$ErrorActionPreference = 'Stop'
foreach ($frame in Get-ChildItem -LiteralPath $Samples -Filter '*.png' -File) {
    $data = Get-Content -Raw -Encoding utf8 -LiteralPath ([IO.Path]::ChangeExtension($frame.FullName,'json')) | ConvertFrom-Json
    $result = & $Exe analyze --file $frame.FullName | ConvertFrom-Json
    if (!$result.ok -or $result.vision.ocr -ne 'ok') { throw "OCR failed on $frame" }
    $targets = @($data.state.controls | Where-Object {
        $_.visible -and $_.fullyVisible -ne $false -and $_.text -and $_.kind -in 'Painted','Button'
    })
    $correct = 0
    $missing = 0
    $duplicates = 0
    $issues = foreach ($item in $targets) {
        $x,$y,$w,$h = $item.rect
        $buttons = @($result.vision.buttons | Where-Object {
            $px = $_.center[0] + $data.shot.origin_x
            $py = $_.center[1] + $data.shot.origin_y
            $px -ge $x -and $px -lt ($x+$w) -and $py -ge $y -and $py -lt ($y+$h)
        })
        if ($buttons.Count -eq 1 -and $buttons[0].text -ceq $item.text) { $correct++ }
        else {
            if (!$buttons.Count) { $missing++ }
            if ($buttons.Count -gt 1) { $duplicates++ }
            "$($item.text)=$($buttons.text -join '|')"
        }
    }
    [pscustomobject]@{ Round=$data.state.round; Total=$targets.Count; Exact=$correct; Miss=$missing; Multi=$duplicates; Ms=$result.elapsed_ms[0]; Errors=$issues -join ' ' }
}
