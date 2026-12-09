#!/bin/bash
# Installs MinerU with the MinerU2.5-Pro document model on macOS (Apple Silicon).
#
# Checks this Mac first. If it can't run the model on an Apple Silicon GPU, it explains why
# and stops before downloading anything large. Otherwise it picks the setup that fits this
# Mac's unified memory, installs everything into one folder, downloads the models and runs
# a short test.
#
# https://github.com/faridbnv/mineru-local
#
# Usage:
#   curl -fsSL https://github.com/faridbnv/mineru-local/releases/latest/download/install.sh | bash
#   curl -fsSL https://github.com/faridbnv/mineru-local/releases/latest/download/install.sh | bash -s -- --dir ~/mineru-local

set -euo pipefail

APP_VERSION='0.0.0-dev'   # stamped by tools/build_release.py
APP_SHA256=''             # stamped: SHA256 of mineru-local-app.zip
REPO='faridbnv/mineru-local'
UV_VERSION='0.13.8'
UV_SHA256='6b71028a6b904f2ae3340ef52e595512de807d06c0a20eaef2f692581b246558'

# ---------------------------------------------------------------- output helpers

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_RESET=$'\033[0m'
    C_GREEN=$'\033[32m'
    C_YELLOW=$'\033[33m'
    C_RED=$'\033[31m'
    C_CYAN=$'\033[36m'
    C_GRAY=$'\033[90m'
else
    C_RESET='' C_GREEN='' C_YELLOW='' C_RED='' C_CYAN='' C_GRAY=''
fi

say()       { printf '%s\n' "$*"; }
say_cyan()  { printf '%s%s%s\n' "$C_CYAN" "$*" "$C_RESET"; }
say_green() { printf '%s%s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
say_warn()  { printf '%s%s%s\n' "$C_YELLOW" "$*" "$C_RESET"; }
say_red()   { printf '%s%s%s\n' "$C_RED" "$*" "$C_RESET"; }
say_gray()  { printf '%s%s%s\n' "$C_GRAY" "$*" "$C_RESET"; }
say_step()  { printf '  %s%s%s\n' "$C_CYAN" "$*" "$C_RESET"; }

# ---------------------------------------------------------------- numeric & JSON helpers

# Memory is sold in multiples of 8 GB but may report slightly lower; display as users know it.
sold_gb() {
    awk -v g="$1" 'BEGIN { print int((g + 7.999999) / 8) * 8 }'
}

num_lt() {
    awk -v a="$1" -v b="$2" 'BEGIN { exit !(a + 0 < b + 0) }'
}

round_int() {
    awk -v x="$1" 'BEGIN { printf "%d", int(x + 0.5) }'
}

floor_int() {
    awk -v x="$1" 'BEGIN { printf "%d", int(x) }'
}

# Read a scalar value from a JSON file using macOS built-in plutil.
json_get() {
    local file="$1" key="$2"
    /usr/bin/plutil -extract "$key" raw "$file" 2>/dev/null || true
}

# Print elements of a JSON string array, one per line.
json_array() {
    local file="$1" key="$2" count i
    count=$(/usr/bin/plutil -extract "$key" raw "$file" 2>/dev/null) || return 0
    case "$count" in ''|*[!0-9]*) return 0 ;; esac
    i=0
    while [ "$i" -lt "$count" ]; do
        /usr/bin/plutil -extract "$key.$i" raw "$file" 2>/dev/null || true
        i=$((i + 1))
    done
}

# List macOS recipe JSON files in `order` order (one path per line).
list_recipes() {
    local dir="$1" f os ord lines=''
    for f in "$dir"/*.json; do
        [ -f "$f" ] || continue
        os=$(json_get "$f" "platform.os")
        [ "$os" = "macos" ] || continue
        ord=$(json_get "$f" "order")
        case "$ord" in ''|*[!0-9]*) ord=999 ;; esac
        lines="${lines}${ord}"$'\t'"${f}"$'\n'
    done
    if [ -n "$lines" ]; then
        printf '%s' "$lines" | sort -n -k1,1 | cut -f2-
    fi
}

# ---------------------------------------------------------------- hardware facts

# Populates FACT_* global variables from built-in macOS tools (zero external dependencies).
collect_hardware_facts() {
    FACT_OS=$(uname -s 2>/dev/null || echo unknown)
    FACT_ARCH=$(uname -m 2>/dev/null || echo unknown)
    FACT_ARM64=$(/usr/sbin/sysctl -n hw.optional.arm64 2>/dev/null || echo 0)
    FACT_ROSETTA=$(/usr/sbin/sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)
    FACT_MACOS_VERSION=$(/usr/bin/sw_vers -productVersion 2>/dev/null || echo 0.0)
    FACT_MACOS_MAJOR="${FACT_MACOS_VERSION%%.*}"
    case "$FACT_MACOS_MAJOR" in ''|*[!0-9]*) FACT_MACOS_MAJOR=0 ;; esac
    FACT_CHIP=$(/usr/sbin/sysctl -n machdep.cpu.brand_string 2>/dev/null || echo "Apple Silicon")
    local mem_bytes
    mem_bytes=$(/usr/sbin/sysctl -n hw.memsize 2>/dev/null || echo 0)
    FACT_RAM_GIB=$(awk -v b="$mem_bytes" 'BEGIN { printf "%.1f", b / 1073741824 }')
    if /usr/bin/pmset -g batt 2>/dev/null | grep -q "Battery Power"; then
        FACT_ON_BATTERY=1
    else
        FACT_ON_BATTERY=0
    fi
}

# ---------------------------------------------------------------- paths & folder state

# Normalizes an install directory: trims whitespace/quotes, expands ~, resolves relative paths, drops trailing slash.
normalize_install_dir() {
    local raw="$1" p parent base
    # Trim leading/trailing whitespace and surrounding double quotes
    p=$(printf '%s' "$raw" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//')
    case "$p" in
        '~')   p="$HOME" ;;
        '~/'*) p="$HOME/${p#\~/}" ;;
    esac
    # Make relative paths absolute against PWD
    case "$p" in
        /*) ;;
        *)  p="$PWD/$p" ;;
    esac
    # Collapse duplicate slashes and trailing slash (keep "/" as "/")
    while [ "${#p}" -gt 1 ] && [ "${p%/}" != "$p" ]; do
        p="${p%/}"
    done
    # Resolve existing prefix cleanly without requiring the leaf to exist
    if [ -d "$p" ]; then
        p=$(cd "$p" && pwd -P)
    else
        parent="$p"
        base=""
        while [ ! -d "$parent" ] && [ "$parent" != "/" ]; do
            if [ -z "$base" ]; then
                base="${parent##*/}"
            else
                base="${parent##*/}/$base"
            fi
            parent="${parent%/*}"
            [ -n "$parent" ] || parent="/"
        done
        if [ -d "$parent" ]; then
            parent=$(cd "$parent" && pwd -P)
            if [ "$parent" = "/" ]; then
                p="/$base"
            else
                p="$parent/$base"
            fi
        fi
    fi
    printf '%s' "$p"
}

