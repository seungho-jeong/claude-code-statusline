#!/usr/bin/env bash
# Verifies Step 2 (E-4) Compact Line 1 width budgeting & branch front-truncation:
#   1. Fast path (no overflow): basename & branch stay intact even when basename > 40% of COLUMNS
#   2. Overflow — both long (real-device COLUMNS=45): plain & exact ANSI
#   3. Overflow — short base + long branch (branch gets remaining width)
#   4. Overflow — long base + short branch (unused branch budget flows to base)
#   5. Overflow — non-git repo (16-cell fixed overhead)
#   6. CJK (Korean 2-cell) visible width & odd/even cell boundaries
#   7. Very narrow / extreme COLUMNS safety (COLUMNS=10, COLUMNS=5, non-git COLUMNS=10)
#   8. 4-line mode untouched (COLUMNS=80 and COLUMNS unset)
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

command -v node >/dev/null 2>&1 || { printf 'SKIP: node not installed\n'; exit 0; }
command -v git >/dev/null 2>&1 || { printf 'SKIP: git not installed\n'; exit 0; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

TMPHOME="$TMP/home"; mkdir -p "$TMPHOME"

make_git_repo() {
    local dir="$1" branch="$2"
    mkdir -p "$dir"
    git init -q "$dir"
    git -C "$dir" checkout -q -b "$branch"
    git -C "$dir" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
}

# Test repositories & directories (isolated inside $TMP)
LONG_BRANCH="dev-seungho/mobile-compact-statusline"

REPO_FAST="$TMP/fast/phase1-log-standardization"
make_git_repo "$REPO_FAST" "main"

REPO_BOTH_LONG="$TMP/both-long/phase1-log-standardization"
make_git_repo "$REPO_BOTH_LONG" "$LONG_BRANCH"

REPO_REAL_MOBILE="$TMP/real-mobile/phase1-log-standardization"
make_git_repo "$REPO_REAL_MOBILE" "dev-seungho/phase1-log-standardization"

REPO_SHORT_BASE="$TMP/short-base/my-app"
make_git_repo "$REPO_SHORT_BASE" "$LONG_BRANCH"

REPO_LONG_BASE="$TMP/long-base/very-long-workspace-directory-name-here-2026"
make_git_repo "$REPO_LONG_BASE" "main"

NOGIT_LONG="$TMP/nogit-long/very-long-non-git-workspace-folder"
mkdir -p "$NOGIT_LONG"

REPO_CJK_MIXED="$TMP/cjk-mixed/클로드-상태줄-프로젝트"
make_git_repo "$REPO_CJK_MIXED" "$LONG_BRANCH"

REPO_CJK_ODD="$TMP/cjk-odd/한글폴더이름테스트입니다"
make_git_repo "$REPO_CJK_ODD" "$LONG_BRANCH"

NOGIT_CJK_EVEN="$TMP/cjk-nogit/한글폴더이름테스트입니다"
mkdir -p "$NOGIT_CJK_EVEN"

ESC=$'\x1b'
strip_ansi() { sed $'s/\x1b\\[[0-9;]*m//g'; }
show_ansi() { sed "s/${ESC}/\\\\x1b/g"; }
plain_line() { strip_ansi < "$1" | sed -n "${2}p"; }
raw_line() { sed -n "${2}p" "$1"; }
line_count() { wc -l < "$1" | tr -d '[:space:]'; }

# run_with_cache <cache_dir> <home_dir> <json> <outfile> [ENV=VAL...]
run_with_cache() {
    local cdir="$1" hdir="$2" json="$3" out="$4"
    shift 4
    printf '%s\0' "$json" \
        | env -u COLUMNS \
              -u CCSL_BAR_WIDTH \
              -u CCSL_COMPACT_COLS \
              -u CCSL_CTX_WARN \
              -u CCSL_CTX_CRIT \
              -u CCSL_FIRE_THRESHOLD \
              -u CCSL_LIMIT_WARN_MIN \
              -u CCSL_COST_WARN \
              -u CCSL_COST_CRIT \
              -u CCSL_GIT_TIMEOUT \
              HOME="$hdir" XDG_RUNTIME_DIR="$cdir" TMPDIR="$cdir" TMP="$cdir" TEMP="$cdir" \
              "$@" \
              node "$ROOT/statusline.js" > "$out"
}

# run_fresh <json> <outfile> [ENV=VAL...]
run_fresh() {
    local json="$1" out="$2" rcache rc
    shift 2
    rcache=$(mktemp -d "$TMP/rcache.XXXXXX")
    run_with_cache "$rcache" "$TMPHOME" "$json" "$out" "$@"
    rc=$?
    rm -rf "$rcache"
    return "$rc"
}

pass=0
fails=0

ok() {
    printf 'PASS %s\n' "$1"
    pass=$((pass + 1))
}

bad() {
    local label="$1" detail="$2"
    printf 'FAIL %s\n  %s\n' "$label" "$detail"
    fails=$((fails + 1))
}

assert_eq() {
    local label="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then
        ok "$label"
    else
        printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$label" "$want" "$got"
        fails=$((fails + 1))
    fi
}

assert_eq_ansi() {
    local label="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then
        ok "$label"
    else
        local want_vis got_vis
        want_vis=$(printf '%s' "$want" | show_ansi)
        got_vis=$(printf '%s' "$got" | show_ansi)
        printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$label" "$want_vis" "$got_vis"
        fails=$((fails + 1))
    fi
}

assert_narrow_safe() {
    local label="$1" dir="$2" cols="$3" want="$4"
    local out="$TMP/out.narrow" rc lc got
    run_fresh "{\"workspace\":{\"current_dir\":\"$dir\"}}" "$out" "COLUMNS=$cols"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$label" "expected exit 0, got $rc"
        return
    fi
    lc=$(line_count "$out")
    if [ "$lc" != "2" ]; then
        bad "$label" "expected 2 lines, got $lc"
        return
    fi
    got=$(plain_line "$out" 1)
    assert_eq "$label" "$want" "$got"
}

assert_4line_untouched() {
    local label="$1" dir="$2" want_base="$3" want_branch="$4"
    shift 4
    local out="$TMP/out.4line" rc lc l1 l2
    run_fresh "{\"workspace\":{\"current_dir\":\"$dir\"}}" "$out" "$@"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$label" "expected exit 0, got $rc"
        return
    fi
    lc=$(line_count "$out")
    if [ "$lc" != "4" ]; then
        bad "$label" "expected 4 lines, got $lc"
        return
    fi
    l1=$(plain_line "$out" 1)
    l2=$(plain_line "$out" 2)
    case "$l1" in
        *"$want_base"*) ;;
        *) bad "$label" "Line 1 missing full basename '$want_base': got '$l1'"; return ;;
    esac
    case "$l2" in
        *"⎇ $want_branch"*) ok "$label" ;;
        *) bad "$label" "Line 2 missing full branch '⎇ $want_branch': got '$l2'" ;;
    esac
}

