#!/usr/bin/env bash
# Verifies Phase 1 mobile Compact layout (0 < COLUMNS < 65):
#   1. 3-stage COLUMNS transition boundaries (Compact <65, Narrow 65..99, Full >=100 / unset / invalid)
#   2. Compact Line 1 plain & exact ANSI (git branch, detached HEAD, non-git, $HOME -> ~, / -> /)
#   3. Compact Line 2 plain & exact ANSI (8 items, alert !, --% FG_MUTED, effort L/M/H/XH/MX/none, CCSL_* overrides, omitted items)
#   4. Bidirectional 5s git cache non-pollution (Full <-> Compact sharing TMPDIR)
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

command -v node >/dev/null 2>&1 || { printf 'SKIP: node not installed\n'; exit 0; }
command -v git >/dev/null 2>&1 || { printf 'SKIP: git not installed\n'; exit 0; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

TMPHOME="$TMP/home"; mkdir -p "$TMPHOME"
NOGIT="$TMP/nogit-dir"; mkdir -p "$NOGIT"

# Git repo on branch feat/mobile under nested parent path
APP_REPO="$TMP/parent/my-app"
mkdir -p "$APP_REPO"
git init -q "$APP_REPO"
git -C "$APP_REPO" checkout -q -b feat/mobile
git -C "$APP_REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init

# Git repo in detached HEAD state with basename my-app
DETACHED_REPO="$TMP/detached-parent/my-app"
mkdir -p "$DETACHED_REPO"
git init -q "$DETACHED_REPO"
git -C "$DETACHED_REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$DETACHED_REPO" checkout -q --detach HEAD

# Dirty git repo + linked worktree for excluded-items and cross-layout cache tests
CACHE_BASE="$TMP/cache-base"
WT_REPO="$TMP/wt-app"
git init -q "$CACHE_BASE"
printf 'hello\n' > "$CACHE_BASE/file.txt"
git -C "$CACHE_BASE" add file.txt
git -C "$CACHE_BASE" -c user.name=t -c user.email=t@t commit -q -m init
git -C "$CACHE_BASE" worktree add -q "$WT_REPO" -b feat/cache-sync
printf 'hello\nworld\n' > "$WT_REPO/file.txt"

# Populated HOME with oauthAccount for excluded-items tenancy check
RICH_HOME="$TMP/rich-home"; mkdir -p "$RICH_HOME"
printf '{"oauthAccount":{"displayName":"Jane","emailAddress":"jane@x.io","organizationName":"Acme","organizationType":"claude_team","seatTier":"team_standard"}}\n' > "$RICH_HOME/.claude.json"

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
    local json="$1" out="$2" rcache
    shift 2
    rcache=$(mktemp -d "$TMP/rcache.XXXXXX")
    run_with_cache "$rcache" "$TMPHOME" "$json" "$out" "$@"
    rm -rf "$rcache"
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

# ============================================================================
# 1. COLUMNS 3-stage transition boundaries
# ============================================================================
BOUNDARY_JSON="{\"model\":{\"display_name\":\"Opus 4.7\"},\"workspace\":{\"current_dir\":\"$NOGIT\"},\"context_window\":{\"total_input_tokens\":68000,\"context_window_size\":200000,\"used_percentage\":34},\"cost\":{\"total_cost_usd\":1.23},\"rate_limits\":{\"five_hour\":{\"resets_at\":0,\"used_percentage\":22},\"seven_day\":{\"used_percentage\":12}}}"

check_compact_boundary() {
    local label="$1"; shift
    local out="$TMP/out.boundary"
    run_fresh "$BOUNDARY_JSON" "$out" "$@"
    local lc plain
    lc=$(line_count "$out")
    plain=$(strip_ansi < "$out")
    if [ "$lc" != "2" ]; then
        bad "$label" "expected 2 lines, got $lc"
        return
    fi
    case "$plain" in
        *▰*|*▱*) bad "$label" "expected no bar glyphs (▰/▱) in Compact output" ;;
        *) ok "$label" ;;
    esac
}

