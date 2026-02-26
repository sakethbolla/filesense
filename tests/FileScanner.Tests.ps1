<#
.SYNOPSIS
    Pester tests for the FileScanner module.

.DESCRIPTION
    Tests for Get-FileManifest, Format-FileSize, and Test-ExcludedPath functions.
    Uses temporary directories with controlled file sets to validate scanning
    behavior, hidden file exclusion, and pattern-based filtering.
#>

BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '..' 'modules' 'FileScanner.psm1'
    Import-Module $modulePath -Force
}

Describe 'Format-FileSize' {
    It 'Formats bytes correctly' {
        Format-FileSize -Bytes 0 | Should -Be '0 B'
    }

    It 'Formats kilobytes correctly' {
        Format-FileSize -Bytes 1024 | Should -Be '1.00 KB'
    }

    It 'Formats megabytes correctly' {
        Format-FileSize -Bytes 1048576 | Should -Be '1.00 MB'
    }

    It 'Formats gigabytes correctly' {
        Format-FileSize -Bytes 1073741824 | Should -Be '1.00 GB'
    }

    It 'Formats small byte values without decimals' {
        Format-FileSize -Bytes 512 | Should -Be '512 B'
    }

    It 'Formats fractional sizes correctly' {
        $result = Format-FileSize -Bytes 1536
        $result | Should -Be '1.50 KB'
    }
}

Describe 'Test-ExcludedPath' {
    It 'Returns true for paths containing an excluded pattern' {
        $result = Test-ExcludedPath -FilePath '/repo/.git/config' -ExcludePatterns @('.git')
        $result | Should -Be $true
    }

    It 'Returns true for node_modules exclusion' {
        $result = Test-ExcludedPath -FilePath '/project/node_modules/package/index.js' -ExcludePatterns @('node_modules')
        $result | Should -Be $true
    }

    It 'Returns false for non-matching paths' {
        $result = Test-ExcludedPath -FilePath '/project/src/main.py' -ExcludePatterns @('.git', 'node_modules')
        $result | Should -Be $false
    }

    It 'Returns false when exclusion list is empty' {
        $result = Test-ExcludedPath -FilePath '/project/.git/HEAD' -ExcludePatterns @()
        $result | Should -Be $false
    }
}

Describe 'Get-FileManifest' {
    BeforeAll {
        # Create a temporary directory structure for testing
        $testDir = Join-Path $TestDrive 'scan-test'
        New-Item -ItemType Directory -Path $testDir -Force | Out-Null

        # Create test files
        'content' | Set-Content (Join-Path $testDir 'report.pdf')
        'content' | Set-Content (Join-Path $testDir 'photo.jpg')
        'content' | Set-Content (Join-Path $testDir 'script.py')

        # Create a subdirectory with a file
        $subDir = Join-Path $testDir 'subdir'
        New-Item -ItemType Directory -Path $subDir -Force | Out-Null
        'content' | Set-Content (Join-Path $subDir 'nested.txt')
    }

    It 'Returns correct number of files (non-recursive)' {
        $manifest = Get-FileManifest -Path $testDir
        $manifest.Count | Should -Be 3
    }

    It 'Returns correct number of files (recursive)' {
        $manifest = Get-FileManifest -Path $testDir -Recurse
        $manifest.Count | Should -Be 4
    }

    It 'Returns objects with all required properties' {
        $manifest = Get-FileManifest -Path $testDir
        $first = $manifest[0]

        $first.PSObject.Properties.Name | Should -Contain 'FileName'
        $first.PSObject.Properties.Name | Should -Contain 'Extension'
        $first.PSObject.Properties.Name | Should -Contain 'SizeBytes'
        $first.PSObject.Properties.Name | Should -Contain 'SizeHuman'
        $first.PSObject.Properties.Name | Should -Contain 'CreatedDate'
        $first.PSObject.Properties.Name | Should -Contain 'ModifiedDate'
        $first.PSObject.Properties.Name | Should -Contain 'FullPath'
        $first.PSObject.Properties.Name | Should -Contain 'ParentFolder'
    }

    It 'Captures correct file extensions' {
        $manifest = Get-FileManifest -Path $testDir
        $extensions = $manifest | ForEach-Object { $_.Extension }
        $extensions | Should -Contain '.pdf'
        $extensions | Should -Contain '.jpg'
        $extensions | Should -Contain '.py'
    }

    It 'Respects MaxFiles limit' {
        $manifest = Get-FileManifest -Path $testDir -MaxFiles 2
        $manifest.Count | Should -Be 2
    }

    It 'Respects exclusion patterns' {
        # Create excluded directory
        $excludeDir = Join-Path $testDir 'node_modules'
        New-Item -ItemType Directory -Path $excludeDir -Force | Out-Null
        'content' | Set-Content (Join-Path $excludeDir 'package.json')

        $manifest = Get-FileManifest -Path $testDir -Recurse -ExcludePatterns @('node_modules')
        $manifest.FileName | Should -Not -Contain 'package.json'
    }

    It 'Handles empty directories gracefully' {
        $emptyDir = Join-Path $TestDrive 'empty-test'
        New-Item -ItemType Directory -Path $emptyDir -Force | Out-Null

        $manifest = Get-FileManifest -Path $emptyDir
        $manifest.Count | Should -Be 0
    }
}