get_disk_free_gb() {
    local p="$1"
    while [ ! -d "$p" ] && [ "$p" != "/" ]; do
        p="${p%/*}"
        [ -n "$p" ] || p="/"
    done
    /bin/df -k "$p" 2>/dev/null | awk 'NR==2 { printf "%.1f", $4 / 1048576 }'
}

get_mount_point() {
    local p="$1" m
    while [ ! -d "$p" ] && [ "$p" != "/" ]; do
        p="${p%/*}"
        [ -n "$p" ] || p="/"
    done
    m=$(/bin/df -k "$p" 2>/dev/null | awk 'NR==2 { $1=$2=$3=$4=$5=$6=$7=$8=""; sub(/^[[:space:]]+/, ""); print }')
    if [ "$m" = "/System/Volumes/Data" ]; then m="/"; fi
    printf '%s' "$m"
}

# Returns: empty | partial | install | foreign
get_folder_status() {
    local root="$1"
    local state_file="$root/state.json" tool recipe app_ver complete
    if [ ! -e "$root" ]; then
        printf 'empty'
        return 0
    fi
    if [ -f "$state_file" ]; then
        tool=$(json_get "$state_file" "tool")
        recipe=$(json_get "$state_file" "recipe")
        app_ver=$(json_get "$state_file" "app_version")
        if [ "$tool" = "mineru-local" ] && [ -n "$recipe" ] && [ -n "$app_ver" ]; then
            complete=$(json_get "$state_file" "complete")
            if [ "$complete" = "true" ] || [ "$complete" = "1" ]; then
                printf 'install'
            else
                printf 'partial'
            fi
            return 0
        fi
    fi
    if [ -d "$root" ] && [ -z "$(ls -A "$root" 2>/dev/null)" ]; then
        printf 'empty'
    else
        printf 'foreign'
    fi
}

# Write state.json safely using plutil (no shell-quoting or escaping bugs).
# Args: root app_version recipe recipe_version gpu_name model_source forced_recipe no_path(0|1) no_shortcut(0|1) complete(0|1) [done_items...]
write_state() {
    local root="$1" app_ver="$2" recipe="$3" recipe_ver="$4" gpu_name="$5"
    local model_source="$6" forced="$7" no_path="$8" no_shortcut="$9" complete="${10}"
    shift 10
    local tmp_plist="$root/.state.plist.$$" tmp_json="$root/.state.json.$$"
    local now b_no_path="NO" b_no_shortcut="NO" b_complete="NO" step
    now=$(date '+%Y-%m-%dT%H:%M:%S')
    [ "$no_path" = "1" ] && b_no_path="YES"
    [ "$no_shortcut" = "1" ] && b_no_shortcut="YES"
    [ "$complete" = "1" ] && b_complete="YES"

    /usr/bin/plutil -create xml1 "$tmp_plist"
    /usr/bin/plutil -insert tool -string "mineru-local" "$tmp_plist"
    /usr/bin/plutil -insert app_version -string "$app_ver" "$tmp_plist"
    /usr/bin/plutil -insert recipe -string "$recipe" "$tmp_plist"
    /usr/bin/plutil -insert recipe_version -string "$recipe_ver" "$tmp_plist"
    /usr/bin/plutil -insert gpu_name -string "$gpu_name" "$tmp_plist"
    /usr/bin/plutil -insert model_source -string "$model_source" "$tmp_plist"
    /usr/bin/plutil -insert forced_recipe -string "$forced" "$tmp_plist"
    /usr/bin/plutil -insert no_path -bool "$b_no_path" "$tmp_plist"
    /usr/bin/plutil -insert no_shortcut -bool "$b_no_shortcut" "$tmp_plist"
    /usr/bin/plutil -insert done -array "$tmp_plist"
    for step in "$@"; do
        [ -n "$step" ] || continue
        /usr/bin/plutil -insert done -string "$step" -append "$tmp_plist"
    done
    /usr/bin/plutil -insert complete -bool "$b_complete" "$tmp_plist"
    /usr/bin/plutil -insert installed -string "$now" "$tmp_plist"
    /usr/bin/plutil -convert json -r -o "$tmp_json" "$tmp_plist"
    rm -f "$tmp_plist"
    mv -f "$tmp_json" "$root/state.json"
}

mark_state_complete() {
    local root="$1"
    local state_file="$root/state.json" tmp_plist="$root/.state.plist.$$" tmp_json="$root/.state.json.$$"
    /usr/bin/plutil -convert xml1 -o "$tmp_plist" "$state_file"
    /usr/bin/plutil -replace complete -bool YES "$tmp_plist"
    /usr/bin/plutil -convert json -r -o "$tmp_json" "$tmp_plist"
    rm -f "$tmp_plist"
    mv -f "$tmp_json" "$state_file"
}

# ---------------------------------------------------------------- network probe

# Echoes hosts that are unreachable over HTTPS (any HTTP response counts as reachable).
test_hosts() {
    local h
    for h in "$@"; do
        [ -n "$h" ] || continue
        if ! /usr/bin/curl -sS -I --max-time 15 -o /dev/null "https://$h" 2>/dev/null; then
            printf '%s\n' "$h"
        fi
    done
}

# ---------------------------------------------------------------- pre-flight checks

# Populates CHECK_* globals:
#   CHECK_OK (1|0), CHECK_FAIL_COUNT, CHECK_RESULTS (newline-delimited "STATUS\tTITLE\tDETAIL1|DETAIL2")
#   CHECK_RECIPE_FILE, CHECK_RECIPE_ID, CHECK_MODEL_SOURCE, CHECK_SKIPPED (newline-delimited "ID\tREASON")
_add_result() {
    local status="$1" title="$2" detail="${3:-}"
    CHECK_RESULTS="${CHECK_RESULTS}${status}"$'\t'"${title}"$'\t'"${detail}"$'\n'
    if [ "$status" = "FAIL" ]; then
        CHECK_OK=0
        CHECK_FAIL_COUNT=$((CHECK_FAIL_COUNT + 1))
    fi
}

