<#
.SYNOPSIS
    File movement and sort plan execution module for FileSense.

.DESCRIPTION
    Executes the AI-generated sort plan by moving files into their classified
    category directories. Handles name collisions, displays a preview table,
    and returns a transaction object for undo logging.
#>

function Get-UniqueFileName {
    <#
    .SYNOPSIS
        Generates a unique filename by appending (1), (2), etc. on collision.

    .DESCRIPTION
        If the destination path already exists, appends an incrementing number
        in parentheses before the extension until a unique name is found.

    .PARAMETER DestinationPath
        The desired full file path that may already exist.

    .EXAMPLE
        Get-UniqueFileName -DestinationPath "C:\Sorted\Documents\report.pdf"
        # Returns "C:\Sorted\Documents\report (1).pdf" if report.pdf exists

    .OUTPUTS
        [string] A unique file path guaranteed not to exist.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$DestinationPath
    )

    if (-not (Test-Path $DestinationPath)) {
        return $DestinationPath
    }

    $directory = Split-Path $DestinationPath -Parent
    $baseName = [IO.Path]::GetFileNameWithoutExtension($DestinationPath)
    $extension = [IO.Path]::GetExtension($DestinationPath)

    $counter = 1
    do {
        $newName = "$baseName ($counter)$extension"
        $newPath = Join-Path $directory $newName
        $counter++
    } while (Test-Path $newPath)

    return $newPath
}

function Show-SortPlan {
    <#
    .SYNOPSIS
        Displays a formatted preview table of the proposed file moves.

    .DESCRIPTION
        Takes the AI classification results and the source file manifest,
        then prints a colored table showing each file, its assigned category,
        subcategory, and confidence score. Also displays a summary of
        category counts.

    .PARAMETER SortPlan
        The sort plan object from Get-SortPlan containing classifications.

    .PARAMETER Manifest
        The file manifest array from Get-FileManifest.

    .PARAMETER DestinationRoot
        The root directory where sorted folders will be created.

    .EXAMPLE
        Show-SortPlan -SortPlan $plan -Manifest $files -DestinationRoot "C:\Sorted"

    .OUTPUTS
        None. Writes formatted output to the console.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$SortPlan,

        [Parameter(Mandatory)]
        [object[]]$Manifest,

        [Parameter(Mandatory)]
        [string]$DestinationRoot
    )

    Write-Host "`n============================================================" -ForegroundColor Cyan
    Write-Host "  FileSense Sort Plan Preview" -ForegroundColor Cyan
    Write-Host "============================================================" -ForegroundColor Cyan

    $classifications = $SortPlan.classifications

    # Build display data
    $displayData = @()
    foreach ($item in $classifications) {
        $destination = if ($item.subcategory) {
            Join-Path $DestinationRoot $item.category $item.subcategory
        } else {
            Join-Path $DestinationRoot $item.category
        }

        $confidence = if ($item.confidence) {
            '{0:P0}' -f $item.confidence
        } else {
            'N/A'
        }

        $displayData += [PSCustomObject]@{
            File        = $item.fileName
            Category    = $item.category
            Subcategory = if ($item.subcategory) { $item.subcategory } else { '-' }
            Confidence  = $confidence
            Destination = $destination
        }
    }

    # Print table
    $displayData | Format-Table -AutoSize -Property File, Category, Subcategory, Confidence | Out-String | Write-Host

    # Category summary
    Write-Host "------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  Category Summary:" -ForegroundColor Yellow
    $categoryCounts = $classifications | Group-Object -Property category | Sort-Object Count -Descending
    foreach ($group in $categoryCounts) {
        Write-Host ("    {0,-20} {1} file(s)" -f $group.Name, $group.Count) -ForegroundColor White
    }
    Write-Host "------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  Total: $($classifications.Count) file(s)" -ForegroundColor White
    Write-Host "  Estimated cost: ~`$$($SortPlan.estimatedCost)" -ForegroundColor DarkGray
    Write-Host "============================================================`n" -ForegroundColor Cyan
}

