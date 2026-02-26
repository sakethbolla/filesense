<#
.SYNOPSIS
    Configuration management module for FileSense.

.DESCRIPTION
    Handles loading, saving, and resolving configuration values including
    API key resolution from multiple sources. Provides first-run initialization
    and config merging with sensible defaults.
#>

# Module-scoped default config path
$script:DefaultConfigPath = Join-Path $PSScriptRoot '..' 'config' 'filesense-config.json'

function Get-FSConfig {
    <#
    .SYNOPSIS
        Loads the FileSense configuration file and merges with defaults.

    .DESCRIPTION
        Reads the JSON configuration file from the specified path or the default
        location. Missing keys are filled in from built-in defaults so the tool
        always has a complete configuration to work with.

    .PARAMETER ConfigPath
        Path to a custom configuration file. Defaults to config/filesense-config.json.

    .EXAMPLE
        $config = Get-FSConfig
        $config.batchSize  # 20

    .EXAMPLE
        $config = Get-FSConfig -ConfigPath "C:\Users\me\custom-config.json"
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$ConfigPath
    )

    $defaults = @{
        model             = 'gpt-4o-mini'
        batchSize         = 20
        maxFiles          = 500
        temperature       = 0.2
        defaultCategories = @('Documents','Images','Videos','Audio','Code','Archives','Finance','Projects','Personal','Misc')
        excludePatterns   = @('.git','node_modules','__pycache__','.vs','bin','obj')
        includeHidden     = $false
        alerts            = @{
            sortComplete         = $true
            largeFolder          = $true
            largeFolderThreshold = 100
            destructiveAction    = $true
            apiCostWarning       = $true
            apiCostThreshold     = 0.50
        }
        undo              = @{
            maxHistory   = 50
            logDirectory = './logs'
        }
    }

    if (-not $ConfigPath) {
        $ConfigPath = $script:DefaultConfigPath
    }

    $resolvedPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)

    if (Test-Path $resolvedPath) {
        try {
            $raw = Get-Content -Path $resolvedPath -Raw -ErrorAction Stop
            $loaded = $raw | ConvertFrom-Json

            # Merge loaded values over defaults
            $config = $defaults.Clone()
            foreach ($prop in $loaded.PSObject.Properties) {
                $config[$prop.Name] = $prop.Value
            }
            return [PSCustomObject]$config
        }
        catch {
            Write-Warning "Failed to parse config at '$resolvedPath': $_. Using defaults."
            return [PSCustomObject]$defaults
        }
    }
    else {
        Write-Verbose "Config file not found at '$resolvedPath'. Using defaults."
        return [PSCustomObject]$defaults
    }
}

function Set-FSConfig {
    <#
    .SYNOPSIS
        Updates a single configuration value and saves the config file.

    .DESCRIPTION
        Loads the current configuration, sets the specified key to the new value,
        then writes the updated configuration back to disk as formatted JSON.

    .PARAMETER Key
        The configuration key to update (e.g., 'batchSize', 'model').

    .PARAMETER Value
        The new value to assign.

    .PARAMETER ConfigPath
        Path to the configuration file. Defaults to config/filesense-config.json.

    .EXAMPLE
        Set-FSConfig -Key 'batchSize' -Value 30

    .EXAMPLE
        Set-FSConfig -Key 'model' -Value 'gpt-4o' -ConfigPath './my-config.json'
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Key,

        [Parameter(Mandatory)]
        $Value,

        [Parameter()]
        [string]$ConfigPath
    )

    if (-not $ConfigPath) {
        $ConfigPath = $script:DefaultConfigPath
    }

    $resolvedPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)
    $config = Get-FSConfig -ConfigPath $resolvedPath

    # Convert to hashtable for mutation
    $hash = @{}
    foreach ($prop in $config.PSObject.Properties) {
        $hash[$prop.Name] = $prop.Value
    }
    $hash[$Key] = $Value

    $json = $hash | ConvertTo-Json -Depth 5
    $parentDir = Split-Path $resolvedPath -Parent
    if (-not (Test-Path $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }
    $json | Set-Content -Path $resolvedPath -Encoding UTF8
    Write-Verbose "Config key '$Key' updated to '$Value' in '$resolvedPath'."
}