# Returns mismatch reason for hardware facts only, or empty string if this Mac qualifies.
recipe_mismatch_reason() {
    local recipe_file="$1" req_ram
    if [ "$FACT_OS" != "Darwin" ]; then
        printf 'needs macOS'
        return 0
    fi
    if [ "$FACT_ARCH" != "arm64" ] && [ "$FACT_ARM64" != "1" ]; then
        printf 'needs an Apple Silicon Mac (M1 or newer)'
        return 0
    fi
    req_ram=$(json_get "$recipe_file" "requires.ram_gib")
    if [ -n "$req_ram" ] && num_lt "$FACT_RAM_GIB" "$req_ram"; then
        printf 'needs %s GB of unified memory; this Mac has %s GB' "$(sold_gb "$req_ram")" "$(round_int "$FACT_RAM_GIB")"
        return 0
    fi
}

# Args: recipes_dir dir disk_free_gb mount_label folder_status forced_recipe host_probe_fn
check_machine() {
    local recipes_dir="$1" dir="$2" disk_free_gb="$3" mount_label="$4"
    local folder_status="${5:-empty}" forced="${6:-}" host_probe_fn="${7:-}"

    CHECK_OK=1
    CHECK_FAIL_COUNT=0
    CHECK_RESULTS=''
    CHECK_RECIPE_FILE=''
    CHECK_RECIPE_ID=''
    CHECK_MODEL_SOURCE=''
    CHECK_SKIPPED=''

    local recipes=() rf
    while IFS= read -r rf; do
        [ -n "$rf" ] && recipes+=("$rf")
    done <<EOF
$(list_recipes "$recipes_dir")
EOF

    # Minimum macOS major version and minimum RAM across macOS recipes
    local min_macos=999 min_ram=9999 m r
    for rf in "${recipes[@]+"${recipes[@]}"}"; do
        m=$(json_get "$rf" "requires.macos_major")
        r=$(json_get "$rf" "requires.ram_gib")
        if [ -n "$m" ] && [ "$m" -lt "$min_macos" ]; then min_macos="$m"; fi
        if [ -n "$r" ] && num_lt "$r" "$min_ram"; then min_ram="$r"; fi
    done
    [ "$min_macos" -eq 999 ] && min_macos=14
    [ "$min_ram" = "9999" ] && min_ram=7.5

    # OS, architecture, Rosetta 2, macOS version
    if [ "$FACT_OS" != "Darwin" ]; then
        _add_result FAIL "Operating system: $FACT_OS (needs macOS)" \
            "This installer is for macOS on Apple Silicon."$'\x1f'"On Windows, use install.ps1 from the README."
    elif [ "$FACT_ROSETTA" = "1" ]; then
        _add_result FAIL "Terminal: running under Rosetta 2 (x86_64) on Apple Silicon" \
            "Your Mac has Apple Silicon, but this terminal is running in Intel translation mode."$'\x1f'"Fix: run the install command with native arm64:"$'\x1f'"  arch -arm64 bash -c \"curl -fsSL https://github.com/$REPO/releases/latest/download/install.sh | bash\""$'\x1f'"Or uncheck 'Open using Rosetta' in Terminal > Get Info."
    elif [ "$FACT_ARCH" != "arm64" ]; then
        _add_result FAIL "Processor: $FACT_ARCH (Intel Mac)" \
            "MinerU 4.3.0's macOS GPU engines (MLX and llama.cpp Metal) only have builds for Apple Silicon (M1 or newer)."$'\x1f'"This Mac can't run MinerU2.5-Pro on its GPU."
    elif [ "$FACT_MACOS_MAJOR" -lt "$min_macos" ]; then
        _add_result FAIL "macOS: $FACT_MACOS_VERSION (needs macOS $min_macos or newer)" \
            "MinerU's Metal and MLX libraries require macOS $min_macos (Sonoma) or newer."$'\x1f'"Fix: update macOS in System Settings > General > Software Update, then run this installer again."
    else
        _add_result OK "macOS: macOS $FACT_MACOS_VERSION (Apple Silicon, arm64)"
    fi

    # Chip
    if [ "$FACT_OS" = "Darwin" ] && [ "$FACT_ARCH" = "arm64" ] && [ "$FACT_ROSETTA" != "1" ]; then
        _add_result OK "Chip: $FACT_CHIP (Metal GPU)"
    fi

    # Unified memory
    local ram_shown
    ram_shown=$(round_int "$FACT_RAM_GIB")
    if num_lt "$FACT_RAM_GIB" "$min_ram"; then
        _add_result FAIL "Memory: $ram_shown GB unified memory, needs at least $(sold_gb "$min_ram") GB" \
            "MinerU holds the page images, the layout models and the reading model in memory"$'\x1f'"at the same time. With less memory it can't load them."$'\x1f'"There is no setting that works around this on this Mac."
    else
        _add_result OK "Memory: $ram_shown GB unified memory"
    fi

    # Recipe selection (only evaluate if hardware is Apple Silicon macOS)
    local avail_ids='' rid why
    for rf in "${recipes[@]+"${recipes[@]}"}"; do
        rid=$(json_get "$rf" "id")
        avail_ids="${avail_ids}${avail_ids:+, }${rid}"
    done

    if [ -n "$forced" ]; then
        local found_rf=''
        for rf in "${recipes[@]+"${recipes[@]}"}"; do
            if [ "$(json_get "$rf" "id")" = "$forced" ]; then
                found_rf="$rf"
                break
            fi
        done
        if [ -z "$found_rf" ]; then
            _add_result FAIL "Setup '$forced' doesn't exist" "Available macOS setups: $avail_ids."
        else
            why=$(recipe_mismatch_reason "$found_rf")
            if [ -n "$why" ]; then
                _add_result FAIL "Setup $forced: this Mac doesn't meet its requirements" "It $why."
            else
                CHECK_RECIPE_FILE="$found_rf"
                CHECK_RECIPE_ID="$forced"
            fi
        fi
    else
        for rf in "${recipes[@]+"${recipes[@]}"}"; do
            rid=$(json_get "$rf" "id")
            why=$(recipe_mismatch_reason "$rf")
            if [ -z "$why" ]; then
                CHECK_RECIPE_FILE="$rf"
                CHECK_RECIPE_ID="$rid"
                break
            fi
            CHECK_SKIPPED="${CHECK_SKIPPED}${rid}"$'\t'"${why}"$'\n'
        done
    fi

    # Disk space (for matched recipe)
    if [ -n "$CHECK_RECIPE_FILE" ]; then
        local req_disk disk_line
        req_disk=$(json_get "$CHECK_RECIPE_FILE" "requires.disk_gb")
        disk_line="Disk: $(floor_int "$disk_free_gb") GB free on $mount_label (needs $req_disk GB)"
        if num_lt "$disk_free_gb" "$req_disk"; then
            _add_result FAIL "$disk_line" "Fix: free up space, or install on another volume, for example --dir /Volumes/Drive/mineru-local."
        else
            _add_result OK "$disk_line"
        fi
    fi

    # Install folder validation
    local non_ascii
    non_ascii=$(printf '%s' "$dir" | LC_ALL=C tr -d '\040-\176')
    if [ "$dir" = "/" ] || [ "$dir" = "$HOME" ] || [ "$dir" = "/Applications" ] || [ "$dir" = "/Users" ] || [ "$dir" = "/Library" ] || [ "$dir" = "/System" ]; then
        _add_result FAIL "Install folder: $dir can't be used directly" \
            "Uninstall removes the install folder, so it must be a dedicated folder of its own."$'\x1f'"Fix: choose a dedicated folder, for example --dir ~/mineru-local."
    elif [ -n "$non_ascii" ]; then
        _add_result FAIL "Install folder: the path has non-ASCII characters" \
            "  $dir"$'\x1f'"Some of MinerU's native libraries can't open files in such folders."$'\x1f'"Fix: choose a plain ASCII folder, for example --dir /Users/Shared/mineru-local."
    elif [ "$folder_status" = "foreign" ]; then
        _add_result FAIL "Install folder: $dir is not empty" \
            "It holds files that are not a mineru-local install. Nothing of yours will be overwritten."$'\x1f'"Fix: choose an empty or new folder with --dir."
    elif [ "$folder_status" = "partial" ]; then
        _add_result OK "Install folder: $dir (unfinished install, will continue)"
    elif [ "$folder_status" = "install" ]; then
        _add_result OK "Install folder: $dir (existing install, will be updated)"
    else
        _add_result OK "Install folder: $dir"
    fi

    # Network reachability (same Hugging Face -> ModelScope fallback logic as Windows)
    if [ -n "$CHECK_RECIPE_FILE" ] && [ -n "$host_probe_fn" ]; then
        local hosts=() model_hosts=() h down_host
        while IFS= read -r h; do [ -n "$h" ] && hosts+=("$h"); done <<EOF
$(json_array "$CHECK_RECIPE_FILE" "hosts")
EOF
        while IFS= read -r h; do [ -n "$h" ] && model_hosts+=("$h"); done <<EOF
$(json_array "$CHECK_RECIPE_FILE" "model_hosts")
EOF
        if [ "${#hosts[@]}" -gt 0 ]; then
            while IFS= read -r down_host; do
                [ -n "$down_host" ] || continue
                _add_result FAIL "Network: can't reach $down_host" \
                    "The installer downloads from this site over HTTPS."$'\x1f'"Fix: check the internet connection; on a work network, a proxy or firewall may block it."
            done <<EOF
$("$host_probe_fn" "${hosts[@]}")
EOF
        fi
        if [ "${#model_hosts[@]}" -gt 0 ]; then
            local down_models=() up_models=() is_down mh
            while IFS= read -r down_host; do
                [ -n "$down_host" ] && down_models+=("$down_host")
            done <<EOF
$("$host_probe_fn" "${model_hosts[@]}")
EOF
            for mh in "${model_hosts[@]}"; do
                is_down=0
                for down_host in "${down_models[@]+"${down_models[@]}"}"; do
                    if [ "$mh" = "$down_host" ]; then is_down=1; break; fi
                done
                if [ "$is_down" -eq 0 ]; then up_models+=("$mh"); fi
            done
            if [ "${#up_models[@]}" -eq 0 ]; then
                local joined_mh=''
                for mh in "${model_hosts[@]}"; do joined_mh="${joined_mh}${joined_mh:+ or }${mh}"; done
                _add_result FAIL "Network: can't reach $joined_mh" \
                    "The models come from Hugging Face, or from ModelScope when Hugging Face is blocked."$'\x1f'"Fix: check the internet connection; on a work network, ask IT to allow one of these sites."
            else
                case "${up_models[0]}" in
                    huggingface.co) CHECK_MODEL_SOURCE="huggingface" ;;
                    modelscope.cn)  CHECK_MODEL_SOURCE="modelscope" ;;
                    *)              CHECK_MODEL_SOURCE="huggingface" ;;
                esac
                if [ "${up_models[0]}" != "${model_hosts[0]}" ]; then
                    _add_result WARN "Models: can't reach ${model_hosts[0]}; they will come from ModelScope (${up_models[0]})" \
                        "ModelScope is the second official source for MinerU's models: the same files."
                fi
            fi
        fi
    fi

    # Battery warning (never fails)
    if [ "$FACT_ON_BATTERY" = "1" ]; then
        _add_result WARN "Power: running on battery" \
            "Plug in the charger before long jobs so macOS doesn't throttle or sleep mid-book."
    fi
}

