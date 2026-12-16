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
# 2. Overflow — both long (real-device COLUMNS=45): plain & exact ANSI
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_BOTH_LONG\"}}" "$OUT" COLUMNS=45
assert_eq "overflow both long: COLUMNS=45 plain" \
    "phase1-log-standa… · ⎇ …le-compact-statusline" \
    "$(plain_line "$OUT" 1)"
assert_eq_ansi "overflow both long: COLUMNS=45 exact ANSI" \
    $'\x1b[38;5;80m\x1b[1mphase1-log-standa…\x1b[0m \x1b[38;5;242m·\x1b[0m ⎇ \x1b[38;5;179m…le-compact-statusline\x1b[0m' \
    "$(raw_line "$OUT" 1)"

# ============================================================================
# 3. Overflow — short base, long branch (COLUMNS=45)
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_SHORT_BASE\"}}" "$OUT" COLUMNS=45
assert_eq "overflow short base + long branch: COLUMNS=45 plain" \
    "my-app · ⎇ …seungho/mobile-compact-statusline" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 4. Overflow — long base, short branch (unused budget flows to base, COLUMNS=45)
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_LONG_BASE\"}}" "$OUT" COLUMNS=45
assert_eq "overflow long base + short branch: COLUMNS=45 plain" \
    "very-long-workspace-directory-name-… · ⎇ main" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 5. Overflow — non-git repo (COLUMNS=35, 16-cell fixed overhead)
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$NOGIT_LONG\"}}" "$OUT" COLUMNS=35
assert_eq "overflow non-git: COLUMNS=35 plain" \
    "very-long-non-git-… · (no git repo)" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 6. CJK (Korean 2-cell) visible width & odd/even cell boundaries
# ============================================================================
run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_CJK_MIXED\"}}" "$OUT" COLUMNS=30
assert_eq "cjk git: COLUMNS=30 mixed Hangul+ASCII base + long branch" \
    "클로드-상태… · ⎇ …t-statusline" \
    "$(plain_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$REPO_CJK_ODD\"}}" "$OUT" COLUMNS=29
assert_eq "cjk git odd boundary: COLUMNS=29 pure Hangul base + long branch" \
    "한글폴더이… · ⎇ …t-statusline" \
    "$(plain_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$NOGIT_CJK_EVEN\"}}" "$OUT" COLUMNS=30
assert_eq "cjk non-git even boundary: COLUMNS=30 pure Hangul base" \
    "한글폴더이름… · (no git repo)" \
    "$(plain_line "$OUT" 1)"

# ============================================================================
# 7. Very narrow / extreme COLUMNS safety
# ============================================================================
assert_narrow_safe "narrow git: COLUMNS=10 -> pha… · ⎇ …" \
    "$REPO_BOTH_LONG" 10 "pha… · ⎇ …"

assert_narrow_safe "narrow git: COLUMNS=5 (avail=0) -> … · ⎇ …" \
    "$REPO_BOTH_LONG" 5 "… · ⎇ …"

assert_narrow_safe "narrow non-git: COLUMNS=10 (avail=-6) -> … · (no git repo)" \
    "$NOGIT_LONG" 10 "… · (no git repo)"

# ============================================================================
# 8. 4-line mode untouched (COLUMNS=80 and COLUMNS unset)
# ============================================================================
assert_4line_untouched "4-line mode untouched: COLUMNS=80" \
    "$REPO_BOTH_LONG" "phase1-log-standardization" "$LONG_BRANCH" COLUMNS=80

assert_4line_untouched "4-line mode untouched: COLUMNS unset" \
    "$REPO_BOTH_LONG" "phase1-log-standardization" "$LONG_BRANCH"

printf '\n%d pass, %d fail\n' "$pass" "$fails"
[ "$fails" -eq 0 ]