OUT="$TMP/out.l1"

# ============================================================================
# 1. Fast path (no overflow): total visible width <= COLUMNS -> no truncation
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_FAST\"}}" "$OUT" COLUMNS=45
assert_eq "fast path: COLUMNS=45 base(26) > 40% + main(4) -> untouched" \
    "phase1-log-standardization · ⎇ main" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 2. Overflow — both long (effective=45 at COLUMNS=49): plain & exact ANSI
#    + real-device reproduction (COLUMNS=48, effective=44)
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_BOTH_LONG\"}}" "$OUT" COLUMNS=49
assert_eq "overflow both long: COLUMNS=49 (effective=45) plain" \
    "phase1-log-standa… · ⎇ …le-compact-statusline" \
    "$(plain_line "$OUT" 1)"
assert_eq_ansi "overflow both long: COLUMNS=49 (effective=45) exact ANSI" \
    $'\x1b[38;5;80m\x1b[1mphase1-log-standa…\x1b[0m \x1b[38;5;242m·\x1b[0m ⎇ \x1b[38;5;179m…le-compact-statusline\x1b[0m' \
    "$(raw_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_REAL_MOBILE\"}}" "$OUT" COLUMNS=48
assert_eq "real-device mobile: COLUMNS=48 (effective=44) plain" \
    "phase1-log-stand… · ⎇ …1-log-standardization" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 3. Overflow — short base, long branch (COLUMNS=49, effective=45)
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_SHORT_BASE\"}}" "$OUT" COLUMNS=49
assert_eq "overflow short base + long branch: COLUMNS=49 (effective=45) plain" \
    "my-app · ⎇ …seungho/mobile-compact-statusline" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 4. Overflow — long base, short branch (unused budget flows to base, COLUMNS=49, effective=45)
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_LONG_BASE\"}}" "$OUT" COLUMNS=49
assert_eq "overflow long base + short branch: COLUMNS=49 (effective=45) plain" \
    "very-long-workspace-directory-name-… · ⎇ main" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 5. Overflow — non-git repo (COLUMNS=39, effective=35, 16-cell fixed overhead)
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$NOGIT_LONG\"}}" "$OUT" COLUMNS=39
assert_eq "overflow non-git: COLUMNS=39 (effective=35) plain" \
    "very-long-non-git-… · (no git repo)" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 6. CJK (Korean 2-cell) visible width & odd/even cell boundaries
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_CJK_MIXED\"}}" "$OUT" COLUMNS=34
assert_eq "cjk git: COLUMNS=34 (effective=30) mixed Hangul+ASCII base + long branch" \
    "클로드-상태… · ⎇ …t-statusline" \
    "$(plain_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_CJK_ODD\"}}" "$OUT" COLUMNS=33
