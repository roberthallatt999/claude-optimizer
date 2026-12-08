#!/usr/bin/env bash
#
# statusline.sh — a Claude Code status line that shows what prompt caching is doing.
#
# Claude Code pipes one JSON object per refresh to the configured statusLine command. This prints
# a single line from it:
#
#   Opus · my-site · main | ctx 23% | cache 91% warm 1h | high | $0.55
#
#   ctx     context used, as a share of the auto-compact window (context_window.used_percentage)
#   cache   share of input tokens served from the prompt cache this session, whether the cached
#           prefix is still warm or has gone cold (prompt_cache.hit_ratio / warm / ttl), and
#           "miss: <cause>" after a miss Claude Code could explain (tools changed, model switch…)
#   effort  the session's effort level, when Claude Code reports one
#   $       estimated session cost at list price (cost.total_cost_usd)
#
# Fields appear only when Claude Code sends them, so the line stays correct on older versions
# (prompt_cache needs Claude Code 2.1.251). Requires jq. Installed into ~/.claude/settings.json by
# scripts/install-statusline.sh; a project's .claude/settings.json statusLine takes precedence.
#
# Colours: context turns yellow at 60% and red at 85%; a cold cache is dimmed.

set -u

input="$(cat)"
command -v jq >/dev/null 2>&1 || { printf 'statusline: jq not found\n'; exit 0; }

# One jq pass. Fields are joined with the unit separator (0x1f): bash's read collapses runs of
# tabs or spaces, which would shift every field after an empty one.
IFS=$'\x1f' read -r model dir branch ctx hit warm ttl cause effort cost < <(
  printf '%s' "$input" | jq -r '[
    (.model.display_name // .model.id // ""),
    ((.workspace.current_dir // .cwd // "") | split("/") | last // ""),
    (.workspace.git_worktree // .worktree.branch // ""),
    ((.context_window.used_percentage // "") | tostring),
    ((.prompt_cache.hit_ratio // "") | tostring),
    (if .prompt_cache.warm == null then "" else (.prompt_cache.warm | tostring) end),
    (.prompt_cache.ttl // ""),
    ((.prompt_cache.last_miss_cause.causes // []) | join("+")),
    (.effort.level // ""),
    ((.cost.total_cost_usd // "") | tostring)
  ] | join("\u001f")' 2>/dev/null
)

# Claude Code renders ANSI colours in the status line (stdout isn't a terminal there).
# NO_COLOR turns them off.
if [[ -z "${NO_COLOR:-}" ]]; then
  DIM=$'\033[2m'; YEL=$'\033[33m'; RED=$'\033[31m'; GRN=$'\033[32m'; NC=$'\033[0m'
else
  DIM=''; YEL=''; RED=''; GRN=''; NC=''
fi

out="${model:-Claude}"
[[ -n "${dir:-}" ]] && out+=" · $dir"
[[ -n "${branch:-}" ]] && out+=" · $branch"

if [[ -n "${ctx:-}" && "$ctx" != null ]]; then
  pct="${ctx%%.*}"
  colour=''
  if [[ "$pct" =~ ^[0-9]+$ ]]; then
    if ((pct >= 85)); then colour="$RED"; elif ((pct >= 60)); then colour="$YEL"; fi
  fi
  out+=" | ${colour}ctx ${pct}%${NC}"
fi

if [[ -n "${hit:-}" && "$hit" != null ]]; then
  hitpct="$(awk -v h="$hit" 'BEGIN { printf "%d", h * 100 + 0.5 }')"
  state=""
  if [[ "${warm:-}" == true ]]; then state=" ${GRN}warm${NC}"; elif [[ "${warm:-}" == false ]]; then state=" ${DIM}cold${NC}"; fi
  [[ -n "${ttl:-}" && "$ttl" != null ]] && state+=" ${DIM}${ttl}${NC}"
  out+=" | cache ${hitpct}%${state}"
  [[ -n "${cause:-}" ]] && out+=" ${DIM}miss: ${cause//_/ }${NC}"
fi

[[ -n "${effort:-}" && "$effort" != null ]] && out+=" | $effort"

if [[ -n "${cost:-}" && "$cost" != null ]]; then
  out+=" | $(awk -v c="$cost" 'BEGIN { printf "$%.2f", c }')"
fi

printf '%s\n' "$out"
