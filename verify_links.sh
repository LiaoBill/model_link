#!/usr/bin/env bash
set -euo pipefail

# ============================================================
# verify_links.sh  -  Verify that model files are hard links to cache
#
# Usage:
#   ./verify_links.sh --target-dir <path>
#   ./verify_links.sh ./ckpts
# ============================================================

TARGET_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --target-dir) TARGET_DIR="$2"; shift 2 ;;
        -*) echo "Unknown option: $1"; exit 1 ;;
        *)  TARGET_DIR="$1"; shift ;;
    esac
done

[[ -z "$TARGET_DIR" ]] && { echo "Usage: $0 --target-dir <path>"; exit 1; }

TARGET_ABS="$(cd "$TARGET_DIR" && pwd)"

# ---- Cache roots ----
MS_CACHE="${MODELSCOPE_CACHE:-$HOME/.cache/modelscope}"
HF_CACHE="${HF_HOME:-$HOME/.cache/huggingface}"
MS_MODELS_DIR="$MS_CACHE/models"
HF_HUB_DIR="$HF_CACHE/hub"

echo "========================================"
echo "  Verify Model File Links"
echo "========================================"
echo "  Target dir:   $TARGET_ABS"
echo "  modelscope:   $MS_CACHE"
echo "  huggingface:  $HF_CACHE"
echo "========================================"
echo ""

# ---- Helper: get inode ----
get_inode() {
    local path="$1"
    [[ ! -f "$path" ]] && { echo ""; return; }
    if stat -f '%i' "$path" 2>/dev/null; then
        :
    else
        stat -c '%i' "$path" 2>/dev/null
    fi
}

# ---- Helper: resolve HF snapshot ----
get_hf_snapshot() {
    local cache_path="$1"
    local refs_main="$cache_path/refs/main"
    [[ ! -f "$refs_main" ]] && { echo ""; return; }
    local commit
    commit="$(<"$refs_main")"
    local snap="$cache_path/snapshots/$commit"
    [[ -d "$snap" ]] && echo "$snap"
}

# ---- Helper: find matching cache ----
find_cache_match() {
    local model_name="$1"

    # Strategy 1: .modelscope_cache
    local meta_file="$TARGET_ABS/$model_name/.modelscope_cache"
    if [[ -f "$meta_file" ]]; then
        local model_id
        model_id="$(<"$meta_file")"
        local cache_path="$MS_MODELS_DIR/${model_id//\//\/}"
        if [[ -d "$cache_path" ]]; then
            echo "modelscope|$model_id|$cache_path|$cache_path"
            return
        fi
    fi

    # Strategy 2: .huggingface_cache
    local hf_meta="$TARGET_ABS/$model_name/.huggingface_cache"
    if [[ -f "$hf_meta" ]]; then
        local model_id
        model_id="$(<"$hf_meta")"
        local cache_path="$HF_HUB_DIR/models--${model_id//\//--}"
        local snap
        snap="$(get_hf_snapshot "$cache_path")"
        if [[ -n "$snap" ]]; then
            echo "huggingface|$model_id|$cache_path|$snap"
            return
        fi
    fi

    # Strategy 3: Search modelscope
    if [[ -d "$MS_MODELS_DIR" ]]; then
        for org_dir in "$MS_MODELS_DIR"/*/; do
            [[ -d "$org_dir" ]] || continue
            local candidate="$org_dir$model_name"
            if [[ -d "$candidate" ]]; then
                local org
                org="$(basename "$org_dir")"
                echo "modelscope|$org/$model_name|$candidate|$candidate"
                return
            fi
        done
    fi

    # Strategy 4: Search huggingface
    if [[ -d "$HF_HUB_DIR" ]]; then
        for d in "$HF_HUB_DIR"/models--*--"$model_name"/; do
            [[ -d "$d" ]] || continue
            local snap
            snap="$(get_hf_snapshot "$d")"
            if [[ -n "$snap" ]]; then
                local name
                name="$(basename "$d")"
                name="${name#models--}"
                local org="${name%%--*}"
                local mdl="${name#*--}"
                echo "huggingface|$org/$mdl|$d|$snap"
                return
            fi
        done
    fi

    echo ""
}

# ---- Main ----
total_linked=0
total_copies=0
total_missing=0

for model_dir in "$TARGET_ABS"/*/; do
    [[ -d "$model_dir" ]] || continue
    model_name="$(basename "$model_dir")"

    echo "----------------------------------------"
    echo "  Model: $model_name"
    echo "----------------------------------------"

    match="$(find_cache_match "$model_name")"
    if [[ -z "$match" ]]; then
        echo "  *** Cache source NOT found ***"
        echo ""
        continue
    fi

    IFS='|' read -r match_type match_id match_path match_snap <<< "$match"
    echo "  Cache: $match_type -> $match_id"

    linked=0
    copy=0
    missing=0

    for f in "$model_dir"/*; do
        [[ -f "$f" ]] || continue
        local_fname="$(basename "$f")"
        [[ "$local_fname" == .* ]] && continue

        local_id="$(get_inode "$f")"

        cache_file="$match_snap/$local_fname"
        cache_id=""
        if [[ -f "$cache_file" ]]; then
            cache_id="$(get_inode "$cache_file")"
        fi

        if [[ -n "$cache_id" && -n "$local_id" && "$cache_id" == "$local_id" ]]; then
            echo "  [OK]  $local_fname"
            ((linked++))
        elif [[ ! -f "$cache_file" ]]; then
            echo "  [??]  $local_fname (no cache counterpart)"
            ((missing++))
        else
            if [[ "$(uname)" == "Darwin" ]]; then
                size_mb=$(( $(stat -f '%z' "$f") / 1048576 ))
            else
                size_mb=$(( $(stat -c '%s' "$f") / 1048576 ))
            fi
            echo "  [COP] $local_fname (~${size_mb} MB) NOT linked to cache"
            ((copy++))
        fi
    done

    ((total_linked += linked))
    ((total_copies += copy))
    ((total_missing += missing))

    echo "  ---"
    echo "  linked: $linked | copies: $copy | missing: $missing"
    echo ""
done

echo ""
echo "========================================"
echo "  SUMMARY:"
echo "    Linked to cache: $total_linked"
if [[ $total_copies -gt 0 ]]; then
    echo "    Copies (waste space): $total_copies"
    echo "    >> Re-run download_models.sh to fix <<"
fi
if [[ $total_missing -gt 0 ]]; then
    echo "    No cache match: $total_missing"
fi
echo "========================================"
