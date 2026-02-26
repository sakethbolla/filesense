# FileSense

**AI-powered file organizer that sorts by meaning, not just extension.**

---

## The Problem

Every file organizer you have used sorts files by extension: `.pdf` goes to PDFs/, `.jpg` goes to Images/, `.csv` goes to Spreadsheets/. But that completely ignores what the file actually *is*. Your `Q4_Revenue_Report.pdf` ends up next to `cat_meme.pdf`. Your `deploy-script.sh` sits beside `install_notes.sh`. An invoice, a contract, and a novel all land in the same Documents/ folder.

File extensions tell you the *format*. Filenames tell you the *meaning*. FileSense uses GPT-4o-mini to read the meaning and sort accordingly -- putting revenue reports in Finance/Reports, deploy scripts in Code/DevOps, and invoices in Finance/Invoices.

## How It Works

```
  Scan           Classify          Preview          Move            Log
 -------      ------------      -----------      ---------      ----------
| Files | -> | GPT-4o-mini | -> | Sort Plan | -> | Execute | -> | Undo Log |
 -------      ------------      -----------      ---------      ----------
   |               |                 |                |              |
   v               v                 v                v              v
 Metadata      AI batches       Pretty table     Progress bar    JSON txn
 collected     with retry       + confirm         + collision    + toast
                                  prompt           handling      alert
```

**Pipeline:**

1. **Scan** -- Collect file metadata (name, extension, size, dates) from the target directory
2. **Classify** -- Send metadata to GPT-4o-mini in configurable batches for semantic categorization
3. **Preview** -- Display a formatted table showing proposed file-to-category mappings
4. **Move** -- Execute moves with collision handling and progress reporting
5. **Log** -- Save a full transaction log enabling one-command undo

## Architecture

```
FileSense.ps1                 Main CLI entry point
    |
    +-- ConfigManager.psm1    Config loading, API key resolution
    +-- FileScanner.psm1      Directory scanning, metadata collection
    +-- AIClassifier.psm1     OpenAI GPT-4o-mini batch classification
    +-- FileMover.psm1        File moves, collision handling, previews
    +-- UndoManager.psm1      JSON transaction logs, LIFO reversal
    +-- AlertManager.psm1     Toast notifications, warnings, confirmations
```

## Features

### AI-Powered Categorization
- Understands filename semantics, not just extensions
- `Invoice_March_2026.pdf` -> Finance/Invoices (not Documents/)
- `deploy-script.sh` -> Code/DevOps (not Scripts/)
- `budget_2026.csv` -> Finance/Budgets (not Spreadsheets/)
- 10 built-in categories: Documents, Images, Videos, Audio, Code, Archives, Finance, Projects, Personal, Misc
- Subcategory support with max 2 nesting levels

### Batch Processing
- Configurable batch size (default: 20 files per API call)
- Handles up to 500 files per run
- Token usage tracking and cost estimation
- Exponential backoff retry (1s, 3s, 9s) on API failures

### Undo System
- Every sort operation is logged as a JSON transaction
- One-command undo: `.\FileSense.ps1 -Undo`
- Target specific operations: `-Undo -OperationId "abc123"`
- LIFO reversal order with automatic empty directory cleanup
- Full operation history with `-History`

### Configurable Alerts
- Windows toast notifications via BurntToast (with console fallback)
- Large folder warnings (configurable threshold, default: 100 files)
- API cost warnings (configurable threshold, default: $0.50)
- Sort completion summaries with category breakdown

### Safety First
- **Dry run mode**: Preview without moving anything (`-DryRun`)
- **Confirmation prompts**: Requires typing 'yes' before destructive actions
- **Collision handling**: Automatic `(1)`, `(2)` suffixes -- never overwrites
- **Exclusion patterns**: Skip .git, node_modules, and other configured directories
- **Hidden file protection**: System and hidden files skipped by default

## Quick Start