assert_eq "cjk git odd boundary: COLUMNS=33 (effective=29) pure Hangul base + long branch" \
    "한글폴더이… · ⎇ …t-statusline" \
    "$(plain_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$NOGIT_CJK_EVEN\"}}" "$OUT" COLUMNS=34
assert_eq "cjk non-git even boundary: COLUMNS=34 (effective=30) pure Hangul base" \
    "한글폴더이름… · (no git repo)" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 7. Very narrow / extreme COLUMNS safety
# ============================================================================
assert_narrow_safe "narrow git: COLUMNS=14 (effective=10) -> pha… · ⎇ …" \
    "$REPO_BOTH_LONG" 14 "pha… · ⎇ …"

assert_narrow_safe "narrow git: COLUMNS=9 (effective=5, avail=0) -> … · ⎇ …" \
    "$REPO_BOTH_LONG" 9 "… · ⎇ …"

assert_narrow_safe "narrow non-git: COLUMNS=14 (effective=10, avail=-6) -> … · (no git repo)" \
    "$NOGIT_LONG" 14 "… · (no git repo)"

E_COLS4_JSON=$(printf '{"model":{"display_name":"Opus 4.7"},"effort":{"level":"high"},"workspace":{"current_dir":"%s"},"context_window":{"used_percentage":64,"total_input_tokens":128000,"context_window_size":200000},"cost":{"total_cost_usd":3.4},"rate_limits":{"five_hour":{"used_percentage":54},"seven_day":{"used_percentage":14}}}' "$REPO_BOTH_LONG")
run_fresh "$E_COLS4_JSON" "$OUT" COLUMNS=4
if [ "$(line_count "$OUT")" != "2" ]; then
    bad "extreme COLUMNS=4 (budgetCols=0) -> 2 lines, Line 1 & Line 2 safe" "expected 2 lines, got $(line_count "$OUT")"
else
    assert_eq "extreme COLUMNS=4 (budgetCols=0) Line 1 -> … · ⎇ …" \
        "… · ⎇ …" \
        "$(plain_line "$OUT" 1)"
    assert_eq "extreme COLUMNS=4 (budgetCols=0) Line 2 -> shrunk to ' '" \
        "Opus 4.7(H) 64% \$3.40 5h 54% W 14%" \
        "$(plain_line "$OUT" 2)"
fi

# ============================================================================
# 8. 4-line mode untouched (COLUMNS=80 and COLUMNS unset)
# ============================================================================
assert_4line_untouched "4-line mode untouched: COLUMNS=80" \
    "$REPO_BOTH_LONG" "phase1-log-standardization" "$LONG_BRANCH" COLUMNS=80

assert_4line_untouched "4-line mode untouched: COLUMNS unset" \
    "$REPO_BOTH_LONG" "phase1-log-standardization" "$LONG_BRANCH"

# ============================================================================
# Step 3 (E-3): Compact Mode Model Name Tag Normalization
# ============================================================================
E3_RESET_2H=$(node -e 'process.stdout.write(String(Math.floor(Date.now() / 1000) + 7200))')
E3_OUT="$TMP/out.e3"

