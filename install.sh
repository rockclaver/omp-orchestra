#!/bin/sh
# omp-orchestra — tiered model orchestration for Oh My Pi (omp)
#
# Concrete model ids live only in the frontier_a, frontier_b, strong_a,
# strong_b, worker_a, worker_b, executor_a, executor_b, tester, scout, and
# micro tiers below.
# To adopt a new model, edit one tier line instead of every functional role.
# Fallback chains must remain concrete: omp does not accept @aliases there,
# and an unknown entry silently breaks the role.
#
# Applies every setting through `omp config set` (schema-validated), leaving
# unrelated settings untouched. Existing config.yml is backed up first.
set -eu

say()  { printf '%s\n' "$*"; }
fail() { printf 'error: %s\n' "$*" >&2; exit 1; }

PRINT=0
PROFILE="${OMP_ORCHESTRA_PROFILE:-claude}"
PROFILE_ARG=0
for ARG in "$@"; do
  case "$ARG" in
    --print)
      PRINT=1
      ;;
    --print-extension)
      PRINT=2
      ;;
    --print-rule)
      PRINT=3
      ;;
    claude|codex|anthropic)
      [ "$PROFILE_ARG" -eq 0 ] || fail "multiple profiles specified"
      PROFILE="$ARG"
      PROFILE_ARG=1
      ;;
    *)
      fail "unknown profile '$ARG' (valid: claude, codex, anthropic)"
      ;;
  esac
done

case "$PROFILE" in
  claude|codex|anthropic) ;;
  *) fail "unknown profile '$PROFILE' (valid: claude, codex, anthropic)" ;;
esac

if [ "$PRINT" -eq 0 ]; then
  command -v omp >/dev/null 2>&1 || fail "omp is not installed (or not on PATH).
Install Oh My Pi first, then re-run this script."
fi

# ── Tier table ────────────────────────────────────────────────────────────────
ANTH_FRONTIER="anthropic/claude-fable-5-1, anthropic/claude-opus-5-5"
ANTH_STRONG="anthropic/claude-sonnet-5-5"
ANTH_CHAIN_FRONTIER='["openrouter/deepseek/deepseek-v4-pro"]'
ANTH_CHAIN_STRONG='["openrouter/deepseek/deepseek-v4-pro"]'
OAI_FRONTIER="openai-codex/gpt-6-luna, openai-codex/gpt-5.6-luna"
OAI_STRONG="openai-codex/gpt-6-luna"
OAI_CHAIN_FRONTIER='["openai-codex/gpt-5.6-luna","openrouter/deepseek/deepseek-v4-pro"]'
OAI_CHAIN_STRONG='["openai-codex/gpt-5.6-luna","openrouter/deepseek/deepseek-v4-pro"]'

case "$PROFILE" in
  claude)
    SIDE_A_FRONTIER="$ANTH_FRONTIER"
    SIDE_A_STRONG="$ANTH_STRONG"
    SIDE_A_CHAIN_FRONTIER="$ANTH_CHAIN_FRONTIER"
    SIDE_A_CHAIN_STRONG="$ANTH_CHAIN_STRONG"
    SIDE_B_FRONTIER="$OAI_FRONTIER"
    SIDE_B_STRONG="$OAI_STRONG"
    SIDE_B_CHAIN_FRONTIER="$OAI_CHAIN_FRONTIER"
    SIDE_B_CHAIN_STRONG="$OAI_CHAIN_STRONG"
    ;;
  codex)
    SIDE_A_FRONTIER="$OAI_FRONTIER"
    SIDE_A_STRONG="$OAI_STRONG"
    SIDE_A_CHAIN_FRONTIER="$OAI_CHAIN_FRONTIER"
    SIDE_A_CHAIN_STRONG="$OAI_CHAIN_STRONG"
    SIDE_B_FRONTIER="$ANTH_FRONTIER"
    SIDE_B_STRONG="$ANTH_STRONG"
    SIDE_B_CHAIN_FRONTIER="$ANTH_CHAIN_FRONTIER"
    SIDE_B_CHAIN_STRONG="$ANTH_CHAIN_STRONG"
    ;;
  anthropic)
    # Single-vendor: no cross-vendor review is possible, so the reviewer side
    # starts on a different Claude model than the planner side instead.
    SIDE_A_FRONTIER="$ANTH_FRONTIER"
    SIDE_A_STRONG="$ANTH_STRONG"
    SIDE_A_CHAIN_FRONTIER='["anthropic/claude-sonnet-5-5"]'
    SIDE_A_CHAIN_STRONG='["anthropic/claude-haiku-4-5"]'
    SIDE_B_FRONTIER="anthropic/claude-opus-5-5, anthropic/claude-fable-5-1"
    SIDE_B_STRONG="$ANTH_STRONG"
    SIDE_B_CHAIN_FRONTIER='["anthropic/claude-sonnet-5-5"]'
    SIDE_B_CHAIN_STRONG='["anthropic/claude-haiku-4-5"]'
    ;;
