<#
.SYNOPSIS
    FileSense - AI-powered file organizer that sorts by meaning, not just extension.

.DESCRIPTION
    FileSense uses OpenAI GPT-4o-mini to intelligently classify and organize files
    based on filename semantics, not just file extensions. It scans a directory,
    sends file metadata to the AI for classification, previews the sort plan, and
    executes moves with full undo support.

    Pipeline: Load Config -> Validate API Key -> Scan -> Classify -> Preview -> Confirm -> Move -> Log -> Alert

.PARAMETER Path
    The directory to scan and organize. Defaults to the current directory.

.PARAMETER DryRun
    Preview the sort plan without moving any files. Useful for testing.

.PARAMETER AutoConfirm
    Skip the confirmation prompt before moving files.

.PARAMETER Undo
    Undo a previous sort operation. Use with -OperationId to target a specific
    operation, or without it to undo the most recent one.

.PARAMETER OperationId
    The operation ID to undo. Used with the -Undo flag.

.PARAMETER History
    Display a list of past sort operations.

.PARAMETER BatchSize
    Number of files to classify per API call. Defaults to 20.

.PARAMETER Recurse
    Scan subdirectories recursively.

.PARAMETER ConfigPath
    Path to a custom configuration file.

.EXAMPLE
    .\FileSense.ps1 -Path "C:\Users\me\Downloads" -DryRun
    # Preview how files would be sorted without moving anything

.EXAMPLE
    .\FileSense.ps1 -Path "C:\Users\me\Desktop" -AutoConfirm -BatchSize 30
    # Sort files automatically in batches of 30

.EXAMPLE
    .\FileSense.ps1 -Undo
    # Undo the most recent sort operation

.EXAMPLE
    .\FileSense.ps1 -Undo -OperationId "a1b2c3d4e5f6"
    # Undo a specific sort operation

.EXAMPLE
    .\FileSense.ps1 -History
    # View past sort operations

.EXAMPLE
    .\FileSense.ps1 -Path ".\projects" -Recurse
    # Recursively scan and sort a projects directory

.LINK
    https://github.com/sakethbolla/filesense
#>

[CmdletBinding(DefaultParameterSetName = 'Sort')]
param(
    [Parameter(ParameterSetName = 'Sort', Position = 0)]
    [string]$Path = '.',

    [Parameter(ParameterSetName = 'Sort')]
    [switch]$DryRun,

    [Parameter(ParameterSetName = 'Sort')]
    [switch]$AutoConfirm,

    [Parameter(ParameterSetName = 'Undo', Mandatory)]
    [switch]$Undo,

    [Parameter(ParameterSetName = 'Undo')]
    [string]$OperationId,

    [Parameter(ParameterSetName = 'History', Mandatory)]
    [switch]$History,

    [Parameter(ParameterSetName = 'Sort')]
    [int]$BatchSize,

    [Parameter(ParameterSetName = 'Sort')]
    [switch]$Recurse,

    [Parameter()]
    [string]$ConfigPath
)

# ============================================================
# Module Imports
# ============================================================
$modulesDir = Join-Path $PSScriptRoot 'modules'
Import-Module (Join-Path $modulesDir 'ConfigManager.psm1') -Force
Import-Module (Join-Path $modulesDir 'FileScanner.psm1') -Force
Import-Module (Join-Path $modulesDir 'AIClassifier.psm1') -Force
Import-Module (Join-Path $modulesDir 'FileMover.psm1') -Force
Import-Module (Join-Path $modulesDir 'UndoManager.psm1') -Force
Import-Module (Join-Path $modulesDir 'AlertManager.psm1') -Force

# ============================================================
# Banner
# ============================================================
function Show-Banner {
    Write-Host ""
    Write-Host "  ============================================" -ForegroundColor Cyan
    Write-Host "   FileSense  |  AI-Powered File Organizer" -ForegroundColor Cyan
    Write-Host "  ============================================" -ForegroundColor Cyan
    Write-Host "   Sort by meaning, not just extension." -ForegroundColor DarkGray
    Write-Host ""
}

# ============================================================
# Main Logic
# ============================================================
Show-Banner

# Load configuration
$config = Get-FSConfig -ConfigPath $ConfigPath
Initialize-Config -ConfigPath $ConfigPath

# Resolve log directory
$logDir = if ($config.undo -and $config.undo.logDirectory) {
    $config.undo.logDirectory
} else {
    Join-Path $PSScriptRoot 'logs'
}
$logDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($logDir)