check_bar_boundary() {
    local label="$1" want_bar="$2"; shift 2
    local out="$TMP/out.boundary"
    run_fresh "$BOUNDARY_JSON" "$out" "$@"
    local lc l4
    lc=$(line_count "$out")
    l4=$(plain_line "$out" 4)
    if [ "$lc" != "4" ]; then
        bad "$label" "expected 4 lines, got $lc"
        return
    fi
    case "$l4" in
        *"$want_bar"*) ok "$label" ;;
        *) bad "$label" "want Line 4 containing '$want_bar', got '$l4'" ;;
    esac
}

check_compact_boundary "boundary: COLUMNS=64 -> Compact (2 lines, no bars)"               COLUMNS=64
check_compact_boundary "boundary: COLUMNS=1 -> Compact (2 lines, no bars)"                COLUMNS=1
check_bar_boundary     "boundary: COLUMNS=65 -> Narrow (4 lines, 5-cell bar)"             "5h ▰▱▱▱▱ "       COLUMNS=65
check_bar_boundary     "boundary: COLUMNS=80 -> Narrow (4 lines, 5-cell bar)"             "5h ▰▱▱▱▱ "       COLUMNS=80
check_bar_boundary     "boundary: COLUMNS=100 -> Full (4 lines, 10-cell bar)"             "5h ▰▰▱▱▱▱▱▱▱▱ "  COLUMNS=100
check_bar_boundary     "boundary: COLUMNS unset -> Full (4 lines, 10-cell bar)"           "5h ▰▰▱▱▱▱▱▱▱▱ "
check_bar_boundary     "boundary: COLUMNS=\"\" -> Full (4 lines, 10-cell bar)"            "5h ▰▰▱▱▱▱▱▱▱▱ "  COLUMNS=
check_bar_boundary     "boundary: COLUMNS=0 -> Full (4 lines, 10-cell bar)"               "5h ▰▰▱▱▱▱▱▱▱▱ "  COLUMNS=0
check_bar_boundary     "boundary: COLUMNS=-5 -> Full (4 lines, 10-cell bar)"              "5h ▰▰▱▱▱▱▱▱▱▱ "  COLUMNS=-5
check_bar_boundary     "boundary: COLUMNS=abc -> Full (4 lines, 10-cell bar)"             "5h ▰▰▱▱▱▱▱▱▱▱ "  COLUMNS=abc
check_compact_boundary "boundary: COLUMNS=50 CCSL_BAR_WIDTH=8 -> Compact wins over bar"   COLUMNS=50 CCSL_BAR_WIDTH=8

# ============================================================================
# 2. Compact Line 1 format (plain & exact ANSI)
# ============================================================================
OUT="$TMP/out.l1"

run_fresh "{\"workspace\":{\"current_dir\":\"$APP_REPO\"}}" "$OUT" COLUMNS=50
assert_eq "line1 git repo plain" \
    "my-app · ⎇ feat/mobile" \
    "$(plain_line "$OUT" 1)"
assert_eq_ansi "line1 git repo exact ANSI" \
    $'\x1b[38;5;80m\x1b[1mmy-app\x1b[0m \x1b[38;5;242m·\x1b[0m ⎇ \x1b[38;5;179mfeat/mobile\x1b[0m' \
    "$(raw_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$DETACHED_REPO\"}}" "$OUT" COLUMNS=50
assert_eq "line1 detached HEAD plain" \
    "my-app · ⎇ detached" \
    "$(plain_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$NOGIT\"}}" "$OUT" COLUMNS=50
assert_eq "line1 non-git plain" \
    "nogit-dir · (no git repo)" \
    "$(plain_line "$OUT" 1)"
assert_eq_ansi "line1 non-git exact ANSI" \
    $'\x1b[38;5;80m\x1b[1mnogit-dir\x1b[0m \x1b[38;5;242m·\x1b[0m \x1b[38;5;238m(no git repo)\x1b[0m' \
    "$(raw_line "$OUT" 1)"

run_fresh "{\"workspace\":{\"current_dir\":\"$TMPHOME\"}}" "$OUT" COLUMNS=50
assert_eq "line1 cwd=\$HOME -> ~ · (no git repo)" \
    "~ · (no git repo)" \
    "$(plain_line "$OUT" 1)"