function Invoke-SortPlan {
    <#
    .SYNOPSIS
        Executes the sort plan by moving files to their classified destinations.

    .DESCRIPTION
        Iterates over each classification in the sort plan, creates the
        destination directory if needed, handles name collisions, and moves
        the file. Displays a progress bar during execution. Returns a
        transaction object containing all move details for undo logging.

    .PARAMETER SortPlan
        The sort plan object from Get-SortPlan.

    .PARAMETER Manifest
        The file manifest array from Get-FileManifest.

    .PARAMETER DestinationRoot
        The root directory where sorted folders will be created. If not specified,
        files are sorted into subdirectories of their current parent folder.

    .PARAMETER SourcePath
        The original source directory path (used for transaction logging).

    .EXAMPLE
        $transaction = Invoke-SortPlan -SortPlan $plan -Manifest $files -DestinationRoot "C:\Sorted" -SourcePath "C:\Downloads"

    .OUTPUTS
        [PSCustomObject] Transaction object with operation details and move log.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$SortPlan,

        [Parameter(Mandatory)]
        [object[]]$Manifest,

        [Parameter()]
        [string]$DestinationRoot,

        [Parameter(Mandatory)]
        [string]$SourcePath
    )

    $operationId = [guid]::NewGuid().ToString('N').Substring(0, 12)
    $timestamp = Get-Date -Format 'yyyy-MM-ddTHH:mm:ss'

    $moves = @()
    $movedCount = 0
    $failedCount = 0
    $total = $SortPlan.classifications.Count

    # Build a lookup from manifest by filename
    $fileLookup = @{}
    foreach ($file in $Manifest) {
        $fileLookup[$file.FileName] = $file
    }

    if (-not $DestinationRoot) {
        $DestinationRoot = $SourcePath
    }

    $index = 0
    foreach ($classification in $SortPlan.classifications) {
        $index++
        Write-Progress `
            -Activity "Moving Files" `
            -Status "Moving $index of $total: $($classification.fileName)" `
            -PercentComplete (($index / $total) * 100)

        $moveRecord = @{
            source      = $null
            destination = $null
            category    = $classification.category
            subcategory = $classification.subcategory
            status      = 'pending'
            error       = $null
        }

        try {
            # Find the source file
            $sourceFile = $fileLookup[$classification.fileName]
            if (-not $sourceFile) {
                throw "File not found in manifest: $($classification.fileName)"
            }

            $moveRecord.source = $sourceFile.FullPath

            # Build destination path
            $destFolder = if ($classification.subcategory) {
                Join-Path $DestinationRoot $classification.category $classification.subcategory
            } else {
                Join-Path $DestinationRoot $classification.category
            }

            # Create destination directory
            if (-not (Test-Path $destFolder)) {
                New-Item -ItemType Directory -Path $destFolder -Force | Out-Null
            }

            $destPath = Join-Path $destFolder $classification.fileName
            $destPath = Get-UniqueFileName -DestinationPath $destPath
            $moveRecord.destination = $destPath

            # Move the file
            Move-Item -Path $sourceFile.FullPath -Destination $destPath -ErrorAction Stop

            $moveRecord.status = 'moved'
            $movedCount++
        }
        catch {
            $moveRecord.status = 'failed'
            $moveRecord.error = $_.ToString()
            $failedCount++
            Write-Warning "Failed to move '$($classification.fileName)': $_"
        }

        $moves += [PSCustomObject]$moveRecord
    }

    Write-Progress -Activity "Moving Files" -Completed

    # Build transaction object
    $transaction = [PSCustomObject]@{
        operationId = $operationId
        timestamp   = $timestamp
        sourcePath  = $SourcePath
        status      = if ($failedCount -eq 0) { 'complete' } else { 'partial' }
        summary     = @{
            total  = $total
            moved  = $movedCount
            failed = $failedCount
        }
        moves       = $moves
    }

    Write-Host "`n[FileSense] Sort complete: $movedCount moved, $failedCount failed (Operation: $operationId)" -ForegroundColor Green

    return $transaction
}

Export-ModuleMember -Function Get-UniqueFileName, Show-SortPlan, Invoke-SortPlan