function Get-ApiKey {
    <#
    .SYNOPSIS
        Resolves the OpenAI API key from multiple sources.

    .DESCRIPTION
        Checks for the API key in the following order:
        1. $env:OPENAI_API_KEY environment variable
        2. $env:FILESENSE_API_KEY environment variable
        3. 'apiKey' field in the config file
        4. Interactive prompt (Read-Host) as a last resort

    .PARAMETER ConfigPath
        Path to the configuration file for fallback key lookup.

    .EXAMPLE
        $key = Get-ApiKey
        # Returns the API key from the first available source

    .OUTPUTS
        [string] The resolved API key.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$ConfigPath
    )

    # 1. Environment variable: OPENAI_API_KEY
    if ($env:OPENAI_API_KEY) {
        Write-Verbose "API key resolved from `$env:OPENAI_API_KEY."
        return $env:OPENAI_API_KEY
    }

    # 2. Environment variable: FILESENSE_API_KEY
    if ($env:FILESENSE_API_KEY) {
        Write-Verbose "API key resolved from `$env:FILESENSE_API_KEY."
        return $env:FILESENSE_API_KEY
    }

    # 3. Config file
    $config = Get-FSConfig -ConfigPath $ConfigPath
    if ($config.apiKey) {
        Write-Verbose "API key resolved from config file."
        return $config.apiKey
    }

    # 4. Interactive prompt
    Write-Host "`n[FileSense] No API key found in environment or config." -ForegroundColor Yellow
    Write-Host "Enter your OpenAI API key (starts with 'sk-'):" -ForegroundColor Cyan
    $key = Read-Host -AsSecureString
    $plainKey = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($key)
    )

    if ($plainKey) {
        Write-Host "Tip: Set `$env:OPENAI_API_KEY to avoid this prompt next time." -ForegroundColor DarkGray
        return $plainKey
    }

    throw "No API key provided. Set OPENAI_API_KEY or add 'apiKey' to your config file."
}

function Initialize-Config {
    <#
    .SYNOPSIS
        Creates the default configuration file on first run.

    .DESCRIPTION
        Checks if the configuration file exists. If not, writes the default
        configuration JSON to the expected path, creating parent directories
        as needed. Safe to call multiple times -- it will not overwrite an
        existing config.

    .PARAMETER ConfigPath
        Destination path for the configuration file.

    .EXAMPLE
        Initialize-Config
        # Creates config/filesense-config.json with default values
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$ConfigPath
    )

    if (-not $ConfigPath) {
        $ConfigPath = $script:DefaultConfigPath
    }

    $resolvedPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath)

    if (Test-Path $resolvedPath) {
        Write-Verbose "Config already exists at '$resolvedPath'. Skipping initialization."
        return
    }

    $defaultJson = @{
        model             = 'gpt-4o-mini'
        batchSize         = 20
        maxFiles          = 500
        temperature       = 0.2
        defaultCategories = @('Documents','Images','Videos','Audio','Code','Archives','Finance','Projects','Personal','Misc')
        excludePatterns   = @('.git','node_modules','__pycache__','.vs','bin','obj')
        includeHidden     = $false
        alerts            = @{
            sortComplete         = $true
            largeFolder          = $true
            largeFolderThreshold = 100
            destructiveAction    = $true
            apiCostWarning       = $true
            apiCostThreshold     = 0.50
        }
        undo              = @{
            maxHistory   = 50
            logDirectory = './logs'
        }
    } | ConvertTo-Json -Depth 5

    $parentDir = Split-Path $resolvedPath -Parent
    if (-not (Test-Path $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }

    $defaultJson | Set-Content -Path $resolvedPath -Encoding UTF8
    Write-Host "[FileSense] Default config created at '$resolvedPath'." -ForegroundColor Green
}

Export-ModuleMember -Function Get-FSConfig, Set-FSConfig, Get-ApiKey, Initialize-Config