print_check_report() {
    say ""
    say "Checking this Mac"
    local status title detail color dline
    while IFS=$'\t' read -r status title detail; do
        [ -n "$status" ] || continue
        case "$status" in
            OK)   color="$C_GREEN" ;;
            WARN) color="$C_YELLOW" ;;
            FAIL) color="$C_RED" ;;
            *)    color="" ;;
        esac
        printf '  %s[%-4s]%s %s\n' "$color" "$status" "$C_RESET" "$title"
        if [ -n "$detail" ]; then
            while IFS= read -r dline; do
                printf '         %s\n' "$dline"
            done <<EOF
$(printf '%s\n' "$detail" | tr '\037' '\n')
EOF
        fi
    done <<EOF
$CHECK_RESULTS
EOF
    say ""
    if [ -n "$CHECK_RECIPE_FILE" ]; then
        say_cyan "Setup for this Mac: $CHECK_RECIPE_ID"
        say "  $(json_get "$CHECK_RECIPE_FILE" "title")"
        say "  $(json_get "$CHECK_RECIPE_FILE" "summary")"
        local sid sreason
        while IFS=$'\t' read -r sid sreason; do
            [ -n "$sid" ] || continue
            say_gray "  (Not $sid: it $sreason.)"
        done <<EOF
$CHECK_SKIPPED
EOF
        say ""
    fi
    if [ "$CHECK_OK" -ne 1 ]; then
        say_red "This Mac can't run MinerU2.5-Pro with this installer yet ($CHECK_FAIL_COUNT problem(s) above). Nothing was installed."
    fi
}

