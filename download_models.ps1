param(
    [Parameter(Mandatory = $false, HelpMessage = "Text file containing download commands")]
    [string]$InputFile = (Join-Path (Split-Path $PSCommandPath -Parent) "models_to_download.txt"),

    [Parameter(Mandatory = $false, HelpMessage = "Project root directory (base for local_dir)")]
    [string]$ProjectRoot = "."
)

$ErrorActionPreference = "Stop"

# ---- Shared helper: get NTFS File ID (avoids pwsh output-capture / cmd-escaping quirks) ----
function Get-FileId {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $tmp = [System.IO.Path]::GetTempFileName()
    try {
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

# ============================================================
# Helper function: create hardlinks from source dir to target
# ============================================================
function Create-Hardlinks {
    param(
        [string]$SourceDir,
        [string]$TargetDir,
        [string]$MetaContent,
        [string]$MetaFile
    )

    # Ensure target directory exists
    New-Item -ItemType Directory -Path $TargetDir -Force -ErrorAction SilentlyContinue | Out-Null

    # Write metadata file for verify_links.ps1
    $MetaContent | Out-File -FilePath $MetaFile -Encoding ASCII -NoNewline -Force

    # Get model files from source (exclude dotfiles and .gitattributes)
    $srcFiles = Get-ChildItem -LiteralPath $SourceDir -File -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -notmatch '^\.' -and
        $_.Name -notin @('.gitattributes')
    }

    if (-not $srcFiles) {
        Write-Host "        [WARN] No model files in source dir"
        return
    }

    $linked  = 0
    $skipped = 0
    $failed  = 0

    foreach ($f in $srcFiles) {
        $dst = Join-Path $TargetDir $f.Name

        # If target exists, check if it's already the same hardlink
        if (Test-Path -LiteralPath $dst) {
            try {
                $srcId = Get-FileId -Path $f.FullName
                $dstId = Get-FileId -Path $dst
                if ($srcId -and $dstId -and $srcId -eq $dstId) {
                    Write-Host "        SKIP: $($f.Name) (already linked)"
                    $skipped++
                    continue
                }
            } catch { }
            # File ID differs or check failed: remove and re-link
            Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
        }

        # Create hardlink via cmd /c mklink /H
        $cmdOutput = cmd /c "mklink /H `"$dst`" `"$($f.FullName)`" 2>&1"
        if ($LASTEXITCODE -eq 0) {
            Write-Host "        OK:   $($f.Name)"
            $linked++
        } else {
            Write-Host "        FAIL: $($f.Name)  -> $cmdOutput"
            $failed++
        }
    }

    Write-Host "  Result: $linked created, $skipped skipped, $failed failed"
}

# ============================================================
# Main
# ============================================================

$projectAbs = (Resolve-Path $ProjectRoot).Path

# ---- Cache roots ----
$msCacheRoot  = if ($env:MODELSCOPE_CACHE)  { $env:MODELSCOPE_CACHE }  else { Join-Path $env:USERPROFILE ".cache\modelscope" }
$hfCacheRoot  = if ($env:HF_HOME)            { $env:HF_HOME }            else { Join-Path $env:USERPROFILE ".cache\huggingface" }
$msModelsDir  = Join-Path $msCacheRoot "models"
$hfHubDir     = Join-Path $hfCacheRoot "hub"

Write-Host "========================================"
Write-Host "  Model Download + HardLink Creator"
Write-Host "========================================"
Write-Host "  modelscope cache:  $msCacheRoot"
Write-Host "  huggingface cache: $hfCacheRoot"
Write-Host "  Project root:      $projectAbs"
Write-Host "========================================"
Write-Host ""

# ---- Parse input file ----
$lines = Get-Content $InputFile | Where-Object { $_ -match '\S' -and $_ -notmatch '^\s*#' }
$total = @($lines).Count
$current = 0

foreach ($line in $lines) {
    $current++
    $line = $line.Trim()

    # Detect source type
    if ($line -match '^modelscope download\s+(\S+?)\s+--local_dir\s+(\S+)') {
        $sourceType = "modelscope"
        $modelId  = $matches[1]
        $localDir = $matches[2].TrimEnd('/').TrimEnd('\')
    }
    elseif ($line -match '^huggingface-cli download\s+(\S+?)\s+--local_dir\s+(\S+)') {
        $sourceType = "huggingface"
        $modelId  = $matches[1]
        $localDir = $matches[2].TrimEnd('/').TrimEnd('\')
    }
    else {
        Write-Host "[$current/$total] SKIP: cannot parse -> $line"
        continue
    }

    Write-Host ""
    Write-Host "========================================"
    Write-Host "[$current/$total] [$sourceType] $modelId"
    Write-Host "           -> $localDir"
    Write-Host "========================================"

    $localAbs = Join-Path $projectAbs $localDir

    if ($sourceType -eq "modelscope") {
        # ---- modelscope flow ----
        $cachePath = Join-Path $msModelsDir $modelId.Replace("/", "\")
        $metaFile  = Join-Path $localAbs ".modelscope_cache"

        # Step 1: Download to cache
        Write-Host "  [1/2] Downloading to modelscope cache ..."
        if (Test-Path $cachePath) {
            $existing = (Get-ChildItem $cachePath -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\.' }).Count
            Write-Host "        Cache exists ($existing model files), skipping download"
        } else {
            Write-Host "        Running: modelscope download $modelId"
            $result = modelscope download $modelId 2>&1
            if ($LASTEXITCODE -ne 0) {
                Write-Host "  [ERROR] Download failed!"
                Write-Host ($result | Out-String)
                continue
            }
            Write-Host "        Download complete"
        }

        $sourceFilesDir = $cachePath

        # Step 2: Create hardlinks
        Write-Host "  [2/2] Creating hardlinks to $localDir ..."
        Create-Hardlinks -SourceDir $sourceFilesDir -TargetDir $localAbs -MetaContent $modelId -MetaFile $metaFile
    }
    else {
        # ---- huggingface flow ----
        $orgModel = $modelId.Replace("/", "--")
        $cachePath = Join-Path $hfHubDir "models--$orgModel"
        $metaFile  = Join-Path $localAbs ".huggingface_cache"

        # Step 1: Resolve snapshot / check cache
        Write-Host "  [1/3] Resolving HF snapshot ..."
        $refsMain = Join-Path $cachePath "refs\main"
        $snapshotsDir = Join-Path $cachePath "snapshots"
        $sourceFilesDir = $null

        if (Test-Path $refsMain) {
            $commitHash = (Get-Content -LiteralPath $refsMain -Raw).Trim()
            $candidateDir = Join-Path $snapshotsDir $commitHash
            if (Test-Path $candidateDir) {
                $existing = (Get-ChildItem $candidateDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^\.' }).Count
                Write-Host "        Cache found ($existing model files), skipping download"
                $sourceFilesDir = $candidateDir
            }
        }

        if (-not $sourceFilesDir) {
            # Step 2: Download
            Write-Host "  [2/3] Downloading to huggingface cache ..."
            Write-Host "        Running: huggingface-cli download $modelId"
            $prevEAP = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            $result = huggingface-cli download $modelId 2>&1
            $ErrorActionPreference = $prevEAP
            $exitCode = $LASTEXITCODE
            if ($exitCode -ne 0) {
                Write-Host "  [ERROR] Download failed (exit=$exitCode)!"
                Write-Host ($result | Out-String)
                continue
            }
            Write-Host "        Download complete"

            # Re-resolve snapshot after download
            if (-not (Test-Path $refsMain)) {
                Write-Host "  [ERROR] Cannot find refs/main in cache after download"
                continue
            }
            $commitHash = (Get-Content -LiteralPath $refsMain -Raw).Trim()
            $sourceFilesDir = Join-Path $snapshotsDir $commitHash
            if (-not (Test-Path $sourceFilesDir)) {
                Write-Host "  [ERROR] Snapshot not found: $sourceFilesDir"
                continue
            }
            Write-Host "        Snapshot: $commitHash"
        }

        # Step 3: Create hardlinks
        Write-Host "  [3/3] Creating hardlinks to $localDir ..."
        Create-Hardlinks -SourceDir $sourceFilesDir -TargetDir $localAbs -MetaContent $modelId -MetaFile $metaFile
    }
}

Write-Host ""
Write-Host "========================================"
Write-Host "  All done"
Write-Host "========================================"
