# omp-orchestra

**Tier-based model routing for [Oh My Pi](https://github.com/oh-my-pi) (`omp`).** Concrete model ids live in one small tier table, so swapping the smartest model is a one-line change. A shared Anthropic + OpenAI worker pool handles implementation volume; frontier models handle decisions; `verify.sh` structurally enforces cross-vendor validation.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/rockclaver/omp-orchestra/main/install.sh | sh
curl -fsSL https://raw.githubusercontent.com/rockclaver/omp-orchestra/main/install.sh | sh -s -- codex
OMP_ORCHESTRA_PROFILE=codex curl -fsSL https://raw.githubusercontent.com/rockclaver/omp-orchestra/main/install.sh | sh
```

Profiles are `claude` (default), `codex`, and `anthropic`. Use `anthropic` when Claude is your only subscription: every role runs on Anthropic models, and the cross-vendor checks are replaced by "the reviewer starts on a different Claude model than the planner". The installer only uses `omp config set`, backs up `config.yml`, and writes `WATCHDOG.md`, the worker-pool extension `extensions/omp-orchestra-worker-pool.ts`, and the plain-language rule `rules/omp-orchestra-plain-language.md`.

## Why the orchestrator is NOT the frontier model

On subscription plans, cost is the quota window, not a per-token price. The orchestrator resends full history every turn, making it the highest-volume session. Frontier capacity belongs in `plan` (architect) and `slow` (reviewer): short, high-leverage jobs. The advisor uses a strong mid-tier model. Promote a model into a tier only for better quality in the same quota class, never because it is novel.

## Routing table

| Tier | `claude` profile value | `codex` profile value | Job |
|---|---|---|---|
| `frontier_a` | `anthropic/claude-fable-5-2, anthropic/claude-opus-5-6` | `openai-codex/gpt-6-luna, openai-codex/gpt-5.6-luna` | Primary frontier side |
| `frontier_b` | `openai-codex/gpt-6-luna, openai-codex/gpt-5.6-luna` | `anthropic/claude-fable-5-2, anthropic/claude-opus-5-6` | Independent frontier side |
| `strong_a` | `anthropic/claude-sonnet-5-6` | `openai-codex/gpt-6-luna` | Primary strong side |
| `strong_b` | `openai-codex/gpt-6-luna` | `anthropic/claude-sonnet-5-6` | Independent strong side |
| `worker_a` | `anthropic/claude-sonnet-5-6, openai-codex/gpt-6-luna, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-pro, openrouter/deepseek/deepseek-v4-flash` | same | Implementer pool, Anthropic lane (`task` agent) |
| `worker_b` | `openai-codex/gpt-6-luna, anthropic/claude-sonnet-5-6, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-pro, openrouter/deepseek/deepseek-v4-flash` | same | Implementer pool, OpenAI lane (`task` agent) |
| `executor_a` | `anthropic/claude-haiku-4-5, openai-codex/gpt-6-luna, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-flash` | same | Executor pool, Anthropic lane (`sonic` agent) |
| `executor_b` | `openai-codex/gpt-6-luna, anthropic/claude-haiku-4-5, openai-codex/gpt-5.6-luna, openrouter/deepseek/deepseek-v4-flash` | same | Executor pool, OpenAI lane (`sonic` agent) |
| `tester` | `anthropic/claude-sonnet-5-6, openai-codex/gpt-6-luna` | same | Tester agent |
| `scout` | `openai-codex/gpt-6-luna, anthropic/claude-haiku-4-5` | same | High-volume exploration |
| `micro` | `openai-codex/gpt-6-luna, anthropic/claude-haiku-4-5` | same | Background work |

The `anthropic` profile uses: `frontier_a` = `anthropic/claude-fable-5-2, anthropic/claude-opus-5-6`; `frontier_b` = `anthropic/claude-opus-5-6, anthropic/claude-fable-5-2`; `strong_a` and `strong_b` = `anthropic/claude-sonnet-5-6`; both worker lanes = `anthropic/claude-sonnet-5-6, anthropic/claude-haiku-4-5`; both executor lanes = `anthropic/claude-haiku-4-5, anthropic/claude-haiku-5-5`; `tester` = `anthropic/claude-sonnet-5-6, anthropic/claude-haiku-4-5`; `scout` and `micro` = `anthropic/claude-haiku-4-5`. Its fallback chains stay on Anthropic: frontier roles fall to `claude-sonnet-5-6`, strong roles and `vision` to `claude-haiku-4-5`, and `smol`/`tiny`/`commit` to `claude-haiku-5-5`.

| Role | Mapping | Job |
|---|---|---|
| `default` | `@strong_a:medium` | Orchestrator |
| `plan` | `@frontier_a:high` | Architect |
| `slow` | `@frontier_b:xhigh` | Reviewer |
| `advisor` | `@strong_b:high` | Per-turn second opinion |
| `task` | `@worker_a:medium` | Implementer (pooled, see below) |
| `smol` | `@scout` | Scout |
| `tiny` | `@micro` | Titles and classification |
| `commit` | `@micro` | Commit messages |
| `designer` | `@strong_a:medium` | Design work |
| `vision` | `@strong_a` | Vision work |

Agent overrides (`task.agentModelOverrides`): `Tester` → `@tester:medium`, `sonic` → `@executor_a:medium`.

## Worker pool

omp resolves a role to its first available model, so one role alone can't spread workers across vendors. The installed extension `omp-orchestra-worker-pool.ts` hooks `before_subagent_spawn` and alternates each pooled spawn between lane `_a` (Anthropic-first) and lane `_b` (OpenAI-first):

- `task` agents alternate `@worker_a` / `@worker_b`: a batch of four runs two `claude-sonnet-5-6` and two `gpt-6-luna` workers at once. In the `anthropic` profile both lanes are the same, so the rotation changes nothing.
- `sonic` executors alternate `@executor_a` / `@executor_b`: `claude-haiku-4-5` and `gpt-6-luna`.
- The rotation is per agent type and process-wide, and it keeps the role's thinking suffix (`:medium`). Spawns with an explicit model (for example `^`-tagged `m1` agents) carry no role and are left alone.
- Without the extension, every pooled spawn takes lane `_a`.

## Adopting a new model

Edit one tier line in `install.sh`, or make a live change with `omp config set modelRoles.<tier> ...`, then run `./verify.sh`. `~provider/x-latest` aliases exist only on OpenRouter; subscription providers require concrete ids.

## Fallback chains

Chains are per-role and contain concrete ids: omp does not accept `@aliases` in chains, and an unknown entry silently breaks the role. They preserve vendors where needed, so a reviewer remains on the other vendor after a 429. Cheap `tiny`, `commit`, and `smol` roles never fall to frontier or strong models. `retry.usageAwareFallback` pre-empts the quota wall with a 10% reserve.

Subagents are different: when an agent's alias expands to several models, omp falls back only through the rest of that list and ignores `retry.fallbackChains.<role>`. Each worker and executor lane therefore carries its full fallback sequence inline, crossing to the other vendor and then DeepSeek, and has no chain entry.

| Role | Fallback chain |
|---|---|
| `default`, `designer` | `claude`: `openrouter/deepseek/deepseek-v4-pro`; `codex`: `openai-codex/gpt-5.6-luna` → `openrouter/deepseek/deepseek-v4-pro` |
| `plan` | `claude`: `openrouter/deepseek/deepseek-v4-pro`; `codex`: `openai-codex/gpt-5.6-luna` → `openrouter/deepseek/deepseek-v4-pro` |
| `slow` | `claude`: `openai-codex/gpt-5.6-luna` → `openrouter/deepseek/deepseek-v4-pro`; `codex`: `openrouter/deepseek/deepseek-v4-pro` |
| `advisor` | `claude`: `openai-codex/gpt-5.6-luna` → `openrouter/deepseek/deepseek-v4-pro`; `codex`: `openrouter/deepseek/deepseek-v4-pro` |
| `smol` | `openai-codex/gpt-5.6-luna` → `openrouter/deepseek/deepseek-v4-flash` |
| `tiny`, `commit` | `openai-codex/gpt-5.6-luna` → `openrouter/deepseek/deepseek-v4-flash` |
| `vision` | `anthropic/claude-sonnet-5-6` → `openrouter/deepseek/deepseek-v4-pro` |

## Plain-language replies

Every model is told to answer in simple, clear English: short sentences, everyday words, the answer first, and technical terms only when no plain word works. Paths, commands, code, and error text stay exact.

- The text lives in `plain_language_rule()` in `install.sh` and is written to `rules/omp-orchestra-plain-language.md` in the agent directory.
- It is an `alwaysApply` rule, so it rides on every request of the main session, and task subagents inherit it. It does not depend on which model or fallback serves the request.
- The advisor builds its own prompt and does not get rules, so the same guidance is also added at the end of `WATCHDOG.md`.
- The installer sets `personality: none`. The bundled `default` personality tells the model to assume a technical reader and write in fragments, which would fight this rule.
- To change the wording, edit `plain_language_rule()` and re-run `install.sh` (or edit the installed file and accept the drift warning). Changes apply on the next session, `/new`, or `/clear`.

## Invariants and verification

- `vendor(default) == vendor(plan) != vendor(slow)`. With a single-provider `modelProviderOrder` (the `anthropic` profile) the cross-vendor checks are skipped; instead `slow` must start on a different model than `plan`.
- `vendor(default) != vendor(advisor)`.
- `vendor(worker_a) != vendor(worker_b)` and `vendor(executor_a) != vendor(executor_b)`, so the pool always spans both vendors. Lanes fall back to the other vendor, so during failover both lanes can land on one vendor.
- The `sonic` override is `@executor_a:medium` (the role the pool keys on), and the worker-pool extension is installed.
- No chain entry of `tiny`/`commit`/`smol` may be an `anthropic/` or `openai-codex/` frontier or strong model; their entries are limited to `anthropic/claude-haiku-*`, `openai-codex/gpt-6-luna`, `openai-codex/gpt-5.6-luna`, and `openrouter/*`.

```sh
./verify.sh
./verify.sh --static
./verify.sh --no-drift
./verify.sh --profile codex
./verify.sh task
```

The drift check compares `install.sh --print` with live config and `install.sh --print-extension` with the installed extension, so the repository cannot silently diverge from the install. The live probe runs each model with `retry.modelFallback` off, so a dead primary cannot answer from its chain and pass. Role names filter the probe.

## Requirements

- [omp](https://github.com/oh-my-pi) installed.
- Credentials for Anthropic and OpenAI Codex, and optionally OpenRouter. The `anthropic` profile needs only Anthropic.
- In the `claude` and `codex` profiles, `slow` and `advisor` hard-fail without side-B credentials.

## Customization

- Swap a tier with one line in `install.sh`, then run `./verify.sh`.
- Disable the advisor: `omp config set advisor.enabled false`.
- Add `.omp/config.yml` for project-specific overrides.

## Uninstall / restore

Restore the backup created next to the live config:

```sh
AGENT_DIR="$(omp config path)"
cp "$AGENT_DIR/config.yml.orchestra-bak.<stamp>" "$AGENT_DIR/config.yml"
rm "$AGENT_DIR/extensions/omp-orchestra-worker-pool.ts"
rm "$AGENT_DIR/rules/omp-orchestra-plain-language.md"
```

## License

[MIT](LICENSE)
