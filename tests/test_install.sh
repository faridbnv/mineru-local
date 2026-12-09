#!/bin/bash
# Tests for the checks, recipe choice and integration helpers in install.sh.
# Plain stock macOS /bin/bash 3.2, no external test framework needed.
# Run: /bin/bash tests/test_install.sh

set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd -P)
RECIPES="$REPO_ROOT/recipes"

export MINERU_LOCAL_TESTING=1
# shellcheck source=../install.sh
source "$REPO_ROOT/install.sh"
unset MINERU_LOCAL_TESTING

FAILED=0

run_case() {
    local name="$1"
    shift
    if "$@"; then
        printf 'PASS %s\n' "$name"
    else
        printf 'FAIL %s\n' "$name" >&2
        FAILED=$((FAILED + 1))
    fi
}

reset_facts() {
    FACT_OS="Darwin"
    FACT_ARCH="arm64"
    FACT_ARM64="1"
    FACT_ROSETTA="0"
    FACT_MACOS_VERSION="15.2"
    FACT_MACOS_MAJOR=15
    FACT_CHIP="Apple M4"
    FACT_RAM_GIB="24.0"
    FACT_ON_BATTERY="0"
}

fail_text() {
    printf '%s' "$CHECK_RESULTS" | awk -F '\t' '$1 == "FAIL" { print $2 " " $3 }'
}

warn_text() {
    printf '%s' "$CHECK_RESULTS" | awk -F '\t' '$1 == "WARN" { print $2 " " $3 }'
}

TEST_DIR="/Users/you/Library/Application Support/mineru-local"

# ---------------------------------------------------------------- recipe & hardware checks

t_m4_24gb() {
    reset_facts
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 1 ] && [ "$CHECK_RECIPE_ID" = "macos-mlx" ]
}
run_case "M4 24 GB -> macos-mlx" t_m4_24gb

t_m1_16gb() {
    reset_facts
    FACT_CHIP="Apple M1"
    FACT_RAM_GIB="16.0"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 1 ] && [ "$CHECK_RECIPE_ID" = "macos-mlx" ]
}
run_case "M1 16 GB -> macos-mlx" t_m1_16gb

t_m1_8gb() {
    reset_facts
    FACT_CHIP="Apple M1"
    FACT_RAM_GIB="8.0"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 1 ] && [ "$CHECK_RECIPE_ID" = "macos-metal" ] && printf '%s' "$CHECK_SKIPPED" | grep -q "16 GB"
}
run_case "M1 8 GB -> macos-metal, says why macos-mlx was skipped" t_m1_8gb

t_intel_refused() {
    reset_facts
    FACT_ARCH="x86_64"
    FACT_ARM64="0"
    FACT_ROSETTA="0"
    FACT_CHIP="Intel(R) Core(TM) i9"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "Intel Mac"
}
run_case "Intel Mac (x86_64) is refused" t_intel_refused

t_rosetta_refused() {
    reset_facts
    FACT_ARCH="x86_64"
    FACT_ARM64="1"
    FACT_ROSETTA="1"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "Rosetta 2" && fail_text | grep -q "arch -arm64"
}
run_case "Rosetta 2 terminal on Apple Silicon is refused with arch -arm64 fix" t_rosetta_refused

t_old_macos_refused() {
    reset_facts
    FACT_MACOS_VERSION="13.6"
    FACT_MACOS_MAJOR=13
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "macOS 14"
}
run_case "macOS 13 (older than Sonoma) is refused with upgrade fix" t_old_macos_refused

t_low_ram_refused() {
    reset_facts
    FACT_RAM_GIB="6.0"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "unified memory"
}
run_case "6 GB unified memory is refused" t_low_ram_refused

t_low_disk_refused() {
    reset_facts
    check_machine "$RECIPES" "$TEST_DIR" 4 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "Disk:"
}
run_case "Not enough disk space is refused" t_low_disk_refused

