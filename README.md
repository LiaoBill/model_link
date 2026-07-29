# Model Scripts

Cross-platform scripts for managing AI model files, solving the problem of large model files consuming excessive disk space across multiple projects.

> :cn: 本文档也有[中文版](README_zh.md)。

## The Problem

AI projects often require downloading tens of GBs of model files. If every project keeps its own independent copy, disk space is wasted rapidly. The better approach is:

- Download models **only once** to a shared cache directory
- Project directories reference cache files via hard links
- Hard links: multiple paths point to the **same physical file** on disk — no extra space consumed

## Applicable Scenario

ModelScope and HuggingFace already have built-in local caching to avoid redundant downloads — models are stored once in a central cache directory. This solution builds on top of that caching layer and is designed for the following scenarios:

- You run model loading code with a custom cache directory via `cache_dir` parameter or `HF_HOME` / `MODELSCOPE_CACHE` environment variables
- You use `HF_HUB_OFFLINE=1` to force offline mode, relying entirely on cached models

**What these scripts add:** Even with the native cache, each project still needs a way to reference model files. Simply copying them wastes disk space. These scripts create **hard links** from the shared cache to your project's `ckpts/` directory — same physical files, zero extra disk usage, and compatible with any loading code that reads from a local directory.

## Supported Platforms

| Platform | File Identity | Hard Link Command |
|----------|--------------|-------------------|
| Windows (NTFS) | NTFS File ID (`fsutil`) | `mklink /H` |
| macOS (APFS/HFS+) | inode (`stat`) | `ln` |
| Linux (ext4/xfs/...) | inode (`stat`) | `ln` |

## What the Scripts Do

| Script | Windows | macOS/Linux | Purpose |
|--------|---------|-------------|---------|
| `download_models` | `.ps1` | `.sh` | Download models to cache → create hard links under `ckpts/` |
| `verify_links` | `.ps1` | `.sh` | Check whether files under `ckpts/` are hard links or independent copies |

## Workflow

```
┌──────────────────────────────────────────────────┐
│  download_models                                 │
│                                                  │
│  ① Download models to shared cache               │
│     modelscope  → $MODELSCOPE_CACHE (or ~/.cache/modelscope)
│     huggingface → $HF_HOME (or ~/.cache/huggingface)       │
│                                                  │
│  ② Create hard links under target directory      │
│     ckpts/<model>/file.safetensors               │
│          ↕ (same physical file / inode)            │
│     ~/.cache/modelscope/models/<org>/<model>/... │
└──────────────────────────────────────────────────┘
                            │
                            ▼
┌──────────────────────────────────────────────────┐
│  verify_links                                    │
│                                                  │
│  Compare each file's identity with cache         │
│  [OK]  = hard link, no extra space               │
│  [COP] = independent copy, wasting space — fix   │
└──────────────────────────────────────────────────┘
```

---

## Usage: Windows (PowerShell)

### 1. Download Models & Create Hard Links

```powershell
# Uses models_to_download.txt in the same directory by default
.\model_scripts\download_models.ps1

# Or specify custom options
.\model_scripts\download_models.ps1 -InputFile .\model_scripts\models_to_download.txt
.\model_scripts\download_models.ps1 -ProjectRoot E:\my_project
```

### 2. Verify Link Status

```powershell
.\model_scripts\verify_links.ps1 -TargetDir .\ckpts
```

---

## Usage: macOS / Linux (Bash)

### 1. Download Models & Create Hard Links

```bash
# Make executable first
chmod +x model_scripts/download_models.sh model_scripts/verify_links.sh

# Uses models_to_download.txt in the same directory by default
./model_scripts/download_models.sh

# Or specify custom options
./model_scripts/download_models.sh --input-file ./model_scripts/models_to_download.txt
./model_scripts/download_models.sh --project-root /home/user/my_project
```

### 2. Verify Link Status

```bash
./model_scripts/verify_links.sh --target-dir ./ckpts
# or simply:
./model_scripts/verify_links.sh ./ckpts
```

---

## Behavior (All Platforms)

- If a model already exists in shared cache → skip download, create hard links directly
- If target already has hard links (identity matches) → skip, no re-creation needed
- If target has independent copies → replace them with hard links
- Safe to run repeatedly; will not re-download

## Download List Format

`models_to_download.txt` — one model per line:

```txt
# modelscope models
modelscope download <org>/<model> --local_dir ckpts/<dirname>

# huggingface models
huggingface-cli download <org>/<model> --local_dir ckpts/<dirname>
```

## Prerequisites

**All platforms:**
- `modelscope` and `huggingface-cli` CLI tools installed

**Windows:**
- NTFS file system
- PowerShell 5.1+ or PowerShell Core

**macOS / Linux:**
- Bash 4.0+ (for `mapfile`)

## Custom Cache Paths

Default cache paths:

| Platform | Path |
|----------|------|
| modelscope | `$MODELSCOPE_CACHE`, falls back to `~/.cache/modelscope` |
| huggingface | `$HF_HOME`, falls back to `~/.cache/huggingface` |

Customize via environment variables:

**Windows (PowerShell):**
```powershell
$env:MODELSCOPE_CACHE = "E:\vault\models\modelscope"
$env:HF_HOME = "E:\vault\models\huggingface"
.\model_scripts\download_models.ps1
```

**macOS / Linux (Bash):**
```bash
export MODELSCOPE_CACHE="/data/models/modelscope"
export HF_HOME="/data/models/huggingface"
./model_scripts/download_models.sh
```

## Adding More Models

Simply append new lines to `models_to_download.txt`. All scripts are driven by this file — no hardcoded model list.

## Sample Output (verify_links)

```
========================================
  Model: some-model
----------------------------------------
  [OK]  model-00001-of-00005.safetensors
  [OK]  model-00002-of-00005.safetensors
  ...
  linked: 15 | copies: 0 | missing: 0

========================================
  SUMMARY:
    Linked to cache: 51
```

If you see `[COP]`, there are independent copies wasting space — re-run `download_models` to fix.
