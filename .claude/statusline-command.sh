#!/usr/bin/env bash
# Claude Code statusline — Catppuccin Macchiato, left/right powerline.
# No `set -e`: a failed optional segment must never blank the whole line.
set -u
umask 077

# Without a UTF-8 locale bash counts bytes, which breaks the width math.
case "${LC_ALL:-${LC_CTYPE:-${LANG:-}}}" in
  *[Uu][Tt][Ff]-8*|*[Uu][Tt][Ff]8*) ;;
  *) export LC_ALL=en_US.UTF-8 ;;
esac

input=$(cat)

if ! command -v jq >/dev/null 2>&1; then
  printf '%s (jq missing)' "${PWD##*/}"
  exit 0
fi

US=$'\037'
esc=$'\033'

is_int() { [[ ${1:-} =~ ^[0-9]+$ ]]; }

now=$(date +%s 2>/dev/null)
is_int "$now" || now=0

# ── JSON (single jq call; unit separator keeps empty fields intact) ──
fields=$(printf '%s' "$input" | jq -r '
  [ (.workspace.current_dir // .cwd // ""),
    (.model.id // ""),
    (.model.display_name // .model.id // ""),
    (.context_window.context_window_size // ""),
    (.context_window.total_input_tokens // ""),
    (.effort.level // ""),
    (.workspace.git_worktree // ""),
    (.rate_limits.five_hour.used_percentage // ""),
    (.rate_limits.five_hour.resets_at // ""),
    (.rate_limits.seven_day.used_percentage // ""),
    (.rate_limits.seven_day.resets_at // ""),
    (.pr.number // ""),
    (.pr.kind // ""),
    (.pr.review_state // "")
  ] | map(tostring) | join("\u001f")' 2>/dev/null) || fields=""

cwd="" model_id="" model="" win="" in_tokens="" effort="" git_worktree=""
rl5="" rl5_reset="" rl7="" rl7_reset="" pr_num="" pr_kind="" pr_state=""
IFS=$US read -r cwd model_id model win in_tokens effort git_worktree \
  rl5 rl5_reset rl7 rl7_reset pr_num pr_kind pr_state <<<"$fields"
[ -n "$cwd" ] || cwd=$PWD

# ── Palette (Catppuccin Macchiato) ───────────────────────────
defcolor() {
  if [ -n "${NO_COLOR:-}" ]; then
    printf -v "F_$1" '%s' ""
    printf -v "B_$1" '%s' ""
  else
    printf -v "F_$1" '%s[38;2;%sm' "$esc" "$2"
    printf -v "B_$1" '%s[48;2;%sm' "$esc" "$2"
  fi
}
defcolor mantle "30;32;48"
defcolor surface0 "54;58;79"
defcolor blue "138;173;244"
defcolor green "166;218;149"
defcolor mauve "198;160;246"
defcolor lavender "183;189;248"
defcolor peach "245;169;127"
defcolor red "237;135;150"
defcolor teal "139;213;202"
defcolor pink "245;189;230"
defcolor sky "145;215;227"
defcolor overlay "110;115;141"
defcolor sub "165;173;203"

if [ -n "${NO_COLOR:-}" ]; then
  rst=""; bold=""; unbold=""
  sep_r="|"; sep_l="|"
  # Powerline end caps only make sense as colored wedges; plain pipes there are noise.
  caps=0
else
  caps=1
  rst="${esc}[0m"; bold="${esc}[1m"; unbold="${esc}[22m"
  printf -v sep_r '\356\202\260'
  printf -v sep_l '\356\202\262'
fi

# Edge padding inside each segment and the gap between distinct items in one;
# single spaces read cramped next to Nerd Font glyphs.
E="  "; G="  "

# Nerd Font glyphs, all single-column. Emoji are avoided because terminals
# render them two columns wide, which skews right-alignment.
printf -v ic_dir    '\357\201\273'
printf -v ic_branch '\356\202\240'
printf -v ic_stash  '\357\206\207'
printf -v ic_clock  '\357\200\227'
printf -v ic_bolt   '\357\203\247'
printf -v ic_rl     '\357\211\224'
printf -v ic_tag    '\363\260\223\271'
printf -v ic_ctx    '\363\260\212\240'
printf -v ic_model  '\363\260\247\221'

# ── Helpers ──────────────────────────────────────────────────
# fmt_tokens N VAR: rounds K, and promotes ~1M to "1.0M" rather than "1000K".
fmt_tokens() {
  local t=$1 k d
  if [ "$t" -ge 1000 ]; then
    k=$(( (t + 500) / 1000 ))
    if [ "$k" -ge 1000 ]; then
      d=$(( (t + 50000) / 100000 ))
      printf -v "$2" '%d.%dM' $((d / 10)) $((d % 10))
    else
      printf -v "$2" '%dK' "$k"
    fi
  else
    printf -v "$2" '%s' "$t"
  fi
}

# fmt_duration SECONDS VAR
fmt_duration() {
  local s=$1 d h m
  d=$((s / 86400)); h=$(( (s % 86400) / 3600 )); m=$(( (s % 3600) / 60 ))
  if [ "$d" -gt 0 ]; then printf -v "$2" '%dd%dh' "$d" "$h"
  elif [ "$h" -gt 0 ]; then printf -v "$2" '%dh%02dm' "$h" "$m"
  elif [ "$m" -gt 0 ]; then printf -v "$2" '%dm' "$m"
  else printf -v "$2" '%s' '<1m'
  fi
}

# Mirrors Claude Code's rules for the compact window: bare tokens or k/M
# suffix, clamped to 100k..1M; anything else (including "auto") is ignored.
parse_window() {
  PW=""
  local v=${1:-} n re='^([0-9]{1,12})([kKmM]?)$'
  [[ $v =~ $re ]] || return 1
  n=$((10#${BASH_REMATCH[1]}))
  case "${BASH_REMATCH[2]}" in
    k|K) n=$((n * 1000)) ;;
    m|M) n=$((n * 1000000)) ;;
  esac
  [ "$n" -lt 100000 ] && n=100000
  [ "$n" -gt 1000000 ] && n=1000000
  PW=$n
}

# ── Compaction window ────────────────────────────────────────
# Precedence matches Claude Code: env var, then per-model setting, then the
# top-level setting, then the built-in default.
settings="${CLAUDE_CONFIG_DIR:-${HOME:-}/.claude}/settings.json"
compact=""
if parse_window "${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-}"; then
  compact=$PW
elif [ -r "$settings" ]; then
  s=$(jq -r --arg m "${model_id%%\[*}" '
    [ (.modelSettings[$m].autoCompactWindow // ""),
      (.autoCompactWindow // "") ] | map(tostring) | join("\u001f")' "$settings" 2>/dev/null) || s=""
  s_model="" s_top=""
  IFS=$US read -r s_model s_top <<<"$s"
  if parse_window "$s_model"; then compact=$PW
  elif parse_window "$s_top"; then compact=$PW
  fi
fi
if [ -z "$compact" ] && is_int "$win" && [ "$win" -gt 0 ]; then
  # Native-1M models compact slightly below the limit; smaller ones at the limit.
  if [ "$win" -ge 1000000 ]; then compact=967000; else compact=$win; fi
fi
eff=$compact
if [ -n "$eff" ] && is_int "$win" && [ "$win" -gt 0 ] && [ "$eff" -gt "$win" ]; then
  eff=$win
fi

# Always rendered: missing data shows "--" so the segment never vanishes.
ctx_pct=0; t_used="--"; pct_txt="--"
if is_int "$in_tokens"; then
  fmt_tokens "$in_tokens" t_used
  if is_int "$eff" && [ "$eff" -gt 0 ]; then
    ctx_pct=$(( (in_tokens * 100 + eff / 2) / eff ))
    [ "$ctx_pct" -gt 100 ] && ctx_pct=100
    pct_txt="${ctx_pct}%"
  fi
fi
ctx_label="${t_used} · ${pct_txt}"

# ── Git (one porcelain call, cached ~5s per directory) ───────
g_in=0 g_branch="" g_oid="" g_ahead=0 g_behind=0 g_staged=0 g_unstaged=0
g_untracked=0 g_conflicts=0 g_stash=0 g_tag="" g_epoch="" g_state=""

gather_git() {
  [ -n "$cwd" ] || return 0
  local h cache c_gen out head gdirs gd gcommon n v
  h=$(printf '%s' "$cwd" | cksum | cut -d' ' -f1)
  cache="${TMPDIR:-/tmp}/claude-statusline-git-${UID:-0}-${h}"

  if [ -r "$cache" ]; then
    IFS=$US read -r c_gen g_in g_branch g_oid g_ahead g_behind g_staged g_unstaged \
      g_untracked g_conflicts g_stash g_tag g_epoch g_state < "$cache"
    if is_int "$c_gen" && [ "$now" -ge "$c_gen" ] && [ $((now - c_gen)) -le 5 ]; then
      git_sanitize
      return 0
    fi
  fi

  g_in=0 g_branch="" g_oid="" g_ahead=0 g_behind=0 g_staged=0 g_unstaged=0
  g_untracked=0 g_conflicts=0 g_stash=0 g_tag="" g_epoch="" g_state=""

  if out=$(git --no-optional-locks -C "$cwd" status --porcelain=v2 --branch 2>/dev/null); then
    g_in=1
    IFS=$US read -r head g_oid g_ahead g_behind g_staged g_unstaged g_untracked g_conflicts \
      < <(printf '%s\n' "$out" | awk '
        /^# branch\.oid /  { oid = $3 }
        /^# branch\.head / { head = $3 }
        /^# branch\.ab /   { a = $3; b = $4; sub(/^\+/, "", a); sub(/^-/, "", b) }
        /^[12] /           { if (substr($2, 1, 1) != ".") s++; if (substr($2, 2, 1) != ".") m++ }
        /^u /              { c++ }
        /^\? /             { u++ }
        END { printf "%s\037%s\037%d\037%d\037%d\037%d\037%d\037%d\n", head, oid, a+0, b+0, s+0, m+0, u+0, c+0 }')
    if [ "$head" = "(detached)" ]; then
      g_branch="detached@${g_oid:0:7}"
    else
      g_branch=$head
    fi
    [ -n "$g_branch" ] || g_branch="HEAD"

    gdirs=$(git --no-optional-locks -C "$cwd" rev-parse --absolute-git-dir --git-common-dir 2>/dev/null)
    gd=${gdirs%%$'\n'*}
    gcommon=${gdirs#*$'\n'}
    case "$gcommon" in /*) ;; *) gcommon="$cwd/$gcommon" ;; esac

    if [ -f "$gcommon/logs/refs/stash" ]; then
      n=$(wc -l < "$gcommon/logs/refs/stash" 2>/dev/null)
      g_stash=$(( ${n:-0} + 0 ))
    fi

    if [ -n "$gd" ]; then
      if [ -d "$gd/rebase-merge" ] || [ -d "$gd/rebase-apply" ]; then g_state="rebase"
      elif [ -f "$gd/MERGE_HEAD" ]; then g_state="merge"
      elif [ -f "$gd/CHERRY_PICK_HEAD" ]; then g_state="cherry"
      fi
    fi

    # An unborn branch has no commit to tag or date.
    if [ "$g_oid" != "(initial)" ]; then
      g_tag=$(git --no-optional-locks -C "$cwd" tag --points-at HEAD 2>/dev/null | head -1)
      g_epoch=$(git --no-optional-locks -C "$cwd" log -1 --format=%ct 2>/dev/null)
    fi
  fi

  # Atomic replace so a concurrent render never reads a half-written cache.
  printf '%s\n' "${now}${US}${g_in}${US}${g_branch}${US}${g_oid}${US}${g_ahead}${US}${g_behind}${US}${g_staged}${US}${g_unstaged}${US}${g_untracked}${US}${g_conflicts}${US}${g_stash}${US}${g_tag}${US}${g_epoch}${US}${g_state}" \
    > "$cache.$$" 2>/dev/null && mv -f "$cache.$$" "$cache" 2>/dev/null
  git_sanitize
  return 0
}

git_sanitize() {
  local n v
  for n in ahead behind staged unstaged untracked conflicts stash; do
    v="g_$n"
    is_int "${!v}" || printf -v "$v" '%s' 0
  done
  [ "$g_in" = 1 ] || g_in=0
}

gather_git

time_ago=""
if is_int "$g_epoch" && [ "$now" -gt 0 ] && [ "$now" -ge "$g_epoch" ]; then
  d=$((now - g_epoch))
  if [ "$d" -ge 86400 ]; then time_ago="$((d / 86400))d"
  elif [ "$d" -ge 3600 ]; then time_ago="$((d / 3600))h"
  elif [ "$d" -ge 60 ]; then time_ago="$((d / 60))m"
  fi
fi

# ── Segment model ────────────────────────────────────────────
S_side=(); S_B=(); S_F=(); S_txt=(); S_w=()
nl=0; nr=0; cur_t=""; cur_p=""; lvl=0

seg_start() { cur_t=""; cur_p=""; }
# cur_p mirrors the visible text so width never has to parse escapes.
seg_part() { cur_t+="$1$2"; cur_p+="$2"; }
# Backgrounds alternate per side so adjacent segments stay distinguishable
# whichever optional segments are present.
seg_end() {
  local side=$1 n bB bF
  if [ "$side" = L ]; then n=$nl; nl=$((nl + 1)); else n=$nr; nr=$((nr + 1)); fi
  if [ $((n % 2)) -eq 0 ]; then bB=$B_surface0; bF=$F_surface0; else bB=$B_mantle; bF=$F_mantle; fi
  S_side+=("$side"); S_B+=("$bB"); S_F+=("$bF"); S_txt+=("$cur_t"); S_w+=("${#cur_p}")
}

# Appends one rate-limit window to the open segment when it is >= 70%.
# The reset timer is shown only when it is actionable: the limit will be hit
# before the window resets at the current pace, or it is nearly exhausted.
rl_part() {
  local label=$1 pct=$2 reset=$3 len=$4 u c endc="" remaining elapsed ttl show=0 t="" re='^[0-9]+(\.[0-9]+)?$'
  [[ $pct =~ $re ]] || return 0
  u=$((10#${pct%%.*}))
  [ "$u" -ge 70 ] || return 0
  if [ "$u" -ge 95 ]; then c="${bold}${F_red}"; endc=$unbold
  elif [ "$u" -ge 85 ]; then c=$F_red
  else c=$F_peach
  fi
  if [ "$lvl" -lt 2 ] && is_int "$reset" && [ "$now" -gt 0 ]; then
    remaining=$((reset - now))
    if [ "$remaining" -gt 0 ]; then
      if [ "$u" -ge 95 ]; then
        show=1
      elif [ "$remaining" -le "$len" ]; then
        elapsed=$((len - remaining))
        if [ "$elapsed" -gt 0 ]; then
          ttl=$(( (100 - u) * elapsed / u ))
          [ "$ttl" -lt "$remaining" ] && show=1
        fi
      fi
      if [ "$show" -eq 1 ]; then
        fmt_duration "$remaining" t
        t=" · ${t}"
      fi
    fi
  fi
  if [ -z "$cur_p" ]; then seg_part "$c" "${E}${ic_rl} "; else seg_part "$c" "${G}"; fi
  seg_part "$c" "${label} ${u}%${t}"
  cur_t+="$endc"
}

# Degradation levels (each includes the previous):
#  1 drop tag+age   2 drop reset timers   3 drop stash/sync/worktree
#  4 drop PR        5 basename-only dir   6 branch <=16
#  7 branch <=10, drop effort   8 drop rate limits   9 drop model
build_all() {
  S_side=(); S_B=(); S_F=(); S_txt=(); S_w=()
  nl=0; nr=0
  local short rest p1 bname maxb pc c label cg

  short=$cwd
  if [ -n "${HOME:-}" ] && { [ "$cwd" = "$HOME" ] || [[ $cwd == "$HOME"/* ]]; }; then
    short="~${cwd#"$HOME"}"
  fi
  if [ "$lvl" -ge 5 ]; then
    short=${short##*/}
    [ -n "$short" ] || short="/"
  elif [[ $short == */*/* ]]; then
    rest=${short%/*}; p1=${rest##*/}
    short="…/${p1}/${short##*/}"
  fi
  if [ -n "$cwd" ]; then
    seg_start; seg_part "$F_blue" "${E}${ic_dir} ${short}${E}"; seg_end L
  fi

  if [ "$g_in" = 1 ]; then
    maxb=999
    if [ "$lvl" -ge 7 ]; then maxb=10; elif [ "$lvl" -ge 6 ]; then maxb=16; fi
    bname=$g_branch
    if [ "${#bname}" -gt "$maxb" ]; then bname="${bname:0:$((maxb - 1))}…"; fi

    seg_start
    seg_part "$F_green" "${E}${ic_branch} ${bname}"
    if [ "$lvl" -lt 3 ] && [ -n "$git_worktree" ] && [ "$git_worktree" != "$g_branch" ]; then
      seg_part "$F_sub" "${G}wt:${git_worktree}"
    fi
    # Counts read as one group: wide gap before it, single spaces within.
    cg=$G
    [ "$g_staged" -gt 0 ]    && { seg_part "$F_green" "${cg}+${g_staged}"; cg=" "; }
    [ "$g_unstaged" -gt 0 ]  && { seg_part "$F_peach" "${cg}~${g_unstaged}"; cg=" "; }
    [ "$g_untracked" -gt 0 ] && { seg_part "$F_sky" "${cg}?${g_untracked}"; cg=" "; }
    [ "$g_conflicts" -gt 0 ] && seg_part "$F_red" "${cg}!${g_conflicts}"
    if [ "$lvl" -lt 3 ]; then
      [ "$g_stash" -gt 0 ]  && seg_part "$F_green" "${G}${ic_stash} ${g_stash}"
      [ "$g_ahead" -gt 0 ]  && seg_part "$F_green" "${G}↑${g_ahead}"
      [ "$g_behind" -gt 0 ] && seg_part "$F_green" " ↓${g_behind}"
    fi
    if [ "$lvl" -lt 1 ] && [ -n "$g_tag" ]; then
      seg_part "$F_green" "${G}${ic_tag} ${g_tag}"
    fi
    case "$g_state" in
      rebase) seg_part "$F_red" "${G}REBASING" ;;
      merge)  seg_part "$F_red" "${G}MERGING" ;;
      cherry) seg_part "$F_red" "${G}CHERRY-PICK" ;;
    esac
    if [ "$lvl" -lt 1 ] && [ -n "$time_ago" ]; then
      seg_part "$F_green" "${G}${ic_clock} ${time_ago}"
    fi
    seg_part "$F_green" "${E}"
    seg_end L
  fi

  if [ "$lvl" -lt 4 ] && is_int "$pr_num"; then
    case "$pr_state" in
      approved)          pc=$F_green ;;
      pending)           pc=$F_peach ;;
      changes_requested) pc=$F_red ;;
      draft)             pc=$F_overlay ;;
      *)                 pc=$F_sub ;;
    esac
    if [ "$pr_kind" = mr ]; then label="MR !${pr_num}"; else label="PR #${pr_num}"; fi
    seg_start; seg_part "$pc" "${E}${label}${E}"; seg_end L
  fi

  # Never gated by $lvl: context is the last thing to give up space.
  if [ "$ctx_pct" -ge 80 ]; then c=$F_red
  elif [ "$ctx_pct" -ge 50 ]; then c=$F_peach
  else c=$F_lavender
  fi
  seg_start; seg_part "$c" "${E}${ic_ctx} ${ctx_label}${E}"; seg_end L

  if [ "$lvl" -lt 9 ] && [ -n "$model" ]; then
    seg_start
    seg_part "$F_mauve" "${E}${ic_model} ${model}"
    if [ "$lvl" -lt 7 ] && [ -n "$effort" ]; then
      case "$effort" in
        low)    seg_part "$F_overlay" "${G}${ic_bolt} low" ;;
        medium) seg_part "$F_teal" "${G}${ic_bolt} med" ;;
        high)   seg_part "$F_mauve" "${G}${ic_bolt} high" ;;
        xhigh)  seg_part "$F_pink" "${G}${ic_bolt} xhigh" ;;
        max)    seg_part "$F_red" "${G}${ic_bolt} max" ;;
        *)      seg_part "$F_sub" "${G}${ic_bolt} ${effort}" ;;
      esac
    fi
    seg_part "$F_mauve" "${E}"
    seg_end R
  fi

  if [ "$lvl" -lt 8 ]; then
    seg_start
    rl_part "5h" "$rl5" "$rl5_reset" 18000
    rl_part "7d" "$rl7" "$rl7_reset" 604800
    if [ -n "$cur_p" ]; then
      seg_part "$F_sub" "${E}"
      seg_end R
    fi
  fi
}

measure() {
  local i=0 n=${#S_side[@]} lcount=0
  lw=0; rw=0
  while [ "$i" -lt "$n" ]; do
    if [ "${S_side[$i]}" = L ]; then
      lw=$((lw + S_w[$i]))
      [ "$lcount" -gt 0 ] && lw=$((lw + 1))
      lcount=$((lcount + 1))
    else
      rw=$((rw + 1 + S_w[$i]))
    fi
    i=$((i + 1))
  done
  [ "$lcount" -gt 0 ] && lw=$((lw + 1))
  return 0
}

# Claude Code exports COLUMNS; it reserves 4 columns for its own spacing.
cols=${COLUMNS:-}
if ! is_int "$cols" || [ "$cols" -le 0 ]; then
  cols=$(tput cols 2>/dev/null)
  is_int "$cols" && [ "$cols" -gt 0 ] || cols=120
fi
max_width=$((cols - 4))
[ "$max_width" -lt 20 ] && max_width=20

lw=0; rw=0
while :; do
  build_all
  measure
  total=$((lw + rw))
  [ "$lw" -gt 0 ] && [ "$rw" -gt 0 ] && total=$((total + 1))
  [ "$total" -le "$max_width" ] && break
  [ "$lvl" -ge 9 ] && break
  lvl=$((lvl + 1))
done

# ── Render ───────────────────────────────────────────────────
i=0; n=${#S_side[@]}; first=1; prevF=""; left_out=""; right_out=""
while [ "$i" -lt "$n" ]; do
  if [ "${S_side[$i]}" = L ]; then
    if [ "$first" -eq 1 ]; then
      left_out+="${S_B[$i]}${S_txt[$i]}"
    else
      left_out+="${S_B[$i]}${prevF}${sep_r}${S_txt[$i]}"
    fi
    prevF=${S_F[$i]}; first=0
  else
    if [ "$caps" -eq 1 ] || [ -n "$right_out" ]; then
      right_out+="${S_F[$i]}${sep_l}${S_B[$i]}${S_txt[$i]}"
    else
      right_out+="${S_B[$i]}${S_txt[$i]}"
    fi
  fi
  i=$((i + 1))
done
[ "$first" -eq 0 ] && [ "$caps" -eq 1 ] && left_out+="${rst}${prevF}${sep_r}${rst}"
[ -n "$right_out" ] && right_out+="$rst"

pad=0
if [ -n "$right_out" ]; then
  pad=$((max_width - lw - rw))
  [ "$pad" -lt 1 ] && pad=1
fi
printf -v padding '%*s' "$pad" ""
# %s, not %b: branch names may contain backslashes.
printf '%s%s%s' "$left_out" "$padding" "$right_out"
exit 0
