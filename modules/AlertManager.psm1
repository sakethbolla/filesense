<#
.SYNOPSIS
    Alert and notification module for FileSense.

.DESCRIPTION
    Provides user-facing notifications for sort operations including Windows
    toast notifications (via BurntToast module when available), console-based
    colored alerts as fallback, and confirmation prompts for destructive actions.
#>

function Send-Alert {
    <#
    .SYNOPSIS
        Sends a notification to the user via toast or console fallback.

    .DESCRIPTION
        Attempts to use the BurntToast PowerShell module for Windows toast
        notifications. If BurntToast is not installed, falls back to a
        colored console message. Supports title, message body, and urgency
        levels that control the color scheme.

    .PARAMETER Title
        The notification title.

    .PARAMETER Message
        The notification body text.

    .PARAMETER Level
        Urgency level: 'Info', 'Warning', or 'Error'. Controls color and icon.

    .EXAMPLE
        Send-Alert -Title "Sort Complete" -Message "15 files organized into 5 categories."

    .EXAMPLE
        Send-Alert -Title "Warning" -Message "Over 100 files detected." -Level Warning

    .OUTPUTS
        None. Displays notification to the user.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Title,

        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter()]
        [ValidateSet('Info', 'Warning', 'Error')]
        [string]$Level = 'Info'
    )

    $colorMap = @{
        Info    = 'Cyan'
        Warning = 'Yellow'
        Error   = 'Red'
    }

    $iconMap = @{
        Info    = '[i]'
        Warning = '[!]'
        Error   = '[X]'
    }

    # Try BurntToast first (Windows only)
    $usedToast = $false
    if (Get-Module -ListAvailable -Name BurntToast -ErrorAction SilentlyContinue) {
        try {
            Import-Module BurntToast -ErrorAction Stop
            New-BurntToastNotification -Text $Title, $Message -ErrorAction Stop
            $usedToast = $true
        }
        catch {
            Write-Verbose "BurntToast failed, falling back to console: $_"
        }
    }

    # Console fallback (always show, even if toast succeeded, for logging)
    $color = $colorMap[$Level]
    $icon = $iconMap[$Level]
    Write-Host ""
    Write-Host "  $icon $Title" -ForegroundColor $color
    Write-Host "     $Message" -ForegroundColor White
    Write-Host ""
}

function Send-SortComplete {
    <#
    .SYNOPSIS
        Sends a summary notification after a sort operation completes.

    .DESCRIPTION
        Formats the sort transaction into a human-readable summary showing
        the total files moved, any failures, and a breakdown by category.

    .PARAMETER Transaction
        The transaction object returned by Invoke-SortPlan.

    .PARAMETER Config
        The FileSense configuration object for alert settings.

    .EXAMPLE
        Send-SortComplete -Transaction $txn -Config $config

    .OUTPUTS
        None. Displays notification to the user.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Transaction,

        [Parameter()]
        [object]$Config
    )

    $alertsEnabled = $true
    if ($Config -and $Config.alerts -and $null -ne $Config.alerts.sortComplete) {
        $alertsEnabled = $Config.alerts.sortComplete
    }

    if (-not $alertsEnabled) {
        Write-Verbose "Sort complete alerts are disabled in config."
        return
    }

    # Build category breakdown
    $categories = $Transaction.moves |
        Where-Object { $_.status -eq 'moved' } |
        Group-Object -Property category

    $breakdownLines = $categories | ForEach-Object {
        "  $($_.Name): $($_.Count) file(s)"
    }
    $breakdown = $breakdownLines -join "`n"

    $level = if ($Transaction.summary.failed -gt 0) { 'Warning' } else { 'Info' }

    $message = "Organized $($Transaction.summary.moved) of $($Transaction.summary.total) files.`n$breakdown"

    if ($Transaction.summary.failed -gt 0) {
        $message += "`n  Failed: $($Transaction.summary.failed)"
    }

    Send-Alert -Title "FileSense Sort Complete" -Message $message -Level $level
}

