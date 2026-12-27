$acuPreviousHome = $env:ACU_HOME
$acuExitCode = 1
try {
    if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'run_cu.py') -PathType Leaf) {
        $entry = Join-Path $PSScriptRoot 'run_cu.py'
        $python = if ($env:ACU_PYTHON) {
            [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($env:ACU_PYTHON))
        } else {
            Join-Path $PSScriptRoot '.venv/Scripts/python.exe'
        }
        if (!$env:ACU_HOME) { $env:ACU_HOME = Join-Path $PSScriptRoot '.acu-state' }
    } else {
        $env:ACU_HOME = $PSScriptRoot
        $python = Join-Path $PSScriptRoot 'venv/Scripts/python.exe'
        $entry = Join-Path $PSScriptRoot 'app/run_cu.py'
    }
    if (!(Test-Path -LiteralPath $python -PathType Leaf)) {
        throw 'Prepare the Python environment described in README.md or set ACU_PYTHON to its python.exe.'
    }
    $statePath = [IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($env:ACU_HOME))
    $env:ACU_HOME = $statePath
    $marker = Join-Path $statePath 'desktop-task-ready'

    if ($args.Count -ge 2 -and $args[0] -eq 'host' -and $args[1] -eq 'provision') {
        $ErrorActionPreference = 'Stop'
        $task = & $python -B -E -X utf8 $entry host task-name
        if ($LASTEXITCODE -ne 0) { throw 'Could not identify the desktop task.' }
        $taskName = ($task | ConvertFrom-Json).host.task
        $pythonw = Join-Path (Split-Path -Parent $python) 'pythonw.exe'
        if (!(Test-Path -LiteralPath $pythonw -PathType Leaf)) { throw 'pythonw.exe is required for the on-demand desktop host.' }
        [IO.Directory]::CreateDirectory($statePath) | Out-Null
        $arguments = '-B -E -X utf8 "' + $entry + '" host serve --automatic --installation "' + $statePath + '"'
        $action = New-ScheduledTaskAction -Execute $pythonw -Argument $arguments -WorkingDirectory $PSScriptRoot
        $principal = New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().User.Value) -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero)
        Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Settings $settings -Force | Out-Null
        [IO.File]::WriteAllText($marker, $taskName)
        @{ok=$true; host=@{registered=$true; task=$taskName}} | ConvertTo-Json -Compress
        $acuExitCode = 0
    } else {
        if ($args.Count -ge 3 -and $args[0] -eq 'session' -and $args[1] -eq 'start' -and
            $args -contains '--agent-managed' -and (Test-Path -LiteralPath $marker)) {
            $taskName = (Get-Content -LiteralPath $marker -Raw).Trim()
            if ($taskName -match '^AgentComputerUse-[a-f0-9]{20}$') {
                $status = & $python -B -E -X utf8 $entry host status | ConvertFrom-Json
                if (!$status.host.active) {
                    try {
                        Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
                        $deadline = [DateTime]::UtcNow.AddSeconds(12)
                        do {
                            Start-Sleep -Milliseconds 100
                            $status = & $python -B -E -X utf8 $entry host status | ConvertFrom-Json
                        } until ($status.host.active -or [DateTime]::UtcNow -ge $deadline)
                    } catch {
                        # The CLI retains its own scheduler error and structured diagnostics.
                    }
                }
            }
        }
        & $python -B -E -X utf8 $entry @args
        $acuExitCode = $LASTEXITCODE
    }
} catch {
    @{ok=$false; error=@{code='host_scheduler_unavailable'; message=$_.Exception.Message}} | ConvertTo-Json -Compress
} finally {
    $env:ACU_HOME = $acuPreviousHome
}
exit $acuExitCode