run_fresh '{"workspace":{"current_dir":"/"}}' "$OUT" COLUMNS=50
L1_ROOT=$(plain_line "$OUT" 1)
case "$L1_ROOT" in
    "/ · "*) ok "line1 cwd=/ starts with '/ · ' (basename not collapsed)" ;;
    *) bad "line1 cwd=/ starts with '/ · ' (basename not collapsed)" "want prefix '/ · ', got '$L1_ROOT'" ;;
esac

# ============================================================================
# 3. Compact Line 2 format — 8 items, thresholds, !, --%, effort, ANSI, exclusions
# ============================================================================
NOW=$(node -e 'process.stdout.write(String(Math.floor(Date.now() / 1000)))')
RESET_2H=$((NOW + 7200))
RESET_10M=$((NOW + 600))
RESET_20M=$((NOW + 1200))

OUT="$TMP/out.l2"

# 3a. Standard payload
STD_JSON="{\"model\":{\"display_name\":\"Opus 4.7\"},\"effort\":{\"level\":\"high\"},\"workspace\":{\"current_dir\":\"$NOGIT\"},\"context_window\":{\"used_percentage\":64,\"total_input_tokens\":128000,\"context_window_size\":200000},\"cost\":{\"total_cost_usd\":3.4},\"rate_limits\":{\"five_hour\":{\"used_percentage\":54,\"resets_at\":$RESET_2H},\"seven_day\":{\"used_percentage\":14}}}"
run_fresh "$STD_JSON" "$OUT" COLUMNS=50
assert_eq "line2 standard plain" \
    "Opus 4.7(H) 64% · \$3.40 · 5h 54% · W 14%" \
    "$(plain_line "$OUT" 2)"
assert_eq_ansi "line2 standard exact ANSI" \
    $'\x1b[38;5;218mOpus 4.7\x1b[0m\x1b[38;5;246m(H)\x1b[0m \x1b[38;5;179m\x1b[1m64%\x1b[0m \x1b[38;5;242m·\x1b[0m $\x1b[38;5;179m\x1b[1m3.40\x1b[0m \x1b[38;5;242m·\x1b[0m 5h \x1b[38;5;179m54%\x1b[0m \x1b[38;5;242m·\x1b[0m W \x1b[38;5;114m14%\x1b[0m' \
    "$(raw_line "$OUT" 2)"

# 3b. Critical / alert threshold payload
CRIT_JSON="{\"model\":{\"display_name\":\"Opus 4.7\"},\"effort\":{\"level\":\"high\"},\"workspace\":{\"current_dir\":\"$NOGIT\"},\"context_window\":{\"used_percentage\":92,\"total_input_tokens\":184000,\"context_window_size\":200000},\"cost\":{\"total_cost_usd\":6.12},\"rate_limits\":{\"five_hour\":{\"used_percentage\":88,\"resets_at\":$RESET_10M},\"seven_day\":{\"used_percentage\":76}}}"
run_fresh "$CRIT_JSON" "$OUT" COLUMNS=50
assert_eq "line2 critical alerts plain" \
    "Opus 4.7(H) 92%! · \$6.12! · 5h 88%! · W 76%" \
    "$(plain_line "$OUT" 2)"
assert_eq_ansi "line2 critical alerts exact ANSI" \
    $'\x1b[38;5;218mOpus 4.7\x1b[0m\x1b[38;5;246m(H)\x1b[0m \x1b[38;5;203m\x1b[1m92%\x1b[0m! \x1b[38;5;242m·\x1b[0m $\x1b[38;5;203m\x1b[1m6.12\x1b[0m! \x1b[38;5;242m·\x1b[0m 5h \x1b[38;5;203m88%\x1b[0m! \x1b[38;5;242m·\x1b[0m W \x1b[38;5;179m76%\x1b[0m' \
    "$(raw_line "$OUT" 2)"

# 3c. Missing rate limits fallback
FALLBACK_JSON="{\"model\":{\"display_name\":\"Opus 4.7\"},\"effort\":{\"level\":\"high\"},\"workspace\":{\"current_dir\":\"$NOGIT\"},\"context_window\":{\"used_percentage\":0,\"total_input_tokens\":0,\"context_window_size\":200000},\"cost\":{\"total_cost_usd\":0}}"
run_fresh "$FALLBACK_JSON" "$OUT" COLUMNS=50
assert_eq "line2 missing rate_limits plain" \
    "Opus 4.7(H) 0% · \$0.00 · 5h --% · W --%" \
    "$(plain_line "$OUT" 2)"
