$ErrorActionPreference='Stop'
try {
    Add-Type -AssemblyName System.Windows.Forms
    $line=[Console]::ReadLine()
    if ($null -eq $line) {exit 0}
    $request=$line | ConvertFrom-Json
    $p=$request.plan
    $file=Join-Path $p.directory 'session.json'
    $stamp=[IO.File]::GetLastWriteTimeUtc($file)
    $obsStamp=[IO.File]::GetLastWriteTimeUtc($p.observation_file)
    $session=[IO.File]::ReadAllText($file) | ConvertFrom-Json
    $obs=[IO.File]::ReadAllText($p.observation_file) | ConvertFrom-Json
    if ($session.session_id -cne $p.session_id -or $session.pid -ne $p.overlay_pid -or $session.mcp_owner) { throw 'session_changed' }
    if ($obs.observation_id -cne $p.observation_id) { throw 'stale_observation' }
    if ($p.action -eq 'scroll' -and ($p.dx -ne 0 -or $p.dy -ne 0)) { throw 'invalid_pointer_plan' }
    Add-Type -LiteralPath $request.library
    $cursor=[Windows.Forms.Cursor]::Position
    if ($cursor.X -ne $request.origin[0] -or $cursor.Y -ne $request.origin[1]) {throw 'origin_changed'}
    if ($cursor.X -ne $p.x -or $cursor.Y -ne $p.y) {
        # Only move while the same validated foreground target is still available.
        $dx=$p.x-$cursor.X
        $dy=$p.y-$cursor.Y
        $frames=[int][Math]::Ceiling((85+0.36*[Math]::Sqrt($dx*$dx+$dy*$dy))/4)
        $old=$cursor
        for ($i=1;$i -le $frames;$i++) {
            $t=$i/$frames
            $u=$t*$t*(3-2*$t)
            $next=[Drawing.Point]::new($cursor.X+[int]($dx*$u),$cursor.Y+[int]($dy*$u))
            if ($next -eq $old) {continue}
            if ([Windows.Forms.Cursor]::Position -ne $old) {throw 'cursor_moved'}
            # Use the host's zero-delta operation to recheck focus, desktop and session.
            [AcuDesktopInput]::Perform('scroll',$p.window,$p.pid,[int[]]$p.rect,$next.X,$next.Y,
                0,0,0,0,1,$p.directory,$p.overlay_pid,$p.observation_file,$obsStamp,$stamp,
                $false,[long]$p.previous_action)
            $p.previous_action=[long][IO.File]::ReadAllText((Join-Path $p.directory 'last-action'))
            $old=$next
        }
        if ([Windows.Forms.Cursor]::Position -ne $old) {throw 'cursor_moved'}
    }
    [AcuDesktopInput]::Perform($p.action,$p.window,$p.pid,[int[]]$p.rect,$p.x,$p.y,
        0,0,$p.down,$p.up,$p.count,$p.directory,$p.overlay_pid,$p.observation_file,
        $obsStamp,$stamp,$false,[long]$p.previous_action)
    [Console]::WriteLine('ok')
} catch {
    $reason=$_.Exception.GetBaseException().Message
    if ($reason -cnotmatch '^[a-z_]+$') {$reason='desktop_input_failed'}
    [Console]::WriteLine($reason)
    exit 1
}
