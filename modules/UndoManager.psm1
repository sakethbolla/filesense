<#
.SYNOPSIS
    Undo and transaction logging module for FileSense.

.DESCRIPTION
    Maintains a JSON-based transaction log for every sort operation. Each
    operation is saved as an individual JSON file in the logs directory,
    enabling full reversal of file moves in LIFO order. Also handles
    cleanup of empty directories after undo operations.
#>

function Save-Transaction {
    <#
    .SYNOPSIS
        Writes a sort operation transaction to a JSON log file.

    .DESCRIPTION
        Takes a transaction object (returned by Invoke-SortPlan) and persists
        it as a JSON file in the configured logs directory. The filename is
        based on the operationId for easy lookup. Enforces the maxHistory
        limit by pruning the oldest logs when exceeded.

    .PARAMETER Transaction
        The transaction object from Invoke-SortPlan.

    .PARAMETER LogDirectory
        The directory where transaction logs are stored. Defaults to './logs'.

    .PARAMETER MaxHistory
        Maximum number of transaction logs to keep. Defaults to 50.

    .EXAMPLE
        Save-Transaction -Transaction $txn -LogDirectory "./logs"

    .OUTPUTS
        [string] The full path to the saved transaction file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Transaction,

        [Parameter()]
        [string]$LogDirectory = './logs',

        [Parameter()]
        [int]$MaxHistory = 50
    )

    $resolvedLogDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogDirectory)

    if (-not (Test-Path $resolvedLogDir)) {
        New-Item -ItemType Directory -Path $resolvedLogDir -Force | Out-Null
    }

    $fileName = "$($Transaction.operationId).json"
    $filePath = Join-Path $resolvedLogDir $fileName

    $Transaction | ConvertTo-Json -Depth 10 | Set-Content -Path $filePath -Encoding UTF8

    Write-Verbose "Transaction saved: $filePath"

    # Prune old logs if exceeding maxHistory
    $existingLogs = Get-ChildItem -Path $resolvedLogDir -Filter '*.json' | Sort-Object CreationTime
    if ($existingLogs.Count -gt $MaxHistory) {
        $toRemove = $existingLogs | Select-Object -First ($existingLogs.Count - $MaxHistory)
        foreach ($old in $toRemove) {
            Remove-Item $old.FullName -Force
            Write-Verbose "Pruned old transaction log: $($old.Name)"
        }
    }

    return $filePath
}

function Get-SortHistory {
    <#
    .SYNOPSIS
        Lists past sort operations sorted by date (newest first).

    .DESCRIPTION
        Reads all transaction JSON files from the logs directory and returns
        a summary of each operation including its ID, timestamp, status,
        source path, and move counts.

    .PARAMETER LogDirectory
        The directory where transaction logs are stored. Defaults to './logs'.

    .EXAMPLE
        Get-SortHistory | Format-Table -AutoSize

    .EXAMPLE
        Get-SortHistory -LogDirectory "C:\FileSense\logs"

    .OUTPUTS
        [PSCustomObject[]] Array of operation summaries sorted by date descending.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$LogDirectory = './logs'
    )

    $resolvedLogDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogDirectory)

    if (-not (Test-Path $resolvedLogDir)) {
        Write-Host "[FileSense] No sort history found." -ForegroundColor Yellow
        return @()
    }

    $logFiles = Get-ChildItem -Path $resolvedLogDir -Filter '*.json' | Sort-Object CreationTime -Descending

    if ($logFiles.Count -eq 0) {
        Write-Host "[FileSense] No sort history found." -ForegroundColor Yellow
        return @()
    }

    $history = @()
    foreach ($logFile in $logFiles) {
        try {
            $raw = Get-Content -Path $logFile.FullName -Raw
            $txn = $raw | ConvertFrom-Json

            $history += [PSCustomObject]@{
                OperationId = $txn.operationId
                Timestamp   = $txn.timestamp
                SourcePath  = $txn.sourcePath
                Status      = $txn.status
                Total       = $txn.summary.total
                Moved       = $txn.summary.moved
                Failed      = $txn.summary.failed
                LogFile     = $logFile.FullName
            }
        }
        catch {
            Write-Warning "Failed to parse log file '$($logFile.Name)': $_"
        }
    }

    return $history
}