e3_make_json() {
    local model_name="$1" effort_field="${2:-}"
    printf '{"model":{"display_name":"%s"}%s,"workspace":{"current_dir":"%s"},"context_window":{"used_percentage":34,"total_input_tokens":68000,"context_window_size":200000},"cost":{"total_cost_usd":1.23},"rate_limits":{"five_hour":{"used_percentage":22,"resets_at":%s},"seven_day":{"used_percentage":12}}}' \
        "$model_name" "$effort_field" "$NOGIT_LONG" "$E3_RESET_2H"
}

assert_e3_compact_model() {
    local label="$1" input_name="$2" want_name="$3" effort_field="${4:-}" want_effort="${5:-}"
    local json rc lc
    json=$(e3_make_json "$input_name" "$effort_field")
    run_fresh "$json" "$E3_OUT" COLUMNS=50
    rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$label" "expected exit 0, got $rc"
        return
    fi
    lc=$(line_count "$E3_OUT")
    if [ "$lc" != "2" ]; then
        bad "$label" "expected 2 lines, got $lc"
        return
    fi
    assert_eq "$label" \
        "${want_name}${want_effort} 34% · \$1.23 · 5h 22% · W 12%" \
        "$(plain_line "$E3_OUT" 2)"
}

assert_e3_4line_model() {
    local label="$1" input_name="$2"
    shift 2
    local json rc lc l3
    json=$(e3_make_json "$input_name")
    run_fresh "$json" "$E3_OUT" "$@"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$label" "expected exit 0, got $rc"
        return
    fi
    lc=$(line_count "$E3_OUT")
    if [ "$lc" != "4" ]; then
        bad "$label" "expected 4 lines, got $lc"
        return
    fi
    l3=$(plain_line "$E3_OUT" 3)
    case "$l3" in
        *"✦ $input_name"*) ok "$label" ;;
        *) bad "$label" "Line 3 missing '✦ $input_name': got '$l3'" ;;
    esac
}

# 3.1 Bracket context-size tags removed (plain & exact ANSI)
E3_ANSI_JSON=$(e3_make_json "Sonnet 4.6 [1M]" ',"effort":{"level":"high"}')
run_fresh "$E3_ANSI_JSON" "$E3_OUT" COLUMNS=50
assert_eq "e3 bracket tag + effort: Sonnet 4.6 [1M] (H) plain" \
    "Sonnet 4.6(H) 34% · \$1.23 · 5h 22% · W 12%" \
    "$(plain_line "$E3_OUT" 2)"
assert_eq_ansi "e3 bracket tag + effort: Sonnet 4.6 [1M] (H) exact ANSI" \
    $'\x1b[38;5;218mSonnet 4.6\x1b[0m\x1b[38;5;246m(H)\x1b[0m \x1b[38;5;114m\x1b[1m34%\x1b[0m \x1b[38;5;242m·\x1b[0m $\x1b[38;5;114m\x1b[1m1.23\x1b[0m \x1b[38;5;242m·\x1b[0m 5h \x1b[38;5;114m22%\x1b[0m \x1b[38;5;242m·\x1b[0m W \x1b[38;5;114m12%\x1b[0m' \
    "$(raw_line "$E3_OUT" 2)"

assert_e3_compact_model "e3 bracket tag: Opus 4.7 [200k]" \
    "Opus 4.7 [200k]" "Opus 4.7"

# 3.2 Parenthetical context-size tags removed
assert_e3_compact_model "e3 paren tag: Opus 4.6 (1M context)" \
    "Opus 4.6 (1M context)" "Opus 4.6"
assert_e3_compact_model "e3 paren tag: Sonnet 4.6 (200k context)" \
    "Sonnet 4.6 (200k context)" "Sonnet 4.6"

# 3.3 Leading 'Claude ' prefix removed (version numbers kept)
assert_e3_compact_model "e3 prefix: Claude Opus 4.7" \
    "Claude Opus 4.7" "Opus 4.7"
assert_e3_compact_model "e3 prefix: Claude 3.5 Sonnet" \
    "Claude 3.5 Sonnet" "3.5 Sonnet"

# 3.4 Combined prefix + context tags removed
assert_e3_compact_model "e3 combined: Claude Sonnet 4.6 [1M]" \
    "Claude Sonnet 4.6 [1M]" "Sonnet 4.6"