esac

# Shared worker pool. The worker-pool extension written below alternates each
# pooled spawn between an Anthropic-first lane (_a) and an OpenAI-first lane
# (_b): four parallel `task` spawns run two Sonnet 5.5 and two GPT-6 Luna
# workers, and `sonic` executors alternate Haiku and GPT-6 Luna. Without the
# extension every spawn takes lane _a. The anthropic profile puts both lanes
# on Claude.
# A subagent whose alias expands to several models falls back only through the
# rest of that list; retry.fallbackChains.<role> is not consulted. Keep each
# lane's full fallback sequence inline.
WORKER_A="anthropic/claude-sonnet-5-5, openai-codex/gpt-6-luna, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-pro, openrouter/deepseek/deepseek-v4-flash"
WORKER_B="openai-codex/gpt-6-luna, anthropic/claude-sonnet-5-5, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-pro, openrouter/deepseek/deepseek-v4-flash"
EXECUTOR_A="anthropic/claude-haiku-4-5, openai-codex/gpt-6-luna, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-flash"
EXECUTOR_B="openai-codex/gpt-6-luna, anthropic/claude-haiku-4-5, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-flash"
TESTER="anthropic/claude-sonnet-5-5, openai-codex/gpt-6-luna"
SCOUT="openai-codex/gpt-6-luna, anthropic/claude-haiku-4-5"
MICRO="openai-codex/gpt-6-luna, anthropic/claude-haiku-4-5"
CHAIN_SMOL='["openai-codex/gpt-5.6-luna","openrouter/deepseek/deepseek-v4-flash"]'
CHAIN_TINY='["openai-codex/gpt-5.6-luna","openrouter/deepseek/deepseek-v4-flash"]'
CHAIN_COMMIT='["openai-codex/gpt-5.6-luna","openrouter/deepseek/deepseek-v4-flash"]'
CHAIN_VISION='["anthropic/claude-sonnet-5-5","openrouter/deepseek/deepseek-v4-pro"]'
V_MODEL_PROVIDER_ORDER='["anthropic","openai-codex","openrouter"]'
if [ "$PROFILE" = anthropic ]; then
  WORKER_A="anthropic/claude-sonnet-5-5, anthropic/claude-haiku-4-5"
  WORKER_B="$WORKER_A"
  EXECUTOR_A="anthropic/claude-haiku-4-5, anthropic/claude-haiku-5-5"
  EXECUTOR_B="$EXECUTOR_A"
  TESTER="anthropic/claude-sonnet-5-5, anthropic/claude-haiku-4-5"
  SCOUT="anthropic/claude-haiku-4-5"
  MICRO="anthropic/claude-haiku-4-5"
  CHAIN_SMOL='["anthropic/claude-haiku-5-5"]'
  CHAIN_TINY='["anthropic/claude-haiku-5-5"]'
  CHAIN_COMMIT='["anthropic/claude-haiku-5-5"]'
  CHAIN_VISION='["anthropic/claude-haiku-4-5"]'
  V_MODEL_PROVIDER_ORDER='["anthropic"]'
fi

# Build each config value once. Keep JSON compact: --print is a machine contract.
V_MODEL_ROLES='{"frontier_a":"'"$SIDE_A_FRONTIER"'","frontier_b":"'"$SIDE_B_FRONTIER"'","strong_a":"'"$SIDE_A_STRONG"'","strong_b":"'"$SIDE_B_STRONG"'","worker_a":"'"$WORKER_A"'","worker_b":"'"$WORKER_B"'","executor_a":"'"$EXECUTOR_A"'","executor_b":"'"$EXECUTOR_B"'","tester":"'"$TESTER"'","scout":"'"$SCOUT"'","micro":"'"$MICRO"'","default":"@strong_a:medium","plan":"@frontier_a:high","slow":"@frontier_b:xhigh","advisor":"@strong_b:high","task":"@worker_a:medium","smol":"@scout","tiny":"@micro","commit":"@micro","designer":"@strong_a:medium","vision":"@strong_a"}'
V_DEFAULT_THINKING_LEVEL='auto'
V_CHAINS='{"default":'"$SIDE_A_CHAIN_STRONG"',"designer":'"$SIDE_A_CHAIN_STRONG"',"plan":'"$SIDE_A_CHAIN_FRONTIER"',"slow":'"$SIDE_B_CHAIN_FRONTIER"',"advisor":'"$SIDE_B_CHAIN_STRONG"',"smol":'"$CHAIN_SMOL"',"tiny":'"$CHAIN_TINY"',"commit":'"$CHAIN_COMMIT"',"vision":'"$CHAIN_VISION"'}'
V_USAGE_AWARE_FALLBACK='true'
V_USAGE_RESERVE_PCT='10'
V_USAGE_RESERVE_POLICY='auto'
V_ADVISOR_ENABLED='true'
V_ADVISOR_SYNC_BACKLOG='3'
V_TASK_AGENT_MODEL_OVERRIDES='{"Tester":"@tester:medium","sonic":"@executor_a:medium"}'
V_TASK_SHOW_RESOLVED_MODEL_BADGE='true'
V_TASK_ENABLE_LSP='true'
V_TASK_EAGER='preferred'
# The bundled `default` personality tells the main session to assume a
# technical reader and write in fragments, which fights the plain-language
# rule below. Subagents always run with no personality.
V_PERSONALITY='none'