# ---------------------------------------------------------------- choices & summary helpers

get_summary_title() {
    local status="$1" old_recipe="$2" old_ver="$3" new_recipe="$4"
    if [ "$status" != "install" ] || [ -z "$old_recipe" ]; then
        printf 'Ready to install'
    elif [ "$old_recipe" != "$new_recipe" ]; then
        printf 'Ready to update: the setup changes from %s to %s (its packages are installed again)' "$old_recipe" "$new_recipe"
    elif [ "$old_ver" != "$APP_VERSION" ]; then
        printf 'Ready to update from %s to %s' "$old_ver" "$APP_VERSION"
    else
        printf 'MinerU is already installed here (%s, %s). Continuing repairs it and keeps what is already right.' "$APP_VERSION" "$new_recipe"
    fi
}

test_uv_ready() {
    local uv_path="$1"
    [ -x "$uv_path" ] || return 1
    "$uv_path" --version 2>/dev/null | grep -Fq "$UV_VERSION"
}

# ---------------------------------------------------------------- macOS integration (PATH, .app bundle, uninstall)

_sq_escape() {
    printf '%s' "$1" | sed "s/'/'\\\\''/g"
}

# Adds or removes `<root>/bin` at the end of PATH in shell rc files using a `# mineru-local` tag.
# Args: bin_dir (add|remove) [rc_files...]
set_user_path() {
    local bin_dir="$1" mode="$2"
    shift 2
    local rc_files=()
    if [ "$#" -gt 0 ]; then
        rc_files=("$@")
    else
        rc_files=("$HOME/.zprofile" "$HOME/.zshrc")
        if [ "${SHELL:-}" = "/bin/bash" ] || [ -f "$HOME/.bash_profile" ]; then
            rc_files+=("$HOME/.bash_profile")
        fi
    fi

    local sq entry rc tmp
    sq=$(_sq_escape "$bin_dir")
    entry="case \":\$PATH:\" in *:'$sq':*) ;; *) export PATH=\"\$PATH\":'$sq' ;; esac # mineru-local"

    for rc in "${rc_files[@]}"; do
        if [ "$mode" = "remove" ]; then
            [ -f "$rc" ] || continue
            if ! grep -Fq "# mineru-local" "$rc" 2>/dev/null || ! grep -Fq "'$sq'" "$rc" 2>/dev/null; then
                continue
            fi
        fi
        tmp="${rc}.mineru-local.$$"
        if [ -f "$rc" ]; then
            # Keep every line that is NOT our marker entry for this bin_dir
            awk -v marker="# mineru-local" -v target="'$sq'" '
                !(index($0, marker) > 0 && index($0, target) > 0) { print }
            ' "$rc" > "$tmp"
        else
            : > "$tmp"
        fi
        if [ "$mode" = "add" ]; then
            printf '%s\n' "$entry" >> "$tmp"
        fi
        mv -f "$tmp" "$rc"
    done
}

default_app_bundle() {
    printf '%s/Applications/MinerU Local.app' "$HOME"
}

create_app_bundle() {
    local root="$1" bundle="${2:-$(default_app_bundle)}" sq icon_src icon_key=''
    sq=$(_sq_escape "$root")
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    icon_src="$root/app/mineru_local/assets/mineru-local.icns"
    if [ -f "$icon_src" ]; then
        cp "$icon_src" "$bundle/Contents/Resources/AppIcon.icns"
        icon_key="    <key>CFBundleIconFile</key>
    <string>AppIcon</string>"
    fi
    cat > "$bundle/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleDisplayName</key>
    <string>MinerU Local</string>
    <key>CFBundleExecutable</key>
    <string>MinerU Local</string>
${icon_key}
    <key>CFBundleIdentifier</key>
    <string>com.mineru-local.app</string>
    <key>CFBundleName</key>
    <string>MinerU Local</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF
    cat > "$bundle/Contents/MacOS/MinerU Local" <<EOF
#!/bin/sh
# mineru-local-root: $root
ROOT='$sq'
export MINERU_HOME="\$ROOT/data/mineru"
export HF_HOME="\$ROOT/data/hf"
export MODELSCOPE_CACHE="\$ROOT/data/modelscope"
export PYTHONUTF8=1
export PYTHONIOENCODING=utf-8
exec "\$ROOT/venv/bin/python" -P "\$ROOT/app/mineru_local/ui.pyw"
EOF
    chmod 0755 "$bundle/Contents/MacOS/MinerU Local"
    touch "$bundle"
    local lsreg="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    if [ -x "$lsreg" ]; then
        "$lsreg" -f "$bundle" >/dev/null 2>&1 || true
    fi
}

# Removes the Applications launcher only when it points to this install.
remove_own_app_bundle() {
    local root="$1" bundle="${2:-$(default_app_bundle)}" launcher
    launcher="$bundle/Contents/MacOS/MinerU Local"
    [ -f "$launcher" ] || return 0
    if grep -Fq "# mineru-local-root: $root" "$launcher" 2>/dev/null; then
        rm -rf "$bundle"
    fi
}

# Lists running processes using this install folder (excluding this script and its parent).
find_running_from() {
    local root="$1"
    # Pass root via environment so it never appears in awk's own argv when ps scans processes.
    /bin/ps -axo pid=,args= 2>/dev/null | ML_ROOT="$root" awk -v self="$$" -v parent="$PPID" '
        BEGIN {
            r = ENVIRON["ML_ROOT"]
            p1 = r "/venv/"
            p2 = r "/python/"
            p3 = r "/app/mineru_local/ui.pyw"
        }
        {
            pid = $1
            if (pid == self || pid == parent) next
            if (index($0, p1) > 0 || index($0, p2) > 0 || index($0, p3) > 0) print $0
        }
    '
}

# Removes installer-managed entries inside $root without following symlinks outside $root.
# Preserves any user files stored in $root.
remove_install_files() {
    local root="$1" name p
    for name in venv python app data cache logs bin; do
        p="$root/$name"
        if [ -L "$p" ] || [ -e "$p" ]; then
            rm -rf "$p"
        fi
    done
    rm -f "$root/state.json"
}

# ---------------------------------------------------------------- download & logging helpers

sha256_file() {
    /usr/bin/shasum -a 256 "$1" | awk '{ print tolower($1) }'
}