# ============================================================
# Handle -History flag
# ============================================================
if ($PSCmdlet.ParameterSetName -eq 'History') {
    Write-Host "  Sort History:" -ForegroundColor Yellow
    Write-Host "  ============================================" -ForegroundColor DarkGray
    $history = Get-SortHistory -LogDirectory $logDir
    if ($history.Count -gt 0) {
        $history | Format-Table -AutoSize -Property OperationId, Timestamp, Status, Moved, Failed, SourcePath
    }
    exit 0
}

# ============================================================
# Handle -Undo flag
# ============================================================
if ($PSCmdlet.ParameterSetName -eq 'Undo') {
    $undoParams = @{ LogDirectory = $logDir }
    if ($OperationId) {
        $undoParams['OperationId'] = $OperationId
    }

    $confirmed = Confirm-DestructiveAction `
        -Message "This will reverse file moves and restore original locations." `
        -Force:$AutoConfirm `
        -Config $config

    if ($confirmed) {
        $result = Undo-SortOperation @undoParams
        $result | Format-List
    }
    exit 0
}

# ============================================================
# Sort Pipeline
# ============================================================

# 1. Resolve target path
$targetPath = Resolve-Path $Path -ErrorAction Stop
Write-Host "  Target: $targetPath" -ForegroundColor White

if ($DryRun) {
    Write-Host "  Mode:   DRY RUN (no files will be moved)" -ForegroundColor Yellow
}

# 2. Validate API key
Write-Host "  Validating API key..." -ForegroundColor DarkGray
$apiKey = Get-ApiKey -ConfigPath $ConfigPath
Write-Host "  API key: ****$(($apiKey).Substring([Math]::Max(0, $apiKey.Length - 4)))" -ForegroundColor DarkGray

# 3. Scan directory
Write-Host "`n  Scanning files..." -ForegroundColor White
$scanParams = @{
    Path            = $targetPath
    ExcludePatterns = if ($config.excludePatterns) { $config.excludePatterns } else { @() }
    IncludeHidden   = if ($config.includeHidden) { $config.includeHidden } else { $false }
    MaxFiles        = if ($config.maxFiles) { $config.maxFiles } else { 500 }
}
if ($Recurse) {
    $scanParams['Recurse'] = $true
}

$manifest = Get-FileManifest @scanParams

if ($manifest.Count -eq 0) {
    Write-Host "  No files found to organize." -ForegroundColor Yellow
    exit 0
}

Write-Host "  Found $($manifest.Count) file(s)." -ForegroundColor Green

# 4. Check for large folder
$isLarge = Test-LargeFolder -FileCount $manifest.Count -Config $config

# 5. Override batch size if provided via parameter
if ($BatchSize -gt 0) {
    $config | Add-Member -NotePropertyName 'batchSize' -NotePropertyValue $BatchSize -Force
}

# 6. Classify with AI
$sortPlan = Get-SortPlan -Manifest $manifest -ApiKey $apiKey -Config $config

if (-not $sortPlan -or $sortPlan.classifications.Count -eq 0) {
    Write-Host "  AI classification returned no results." -ForegroundColor Red
    exit 1
}

# 7. Check API cost
Test-ApiCostWarning -EstimatedCost $sortPlan.estimatedCost -Config $config | Out-Null

# 8. Show preview
Show-SortPlan -SortPlan $sortPlan -Manifest $manifest -DestinationRoot $targetPath

# 9. Dry run exits here
if ($DryRun) {
    Write-Host "  [DRY RUN] No files were moved. Remove -DryRun to execute." -ForegroundColor Yellow
    exit 0
}

# 10. Confirm
$confirmed = Confirm-DestructiveAction `
    -Message "Move $($sortPlan.classifications.Count) file(s) into category folders?" `
    -Force:$AutoConfirm `
    -Config $config

if (-not $confirmed) {
    exit 0
}

# 11. Execute moves
$transaction = Invoke-SortPlan `
    -SortPlan $sortPlan `
    -Manifest $manifest `
    -DestinationRoot $targetPath `
    -SourcePath $targetPath

# 12. Save transaction log
$maxHistory = if ($config.undo -and $config.undo.maxHistory) { $config.undo.maxHistory } else { 50 }
$logPath = Save-Transaction -Transaction $transaction -LogDirectory $logDir -MaxHistory $maxHistory
Write-Host "  Transaction log saved: $logPath" -ForegroundColor DarkGray

# 13. Send completion alert
Send-SortComplete -Transaction $transaction -Config $config

Write-Host "  Tip: Run with -Undo to reverse this operation (ID: $($transaction.operationId))" -ForegroundColor DarkGray
Write-Host ""