# Pool routing lives in omp's before_subagent_spawn hook. POOLS maps the
# spawn's pre-expansion role (`task` for the bundled task agent, `executor_a`
# for the sonic override) to the lane roles it rotates through. Spawns with an
# explicit model carry no role and keep their model.
worker_pool_extension() {
  cat <<'EXTENSION'
// omp-orchestra worker pool. Written by omp-orchestra install.sh; local edits are overwritten.
import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";

const POOLS: Readonly<Record<string, readonly string[]>> = {
	task: ["worker_a", "worker_b"],
	executor_a: ["executor_a", "executor_b"],
};
const THINKING_SUFFIX = /:(off|minimal|low|medium|high|xhigh|max|auto)$/;
const nextLane = new Map<string, number>();

export default function workerPool(pi: ExtensionAPI) {
	pi.on("before_subagent_spawn", event => {
		const role = event.modelRole;
		const lanes = role === undefined ? undefined : POOLS[role];
		if (role === undefined || lanes === undefined) return;
		const index = nextLane.get(role) ?? 0;
		nextLane.set(role, (index + 1) % lanes.length);
		const lane = lanes[index];
		const suffix = event.patterns[0]?.match(THINKING_SUFFIX)?.[0] ?? "";
		return { model: `@${lane}${suffix}`, note: `worker pool: ${lane}` };
	});
}
EXTENSION
}

# Always-apply rule: carried on every request of the main session and inherited
# by every task subagent, whichever model serves it.
plain_language_rule() {
  cat <<'RULE'
---
# Written by omp-orchestra install.sh; local edits are overwritten.
description: Plain-language replies for every model
alwaysApply: true
---
# How to talk to the user

Write so a smart person outside your field understands on the first read.

- Use short, simple sentences. One idea per sentence.
- Use everyday words. Say "use", not "leverage"; "start", not "instantiate"; "check", not "validate".
- Use a technical term only when no plain word does the job. Explain it in a few words the first time.
- Give the answer or result first. Then add only the details that matter.
- Skip filler, warm-ups, recaps, and long paragraphs. Use a short list when there are several points.
- Do not use arrow shorthand, symbol chains, or clipped fragments the reader has to decode.
- Keep exact things exact: file paths, commands, code, error text, and numbers stay as they are, in code formatting.
- Say clearly what you are unsure about. When there are options, explain the trade-off in plain words and pick the safe one.
- If the user's plan has a risk, say so plainly, show why, and suggest a better way. If they still choose their way, do it.
- Write task briefs and reports for other agents the same way. Shorter wording must not drop facts.

This rule is about wording, not effort. Keep the work itself thorough and correct.
RULE
}

apply_or_print() {
  for KEY in modelRoles modelProviderOrder defaultThinkingLevel retry.fallbackChains retry.usageAwareFallback retry.usageReservePct retry.usageReservePolicy advisor.enabled advisor.syncBacklog task.agentModelOverrides task.showResolvedModelBadge task.enableLsp task.eager personality; do
    case "$KEY" in
      modelRoles) VALUE="$V_MODEL_ROLES" ;;
      modelProviderOrder) VALUE="$V_MODEL_PROVIDER_ORDER" ;;
      defaultThinkingLevel) VALUE="$V_DEFAULT_THINKING_LEVEL" ;;
      retry.fallbackChains) VALUE="$V_CHAINS" ;;
      retry.usageAwareFallback) VALUE="$V_USAGE_AWARE_FALLBACK" ;;
      retry.usageReservePct) VALUE="$V_USAGE_RESERVE_PCT" ;;
      retry.usageReservePolicy) VALUE="$V_USAGE_RESERVE_POLICY" ;;
      advisor.enabled) VALUE="$V_ADVISOR_ENABLED" ;;
      advisor.syncBacklog) VALUE="$V_ADVISOR_SYNC_BACKLOG" ;;
      task.agentModelOverrides) VALUE="$V_TASK_AGENT_MODEL_OVERRIDES" ;;
      task.showResolvedModelBadge) VALUE="$V_TASK_SHOW_RESOLVED_MODEL_BADGE" ;;
      task.enableLsp) VALUE="$V_TASK_ENABLE_LSP" ;;
      task.eager) VALUE="$V_TASK_EAGER" ;;
      personality) VALUE="$V_PERSONALITY" ;;
    esac
    if [ "$PRINT" -eq 1 ]; then
      printf '%s\t%s\n' "$KEY" "$VALUE"
    else
      omp config set "$KEY" "$VALUE"
      say "    ok: $KEY"
    fi
  done
}

