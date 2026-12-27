param(
    [Parameter(Mandatory = $true)][string]$RequestFile,
    [Parameter(Mandatory = $true)][string]$ResponseFile
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient
Add-Type -AssemblyName UIAutomationTypes

$script:Request = $null
$script:Operation = ''
$script:Nodes = New-Object System.Collections.ArrayList
$script:Errors = New-Object System.Collections.ArrayList

function Write-Response {
    param($Payload)
    $json = $Payload | ConvertTo-Json -Depth 100 -Compress
    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($ResponseFile, $json, $encoding)
}

function Fail {
    param([string]$Code, [string]$Message)
    $payload = [ordered]@{
        ok = $false
        operation = $script:Operation
        error_code = $Code
        error = $Message
    }
    Write-Response $payload
    exit 0
}

function Get-TextValue {
    param($Element, [string]$ControlType, [string]$ClassName, [int]$MaxChars = 4000)

    $result = $null
    $password = $false
    try { $password = [bool]$Element.Current.IsPassword } catch { }

    $maybeValue = $false
    if ($ControlType -in @('Edit', 'Document', 'ComboBox', 'Spinner')) { $maybeValue = $true }
    if ($ClassName -match 'EDIT|TEXTBOX|RICHEDIT|COMBOBOX|TEXTFIELD') { $maybeValue = $true }
    if (-not $maybeValue -or $password) {
        return [ordered]@{ value = $null; is_password = $password }
    }

    $patternObject = $null
    try {
        if ($Element.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$patternObject)) {
            $candidate = $patternObject.Current.Value
            if ($candidate -is [string] -and $candidate.Length -gt 0) {
                if ($candidate.Length -gt $MaxChars) { $candidate = $candidate.Substring(0, $MaxChars) }
                $result = $candidate
            }
        }
    } catch { }

    if ($null -eq $result) {
        try {
            $patternObject = $null
            if ($Element.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref]$patternObject)) {
                $candidate = $patternObject.DocumentRange.GetText($MaxChars)
                if ($candidate -is [string] -and $candidate.Length -gt 0) { $result = $candidate }
            }
        } catch { }
    }

    return [ordered]@{ value = $result; is_password = $password }
}

function New-NodeRecord {
    param($Element, [int]$Index, [int]$Depth, $Path, [bool]$IncludeValues, [int]$MaxChars)

    $controlType = ''
    $name = ''
    $automationId = ''
    $className = ''
    $rect = @(0, 0, 0, 0)
    $enabled = $false
    $offscreen = $false
    $focused = $false
    $nativeHandle = 0
    $runtimeId = @()

    try { $controlType = ($Element.Current.ControlType.ProgrammaticName -replace '^ControlType\.', '') } catch { }
    try { $name = [string]$Element.Current.Name } catch { }
    try { $automationId = [string]$Element.Current.AutomationId } catch { }
    try { $className = [string]$Element.Current.ClassName } catch { }
    try {
        $r = $Element.Current.BoundingRectangle
        if (-not [double]::IsInfinity($r.Left) -and -not [double]::IsNaN($r.Left) -and
            -not [double]::IsInfinity($r.Top) -and -not [double]::IsNaN($r.Top) -and
            -not [double]::IsInfinity($r.Width) -and -not [double]::IsNaN($r.Width) -and
            -not [double]::IsInfinity($r.Height) -and -not [double]::IsNaN($r.Height)) {
            $rect = @([int][math]::Round($r.Left), [int][math]::Round($r.Top), [int][math]::Round($r.Width), [int][math]::Round($r.Height))
        }
    } catch { }
    try { $enabled = [bool]$Element.Current.IsEnabled } catch { }
    try { $offscreen = [bool]$Element.Current.IsOffscreen } catch { }
    try { $focused = [bool]$Element.Current.HasKeyboardFocus } catch { }
    try { $nativeHandle = [int64]$Element.Current.NativeWindowHandle } catch { }
    try { $runtimeId = @($Element.GetRuntimeId() | ForEach-Object { [int]$_ }) } catch { }

    $record = [ordered]@{
        index = $Index
        depth = $Depth
        path = @($Path)
        runtime_id = $runtimeId
        control_type = $controlType
        name = $name
        automation_id = $automationId
        class_name = $className
        rect = $rect
        enabled = $enabled
        offscreen = $offscreen
        focused = $focused
        native_window_handle = $nativeHandle
    }

    if ($IncludeValues) {
        $textInfo = Get-TextValue -Element $Element -ControlType $controlType -ClassName $className -MaxChars $MaxChars
        $record.is_password = $textInfo.is_password
        if ($null -ne $textInfo.value) { $record.value = $textInfo.value }
    }

    return $record
}