function Confirm-DestructiveAction {
    <#
    .SYNOPSIS
        Prompts the user to confirm a potentially destructive action.

    .DESCRIPTION
        Displays a yellow warning message describing the action and requires
        the user to type 'yes' to proceed. Returns $true if confirmed,
        $false otherwise. Can be bypassed with the -Force flag.

    .PARAMETER Message
        Description of the action that requires confirmation.

    .PARAMETER Force
        If set, skips the confirmation prompt and returns $true.

    .PARAMETER Config
        The FileSense configuration object for alert settings.

    .EXAMPLE
        if (Confirm-DestructiveAction -Message "This will move 250 files.") {
            # proceed with operation
        }

    .EXAMPLE
        Confirm-DestructiveAction -Message "Move files" -Force  # Skips prompt

    .OUTPUTS
        [bool] $true if the user confirms, $false otherwise.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Message,

        [Parameter()]
        [switch]$Force,

        [Parameter()]
        [object]$Config
    )

    if ($Force) {
        return $true
    }

    $alertsEnabled = $true
    if ($Config -and $Config.alerts -and $null -ne $Config.alerts.destructiveAction) {
        $alertsEnabled = $Config.alerts.destructiveAction
    }

    if (-not $alertsEnabled) {
        return $true
    }

    Write-Host ""
    Write-Host "  [!] WARNING: $Message" -ForegroundColor Yellow
    Write-Host "      Type 'yes' to confirm, or anything else to cancel:" -ForegroundColor Yellow
    $response = Read-Host "  "

    if ($response -eq 'yes') {
        return $true
    }

    Write-Host "  Operation cancelled." -ForegroundColor DarkGray
    return $false
}

function Test-LargeFolder {
    <#
    .SYNOPSIS
        Warns the user if the target folder contains more files than the threshold.

    .DESCRIPTION
        Checks the file count against the configured threshold and displays
        a warning if exceeded. Returns $true if the folder is considered large
        (above threshold), $false otherwise.

    .PARAMETER FileCount
        The number of files detected in the target directory.

    .PARAMETER Config
        The FileSense configuration object containing alert thresholds.

    .EXAMPLE
        if (Test-LargeFolder -FileCount 250 -Config $config) {
            Write-Host "Proceeding with large folder..."
        }

    .OUTPUTS
        [bool] $true if the file count exceeds the threshold.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [int]$FileCount,

        [Parameter()]
        [object]$Config
    )

    $threshold = 100
    $enabled = $true

    if ($Config -and $Config.alerts) {
        if ($null -ne $Config.alerts.largeFolderThreshold) {
            $threshold = $Config.alerts.largeFolderThreshold
        }
        if ($null -ne $Config.alerts.largeFolder) {
            $enabled = $Config.alerts.largeFolder
        }
    }

    if (-not $enabled) {
        return $false
    }

    if ($FileCount -gt $threshold) {
        Send-Alert `
            -Title "Large Folder Detected" `
            -Message "$FileCount files found (threshold: $threshold). This may take longer and cost more API tokens." `
            -Level Warning
        return $true
    }

    return $false
}

function Test-ApiCostWarning {
    <#
    .SYNOPSIS
        Warns the user if the estimated API cost exceeds the configured threshold.

    .DESCRIPTION
        Compares the estimated cost of the classification against the configured
        threshold. Displays a warning if the estimate exceeds the limit.

    .PARAMETER EstimatedCost
        The estimated API cost in USD.

    .PARAMETER Config
        The FileSense configuration object containing cost thresholds.

    .EXAMPLE
        Test-ApiCostWarning -EstimatedCost 0.75 -Config $config

    .OUTPUTS
        [bool] $true if cost exceeds threshold and user should be warned.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [double]$EstimatedCost,

        [Parameter()]
        [object]$Config
    )

    $threshold = 0.50
    $enabled = $true

    if ($Config -and $Config.alerts) {
        if ($null -ne $Config.alerts.apiCostThreshold) {
            $threshold = $Config.alerts.apiCostThreshold
        }
        if ($null -ne $Config.alerts.apiCostWarning) {
            $enabled = $Config.alerts.apiCostWarning
        }
    }

    if (-not $enabled) {
        return $false
    }

    if ($EstimatedCost -gt $threshold) {
        Send-Alert `
            -Title "API Cost Warning" `
            -Message "Estimated cost: `$$EstimatedCost (threshold: `$$threshold)." `
            -Level Warning
        return $true
    }

    return $false
}

Export-ModuleMember -Function Send-Alert, Send-SortComplete, Confirm-DestructiveAction, Test-LargeFolder, Test-ApiCostWarning