assert_e3_compact_model "e3 combined: Claude Opus 4.7 (1M context)" \
    "Claude Opus 4.7 (1M context)" "Opus 4.7"
assert_e3_compact_model "e3 combined: Claude Sonnet 4.6 [1M] (1M context)" \
    "Claude Sonnet 4.6 [1M] (1M context)" "Sonnet 4.6"

# 3.5 Fallback 'Claude' preserved (never collapses to empty string)
assert_e3_compact_model "e3 fallback: Claude" \
    "Claude" "Claude"
assert_e3_compact_model "e3 fallback: Claude [1M]" \
    "Claude [1M]" "Claude"
assert_e3_compact_model "e3 fallback: Claude (1M context)" \
    "Claude (1M context)" "Claude"

# 3.6 Non-context parens & plain model names untouched
assert_e3_compact_model "e3 untouched: Custom (beta)" \
    "Custom (beta)" "Custom (beta)"
assert_e3_compact_model "e3 untouched: Fable 5.2" \
    "Fable 5.2" "Fable 5.2"

# 3.7 4-line mode 100% untouched
assert_e3_4line_model "e3 4-line untouched (Narrow COLUMNS=80): Sonnet 4.6 [1M]" \
    "Sonnet 4.6 [1M]" COLUMNS=80
assert_e3_4line_model "e3 4-line untouched (Full COLUMNS unset): Sonnet 4.6 [1M]" \
    "Sonnet 4.6 [1M]"
assert_e3_4line_model "e3 4-line untouched (Narrow COLUMNS=80): Claude Opus 4.7 (1M context)" \
    "Claude Opus 4.7 (1M context)" COLUMNS=80

# ============================================================================
# Step 4 (E-5): Compact Line 2 Separator Auto-Shrink on Overflow
# ============================================================================
E5_RESET_2H=$(node -e 'process.stdout.write(String(Math.floor(Date.now() / 1000) + 7200))')
E5_RESET_10M=$(node -e 'process.stdout.write(String(Math.floor(Date.now() / 1000) + 600))')
E5_OUT="$TMP/out.e5"

E5_OPUS_JSON=$(printf '{"model":{"display_name":"Opus 4.7"},"effort":{"level":"high"},"workspace":{"current_dir":"%s"},"context_window":{"used_percentage":64,"total_input_tokens":128000,"context_window_size":200000},"cost":{"total_cost_usd":3.4},"rate_limits":{"five_hour":{"used_percentage":54,"resets_at":%s},"seven_day":{"used_percentage":14}}}' "$NOGIT_LONG" "$E5_RESET_2H")

E5_ALERT_JSON=$(printf '{"model":{"display_name":"Sonnet 4.6"},"effort":{"level":"xhigh"},"workspace":{"current_dir":"%s"},"context_window":{"used_percentage":92,"total_input_tokens":184000,"context_window_size":200000},"cost":{"total_cost_usd":11.26},"rate_limits":{"five_hour":{"used_percentage":88,"resets_at":%s},"seven_day":{"used_percentage":76}}}' "$NOGIT_LONG" "$E5_RESET_10M")

E5_NORM_JSON=$(printf '{"model":{"display_name":"Sonnet 4.6 [1M]"},"effort":{"level":"high"},"workspace":{"current_dir":"%s"},"context_window":{"used_percentage":34,"total_input_tokens":68000,"context_window_size":200000},"cost":{"total_cost_usd":1.23},"rate_limits":{"five_hour":{"used_percentage":22,"resets_at":%s},"seven_day":{"used_percentage":12}}}' "$NOGIT_LONG" "$E5_RESET_2H")

# 4.1 Fits with room (COLUMNS=49, effective=45, 40 <= 45) — keeps ' · '
run_fresh "$E5_OPUS_JSON" "$E5_OUT" COLUMNS=49
assert_eq "e5 fits with room: COLUMNS=49 (effective=45, 40 <= 45) keeps ' · '" \
    "Opus 4.7(H) 64% · \$3.40 · 5h 54% · W 14%" \
    "$(plain_line "$E5_OUT" 2)"