function Get-RuntimeKey {
    param($RuntimeId)
    if ($null -eq $RuntimeId) { return '' }
    return (@($RuntimeId | ForEach-Object { [int]$_ }) -join ',')
}

function Find-Element {
    param($Root, [int[]]$RuntimeId, $Path, $walker)
    $desired = Get-RuntimeKey $RuntimeId

    if ($null -ne $Path) {
        $current = $Root
        $ok = $true
        foreach ($step in @($Path)) {
            $index = [int]$step
            $child = $walker.GetFirstChild($current)
            $i = 0
            while ($null -ne $child -and $i -lt $index) {
                $child = $walker.GetNextSibling($child)
                $i++
            }
            if ($null -eq $child) { $ok = $false; break }
            $current = $child
        }
        if ($ok) {
            $currentKey = ''
            try { $currentKey = Get-RuntimeKey $current.GetRuntimeId() } catch { }
            if ($currentKey -eq $desired) { return $current }
        }
    }

    $queue = New-Object System.Collections.Queue
    $queue.Enqueue(@($Root, 0))
    $visited = 0
    while ($queue.Count -gt 0 -and $visited -lt 8000) {
        $entry = $queue.Dequeue()
        $element = $entry[0]
        $depth = [int]$entry[1]
        $visited++
        $key = ''
        try { $key = Get-RuntimeKey $element.GetRuntimeId() } catch { }
        if ($key -eq $desired) { return $element }
        if ($depth -ge 60) { continue }
        try {
            $child = $walker.GetFirstChild($element)
            while ($null -ne $child) {
                $queue.Enqueue(@($child, $depth + 1))
                $child = $walker.GetNextSibling($child)
            }
        } catch { }
    }
    return $null
}

function Get-PatternNames {
    param($Element)
    $names = New-Object System.Collections.ArrayList
    $checks = @(
        @('Invoke', [System.Windows.Automation.InvokePattern]::Pattern),
        @('Value', [System.Windows.Automation.ValuePattern]::Pattern),
        @('Toggle', [System.Windows.Automation.TogglePattern]::Pattern),
        @('SelectionItem', [System.Windows.Automation.SelectionItemPattern]::Pattern),
        @('ExpandCollapse', [System.Windows.Automation.ExpandCollapsePattern]::Pattern),
        @('Text', [System.Windows.Automation.TextPattern]::Pattern),
        @('ScrollItem', [System.Windows.Automation.ScrollItemPattern]::Pattern)
    )
    foreach ($check in $checks) {
        $patternObject = $null
        try {
            if ($Element.TryGetCurrentPattern($check[1], [ref]$patternObject)) {
                [void]$names.Add($check[0])
            }
        } catch { }
    }
    return @($names)
}

function Get-ElementPayload {
    param($Element, [bool]$IncludeValues = $true, [int]$MaxChars = 4000)

    $node = New-NodeRecord -Element $Element -Index 0 -Depth 0 -Path @() -IncludeValues $IncludeValues -MaxChars $MaxChars
    $payload = [ordered]@{ node = $node; patterns = @(Get-PatternNames $Element) }

    try {
        $point = $Element.GetClickablePoint()
        if ($null -ne $point) { $payload.clickable_point = @([int][math]::Round($point.X), [int][math]::Round($point.Y)) }
    } catch { }

    return $payload
}

