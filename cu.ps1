$entry = Join-Path $PSScriptRoot 'cu.exe'
if (!(Test-Path -LiteralPath $entry -PathType Leaf)) {
    throw 'Missing cu.exe. Extract the complete Windows Rust package.'
}

if ($args.Count -gt 0 -and $args[0] -ceq 'turbo') {
    if ($PSVersionTable.PSVersion.Major -lt 7 -or $args.Count -lt 2) {throw 'Use pwsh 7: ./cu.ps1 turbo session start'}
    $selected = & $entry config show | ConvertFrom-Json -ErrorAction Stop
    if (!$selected.ok -or $selected.config.permission -cne 'turbo') {throw 'turbo_not_selected'}
    if ($args[1] -in 'host','config','mcp','lab') {throw 'unsupported_turbo_command'}
    if ([Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        & $entry @($args[1..($args.Count-1)])
        exit $LASTEXITCODE
    }
    if ($env:ACU_HOME) {throw 'Use an elevated terminal for a custom ACU_HOME'}
    $start = [Diagnostics.ProcessStartInfo]::new($entry)
    $start.UseShellExecute = $true
    $start.Verb = 'runas'
    $start.WorkingDirectory = $PSScriptRoot
    foreach ($item in $args[1..($args.Count-1)]) {$start.ArgumentList.Add([string]$item)}
    try {
        $child = [Diagnostics.Process]::Start($start)
        $child.WaitForExit()
        $code = $child.ExitCode
        $child.Dispose()
    } catch {
        if ($_.Exception.GetBaseException().NativeErrorCode -ne 1223) {throw}
        '{"ok":false,"error":{"code":"uac_cancelled","retryable":false}}'
        exit 1
    }
    @{ok=($code -eq 0);exit_code=$code;permission='turbo'} | ConvertTo-Json -Compress
    exit $code
}

if ($args.Count -gt 0 -and $args[0] -ceq 'lab') {
    if ($args.Count -notin 3,5 -or $args[1] -cne '--window' -or $args[2] -notmatch '^[1-9][0-9]*$' -or
        ($args.Count -eq 5 -and ($args[3] -cne '--read-only-pid' -or $args[4] -notmatch '^[1-9][0-9]*$'))) {
        throw 'Usage: cu.ps1 lab --window ID [--read-only-pid PID]'
    }
    $options=@{Window=[long]$args[2]}
    if ($args.Count -eq 5) {$options.ReadOnlyPid=[int]$args[4]}
    & "$PSScriptRoot/lab-host.ps1" @options
    return
}
$provisionHost = $args.Count -eq 2 -and $args[0] -ceq 'host' -and $args[1] -ceq 'provision'
$startManagedHost = $args.Count -ge 3 -and $args[0] -ceq 'session' -and $args[1] -ceq 'start' -and
    ('--agent-managed' -cin $args -or '--agent-managed=true' -cin $args)
$checkHost = $args.Count -eq 2 -and $args[0] -ceq 'host' -and $args[1] -ceq 'status'
$warmHost = $args.Count -eq 2 -and $args[0] -ceq 'host' -and $args[1] -ceq 'start'
if ($provisionHost -or $startManagedHost -or $checkHost -or $warmHost) {
    try {
        function Get-AcuHostStatus {
            $response = & $entry host status | ConvertFrom-Json -ErrorAction Stop
            if (!$response.ok) { throw $response.error.message }
            return $response.host
        }

        $acuHost = Get-AcuHostStatus
        if ($provisionHost) {
            $hostLauncher = Join-Path $PSScriptRoot 'bin/cu-host.exe'
            if (!(Test-Path -LiteralPath $hostLauncher -PathType Leaf)) {
                throw 'Missing bin/cu-host.exe. Extract the complete Windows Rust package.'
            }
            # Quote the installation path using Windows argv rules, including a trailing slash.
            $installation = '"' + ($acuHost.state_directory -replace '(\\+)$', '$1$1') + '"'
            $action = New-ScheduledTaskAction -Execute $hostLauncher -Argument $installation -WorkingDirectory $PSScriptRoot -ErrorAction Stop
            $sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
            $principal = New-ScheduledTaskPrincipal -UserId $sid -LogonType Interactive -RunLevel Limited -ErrorAction Stop
            $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -ErrorAction Stop
            Register-ScheduledTask -TaskName $acuHost.task -Action $action -Principal $principal -Settings $settings -Force -ErrorAction Stop | Out-Null
            [IO.File]::WriteAllText((Join-Path $acuHost.state_directory 'rust-task'), $acuHost.task)
            @{ok=$true; host=Get-AcuHostStatus} | ConvertTo-Json -Compress -Depth 4
            exit 0
        }

        if ($checkHost -or ($acuHost.registered -and !$acuHost.active)) {
            $task = Get-ScheduledTask -TaskName $acuHost.task -TaskPath '\' -ErrorAction SilentlyContinue
            $expected = Join-Path $PSScriptRoot 'bin/cu-host.exe'
            $quoted = '"' + ($acuHost.state_directory -replace '(\\+)$', '$1$1') + '"'
            $valid = $task -and $task.State -ne 'Disabled' -and $task.Actions.Count -eq 1 -and
                $task.Actions[0].Execute -eq $expected -and $task.Actions[0].Arguments -eq $quoted -and
                (Test-Path -LiteralPath $expected -PathType Leaf)
            $acuHost | Add-Member -NotePropertyName task_valid -NotePropertyValue ([bool]$valid)
            if ($checkHost) {
                $acuHost.registered = $acuHost.registered -and $valid
                @{ok=$true; host=$acuHost} | ConvertTo-Json -Compress -Depth 4
                exit 0
            }
            if (!$valid) { throw 'Missing or outdated task. Run .\cu.ps1 host provision.' }
        }
        if ($acuHost.registered -and !$acuHost.active) {
            Start-ScheduledTask -TaskName $acuHost.task -ErrorAction Stop
            $wait = [Diagnostics.Stopwatch]::StartNew()
            do {
                $acuHost = Get-AcuHostStatus
                if ($acuHost.active) { break }
                Start-Sleep -Milliseconds 80
            } while ($wait.ElapsedMilliseconds -lt 9000)
            if (!$acuHost.active) { throw 'The scheduled host did not become ready.' }
        }
        if ($warmHost) {
            if (!$acuHost.active) {throw 'Run .\cu.ps1 host provision before host start.'}
            @{ok=$true; host=$acuHost} | ConvertTo-Json -Compress -Depth 4
            exit 0
        }
    } catch {
        $code = if ($provisionHost) { 'host_scheduler_unavailable' } else { 'host_unavailable' }
        @{ok=$false; error=@{code=$code; message=$_.Exception.GetBaseException().Message}} | ConvertTo-Json -Compress
        exit 1
    }
}

$manualPointer = $args.Count -gt 0 -and $args[0] -eq 'desktop-input'
$pointerLibrary = Join-Path $PSScriptRoot 'bin/desktop-input.dll'
$autoPointer = $args.Count -gt 0 -and $args[0] -in @('click', 'scroll') -and
    (Test-Path -LiteralPath $pointerLibrary -PathType Leaf)
if ($manualPointer -or $autoPointer) {
    try {
        if ($manualPointer) {
            if ($args.Count -lt 2 -or $args[1] -notin @('click', 'scroll')) {
                throw [InvalidOperationException]::new('invalid_argument')
            }
            $actionArgs = $args[1..($args.Count - 1)]
            $response = & $entry @actionArgs --prepare-pointer
        } else {
            $response = & $entry @args --auto-pointer
        }
        $status = $LASTEXITCODE
        if ($status -ne 0) {
            $response
            exit $status
        }
        $plan = ($response | ConvertFrom-Json -ErrorAction Stop).pointer
        if (!$plan) {
            $response
            exit $status
        }
        if (!('AcuDesktopInput' -as [type])) {
            Add-Type -Path $pointerLibrary -ErrorAction Stop
        }
        $observationStamp = [IO.File]::GetLastWriteTimeUtc($plan.observation_file)
        $sessionPath = Join-Path $plan.directory 'session.json'
        $sessionStamp = [IO.File]::GetLastWriteTimeUtc($sessionPath)
        $session = Get-Content -LiteralPath $sessionPath -Raw | ConvertFrom-Json
        $observation = Get-Content -LiteralPath $plan.observation_file -Raw | ConvertFrom-Json
        if ($session.session_id -ne $plan.session_id -or $session.pid -ne $plan.overlay_pid) {
            throw [InvalidOperationException]::new('no_active_session')
        }
        if ($observation.observation_id -ne $plan.observation_id) {
            throw [InvalidOperationException]::new('stale_observation')
        }
        [AcuDesktopInput]::Perform(
            $plan.action, $plan.window, $plan.pid, [int[]]$plan.rect, $plan.x, $plan.y,
            $plan.dx, $plan.dy, $plan.down, $plan.up, $plan.count, $plan.directory,
            $plan.overlay_pid, $plan.observation_file, $observationStamp, $sessionStamp,
            $false, [long]$plan.previous_action)
        $reply = @{ok=$true; action=$plan.action; window=$plan.window; method='desktop-input'}
        if (!$plan.no_refresh) {
            $snapshotArgs = @('snapshot', '--window', $plan.window)
            if ($plan.refresh_llm) { $snapshotArgs += @('--fast', '--llm') }
            elseif ($plan.refresh_fast) { $snapshotArgs += @('--fast', '--compact') }
            try {
                $refreshed = & $entry @snapshotArgs | ConvertFrom-Json -ErrorAction Stop
                if ($refreshed.ok) {
                    $reply.state = $refreshed.state
                    $after = Get-Content -LiteralPath $plan.observation_file -Raw | ConvertFrom-Json
                    if ($null -ne $after.digest -and $null -ne $observation.digest) {
                        $reply.screen_changed = $after.digest -ne $observation.digest
                    }
                } else { $reply.refresh_error = $refreshed.error }
            } catch {
                $reply.refresh_error = @{code='refresh_failed'; message=$_.Exception.Message}
            }
        }
        $reply | ConvertTo-Json -Compress -Depth 25
        exit 0
    } catch {
        $message = $_.Exception.GetBaseException().Message
        $code = if ($message -cmatch '^[a-z_]+$') { $message } else { 'desktop_input_failed' }
        if ($code -eq 'user_cancelled') {
            @{ok=$false; paused=$true; error=@{code=$code; source='physical_esc'; retryable=$false; message='User pressed Esc. Stop the entire task and wait for new user instructions.'}} | ConvertTo-Json -Compress
        } else {
            @{ok=$false; error=@{code=$code; message=$message}} | ConvertTo-Json -Compress
        }
        exit 1
    }
}
if ($args.Count -gt 0 -and $args[0] -ceq 'batch' -and (Test-Path -LiteralPath $pointerLibrary -PathType Leaf)) {
    & $entry @args --auto-pointer
    exit $LASTEXITCODE
}
& $entry @args
exit $LASTEXITCODE