# 4.2 Exact boundary (COLUMNS=44, effective=40, 40 === 40) — keeps ' · '
run_fresh "$E5_OPUS_JSON" "$E5_OUT" COLUMNS=44
assert_eq "e5 exact boundary: COLUMNS=44 (effective=40, 40 === 40) keeps ' · '" \
    "Opus 4.7(H) 64% · \$3.40 · 5h 54% · W 14%" \
    "$(plain_line "$E5_OUT" 2)"

# 4.3 Boundary overflow by 1 (COLUMNS=43, effective=39, 40 > 39) — shrinks to ' '
run_fresh "$E5_OPUS_JSON" "$E5_OUT" COLUMNS=43
assert_eq "e5 boundary overflow by 1: COLUMNS=43 (effective=39, 40 > 39) shrinks to ' '" \
    "Opus 4.7(H) 64% \$3.40 5h 54% W 14%" \
    "$(plain_line "$E5_OUT" 2)"

# 4.4 Real-device multi-alert overflow (COLUMNS=49, effective=45, 47 > 45 -> 41 <= 45): plain & exact ANSI
run_fresh "$E5_ALERT_JSON" "$E5_OUT" COLUMNS=49
assert_eq "e5 multi-alert overflow: COLUMNS=49 (effective=45) plain" \
    "Sonnet 4.6(XH) 92%! \$11.26! 5h 88%! W 76%" \
    "$(plain_line "$E5_OUT" 2)"
assert_eq_ansi "e5 multi-alert overflow: COLUMNS=49 (effective=45) exact ANSI" \
    $'\x1b[38;5;218mSonnet 4.6\x1b[0m\x1b[38;5;246m(XH)\x1b[0m \x1b[38;5;203m\x1b[1m92%\x1b[0m! $\x1b[38;5;203m\x1b[1m11.26\x1b[0m! 5h \x1b[38;5;203m88%\x1b[0m! W \x1b[38;5;179m76%\x1b[0m' \
    "$(raw_line "$E5_OUT" 2)"

# 4.4b Real-device mobile reproduction (COLUMNS=48, effective=44): multi-alert shrinks, standard keeps ' · '
run_fresh "$E5_ALERT_JSON" "$E5_OUT" COLUMNS=48
assert_eq "e5 real-device mobile multi-alert: COLUMNS=48 (effective=44, 47 > 44) plain" \
    "Sonnet 4.6(XH) 92%! \$11.26! 5h 88%! W 76%" \
    "$(plain_line "$E5_OUT" 2)"
assert_eq_ansi "e5 real-device mobile multi-alert: COLUMNS=48 (effective=44, 47 > 44) exact ANSI" \
    $'\x1b[38;5;218mSonnet 4.6\x1b[0m\x1b[38;5;246m(XH)\x1b[0m \x1b[38;5;203m\x1b[1m92%\x1b[0m! $\x1b[38;5;203m\x1b[1m11.26\x1b[0m! 5h \x1b[38;5;203m88%\x1b[0m! W \x1b[38;5;179m76%\x1b[0m' \
    "$(raw_line "$E5_OUT" 2)"

run_fresh "$E5_OPUS_JSON" "$E5_OUT" COLUMNS=48
assert_eq "e5 real-device mobile standard: COLUMNS=48 (effective=44, 40 <= 44) keeps ' · '" \
    "Opus 4.7(H) 64% · \$3.40 · 5h 54% · W 14%" \
    "$(plain_line "$E5_OUT" 2)"

# 4.5 Interaction with E-3 normalization (normalized width 42 governs shrink)
run_fresh "$E5_NORM_JSON" "$E5_OUT" COLUMNS=46
assert_eq "e5 + e3 normalized fits: COLUMNS=46 (effective=42, 42 <= 42) keeps ' · '" \
    "Sonnet 4.6(H) 34% · \$1.23 · 5h 22% · W 12%" \
    "$(plain_line "$E5_OUT" 2)"

run_fresh "$E5_NORM_JSON" "$E5_OUT" COLUMNS=45
assert_eq "e5 + e3 normalized overflow: COLUMNS=45 (effective=41, 42 > 41) shrinks to ' '" \
    "Sonnet 4.6(H) 34% \$1.23 5h 22% W 12%" \
    "$(plain_line "$E5_OUT" 2)"

