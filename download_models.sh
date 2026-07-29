#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# download_models.sh  -  Download models to cache & create hard links
#
# Usage:
#   ./download_models.sh [--input-file <file>] [--project-root <dir>]
#
# Defaults:
#   --input-file    = models_to_download.txt (same dir as this script)
#   --project-root  = .
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
INPUT_FILE="${SCRIPT_DIR}/models_to_download.txt"
PROJECT_ROOT="."

while [[ $# -gt 0 ]]; do
    case "$1" in
        --input-file) INPUT_FILE="$2"; shift 2 ;;
        --project-root) PROJECT_ROOT="$2"; shift 2 ;;
        *) echo "Unknown option: $1"; exit 1 ;;
    esac
done

PROJECT_ABS="$(cd "$PROJECT_ROOT" && pwd)"

# ---- Cache roots ----
MS_CACHE_ROOT="${MODELSCOPE_CACHE:-$HOME/.cache/modelscope}"
HF_CACHE_ROOT="${HF_HOME:-$HOME/.cache/huggingface}"
MS_MODELS_DIR="$MS_CACHE_ROOT/models"
HF_HUB_DIR="$HF_CACHE_ROOT/hub"

echo "========================================"
echo "  Model Download + HardLink Creator"
echo "========================================"
echo "  modelscope cache:  $MS_CACHE_ROOT"
echo "  huggingface cache: $HF_CACHE_ROOT"
echo "  Project root:      $PROJECT_ABS"
echo "========================================"
echo ""

# ---- Helper: get inode number ----
get_inode() {
    local path="$1"
    if [[ ! -f "$path" ]]; then
        echo ""
        return
    fi
    # macOS uses -f '%i', Linux uses -c '%i'
    if stat -f '%i' "$path" 2>/dev/null; then
        :
    else
        stat -c '%i' "$path" 2>/dev/null
    fi
}

# ---- Helper: create hardlinks from source dir to target ----
create_hardlinks() {
    local src_dir="$1"
    local tgt_dir="$2"
    local meta_content="$3"
    local meta_file="$4"

    mkdir -p "$tgt_dir"
    echo "$meta_content" > "$meta_file"

    local linked=0 skipped=0 failed=0

    for f in "$src_dir"/*; do
        [[ -f "$f" ]] || continue
        local fname
        fname="$(basename "$f")"

        # Skip dotfiles and .gitattributes
        [[ "$fname" == .* ]] && continue
        [[ "$fname" == ".gitattributes" ]] && continue

        local dst="$tgt_dir/$fname"

        # If target exists, check if already the same hardlink
        if [[ -f "$dst" ]]; then
            local src_id dst_id
            src_id="$(get_inode "$f")"
            dst_id="$(get_inode "$dst")"
            if [[ -n "$src_id" && -n "$dst_id" && "$src_id" == "$dst_id" ]]; then
                echo "        SKIP: $fname (already linked)"
                ((skipped++))
                continue
            fi
            rm -f "$dst"
        fi

        if ln "$f" "$dst" 2>/dev/null; then
            echo "        OK:   $fname"
            ((linked++))
        else
            echo "        FAIL: $fname"
            ((failed++))
        fi
    done

    echo "  Result: $linked created, $skipped skipped, $failed failed"
}

# ---- Read input file ----
[[ ! -f "$INPUT_FILE" ]] && { echo "ERROR: Input file not found: $INPUT_FILE"; exit 1; }

mapfile -t lines < <(grep -v '^[[:space:]]*#' "$INPUT_FILE" | grep '[^[:space:]]' || true)
total="${#lines[@]}"
current=0

for line in "${lines[@]}"; do
    ((current++))
    line="${line#"${line%%[![:space:]]*}"}"  # trim leading
    line="${line%"${line##*[![:space:]]}"}"  # trim trailing

    if [[ "$line" =~ ^modelscope\ download\ ([^ ]+)\ --local_dir\ (.+)$ ]]; then
        source_type="modelscope"
        model_id="${BASH_REMATCH[1]}"
        local_dir="${BASH_REMATCH[2]%/}"
    elif [[ "$line" =~ ^huggingface-cli\ download\ ([^ ]+)\ --local_dir\ (.+)$ ]]; then
        source_type="huggingface"
        model_id="${BASH_REMATCH[1]}"
        local_dir="${BASH_REMATCH[2]%/}"
    else
        echo "[$current/$total] SKIP: cannot parse -> $line"
        continue
    fi

    echo ""
    echo "========================================"
    echo "[$current/$total] [$source_type] $model_id"
    echo "           -> $local_dir"
    echo "========================================"

    local_abs="$PROJECT_ABS/$local_dir"

    if [[ "$source_type" == "modelscope" ]]; then
        # ---- modelscope flow ----
        cache_path="$MS_MODELS_DIR/${model_id//\//\/}"
        meta_file="$local_abs/.modelscope_cache"

        # Step 1: Download to cache
        echo "  [1/2] Downloading to modelscope cache ..."
        if [[ -d "$cache_path" ]]; then
            existing=$(find "$cache_path" -maxdepth 1 -type f ! -name '.*' | wc -l | tr -d ' ')
            echo "        Cache exists ($existing model files), skipping download"
        else
            echo "        Running: modelscope download $model_id"
            if ! modelscope download "$model_id"; then
                echo "  [ERROR] Download failed!"
                continue
            fi
            echo "        Download complete"
        fi

        # Step 2: Create hardlinks
        echo "  [2/2] Creating hardlinks to $local_dir ..."
        create_hardlinks "$cache_path" "$local_abs" "$model_id" "$meta_file"
    else
        # ---- huggingface flow ----
        org_model="${model_id//\//--}"
        cache_path="$HF_HUB_DIR/models--$org_model"
        meta_file="$local_abs/.huggingface_cache"

        # Step 1: Resolve snapshot / check cache
        echo "  [1/3] Resolving HF snapshot ..."
        refs_main="$cache_path/refs/main"
        snapshots_dir="$cache_path/snapshots"
        source_files_dir=""

        if [[ -f "$refs_main" ]]; then
            commit_hash="$(<"$refs_main")"
            candidate_dir="$snapshots_dir/$commit_hash"
            if [[ -d "$candidate_dir" ]]; then
                existing=$(find "$candidate_dir" -maxdepth 1 -type f ! -name '.*' | wc -l | tr -d ' ')
                echo "        Cache found ($existing model files), skipping download"
                source_files_dir="$candidate_dir"
            fi
        fi

        if [[ -z "$source_files_dir" ]]; then
            # Step 2: Download
            echo "  [2/3] Downloading to huggingface cache ..."
            echo "        Running: huggingface-cli download $model_id"
            if ! huggingface-cli download "$model_id"; then
                echo "  [ERROR] Download failed!"
                continue
            fi
            echo "        Download complete"

            # Re-resolve snapshot
            if [[ ! -f "$refs_main" ]]; then
                echo "  [ERROR] Cannot find refs/main in cache after download"
                continue
            fi
            commit_hash="$(<"$refs_main")"
            source_files_dir="$snapshots_dir/$commit_hash"
            if [[ ! -d "$source_files_dir" ]]; then
                echo "  [ERROR] Snapshot not found: $source_files_dir"
                continue
            fi
            echo "        Snapshot: $commit_hash"
        fi

        # Step 3: Create hardlinks
        echo "  [3/3] Creating hardlinks to $local_dir ..."
        create_hardlinks "$source_files_dir" "$local_abs" "$model_id" "$meta_file"
    fi
done

echo ""
echo "========================================"
echo "  All done"
echo "========================================"