assert_eq_ansi "line2 missing rate_limits exact ANSI (FG_MUTED whole segments)" \
    $'\x1b[38;5;218mOpus 4.7\x1b[0m\x1b[38;5;246m(H)\x1b[0m \x1b[38;5;114m\x1b[1m0%\x1b[0m \x1b[38;5;242m·\x1b[0m $\x1b[38;5;114m\x1b[1m0.00\x1b[0m \x1b[38;5;242m·\x1b[0m \x1b[38;5;246m5h --%\x1b[0m \x1b[38;5;242m·\x1b[0m \x1b[38;5;246mW --%\x1b[0m' \
    "$(raw_line "$OUT" 2)"

# 3d. effort.level abbreviation mapping
check_effort() {
    local label="$1" effort_field="$2" want_prefix="$3"
    local json="{\"model\":{\"display_name\":\"Opus 4.7\"}${effort_field},\"workspace\":{\"current_dir\":\"$NOGIT\"},\"context_window\":{\"used_percentage\":64},\"cost\":{\"total_cost_usd\":3.4},\"rate_limits\":{\"five_hour\":{\"used_percentage\":54,\"resets_at\":$RESET_2H},\"seven_day\":{\"used_percentage\":14}}}"
    run_fresh "$json" "$OUT" COLUMNS=50
    assert_eq "$label" \
        "${want_prefix} · \$3.40 · 5h 54% · W 14%" \
        "$(plain_line "$OUT" 2)"
}

check_effort "effort: low -> (L)"       ',"effort":{"level":"low"}'    "Opus 4.7(L) 64%"
check_effort "effort: medium -> (M)"    ',"effort":{"level":"medium"}' "Opus 4.7(M) 64%"
check_effort "effort: high -> (H)"      ',"effort":{"level":"high"}'   "Opus 4.7(H) 64%"
check_effort "effort: xhigh -> (XH)"    ',"effort":{"level":"xhigh"}'  "Opus 4.7(XH) 64%"
check_effort "effort: max -> (MX)"      ',"effort":{"level":"max"}'    "Opus 4.7(MX) 64%"
check_effort "effort: omitted -> none"  ''                             "Opus 4.7 64%"
check_effort "effort: empty -> none"    ',"effort":{"level":""}'       "Opus 4.7 64%"

# 3e. CCSL_* threshold env overrides
OVERRIDE_JSON="{\"model\":{\"display_name\":\"Opus 4.7\"},\"effort\":{\"level\":\"high\"},\"workspace\":{\"current_dir\":\"$NOGIT\"},\"context_window\":{\"used_percentage\":64},\"cost\":{\"total_cost_usd\":3.4},\"rate_limits\":{\"five_hour\":{\"used_percentage\":54,\"resets_at\":$RESET_20M},\"seven_day\":{\"used_percentage\":14}}}"
run_fresh "$OVERRIDE_JSON" "$OUT" \
    COLUMNS=50 \
    CCSL_FIRE_THRESHOLD=60 \
    CCSL_COST_CRIT=3.0 \
    CCSL_LIMIT_WARN_MIN=30
assert_eq "line2 CCSL_* alert overrides trigger !" \
    "Opus 4.7(H) 64%! · \$3.40! · 5h 54%! · W 14%" \
    "$(plain_line "$OUT" 2)"

# 3f. Excluded items check
RICH_CACHE=$(mktemp -d "$TMP/richcache.XXXXXX")
RICH_JSON="{\"model\":{\"display_name\":\"Opus 4.7\"},\"effort\":{\"level\":\"high\"},\"workspace\":{\"current_dir\":\"$WT_REPO\",\"git_worktree\":\"my-wt\"},\"pr\":{\"number\":12,\"review_state\":\"approved\"},\"prompt_cache\":{\"warm\":true,\"hit_ratio\":0.65},\"context_window\":{\"used_percentage\":64,\"total_input_tokens\":128000,\"context_window_size\":200000},\"cost\":{\"total_cost_usd\":3.4},\"rate_limits\":{\"spend_limit\":{\"used_percentage\":54,\"used_usd\":271,\"limit_usd\":500,\"resets_at\":0},\"five_hour\":{\"used_percentage\":54,\"resets_at\":0},\"seven_day\":{\"used_percentage\":14,\"resets_at\":0}}}"
run_with_cache "$RICH_CACHE" "$RICH_HOME" "$RICH_JSON" "$OUT" COLUMNS=50
RICH_LC=$(line_count "$OUT")
RICH_PLAIN=$(strip_ansi < "$OUT")
if [ "$RICH_LC" != "2" ]; then
    bad "excluded items: strictly 2 lines and zero omitted tokens" "expected 2 lines, got $RICH_LC"