# 4.6 Extreme narrow width (COLUMNS=34, effective=30) — shrinks separators only, preserves all 8 core items
run_fresh "$E5_ALERT_JSON" "$E5_OUT" COLUMNS=34
assert_eq "e5 extreme narrow: COLUMNS=34 (effective=30) preserves all 8 core items" \
    "Sonnet 4.6(XH) 92%! \$11.26! 5h 88%! W 76%" \
    "$(plain_line "$E5_OUT" 2)"

# 4.7 4-line mode untouched (COLUMNS=80)
run_fresh "$E5_ALERT_JSON" "$E5_OUT" COLUMNS=80
E5_4L_COUNT=$(line_count "$E5_OUT")
if [ "$E5_4L_COUNT" != "4" ]; then
    bad "e5 4-line mode untouched: COLUMNS=80" "expected 4 lines, got $E5_4L_COUNT"
else
    E5_4L_L4=$(plain_line "$E5_OUT" 4)
    case "$E5_4L_L4" in
        *"  ·  "*) ok "e5 4-line mode untouched: COLUMNS=80" ;;
        *) bad "e5 4-line mode untouched: COLUMNS=80" "Line 4 missing '  ·  ': got '$E5_4L_L4'" ;;
    esac
fi

# ============================================================================
# Step 5 (E-6): CCSL_COMPACT_COLS Threshold Env Override
# ============================================================================
E6_OUT="$TMP/out.e6"
E6_JSON="$E5_NORM_JSON"

assert_e6_compact() {
    local label="$1"
    shift
    local rc lc l2
    run_fresh "$E6_JSON" "$E6_OUT" "$@"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$label" "expected exit 0, got $rc"
        return
    fi
    lc=$(line_count "$E6_OUT")
    if [ "$lc" != "2" ]; then
        bad "$label" "expected 2 lines (Compact), got $lc"
        return
    fi
    l2=$(plain_line "$E6_OUT" 2)
    case "$l2" in
        *▰*|*▱*) bad "$label" "Compact line 2 should have no bars: got '$l2'" ;;
        *) ok "$label" ;;
    esac
}

assert_e6_4line() {
    local label="$1" want_bar="$2"
    shift 2
    local rc lc l4
    run_fresh "$E6_JSON" "$E6_OUT" "$@"
    rc=$?
    if [ "$rc" -ne 0 ]; then
        bad "$label" "expected exit 0, got $rc"
        return
    fi
    lc=$(line_count "$E6_OUT")
    if [ "$lc" != "4" ]; then
        bad "$label" "expected 4 lines, got $lc"
        return
    fi
    l4=$(plain_line "$E6_OUT" 4)
    case "$l4" in
        *"$want_bar"*) ok "$label" ;;
        *) bad "$label" "Line 4 missing '$want_bar': got '$l4'" ;;
    esac
}

# 5.1 Disable auto-compact (<= 0)
assert_e6_4line "e6 disable: CCSL_COMPACT_COLS=0 COLUMNS=45 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " CCSL_COMPACT_COLS=0 COLUMNS=45
assert_e6_4line "e6 disable: CCSL_COMPACT_COLS=-10 COLUMNS=45 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " CCSL_COMPACT_COLS=-10 COLUMNS=45
assert_e6_4line "e6 disable: CCSL_COMPACT_COLS=0 COLUMNS=120 -> Full 10-cell bar" \
    "5h ▰▰▱▱▱▱▱▱▱▱ " CCSL_COMPACT_COLS=0 COLUMNS=120

# 5.2 Custom positive threshold < 100
assert_e6_compact "e6 custom <100: CCSL_COMPACT_COLS=90 COLUMNS=80 -> Compact" \
    CCSL_COMPACT_COLS=90 COLUMNS=80
assert_e6_compact "e6 custom <100: CCSL_COMPACT_COLS=90 COLUMNS=89 -> Compact" \
    CCSL_COMPACT_COLS=90 COLUMNS=89
assert_e6_4line "e6 custom <100: CCSL_COMPACT_COLS=90 COLUMNS=90 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " CCSL_COMPACT_COLS=90 COLUMNS=90
assert_e6_4line "e6 custom <100: CCSL_COMPACT_COLS=40 COLUMNS=50 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " CCSL_COMPACT_COLS=40 COLUMNS=50
assert_e6_compact "e6 custom <100: CCSL_COMPACT_COLS=40 COLUMNS=39 -> Compact" \
    CCSL_COMPACT_COLS=40 COLUMNS=39

