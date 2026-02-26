<#
.SYNOPSIS
    File scanning and metadata collection module for FileSense.

.DESCRIPTION
    Scans a target directory and builds a structured manifest of file metadata
    including name, extension, size, dates, and paths. Respects exclusion
    patterns and hidden file settings from the configuration.
#>

function Format-FileSize {
    <#
    .SYNOPSIS
        Converts a byte count into a human-readable string.

    .DESCRIPTION
        Takes a file size in bytes and returns a formatted string using the
        most appropriate unit (B, KB, MB, GB, TB).

    .PARAMETER Bytes
        The file size in bytes.

    .EXAMPLE
        Format-FileSize -Bytes 1048576
        # Returns "1.00 MB"

    .EXAMPLE
        Format-FileSize -Bytes 512
        # Returns "512 B"

    .OUTPUTS
        [string] Human-readable file size.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [long]$Bytes
    )

    switch ($Bytes) {
        { $_ -ge 1TB } { return '{0:N2} TB' -f ($Bytes / 1TB) }
        { $_ -ge 1GB } { return '{0:N2} GB' -f ($Bytes / 1GB) }
        { $_ -ge 1MB } { return '{0:N2} MB' -f ($Bytes / 1MB) }
        { $_ -ge 1KB } { return '{0:N2} KB' -f ($Bytes / 1KB) }
        default        { return "$Bytes B" }
    }
}

function Test-ExcludedPath {
    <#
    .SYNOPSIS
        Checks whether a file path matches any exclusion pattern.

    .DESCRIPTION
        Iterates over the configured exclusion patterns and returns $true if the
        given path contains any of them as a path segment. This prevents scanning
        into directories like .git, node_modules, etc.

    .PARAMETER FilePath
        The full path to test.

    .PARAMETER ExcludePatterns
        Array of directory or file name patterns to exclude.

    .EXAMPLE
        Test-ExcludedPath -FilePath "C:\repo\.git\config" -ExcludePatterns @('.git')
        # Returns $true

    .OUTPUTS
        [bool]
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter()]
        [string[]]$ExcludePatterns = @()
    )

    foreach ($pattern in $ExcludePatterns) {
        $separator = [IO.Path]::DirectorySeparatorChar
        $altSeparator = [IO.Path]::AltDirectorySeparatorChar

        if ($FilePath -match "(^|[\\/])$([regex]::Escape($pattern))([\\/]|$)") {
            return $true
        }
    }

    return $false
}

function Get-FileManifest {
    <#
    .SYNOPSIS
        Scans a directory and returns a structured file metadata manifest.

    .DESCRIPTION
        Enumerates all files in the target directory (optionally recursing into
        subdirectories) and collects metadata for each file. System and hidden
        files are skipped unless includeHidden is set in the configuration.
        Files matching exclusion patterns are also skipped.

        Each entry in the returned array is a PSCustomObject with:
        FileName, Extension, SizeBytes, SizeHuman, CreatedDate, ModifiedDate,
        FullPath, ParentFolder.

    .PARAMETER Path
        The directory path to scan.

    .PARAMETER Recurse
        If set, subdirectories are scanned recursively.

    .PARAMETER ExcludePatterns
        Array of directory/file name patterns to exclude from scanning.

    .PARAMETER IncludeHidden
        If $true, hidden and system files are included.

    .PARAMETER MaxFiles
        Maximum number of files to include in the manifest. Defaults to 500.

    .EXAMPLE
        $manifest = Get-FileManifest -Path "C:\Users\me\Downloads"
        $manifest | Format-Table FileName, SizeHuman, Extension

    .EXAMPLE
        $manifest = Get-FileManifest -Path "./projects" -Recurse -MaxFiles 100

    .OUTPUTS
        [PSCustomObject[]] Array of file metadata objects.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path $_ -PathType Container })]
        [string]$Path,

        [Parameter()]
        [switch]$Recurse,

        [Parameter()]
        [string[]]$ExcludePatterns = @(),

        [Parameter()]
        [bool]$IncludeHidden = $false,

        [Parameter()]
        [int]$MaxFiles = 500
    )

    $resolvedPath = Resolve-Path $Path

    Write-Verbose "Scanning directory: $resolvedPath (Recurse: $Recurse)"

    $getChildItemParams = @{
        Path = $resolvedPath
        File = $true
        ErrorAction = 'SilentlyContinue'
    }

    if ($Recurse) {
        $getChildItemParams['Recurse'] = $true
    }

    $files = Get-ChildItem @getChildItemParams

    $manifest = @()
    $count = 0

    foreach ($file in $files) {
        # Respect max file limit
        if ($count -ge $MaxFiles) {
            Write-Warning "File limit of $MaxFiles reached. Remaining files skipped."
            break
        }

        # Skip hidden/system files unless configured to include them
        if (-not $IncludeHidden) {
            $isHidden = $file.Attributes -band [IO.FileAttributes]::Hidden
            $isSystem = $file.Attributes -band [IO.FileAttributes]::System
            if ($isHidden -or $isSystem) {
                Write-Verbose "Skipping hidden/system file: $($file.FullName)"
                continue
            }
        }

        # Check exclusion patterns
        if ($ExcludePatterns.Count -gt 0) {
            if (Test-ExcludedPath -FilePath $file.FullName -ExcludePatterns $ExcludePatterns) {
                Write-Verbose "Skipping excluded path: $($file.FullName)"
                continue
            }
        }

        $entry = [PSCustomObject]@{
            FileName     = $file.Name
            Extension    = $file.Extension.ToLower()
            SizeBytes    = $file.Length
            SizeHuman    = Format-FileSize -Bytes $file.Length
            CreatedDate  = $file.CreationTime.ToString('yyyy-MM-dd HH:mm:ss')
            ModifiedDate = $file.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
            FullPath     = $file.FullName
            ParentFolder = $file.DirectoryName
        }

        $manifest += $entry
        $count++
    }

    Write-Verbose "Scan complete. Found $count file(s)."
    return $manifest
}

Export-ModuleMember -Function Get-FileManifest, Format-FileSize, Test-ExcludedPath