else
    leaked=""
    for forbidden in "⌥" "wt:" "clean" "files" "#12" "▰" "▱" "/ 200k" "⚡" "warm" "@" "Spend" "✦" "(reset)"; do
        case "$RICH_PLAIN" in
            *"$forbidden"*) leaked="${leaked:+$leaked, }$forbidden" ;;
        esac
    done
    if [ -n "$leaked" ]; then
        bad "excluded items: strictly 2 lines and zero omitted tokens" "leaked forbidden tokens: $leaked"
    else
        ok "excluded items: strictly 2 lines and zero omitted tokens"
    fi
fi

# ============================================================================
# 4. Cross-layout Git cache non-pollution (shared TMPDIR within 5s TTL)
# ============================================================================
WT_JSON="{\"model\":{\"display_name\":\"Opus 4.7\"},\"workspace\":{\"current_dir\":\"$WT_REPO\"}}"

# Direction 1: Full (COLUMNS=200) -> Compact (COLUMNS=50)
SHARED_1=$(mktemp -d "$TMP/shared1.XXXXXX")
run_with_cache "$SHARED_1" "$TMPHOME" "$WT_JSON" "$TMP/d1.full" COLUMNS=200
run_with_cache "$SHARED_1" "$TMPHOME" "$WT_JSON" "$TMP/d1.compact" COLUMNS=50
D1_LC=$(line_count "$TMP/d1.compact")
D1_L1=$(plain_line "$TMP/d1.compact" 1)
D1_PLAIN=$(strip_ansi < "$TMP/d1.compact")
if [ "$D1_LC" != "2" ] || [ "$D1_L1" != "wt-app · ⎇ feat/cache-sync" ]; then
    bad "cache non-pollution: Full -> Compact" "expected 2 lines with Line 1 'wt-app · ⎇ feat/cache-sync', got ${D1_LC} lines and Line 1 '${D1_L1}'"
else
    case "$D1_PLAIN" in
        *"⌥"*|*"wt:"*|*"files"*) bad "cache non-pollution: Full -> Compact" "Full git tokens leaked into Compact output" ;;
        *) ok "cache non-pollution: Full -> Compact" ;;
    esac
fi

# Direction 2: Compact (COLUMNS=50) -> Full (COLUMNS=200)
SHARED_2=$(mktemp -d "$TMP/shared2.XXXXXX")
run_with_cache "$SHARED_2" "$TMPHOME" "$WT_JSON" "$TMP/d2.compact" COLUMNS=50
run_with_cache "$SHARED_2" "$TMPHOME" "$WT_JSON" "$TMP/d2.full" COLUMNS=200
D2_COMPACT_LC=$(line_count "$TMP/d2.compact")
D2_FULL_LC=$(line_count "$TMP/d2.full")
D2_FULL_L2=$(plain_line "$TMP/d2.full" 2)
if [ "$D2_COMPACT_LC" != "2" ]; then
    bad "cache non-pollution: Compact -> Full" "Compact warm-up expected 2 lines, got $D2_COMPACT_LC"
elif [ "$D2_FULL_LC" != "4" ]; then
    bad "cache non-pollution: Compact -> Full" "Full follow-up expected 4 lines, got $D2_FULL_LC"
else
    case "$D2_FULL_L2" in
        *"⌥ wt:wt-app"*"⎇ feat/cache-sync"*"± 1 files"*)
            ok "cache non-pollution: Compact -> Full" ;;
        *)
            bad "cache non-pollution: Compact -> Full" "Full Line 2 missing worktree/branch/dirty info: '$D2_FULL_L2'" ;;
    esac
fi

printf '\n%d pass, %d fail\n' "$pass" "$fails"
[ "$fails" -eq 0 ]