# 5.3 Custom threshold > 100 (absorbs Narrow band)
assert_e6_compact "e6 custom >100: CCSL_COMPACT_COLS=120 COLUMNS=110 -> Compact" \
    CCSL_COMPACT_COLS=120 COLUMNS=110
assert_e6_4line "e6 custom >100: CCSL_COMPACT_COLS=120 COLUMNS=120 -> Full 10-cell bar" \
    "5h ▰▰▱▱▱▱▱▱▱▱ " CCSL_COMPACT_COLS=120 COLUMNS=120

# 5.4 Actual COLUMNS governs width budget (not CCSL_COMPACT_COLS)
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_BOTH_LONG\"}}" "$E6_OUT" CCSL_COMPACT_COLS=90 COLUMNS=80
E6_BUDGET_LC=$(line_count "$E6_OUT")
if [ "$E6_BUDGET_LC" != "2" ]; then
    bad "e6 width budget: CCSL_COMPACT_COLS=90 COLUMNS=80 -> 2 lines untruncated" \
        "expected 2 lines, got $E6_BUDGET_LC"
else
    assert_eq "e6 width budget: CCSL_COMPACT_COLS=90 COLUMNS=80 -> 2 lines untruncated" \
        "phase1-log-standardization · ⎇ dev-seungho/mobile-compact-statusline" \
        "$(plain_line "$E6_OUT" 1)"
fi

# 5.5 COLUMNS unset or non-positive remains Full even with high CCSL_COMPACT_COLS
assert_e6_4line "e6 COLUMNS unset: CCSL_COMPACT_COLS=120 -> Full 10-cell bar" \
    "5h ▰▰▱▱▱▱▱▱▱▱ " CCSL_COMPACT_COLS=120
assert_e6_4line "e6 COLUMNS=0: CCSL_COMPACT_COLS=120 -> Full 10-cell bar" \
    "5h ▰▰▱▱▱▱▱▱▱▱ " CCSL_COMPACT_COLS=120 COLUMNS=0

# 5.6 Empty / whitespace-only / non-numeric / non-finite fallback to default 65
assert_e6_compact "e6 fallback empty: CCSL_COMPACT_COLS='' COLUMNS=64 -> Compact" \
    CCSL_COMPACT_COLS="" COLUMNS=64
assert_e6_compact "e6 fallback spaces: CCSL_COMPACT_COLS='   ' COLUMNS=64 -> Compact" \
    "CCSL_COMPACT_COLS=   " COLUMNS=64
assert_e6_4line "e6 fallback spaces: CCSL_COMPACT_COLS='   ' COLUMNS=65 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " "CCSL_COMPACT_COLS=   " COLUMNS=65
assert_e6_compact "e6 fallback non-numeric: CCSL_COMPACT_COLS=abc COLUMNS=64 -> Compact" \
    CCSL_COMPACT_COLS=abc COLUMNS=64
assert_e6_4line "e6 fallback non-numeric: CCSL_COMPACT_COLS=abc COLUMNS=65 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " CCSL_COMPACT_COLS=abc COLUMNS=65
assert_e6_compact "e6 fallback non-finite: CCSL_COMPACT_COLS=Infinity COLUMNS=64 -> Compact" \
    CCSL_COMPACT_COLS=Infinity COLUMNS=64
assert_e6_4line "e6 fallback non-finite: CCSL_COMPACT_COLS=Infinity COLUMNS=65 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " CCSL_COMPACT_COLS=Infinity COLUMNS=65

# 5.7 Fractional positive threshold
assert_e6_compact "e6 fractional: CCSL_COMPACT_COLS=65.5 COLUMNS=65 -> Compact" \
    CCSL_COMPACT_COLS=65.5 COLUMNS=65
assert_e6_4line "e6 fractional: CCSL_COMPACT_COLS=65.5 COLUMNS=66 -> Narrow 5-cell bar" \
    "5h ▰▱▱▱▱ " CCSL_COMPACT_COLS=65.5 COLUMNS=66

printf '\n%d pass, %d fail\n' "$pass" "$fails"
[ "$fails" -eq 0 ]