save_download() {
    local url="$1" out="$2" expected="${3:-}" actual
    /usr/bin/curl -fsSL "$url" -o "$out"
    if [ -n "$expected" ]; then
        actual=$(sha256_file "$out")
        expected=$(printf '%s' "$expected" | tr '[:upper:]' '[:lower:]')
        if [ "$actual" != "$expected" ]; then
            rm -f "$out"
            say_red "The download of $url doesn't match its published checksum."
            say "Try again later; if it repeats, report it at https://github.com/$REPO/issues"
            return 1
        fi
    fi
}

invoke_logged() {
    local log="$1"
    shift
    printf '\n> %s\n' "$*" >> "$log"
    if ! "$@" >> "$log" 2>&1; then
        local code=$?
        say_red "$(basename "$1") failed (exit code $code). Last lines of $log:"
        tail -n 15 "$log" | sed 's/^/    /'
        return "$code"
    fi
}

# Resolves app source folder (local checkout, --source path/zip, or GitHub release zip).
get_app_files() {
    local src="$1" temp="$2" script_dir=''
    if [ -z "$src" ] && [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
        script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
        if [ -d "$script_dir/recipes" ]; then
            src="$script_dir"
        fi
    fi
    if [ -z "$src" ]; then
        if [ -z "$APP_SHA256" ]; then
            say_red "This copy of install.sh is not from a release. Run it from a checkout, or pass --source <folder>."
            return 1
        fi
        src="$temp/mineru-local-app.zip"
        save_download "https://github.com/$REPO/releases/download/v$APP_VERSION/mineru-local-app.zip" "$src" "$APP_SHA256"
    fi
    if [ -d "$src" ]; then
        (cd "$src" && pwd -P)
        return 0
    fi
    local out="$temp/app"
    mkdir -p "$out"
    /usr/bin/unzip -q "$src" -d "$out"
    printf '%s' "$out"
}

# ---------------------------------------------------------------- uninstall & upgrade

do_uninstall() {
    local root="$1" yes="$2" status running size_kb size_gb ans kept
    status=$(get_folder_status "$root")
    if [ "$status" != "install" ] && [ "$status" != "partial" ]; then
        say_red "No mineru-local install found in $root."
        return 2
    fi
    running=$(find_running_from "$root")
    if [ -n "$running" ]; then
        say_red "MinerU is still running from this folder:"
        printf '  %s\n' "$running"
        say "Close the MinerU Local window and any running jobs, then try again."
        return 1
    fi
    size_kb=$(/usr/bin/du -sk "$root" 2>/dev/null | awk '{ print $1 }')
    size_gb=$(awk -v k="${size_kb:-0}" 'BEGIN { printf "%.1f", k / 1048576 }')
    say "This removes $root ($size_gb GB, models included), its PATH entry and its Applications launcher."
    if [ "$yes" != "1" ]; then
        if [ -r /dev/tty ]; then
            printf 'Type Y to uninstall: '
            IFS= read -r ans </dev/tty || ans=""
        else
            say "No terminal to ask (non-interactive). Run again with --yes to uninstall without asking."
            return 3
        fi
        case "$ans" in
            [Yy]*) ;;
            *) say "Nothing was removed."; return 3 ;;
        esac
    fi
    cd /tmp
    set_user_path "$root/bin" remove
    remove_own_app_bundle "$root"
    remove_install_files "$root"
    if [ -d "$root" ]; then
        kept=$(ls -A "$root" 2>/dev/null || true)
        if [ -z "$kept" ]; then
            rmdir "$root" 2>/dev/null || true
        else
            say "Other files in $root were kept: $(printf '%s' "$kept" | tr '\n' ' ')"
        fi
    fi
    say_green "mineru-local was removed."
    return 0
}

extract_installer_version() {
    sed -n "s/^APP_VERSION='\([^']*\)'.*/\1/p" "$1" 2>/dev/null | head -n 1
}

# Returns: up_to_date | check_available | run
get_update_action() {
    local installed_ver="$1" latest_ver="$2" status="$3" force="$4" check_only="$5"
    if [ "$status" = "install" ] && [ -n "$latest_ver" ] && [ "$installed_ver" = "$latest_ver" ] && [ "$force" != "1" ]; then
        printf 'up_to_date'
    elif [ "$check_only" = "1" ]; then
        printf 'check_available'
    else
        printf 'run'
    fi
}

do_upgrade() {
    local root="$1" yes="$2" no_path="$3" no_shortcut="$4" force="$5" check_only="$6" status latest installed_ver latest_ver action argv
    status=$(get_folder_status "$root")
    if [ "$status" != "install" ] && [ "$status" != "partial" ]; then
        say_red "No mineru-local install found in $root."
        return 2
    fi
    installed_ver=$(json_get "$root/state.json" "app_version")
    latest="/tmp/mineru-local-latest-install.$$.sh"
    say ""
    say "Checking the latest release..."
    if ! /usr/bin/curl -fsSL "https://github.com/$REPO/releases/latest/download/install.sh" -o "$latest" 2>/dev/null; then
        rm -f "$latest"
        say_red "Couldn't download the latest installer."
        say "Check the internet connection and try again. Nothing was changed."
        return 1
    fi
    latest_ver=$(extract_installer_version "$latest")
    action=$(get_update_action "$installed_ver" "$latest_ver" "$status" "$force" "$check_only")
    if [ "$action" = "up_to_date" ]; then
        rm -f "$latest"
        say_green "mineru-local is already up to date ($installed_ver)."
        if [ "$check_only" != "1" ]; then
            say "Run 'mineru-local update --force' to repair or reinstall."
        fi
        return 0
    fi
    if [ "$action" = "check_available" ]; then
        rm -f "$latest"
        if [ "$status" = "partial" ]; then
            say_warn "Install in $root is unfinished ($installed_ver). Latest release is ${latest_ver:-unknown}."
            say "Run 'mineru-local update' to finish and update it."
        else
            say_cyan "Update available: $installed_ver -> $latest_ver"
            say "Run 'mineru-local update' to install it (your models and settings are kept)."
        fi
        return 0
    fi
    if [ "$installed_ver" = "$latest_ver" ]; then
        say_cyan "Reinstalling mineru-local $latest_ver..."
    else
        say_cyan "Updating mineru-local from $installed_ver to ${latest_ver:-latest}..."
    fi
    argv=(--dir "$root")
    [ "$yes" = "1" ] && argv+=(--yes)
    [ "$no_path" = "1" ] && argv+=(--no-path)
    [ "$no_shortcut" = "1" ] && argv+=(--no-shortcut)
    local rc=0
    /bin/bash "$latest" "${argv[@]}" || rc=$?
    rm -f "$latest"
    return "$rc"
}