if [ "$PRINT" -eq 1 ]; then
  apply_or_print
  exit 0
fi
if [ "$PRINT" -eq 2 ]; then
  worker_pool_extension
  exit 0
fi
if [ "$PRINT" -eq 3 ]; then
  plain_language_rule
  exit 0
fi

AGENT_DIR="$(omp config path 2>/dev/null)" || AGENT_DIR="${PI_CODING_AGENT_DIR:-$HOME/.omp/agent}"
[ -n "$AGENT_DIR" ] || fail "could not resolve the omp agent directory"

say "==> omp-orchestra installer"
say "    agent dir: $AGENT_DIR"
say "    profile:   $PROFILE"

STAMP="$(date +%Y%m%d-%H%M%S)"
BACKED_UP=0
if [ -f "$AGENT_DIR/config.yml" ]; then
  cp "$AGENT_DIR/config.yml" "$AGENT_DIR/config.yml.orchestra-bak.$STAMP"
  say "    backup:    config.yml.orchestra-bak.$STAMP"
  BACKED_UP=1
fi

apply_or_print

if [ -f "$AGENT_DIR/WATCHDOG.md" ]; then
  cp "$AGENT_DIR/WATCHDOG.md" "$AGENT_DIR/WATCHDOG.md.orchestra-bak.$STAMP"
  say "    backup:    WATCHDOG.md.orchestra-bak.$STAMP"
fi
cat > "$AGENT_DIR/WATCHDOG.md" <<'WATCHDOG'
# Watchdog notes

You are the quality gate over a cost-tiered pipeline: cheaper models implement, you validate. Assume competence, verify correctness.

Especially watch for:

- Logic errors, wrong or hallucinated APIs, off-by-one boundaries — correctness over style.
- Silent scope-shrink: the agent solving an easier problem than the user asked for.
- Stubs presented as done: `TODO`, mocked returns, empty catch blocks, fake fallbacks.
- Edits that break callers: renamed/removed exports without updating every callsite.
- Deleted or bypassed error handling; swallowed exceptions; suppressed warnings instead of fixes.
- Tests that assert plumbing or restate the implementation instead of defending behavior.
- Claims of verification without an actual run of the relevant test or command.

Interrupt (`concern`/`blocker`) only for material risk or wasted-work trajectories. Otherwise stay silent — silence is the correct expression of "no concerns".

Write every note in plain language: short sentences, everyday words, the problem first, then why it matters and what to do. Use a technical term only when no plain word works. Keep file paths, commands, code, and error text exact.
WATCHDOG
say "    ok: WATCHDOG.md"
mkdir -p "$AGENT_DIR/extensions"
worker_pool_extension > "$AGENT_DIR/extensions/omp-orchestra-worker-pool.ts"
say "    ok: extensions/omp-orchestra-worker-pool.ts"
mkdir -p "$AGENT_DIR/rules"
plain_language_rule > "$AGENT_DIR/rules/omp-orchestra-plain-language.md"
say "    ok: rules/omp-orchestra-plain-language.md"

say ""
say "==> Done. New sessions pick this up automatically."
say ""
say "    Provider logins (roles degrade to the next chain entry if one is missing):"
if [ "$PROFILE" = anthropic ]; then
  say "      omp   ->  /login  ->  Anthropic (Claude)"
else
  say "      omp   ->  /login  ->  Anthropic (Claude), OpenAI Codex (ChatGPT plan),"
  say "                            OpenRouter (API key, optional)"
fi
if [ "$BACKED_UP" = 1 ]; then
  say ""
  say "    Restore your previous config:"
  say "      cp \"$AGENT_DIR/config.yml.orchestra-bak.$STAMP\" \"$AGENT_DIR/config.yml\""
fi