t_non_ascii_refused() {
    reset_facts
    check_machine "$RECIPES" "/Users/José/mineru-local" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "ASCII"
}
run_case "Non-ASCII install path is refused" t_non_ascii_refused

t_unsafe_dir_refused() {
    reset_facts
    check_machine "$RECIPES" "/" 200 "/" "empty" "" ""
    local r1="$CHECK_OK"
    check_machine "$RECIPES" "$HOME" 200 "/" "empty" "" ""
    local r2="$CHECK_OK"
    [ "$r1" -eq 0 ] && [ "$r2" -eq 0 ]
}
run_case "Root / and HOME are refused as install folders" t_unsafe_dir_refused

t_foreign_folder_refused() {
    reset_facts
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "foreign" "" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "not empty"
}
run_case "Foreign non-empty folder is refused" t_foreign_folder_refused

t_partial_folder_continues() {
    reset_facts
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "partial" "" ""
    [ "$CHECK_OK" -eq 1 ] && printf '%s' "$CHECK_RESULTS" | grep -q "unfinished install"
}
run_case "Unfinished install folder is continued and says so" t_partial_folder_continues

t_forced_metal_on_24gb() {
    reset_facts
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "macos-metal" ""
    [ "$CHECK_OK" -eq 1 ] && [ "$CHECK_RECIPE_ID" = "macos-metal" ]
}
run_case "--recipe macos-metal on a 24 GB Mac is honoured" t_forced_metal_on_24gb

t_forced_mlx_on_8gb_refused() {
    reset_facts
    FACT_RAM_GIB="8.0"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "macos-mlx" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "macos-mlx"
}
run_case "--recipe macos-mlx on an 8 GB Mac is refused" t_forced_mlx_on_8gb_refused

t_unknown_recipe_refused() {
    reset_facts
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "nope" ""
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "nope"
}
run_case "--recipe with unknown name is refused" t_unknown_recipe_refused

t_battery_warns_only() {
    reset_facts
    FACT_ON_BATTERY="1"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" ""
    [ "$CHECK_OK" -eq 1 ] && warn_text | grep -q "battery"
}
run_case "On battery gives a warning, not a failure" t_battery_warns_only

t_list_recipes_macos_only() {
    local ids
    ids=$(list_recipes "$RECIPES" | while IFS= read -r f; do json_get "$f" "id"; done | tr '\n' ',')
    [ "$ids" = "macos-mlx,macos-metal," ]
}
run_case "list_recipes returns only macOS recipes in order" t_list_recipes_macos_only

# ---------------------------------------------------------------- network & ModelScope fallback

BLOCKED_HOSTS=""
fake_probe() {
    local h
    for h in "$@"; do
        case " $BLOCKED_HOSTS " in
            *" $h "*) printf '%s\n' "$h" ;;
        esac
    done
}

t_net_hf_ok() {
    reset_facts
    BLOCKED_HOSTS=""
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" "fake_probe"
    [ "$CHECK_OK" -eq 1 ] && [ "$CHECK_MODEL_SOURCE" = "huggingface" ]
}
run_case "Models come from Hugging Face when reachable" t_net_hf_ok

t_net_hf_blocked_uses_modelscope() {
    reset_facts
    BLOCKED_HOSTS="huggingface.co"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" "fake_probe"
    [ "$CHECK_OK" -eq 1 ] && [ "$CHECK_MODEL_SOURCE" = "modelscope" ] && warn_text | grep -q "ModelScope"
}
run_case "Hugging Face blocked: models come from ModelScope with warning" t_net_hf_blocked_uses_modelscope

t_net_both_model_hosts_blocked() {
    reset_facts
    BLOCKED_HOSTS="huggingface.co modelscope.cn"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" "fake_probe"
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "huggingface.co" && fail_text | grep -q "modelscope.cn"
}
run_case "Both model sites blocked is refused, naming both" t_net_both_model_hosts_blocked