# ---------------------------------------------------------------- usage & main

usage() {
    cat <<EOF
Usage: install.sh [options]

Options:
  --dir <folder>        Install here (default: \$MINERU_LOCAL_DIR or ~/Library/Application Support/mineru-local)
  --check-only          Only check this Mac and show which setup it would get. Downloads nothing.
  --recipe <setup>      Use this setup instead of the automatic choice (e.g. macos-mlx, macos-metal).
  --yes, -y             Don't ask for confirmation.
  --no-path             Don't add the folder's bin to your PATH.
  --no-shortcut         Don't add "MinerU Local" to ~/Applications.
  --source <path|zip>   Install from a local copy of the repository instead of the GitHub release.
  --update, --upgrade   Update an existing install to the latest release (keeps models and settings).
  --check               With --update: only check whether a newer release is available.
  --force               With --update: reinstall even if already on the latest release.
  --uninstall           Remove an existing install, its PATH entry and its Applications launcher.
  --help, -h            Show this message.
EOF
}

main() {
    local opt_dir='' opt_check_only=0 opt_recipe='' opt_yes=0 opt_no_path=0 opt_no_shortcut=0
    local opt_source='' opt_upgrade=0 opt_force=0 opt_check=0 opt_uninstall=0

    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dir)         [ "$#" -ge 2 ] || { say_red "--dir requires a folder path"; return 2; }; opt_dir="$2"; shift 2 ;;
            --dir=*)       opt_dir="${1#--dir=}"; shift ;;
            --check-only)  opt_check_only=1; shift ;;
            --recipe)      [ "$#" -ge 2 ] || { say_red "--recipe requires a setup id"; return 2; }; opt_recipe="$2"; shift 2 ;;
            --recipe=*)    opt_recipe="${1#--recipe=}"; shift ;;
            --yes|-y)      opt_yes=1; shift ;;
            --no-path)     opt_no_path=1; shift ;;
            --no-shortcut) opt_no_shortcut=1; shift ;;
            --source)      [ "$#" -ge 2 ] || { say_red "--source requires a folder or zip"; return 2; }; opt_source="$2"; shift 2 ;;
            --source=*)    opt_source="${1#--source=}"; shift ;;
            --update|--upgrade) opt_upgrade=1; shift ;;
            --check)       opt_check=1; shift ;;
            --force)       opt_force=1; shift ;;
            --uninstall)   opt_uninstall=1; shift ;;
            --help|-h)     usage; return 0 ;;
            *)             say_red "Unknown option: $1"; usage; return 2 ;;
        esac
    done

    local raw_dir="${opt_dir:-${MINERU_LOCAL_DIR:-$HOME/Library/Application Support/mineru-local}}"
    local root
    root=$(normalize_install_dir "$raw_dir")

    say ""
    say_cyan "MinerU Local installer $APP_VERSION"
    say "Sets up MinerU 4.3.0 with the MinerU2.5-Pro document model on your Apple Silicon GPU."

    if [ "$opt_uninstall" = "1" ]; then
        do_uninstall "$root" "$opt_yes"
        return $?
    fi

    # Carry forward saved choices on rerun or upgrade unless explicitly overridden
    local init_status
    init_status=$(get_folder_status "$root")
    if [ "$init_status" = "install" ] || [ "$init_status" = "partial" ]; then
        local sf="$root/state.json"
        if [ -z "$opt_recipe" ]; then
            opt_recipe=$(json_get "$sf" "forced_recipe")
        fi
        if [ "$opt_no_path" = "0" ] && [ "$(json_get "$sf" "no_path")" = "true" ]; then
            opt_no_path=1
        fi
        if [ "$opt_no_shortcut" = "0" ] && [ "$(json_get "$sf" "no_shortcut")" = "true" ]; then
            opt_no_shortcut=1
        fi
    fi

    if [ "$opt_upgrade" = "1" ]; then
        do_upgrade "$root" "$opt_yes" "$opt_no_path" "$opt_no_shortcut" "$opt_force" "$opt_check"
        return $?
    fi

    _MINERU_TEMP=$(mktemp -d "${TMPDIR:-/tmp}/mineru-local.XXXXXXXX")
    trap 'rm -rf "${_MINERU_TEMP:-}"' EXIT

    local app
    app=$(get_app_files "$opt_source" "$_MINERU_TEMP") || return 1

    say ""
    say "Looking at this Mac..."
    collect_hardware_facts

    local status disk_free mount_label
    while true; do
        status=$(get_folder_status "$root")
        disk_free=$(get_disk_free_gb "$root")
        mount_label=$(get_mount_point "$root")
        check_machine "$app/recipes" "$root" "${disk_free:-0}" "${mount_label:-/}" "$status" "$opt_recipe" "test_hosts"
        print_check_report
        if [ "$CHECK_OK" -ne 1 ]; then
            return 2
        fi
        if [ "$opt_check_only" = "1" ]; then
            say_green "This Mac can run this setup. (--check-only: nothing was installed.)"
            return 0
        fi

        local old_recipe='' old_ver='' title repair=0
        if [ "$status" = "install" ] || [ "$status" = "partial" ]; then
            old_recipe=$(json_get "$root/state.json" "recipe")
            old_ver=$(json_get "$root/state.json" "app_version")
        fi
        title=$(get_summary_title "$status" "$old_recipe" "$old_ver" "$CHECK_RECIPE_ID")
        case "$title" in "MinerU is already installed"*) repair=1 ;; esac

        say "$title"
        say "  Folder     $root"
        if [ "$repair" -eq 0 ]; then
            say "  Downloads  about $(json_get "$CHECK_RECIPE_FILE" "download_gb") GB ($(json_get "$CHECK_RECIPE_FILE" "download_note"))"
            say "  Disk use   about $(json_get "$CHECK_RECIPE_FILE" "installed_gb") GB after install"
        fi
        local also=''
        if [ "$opt_no_path" = "0" ]; then also="adds $root/bin to your PATH"; fi
        if [ "$opt_no_shortcut" = "0" ]; then also="${also}${also:+, }adds \"MinerU Local\" to ~/Applications"; fi
        if [ -n "$also" ]; then say "  Also       $also"; fi
        if [ "$repair" -eq 0 ]; then say "  Time       10-30 minutes, mostly downloads"; fi
        say ""

        if [ "$opt_yes" = "1" ]; then
            break
        fi
        local answer=''
        if [ -r /dev/tty ]; then
            printf 'Press Enter to install here, type another folder, or N to cancel: '
            IFS= read -r answer </dev/tty || { say "Cancelled. Nothing was installed."; return 3; }
        else
            say "No terminal to ask (non-interactive). Run again with --yes to install without asking."
            return 3
        fi
        answer=$(printf '%s' "$answer" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//')
        if [ -z "$answer" ]; then
            break
        fi
        case "$answer" in
            [Nn]) say "Cancelled. Nothing was installed."; return 3 ;;
        esac
        root=$(normalize_install_dir "$answer")
    done

    local running
    running=$(find_running_from "$root")
    if [ -n "$running" ]; then
        say_red "MinerU is running from $root. Close it and any running jobs, then run the installer again."
        return 1
    fi

    # Write state.json first so a rerun can resume after any later failure
    mkdir -p "$root"
    local prev_done=()
    if [ -f "$root/state.json" ]; then
        local prev_complete prev_recipe prev_ver dstep
        prev_complete=$(json_get "$root/state.json" "complete")
        prev_recipe=$(json_get "$root/state.json" "recipe")
        prev_ver=$(json_get "$root/state.json" "app_version")
        if [ "$prev_complete" != "true" ] && [ "$prev_complete" != "1" ] && [ "$prev_recipe" = "$CHECK_RECIPE_ID" ] && [ "$prev_ver" = "$APP_VERSION" ]; then
            while IFS= read -r dstep; do [ -n "$dstep" ] && prev_done+=("$dstep"); done <<EOF
