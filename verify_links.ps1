param(
    [Parameter(Mandatory = $true, HelpMessage = "The model directory to check, e.g., ./ckpts/")]
    [string]$TargetDir
)

$ErrorActionPreference = "Continue"
$targetAbs = (Resolve-Path $TargetDir -ErrorAction Stop).Path

# ---- Read cache roots ----
$msCache = if ($env:MODELSCOPE_CACHE) { $env:MODELSCOPE_CACHE } else { Join-Path $env:USERPROFILE ".cache\modelscope" }
$hfCache = if ($env:HF_HOME) { $env:HF_HOME } else { Join-Path $env:USERPROFILE ".cache\huggingface" }
$msModelsDir = Join-Path $msCache "models"
$hfHubDir     = Join-Path $hfCache "hub"

Write-Host "========================================"
Write-Host "  Verify Model File Links"
Write-Host "========================================"
Write-Host "  Target dir:   $targetAbs"
Write-Host "  modelscope:   $msCache"
Write-Host "  huggingface:  $hfCache"
Write-Host "========================================"
Write-Host ""

function Get-FileId {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
        # Start-Process + RedirectStandardOutput avoids pwsh output-capture / cmd-escaping quirks
        $proc = Start-Process -FilePath 'cmd' -ArgumentList '/c', "fsutil file queryfileid `"\\?\$Path`"" -NoNewWindow -Wait -RedirectStandardOutput $tmp -PassThru
        if ($proc.ExitCode -eq 0) {
            $raw = Get-Content -LiteralPath $tmp -Raw -ErrorAction SilentlyContinue
            if ($raw -match '0x[0-9a-fA-F]+') {
                return $matches[0]
            }
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
    return $null
}

function Get-HFSnapshotPath {
    param([string]$CachePath)
    $refsMain = Join-Path $CachePath "refs\main"
    if (-not (Test-Path -LiteralPath $refsMain)) { return $null }
    $commitHash = (Get-Content -LiteralPath $refsMain -Raw).Trim()
    $snapPath = Join-Path $CachePath "snapshots\$commitHash"
    if (Test-Path -LiteralPath $snapPath) { return $snapPath }
    return $null
}

function Find-CacheMatch {
    param([string]$ModelDirName)

    # Strategy 1: .modelscope_cache metadata file
    $metaFile = "$targetAbs\$ModelDirName\.modelscope_cache"
    if (Test-Path -LiteralPath $metaFile) {
        $modelId = (Get-Content -LiteralPath $metaFile -Raw).Trim()
        $cachePath = Join-Path $msModelsDir $modelId.Replace("/", "\")
        if (Test-Path -LiteralPath $cachePath) {
            return @{ Type = "modelscope"; Path = $cachePath; ModelId = $modelId; SnapshotPath = $cachePath }
        }
    }

    # Strategy 2: .huggingface_cache metadata file
    $hfMetaFile = "$targetAbs\$ModelDirName\.huggingface_cache"
    if (Test-Path -LiteralPath $hfMetaFile) {
        $modelId = (Get-Content -LiteralPath $hfMetaFile -Raw).Trim()
        $cachePath = Join-Path $hfHubDir "models--$($modelId.Replace('/', '--'))"
        $snapPath = Get-HFSnapshotPath -CachePath $cachePath
        if ($snapPath) {
            return @{ Type = "huggingface"; Path = $cachePath; ModelId = $modelId; SnapshotPath = $snapPath }
        }
    }

    # Strategy 3: Search modelscope
    if (Test-Path -LiteralPath $msModelsDir) {
        foreach ($org in (Get-ChildItem -LiteralPath $msModelsDir -Directory -ErrorAction SilentlyContinue)) {
            $candidate = Join-Path $org.FullName $ModelDirName
            if (Test-Path -LiteralPath $candidate) {
                return @{ Type = "modelscope"; Path = $candidate; ModelId = "$($org.Name)/$ModelDirName"; SnapshotPath = $candidate }
            }
        }
    }

    # Strategy 4: Search huggingface
    if (Test-Path -LiteralPath $hfHubDir) {
        foreach ($d in (Get-ChildItem -LiteralPath $hfHubDir -Directory -ErrorAction SilentlyContinue)) {
            if ($d.Name -like "models--*--${ModelDirName}") {
                $parts = $d.Name -split '--', 3
                $snapPath = Get-HFSnapshotPath -CachePath $d.FullName
                if ($snapPath) {
                    return @{ Type = "huggingface"; Path = $d.FullName; ModelId = "$($parts[1])/$($parts[2])"; SnapshotPath = $snapPath }
                }
            }
        }
    }

    return $null
}

# ---- Walk model subdirectories ----
$modelDirs = Get-ChildItem -LiteralPath $targetAbs -Directory -ErrorAction SilentlyContinue
if (-not $modelDirs) {
    Write-Host "[ERROR] No model subdirectories found"
    exit 1
}

$totalLinked  = 0
$totalCopies  = 0
$totalMissing = 0

foreach ($modelDir in $modelDirs) {
    Write-Host "----------------------------------------"
    Write-Host "  Model: $($modelDir.Name)"
    Write-Host "----------------------------------------"

    $cacheMatch = Find-CacheMatch -ModelDirName $modelDir.Name
    if (-not $cacheMatch) {
        Write-Host "  *** Cache source NOT found ***"
        Write-Host ""
        continue
    }
    Write-Host "  Cache: $($cacheMatch.Type) -> $($cacheMatch.ModelId)"

    $files = Get-ChildItem -LiteralPath $modelDir.FullName -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -notmatch '^\.'
    }

    if (-not $files) {
        Write-Host "  (empty)"
        continue
    }

    $linked  = 0
    $copy    = 0
    $missing = 0

    foreach ($f in $files) {
        $localId = Get-FileId -Path $f.FullName

        # Build expected cache file path (SnapshotPath = actual file dir: cache dir for modelscope, snapshot dir for HF)
        $cacheFile = if ($cacheMatch.SnapshotPath) {
            Join-Path $cacheMatch.SnapshotPath $f.Name
        } else {
            $null
        }

        $cacheId = $null
        if ($cacheFile -and (Test-Path -LiteralPath $cacheFile)) {
            $cacheId = Get-FileId -Path $cacheFile
        }

        # Check
        if ($cacheId -and $localId -and $localId -eq $cacheId) {
            Write-Host "  [OK]  $($f.Name)"
            $linked++
        }
        elseif ($f.LinkType -eq "SymbolicLink") {
            $target = $f.Target
            if ($target -and ($target -match [regex]::Escape($msCache) -or $target -match [regex]::Escape($hfCache))) {
                Write-Host "  [OK]  $($f.Name) (symlink -> cache)"
                $linked++
            } else {
                Write-Host "  [??]  $($f.Name) (symlink -> $target)"
                $copy++
            }
        }
        elseif (-not $cacheFile -or -not (Test-Path -LiteralPath $cacheFile)) {
            Write-Host "  [??]  $($f.Name) (no cache counterpart)"
            $missing++
        }
        else {
            $sizeMB = [math]::Round($f.Length / 1MB, 2)
            Write-Host "  [COP] $($f.Name) ($sizeMB MB) NOT linked to cache"
            $copy++
        }
    }

    $totalLinked  += $linked
    $totalCopies  += $copy
    $totalMissing += $missing

    Write-Host "  ---"
    Write-Host "  linked: $linked | copies: $copy | missing: $missing"
    Write-Host ""
}

Write-Host ""
Write-Host "========================================"
Write-Host "  SUMMARY:"
Write-Host "    Linked to cache: $totalLinked"
if ($totalCopies -gt 0) {
    Write-Host "    Copies (waste space): $totalCopies"
    Write-Host "    >> Re-run download_models.ps1 to fix <<"
}
if ($totalMissing -gt 0) {
    Write-Host "    No cache match: $totalMissing"
}
Write-Host "========================================"