```powershell
# 1. Clone the repository
git clone https://github.com/sakethbolla/filesense.git
cd filesense

# 2. Set your OpenAI API key
$env:OPENAI_API_KEY = "sk-your-key-here"

# 3. Preview a sort (dry run -- no files moved)
.\FileSense.ps1 -Path ".\examples\demo-unsorted" -DryRun

# 4. Sort for real
.\FileSense.ps1 -Path "C:\Users\you\Downloads"
```

## Usage

```powershell
# Basic sort (with confirmation prompt)
.\FileSense.ps1 -Path "C:\Users\me\Downloads"

# Dry run -- preview the AI's classification without moving files
.\FileSense.ps1 -Path "C:\Users\me\Desktop" -DryRun

# Auto-confirm (skip the 'yes' prompt)
.\FileSense.ps1 -Path ".\messy-folder" -AutoConfirm

# Recursive scan into subdirectories
.\FileSense.ps1 -Path ".\projects" -Recurse

# Custom batch size (larger batches = fewer API calls)
.\FileSense.ps1 -Path ".\files" -BatchSize 50

# Undo the most recent sort
.\FileSense.ps1 -Undo

# Undo a specific operation
.\FileSense.ps1 -Undo -OperationId "a1b2c3d4e5f6"

# View sort history
.\FileSense.ps1 -History

# Use a custom config file
.\FileSense.ps1 -Path ".\files" -ConfigPath "C:\my-config.json"
```

## Configuration

FileSense is configured via `config/filesense-config.json`:

| Setting | Default | Description |
|---------|---------|-------------|
| `model` | `gpt-4o-mini` | OpenAI model for classification |
| `batchSize` | `20` | Files per API call |
| `maxFiles` | `500` | Maximum files to process per run |
| `temperature` | `0.2` | AI creativity (lower = more deterministic) |
| `excludePatterns` | `.git`, `node_modules`, ... | Directories to skip |
| `includeHidden` | `false` | Whether to scan hidden/system files |
| `alerts.largeFolderThreshold` | `100` | Warn above this file count |
| `alerts.apiCostThreshold` | `$0.50` | Warn above this estimated cost |
| `undo.maxHistory` | `50` | Transaction logs to retain |

### API Key Resolution Order

1. `$env:OPENAI_API_KEY` environment variable
2. `$env:FILESENSE_API_KEY` environment variable
3. `apiKey` field in config file
4. Interactive prompt (last resort)

## Tech Stack

| Component | Technology | Purpose |
|-----------|-----------|---------|
| Runtime | PowerShell 5.1+ | Cross-platform scripting |
| AI | OpenAI GPT-4o-mini | Semantic file classification |
| Data | JSON | Config, transaction logs, API payloads |
| Notifications | Windows Toast API (BurntToast) | Desktop alerts with console fallback |
| Testing | Pester | Unit and integration tests |

## Project Structure

```
filesense/
├── FileSense.ps1              # Main CLI entry point
├── modules/
│   ├── FileScanner.psm1       # Scan directory, collect file metadata
│   ├── AIClassifier.psm1      # OpenAI GPT-4o-mini batch classification
│   ├── FileMover.psm1         # Execute moves with progress bar
│   ├── UndoManager.psm1       # JSON transaction logs + reversal
│   ├── AlertManager.psm1      # Toast notifications + warnings
│   └── ConfigManager.psm1     # Config loading, API key resolution
├── config/
│   ├── filesense-config.json  # User settings
│   └── default-categories.json
├── tests/
│   ├── FileScanner.Tests.ps1
│   ├── AIClassifier.Tests.ps1
│   ├── FileMover.Tests.ps1
│   └── UndoManager.Tests.ps1
├── examples/
│   └── demo-unsorted/         # 15 sample files with realistic names
├── logs/                      # Transaction logs (git-ignored)
├── .env.example
├── .gitignore
├── README.md
└── LICENSE
```

## Running Tests

```powershell
# Install Pester (if not already installed)
Install-Module Pester -Force -SkipPublisherCheck

# Run all tests
Invoke-Pester -Path .\tests\ -Output Detailed

# Run a specific test file
Invoke-Pester -Path .\tests\FileScanner.Tests.ps1 -Output Detailed
```

## License

[MIT](LICENSE) -- Sai Saketh Bolla, 2026