$(json_array "$root/state.json" "done")
EOF
        fi
    fi

    local recipe_ver recipe_py
    recipe_ver=$(json_get "$CHECK_RECIPE_FILE" "version")
    recipe_py=$(json_get "$CHECK_RECIPE_FILE" "python")

    write_state "$root" "$APP_VERSION" "$CHECK_RECIPE_ID" "$recipe_ver" "$FACT_CHIP" \
        "${CHECK_MODEL_SOURCE:-huggingface}" "$opt_recipe" "$opt_no_path" "$opt_no_shortcut" 0 \
        "${prev_done[@]+"${prev_done[@]}"}"

    mkdir -p "$root/bin" "$root/logs" "$root/cache" "$root/data"

    local app_dir="$root/app"
    if [ "$app" != "$app_dir" ]; then
        rm -rf "$app_dir"
        mkdir -p "$app_dir/tests"
        cp "$app/install.sh" "$app_dir/install.sh"
        chmod 0755 "$app_dir/install.sh"
        if [ -f "$app/install.ps1" ]; then cp "$app/install.ps1" "$app_dir/install.ps1"; fi
        cp -R "$app/recipes" "$app_dir/recipes"
        cp -R "$app/mineru_local" "$app_dir/mineru_local"
        cp "$app/LICENSE" "$app_dir/LICENSE"
        cp "$app/tests/smoke.pdf" "$app_dir/tests/smoke.pdf"
    fi

    local log="$root/logs/install-$(date '+%Y%m%d-%H%M%S').log"
    : > "$log"

    say ""
    say "Preparing"
    local uv="$root/bin/uv"
    export UV_CACHE_DIR="$root/cache"
    export UV_PYTHON_INSTALL_DIR="$root/python"
    export UV_PYTHON_PREFERENCE="only-managed"
    export UV_NO_CONFIG="1"

    if ! test_uv_ready "$uv"; then
        say_step "[1/3] Getting uv $UV_VERSION (the tool that downloads Python and the packages)"
        local uv_tgz="$_MINERU_TEMP/uv.tar.gz" uv_dir="$_MINERU_TEMP/uv" uv_found
        save_download "https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz" "$uv_tgz" "$UV_SHA256" || return 1
        mkdir -p "$uv_dir"
        /usr/bin/tar -xzf "$uv_tgz" -C "$uv_dir"
        uv_found=$(find "$uv_dir" -type f -name uv | head -n 1)
        if [ -z "$uv_found" ]; then
            say_red "Could not find uv binary inside downloaded archive."
            return 1
        fi
        cp "$uv_found" "$uv"
        chmod 0755 "$uv"
    else
        say_step "[1/3] uv $UV_VERSION is already here"
    fi

    say_step "[2/3] Getting Python $recipe_py (a private copy inside the folder; your system is not changed)"
    invoke_logged "$log" "$uv" python install "$recipe_py" --no-bin || return 1

    local venv_py="$root/venv/bin/python" cfg="$root/venv/pyvenv.cfg"
    if [ -f "$cfg" ] && ! grep -Fq "version_info = $recipe_py" "$cfg"; then
        rm -rf "$root/venv"
    fi
    if [ ! -x "$venv_py" ]; then
        say_step "[3/3] Creating the environment that holds MinerU"
        invoke_logged "$log" "$uv" venv "$root/venv" --python "$recipe_py" || return 1
    else
        say_step "[3/3] The environment is already here"
    fi

    # Hand over to the shared Python core: packages, checks, config, models, test, shims.
    export PYTHONPATH="$app_dir"
    local core_rc=0
    "$venv_py" -P -m mineru_local install --log "$log" || core_rc=$?
    if [ "$core_rc" -ne 0 ]; then
        say ""
        say_warn "Run the same install command again to continue from the step that failed."
        return 1
    fi

    # macOS integration, cleanup, mark complete
    if [ "$opt_no_path" = "0" ]; then set_user_path "$root/bin" add; fi
    if [ "$opt_no_shortcut" = "0" ]; then create_app_bundle "$root"; fi
    rm -rf "$root/cache"
    mark_state_complete "$root"

    say ""
    say_green "MinerU is installed and passed its test."
    say ""
    say "What now"
    if [ "$opt_no_shortcut" = "0" ]; then
        say '  Open "MinerU Local" from Applications or Spotlight for the window, or'
    fi
    if [ "$opt_no_path" = "0" ]; then
        say "  open a NEW terminal and run, for example:"
        say '    mineru-kit parse ~/Books/book.pdf -o ~/Books/out/book.md'
        say '    mineru-local doctor     (checks the install)'
    else
        say "  run \"$root/bin/mineru-kit\" parse <file> -o <output.md>"
    fi
    say "  Log of this install: $log"
    return 0
}

if [ "${MINERU_LOCAL_TESTING:-}" != "1" ]; then
    main "$@"
fi