try {
    $raw = [System.IO.File]::ReadAllText($RequestFile, [System.Text.Encoding]::UTF8)
    $script:Request = $raw | ConvertFrom-Json
    $script:Operation = [string]$script:Request.op
    if ([string]::IsNullOrWhiteSpace($script:Operation)) { Fail 'invalid_request' 'Missing operation.' }

    $windowHandle = [int64]$script:Request.window
    if ($windowHandle -le 0) { Fail 'invalid_window' 'window must be a positive integer handle.' }
    $root = [System.Windows.Automation.AutomationElement]::FromHandle([IntPtr]$windowHandle)
    if ($null -eq $root) { Fail 'window_not_found' 'UIAutomation could not bind to the window handle.' }
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    if ($script:Request.view -eq 'raw') {
        $walker = [System.Windows.Automation.TreeWalker]::RawViewWalker
    }

    if ($script:Operation -eq 'tree') {
        $maxDepth = 10
        $maxNodes = 400
        $includeValues = $true
        $maxChars = 4000
        if ($null -ne $script:Request.max_depth) { $maxDepth = [int]$script:Request.max_depth }
        if ($null -ne $script:Request.max_nodes) { $maxNodes = [int]$script:Request.max_nodes }
        if ($null -ne $script:Request.include_values) { $includeValues = [bool]$script:Request.include_values }
        if ($null -ne $script:Request.max_chars) { $maxChars = [int]$script:Request.max_chars }
        $maxDepth = [math]::Max(0, [math]::Min($maxDepth, 60))
        $maxNodes = [math]::Max(1, [math]::Min($maxNodes, 8000))
        $maxChars = [math]::Max(100, [math]::Min($maxChars, 20000))

        $script:Nodes = New-Object System.Collections.ArrayList
        $script:Errors = New-Object System.Collections.ArrayList
        $script:FocusedIndex = $null
        $script:Truncated = $false

        $script:Walk = {
            param($Element, [int]$Depth, $Path)
            if ($script:Nodes.Count -ge $maxNodes) { $script:Truncated = $true; return }
            $index = $script:Nodes.Count
            try {
                $record = New-NodeRecord -Element $Element -Index $index -Depth $Depth -Path $Path -IncludeValues $includeValues -MaxChars $maxChars
                [void]$script:Nodes.Add($record)
                if ($record.focused -and $null -eq $script:FocusedIndex) { $script:FocusedIndex = $index }
            } catch {
                [void]$script:Errors.Add([ordered]@{ index = $index; depth = $Depth; error = $_.Exception.Message })
                return
            }
            if ($Depth -ge $maxDepth) {
                try {
                    if ($null -ne $walker.GetFirstChild($Element)) { $script:Truncated = $true }
                } catch { }
                return
            }
            $child = $null
            try { $child = $walker.GetFirstChild($Element) } catch { return }
            $childIndex = 0
            while ($null -ne $child) {
                if ($script:Nodes.Count -ge $maxNodes) { $script:Truncated = $true; break }
                $childPath = @($Path) + $childIndex
                & $script:Walk $child ($Depth + 1) $childPath
                try { $child = $walker.GetNextSibling($child) } catch { break }
                $childIndex++
            }
        }

        & $script:Walk $root 0 @()
        $payload = [ordered]@{
            ok = $true
            operation = 'tree'
            nodes = @($script:Nodes)
            focused_index = $script:FocusedIndex
            truncated = [bool]$script:Truncated
            node_count = $script:Nodes.Count
            errors = @($script:Errors)
            max_depth = $maxDepth
            max_nodes = $maxNodes
        }
        Write-Response $payload
        exit 0
    }

    $runtimeIdInput = @()
    if ($null -ne $script:Request.runtime_id) { $runtimeIdInput = @($script:Request.runtime_id | ForEach-Object { [int]$_ }) }
    $pathInput = $null
    if ($null -ne $script:Request.path) { $pathInput = @($script:Request.path | ForEach-Object { [int]$_ }) }

    $target = $null
    if ($runtimeIdInput.Count -gt 0 -or $null -ne $pathInput) {
        $target = Find-Element -Root $root -RuntimeId $runtimeIdInput -Path $pathInput -walker $walker
    }
    if ($null -eq $target) { Fail 'element_not_found' 'The referenced element could not be found. Re-observe the window.' }

    if ($script:Operation -eq 'element') {
        $payload = Get-ElementPayload -Element $target
        $payload.ok = $true
        $payload.operation = 'element'
        Write-Response $payload
        exit 0
    }

    if ($script:Operation -eq 'set_value' -or $script:Operation -eq 'perform') {
        if ($target.Current.IsPassword) { Fail 'password_element' 'The referenced element is a password control.' }
        if ($script:Request.cancel_file -and (Test-Path -LiteralPath $script:Request.cancel_file)) {
            Fail 'user_cancelled' 'The user pressed Esc. Stop Computer Use for this turn.'
        }
        if ($script:Request.stop_file -and (Test-Path -LiteralPath $script:Request.stop_file)) {
            Fail 'session_stopped' 'The Computer Use session was stopped.'
        }
        $action = 'set_value'
        if ($script:Operation -eq 'perform') { $action = [string]$script:Request.action }
        $patternObject = $null
        switch ($action) {
            'set_value' {
                if (-not $target.TryGetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern, [ref]$patternObject)) {
                    Fail 'value_pattern_unavailable' 'This element does not expose ValuePattern; click it and type instead.'
                }
                $value = [string]$script:Request.value
                if ($null -eq $value) { $value = '' }
                $patternObject.SetValue($value)
                Write-Response ([ordered]@{ ok = $true; operation = 'set_value' })
                exit 0
            }
            'invoke' {
                if (-not $target.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref]$patternObject)) { Fail 'pattern_unavailable' 'InvokePattern is unavailable.' }
                $patternObject.Invoke()
                Write-Response ([ordered]@{ ok = $true; operation = 'perform'; action = 'invoke' })
                exit 0
            }
            'toggle' {
                if (-not $target.TryGetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern, [ref]$patternObject)) { Fail 'pattern_unavailable' 'TogglePattern is unavailable.' }
                $patternObject.Toggle()
                Write-Response ([ordered]@{ ok = $true; operation = 'perform'; action = 'toggle' })
                exit 0
            }
            'select' {
                if (-not $target.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref]$patternObject)) { Fail 'pattern_unavailable' 'SelectionItemPattern is unavailable.' }
                $patternObject.Select()
                Write-Response ([ordered]@{ ok = $true; operation = 'perform'; action = 'select' })
                exit 0
            }
            'expand' {
                if (-not $target.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$patternObject)) { Fail 'pattern_unavailable' 'ExpandCollapsePattern is unavailable.' }
                $patternObject.Expand()
                Write-Response ([ordered]@{ ok = $true; operation = 'perform'; action = 'expand' })
                exit 0
            }
            'collapse' {
                if (-not $target.TryGetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern, [ref]$patternObject)) { Fail 'pattern_unavailable' 'ExpandCollapsePattern is unavailable.' }
                $patternObject.Collapse()
                Write-Response ([ordered]@{ ok = $true; operation = 'perform'; action = 'collapse' })
                exit 0
            }
            'focus' {
                $target.SetFocus()
                Write-Response ([ordered]@{ ok = $true; operation = 'perform'; action = 'focus' })
                exit 0
            }
            'scroll_into_view' {
                if (-not $target.TryGetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern, [ref]$patternObject)) { Fail 'pattern_unavailable' 'ScrollItemPattern is unavailable.' }
                $patternObject.ScrollIntoView()
                Write-Response ([ordered]@{ ok = $true; operation = 'perform'; action = 'scroll_into_view' })
                exit 0
            }
            default { Fail 'invalid_action' ("Unsupported UIA action: " + $action) }
        }
    }

    Fail 'invalid_request' ("Unsupported UIA operation: " + $script:Operation)
}
catch {
    try {
        Fail 'uia_failed' $_.Exception.Message
    } catch {
        exit 1
    }
}