t_net_pypi_blocked() {
    reset_facts
    BLOCKED_HOSTS="pypi.org"
    check_machine "$RECIPES" "$TEST_DIR" 200 "/" "empty" "" "fake_probe"
    [ "$CHECK_OK" -eq 0 ] && fail_text | grep -q "pypi.org"
}
run_case "Unreachable package host is refused" t_net_pypi_blocked

# ---------------------------------------------------------------- state, PATH, app bundle, uninstall

TMP_ROOT=$(mktemp -d "${TMPDIR:-/tmp}/ml-sh-test.XXXXXXXX")
trap 'rm -rf "$TMP_ROOT"' EXIT

t_folder_status_and_state() {
    local d="$TMP_ROOT/status test"
    mkdir -p "$d"
    [ "$(get_folder_status "$d")" = "empty" ] || return 1
    write_state "$d" "0.3.0" "macos-mlx" "2026.12.0" "Apple M4" "huggingface" "" 0 0 0 "packages"
    [ "$(get_folder_status "$d")" = "partial" ] || return 1
    [ "$(json_get "$d/state.json" "done.0")" = "packages" ] || return 1
    mark_state_complete "$d"
    [ "$(get_folder_status "$d")" = "install" ] || return 1
    # Foreign state.json without tool=mineru-local
    local f="$TMP_ROOT/foreign"
    mkdir -p "$f"
    printf '{"other":"tool","complete":true}\n' > "$f/state.json"
    [ "$(get_folder_status "$f")" = "foreign" ]
}
run_case "State write/read, partial/install/foreign folder status with spaces" t_folder_status_and_state

t_summary_title() {
    local a b c d
    a=$(get_summary_title "empty" "" "" "macos-mlx")
    b=$(get_summary_title "install" "macos-mlx" "$APP_VERSION" "macos-mlx")
    c=$(get_summary_title "install" "macos-mlx" "$APP_VERSION" "macos-metal")
    d=$(get_summary_title "install" "macos-mlx" "0.2.0" "macos-mlx")
    [ "$a" = "Ready to install" ] &&
        printf '%s' "$b" | grep -q "already installed" &&
        printf '%s' "$c" | grep -q "macos-mlx to macos-metal" &&
        printf '%s' "$d" | grep -q "0.2.0"
}
run_case "Summary title distinguishes fresh, repair, recipe change, and upgrade" t_summary_title

t_set_user_path() {
    local rc="$TMP_ROOT/test_zshrc"
    printf 'export FOO="bar"\n' > "$rc"
    local bin1="$TMP_ROOT/My App/mineru-local/bin"
    local bin2="$TMP_ROOT/Other/bin"
    set_user_path "$bin1" add "$rc"
    set_user_path "$bin1" add "$rc"  # idempotent
    set_user_path "$bin2" add "$rc"
    [ "$(grep -c '# mineru-local' "$rc")" -eq 2 ] || return 1
    # Evaluate inside a clean subshell to verify PATH appends at the end and handles spaces
    local new_path
    new_path=$(PATH="/usr/bin:/bin" /bin/sh -c ". '$rc'; printf '%s' \"\$PATH\"")
    [ "$new_path" = "/usr/bin:/bin:$bin1:$bin2" ] || return 1
    # Remove only bin1; keep FOO and bin2
    set_user_path "$bin1" remove "$rc"
    grep -Fq 'export FOO="bar"' "$rc" && ! grep -Fq "$bin1" "$rc" && grep -Fq "$bin2" "$rc"
}
run_case "set_user_path appends idempotently with spaces and removes only own entry" t_set_user_path