function Remove-EmptyDirectories {
    <#
    .SYNOPSIS
        Recursively removes empty directories under a given path.

    .DESCRIPTION
        Walks the directory tree bottom-up and removes any directories that
        contain no files or subdirectories. Useful for cleaning up after an
        undo operation that moves files back to their original locations.

    .PARAMETER Path
        The root path to search for empty directories.

    .EXAMPLE
        Remove-EmptyDirectories -Path "C:\Sorted"

    .OUTPUTS
        [int] The number of directories removed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (-not (Test-Path $Path)) {
        return 0
    }

    $removed = 0
    $dirs = Get-ChildItem -Path $Path -Directory -Recurse | Sort-Object { $_.FullName.Length } -Descending

    foreach ($dir in $dirs) {
        $children = Get-ChildItem -Path $dir.FullName -Force
        if ($children.Count -eq 0) {
            Remove-Item -Path $dir.FullName -Force
            $removed++
            Write-Verbose "Removed empty directory: $($dir.FullName)"
        }
    }

    return $removed
}

function Undo-SortOperation {
    <#
    .SYNOPSIS
        Reverses a previous sort operation by moving files back to their original locations.

    .DESCRIPTION
        Reads the specified transaction log and reverses all successful moves
        in LIFO (last-in, first-out) order. After all files are moved back,
        cleans up any empty directories left behind. Updates the transaction
        log status to 'undone'.

    .PARAMETER OperationId
        The operation ID of the sort to undo. If not specified, undoes the
        most recent operation.

    .PARAMETER LogDirectory
        The directory where transaction logs are stored. Defaults to './logs'.

    .EXAMPLE
        Undo-SortOperation -OperationId "a1b2c3d4e5f6"

    .EXAMPLE
        Undo-SortOperation  # Undoes the most recent sort

    .OUTPUTS
        [PSCustomObject] Summary of the undo operation.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$OperationId,

        [Parameter()]
        [string]$LogDirectory = './logs'
    )

    $resolvedLogDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($LogDirectory)

    # Find the transaction
    if ($OperationId) {
        $logPath = Join-Path $resolvedLogDir "$OperationId.json"
        if (-not (Test-Path $logPath)) {
            throw "Transaction log not found: $logPath"
        }
    }
    else {
        # Get most recent
        $latest = Get-ChildItem -Path $resolvedLogDir -Filter '*.json' |
            Sort-Object CreationTime -Descending |
            Select-Object -First 1

        if (-not $latest) {
            throw "No transaction logs found in '$resolvedLogDir'."
        }
        $logPath = $latest.FullName
    }

    $raw = Get-Content -Path $logPath -Raw
    $txn = $raw | ConvertFrom-Json

    if ($txn.status -eq 'undone') {
        Write-Warning "Operation '$($txn.operationId)' has already been undone."
        return
    }

    Write-Host "`n[FileSense] Undoing operation '$($txn.operationId)' from $($txn.timestamp)..." -ForegroundColor Yellow

    # Reverse moves in LIFO order
    $moves = @($txn.moves)
    [Array]::Reverse($moves)

    $restoredCount = 0
    $failedCount = 0

    $index = 0
    foreach ($move in $moves) {
        $index++
        Write-Progress `
            -Activity "Undoing Sort" `
            -Status "Restoring $index of $($moves.Count): $(Split-Path $move.destination -Leaf)" `
            -PercentComplete (($index / $moves.Count) * 100)

        if ($move.status -ne 'moved') {
            continue
        }

        try {
            if (-not (Test-Path $move.destination)) {
                Write-Warning "Destination file not found (may have been moved manually): $($move.destination)"
                $failedCount++
                continue
            }

            # Ensure source directory exists
            $sourceDir = Split-Path $move.source -Parent
            if (-not (Test-Path $sourceDir)) {
                New-Item -ItemType Directory -Path $sourceDir -Force | Out-Null
            }

            Move-Item -Path $move.destination -Destination $move.source -ErrorAction Stop
            $restoredCount++
        }
        catch {
            $failedCount++
            Write-Warning "Failed to restore '$($move.destination)': $_"
        }
    }

    Write-Progress -Activity "Undoing Sort" -Completed

    # Clean up empty directories
    $cleanedDirs = Remove-EmptyDirectories -Path $txn.sourcePath

    # Update transaction status
    $txn.status = 'undone'
    $txn | ConvertTo-Json -Depth 10 | Set-Content -Path $logPath -Encoding UTF8

    $summary = [PSCustomObject]@{
        OperationId      = $txn.operationId
        Restored         = $restoredCount
        Failed           = $failedCount
        DirectoriesCleaned = $cleanedDirs
    }

    Write-Host "[FileSense] Undo complete: $restoredCount restored, $failedCount failed, $cleanedDirs empty dirs removed." -ForegroundColor Green

    return $summary
}

Export-ModuleMember -Function Save-Transaction, Get-SortHistory, Remove-EmptyDirectories, Undo-SortOperation