t_app_bundle_ownership() {
    local r1="$TMP_ROOT/install one" r2="$TMP_ROOT/install two"
    local bundle="$TMP_ROOT/MinerU Local.app"
    mkdir -p "$r1/app/mineru_local/assets" "$r2"
    cp "$REPO_ROOT/mineru_local/assets/mineru-local.icns" "$r1/app/mineru_local/assets/mineru-local.icns"
    create_app_bundle "$r1" "$bundle"
    [ -x "$bundle/Contents/MacOS/MinerU Local" ] || return 1
    [ -f "$bundle/Contents/Info.plist" ] || return 1
    [ -f "$bundle/Contents/Resources/AppIcon.icns" ] || return 1
    grep -Fq "<key>CFBundleIconFile</key>" "$bundle/Contents/Info.plist" || return 1
    # Uninstall of r2 must NOT delete r1's app bundle
    remove_own_app_bundle "$r2" "$bundle"
    [ -d "$bundle" ] || return 1
    # Uninstall of r1 MUST delete its own app bundle
    remove_own_app_bundle "$r1" "$bundle"
    [ ! -e "$bundle" ]
}
run_case "Applications launcher embeds icon and is removed only when it belongs to this install" t_app_bundle_ownership

t_remove_install_files_keeps_user_and_symlink_targets() {
    local inst="$TMP_ROOT/uninstall test" outside="$TMP_ROOT/outside models"
    mkdir -p "$inst/venv" "$inst/app" "$inst/bin" "$inst/data" "$inst/Books" "$outside"
    printf 'keep me\n' > "$inst/Books/book.pdf"
    printf 'external\n' > "$outside/weights.bin"
    ln -s "$outside" "$inst/data/models"
    write_state "$inst" "0.3.0" "macos-mlx" "2026.12.0" "Apple M4" "huggingface" "" 0 0 1
    remove_install_files "$inst"
    [ ! -e "$inst/venv" ] && [ ! -e "$inst/app" ] && [ ! -e "$inst/bin" ] && [ ! -e "$inst/data" ] &&
        [ ! -e "$inst/state.json" ] && [ -f "$inst/Books/book.pdf" ] && [ -f "$outside/weights.bin" ]
}
run_case "Uninstall removes managed folders, preserves user files, does not follow symlinks" t_remove_install_files_keeps_user_and_symlink_targets

t_normalize_dir() {
    local p1 p2
    p1=$(normalize_install_dir '  "~/mineru-local/"  ')
    p2=$(normalize_install_dir "/")
    [ "$p1" = "$HOME/mineru-local" ] && [ "$p2" = "/" ]
}
run_case "normalize_install_dir expands ~, trims quotes/slashes, keeps /" t_normalize_dir

t_broken_uv_rejected() {
    local fake="$TMP_ROOT/bad-uv"
    printf 'half a file\n' > "$fake"
    chmod +x "$fake"
    ! test_uv_ready "$fake" && ! test_uv_ready "$TMP_ROOT/missing-uv"
}
run_case "A broken or missing uv binary is detected" t_broken_uv_rejected

t_find_running_from_no_false_positive() {
    local out
    out=$(find_running_from "$TMP_ROOT/nothing running here")
    [ -z "$out" ]
}
run_case "find_running_from does not match its own awk process" t_find_running_from_no_false_positive

t_update_version_and_plan() {
    local ver
    ver=$(extract_installer_version "$REPO_ROOT/install.sh")
    [ "$ver" = "$APP_VERSION" ] || return 1
    [ "$(get_update_action "0.3.0" "0.3.0" "install" 0 0)" = "up_to_date" ] || return 1
    [ "$(get_update_action "0.3.0" "0.3.0" "install" 0 1)" = "up_to_date" ] || return 1
    [ "$(get_update_action "0.3.0" "0.3.0" "install" 1 0)" = "run" ] || return 1
    [ "$(get_update_action "0.3.0" "0.4.0" "install" 0 1)" = "check_available" ] || return 1
    [ "$(get_update_action "0.3.0" "0.4.0" "install" 0 0)" = "run" ] || return 1
    [ "$(get_update_action "0.3.0" "0.3.0" "partial" 0 0)" = "run" ]
}
run_case "update version parsing and up_to_date / --check / --force / partial planning" t_update_version_and_plan

if [ "$FAILED" -gt 0 ]; then
    printf '%d test(s) failed\n' "$FAILED" >&2
    exit 1
fi
printf 'All install.sh tests passed\n'
