#!/usr/bin/env bash
set -euo pipefail

fail() {
  printf 'dev config: %s\n' "$*" >&2
  exit 1
}

jq empty opencode.json || fail 'opencode.json is not valid JSON'

for key in model default_agent providers compaction warming username share update; do
  if jq -e --arg key "$key" 'has($key)' opencode.json >/dev/null; then
    fail "project opencode.json must not own global/runtime field: $key"
  fi
done
if jq -e 'has("plugins") or (.experimental? != null)' opencode.json >/dev/null; then
  fail 'project OpenCode plugins/experimental hooks require an explicit area-8 review'
fi
if find .opencode -maxdepth 1 -type f \( -name opencode.json -o -name opencode.jsonc \) |
  grep -q .; then
  fail 'use root opencode.json; duplicate .opencode config changes precedence'
fi

grep -q 'sole active OpenCode project-instruction authority' AGENTS.md ||
  fail 'AGENTS.md must declare instruction authority'
grep -q '(AGENTS.md)' CLAUDE.md ||
  fail 'CLAUDE.md must point to AGENTS.md'
if grep -Eq '^## (Identity|Project state|Source of truth|The thesis|Conventions)$' CLAUDE.md; then
  fail 'CLAUDE.md duplicates canonical project policy'
fi

agents=(
  gstack-architect
  gstack-implementer
  gstack-product
  gstack-qa
  gstack-reviewer
  gstack-security
  researcher
)
for agent in "${agents[@]}"; do
  file=".opencode/agents/${agent}.md"
  test -f "$file" || fail "missing $file"
  grep -q '^description: .' "$file" || fail "$file has no description"
  grep -q '^mode: subagent$' "$file" || fail "$file is not a subagent"
  grep -q '^model: bifrost/' "$file" || fail "$file does not use Bifrost"
  grep -q '^permissions:$' "$file" || fail "$file has no native V2 permissions"
  if grep -Eq '^(disabled|disable): true$' "$file"; then
    fail "$file is disabled"
  fi
done
if grep -RqsE '^model: bifrost/bedrock/gpt-(5\.6|6)-' .opencode/agents; then
  fail 'preferred OpenAI agents must use the current bifrost/openai namespace, not stale bifrost/bedrock routes'
fi

for file in .opencode/agents/gstack-*.md; do
  if awk '
    /^  - action: shell$/ { shell=1; next }
    shell && /^    resource: "\*"$/ { found=1 }
    shell && /^  - action:/ { shell=0 }
    END { exit !found }
  ' "$file"; then
    fail "$file has wildcard shell access"
  fi
done
if grep -Rqs 'resource: "make \*"' .opencode/agents/gstack-*.md; then
  fail 'gstack agents must not have wildcard make access; inline make recipes bypass the shell allowlist'
fi
bad_make=$(grep -h 'resource: "make' .opencode/agents/gstack-*.md |
  grep -Ev '^    resource: "make( (build|check|check-dev|coverage|spec|spec-prob|test))?"$' || true)
test -z "$bad_make" || fail "gstack make allowlist contains unapproved forms: $bad_make"
if grep -RqsE 'resource: "git (add|commit|push)' .opencode/agents/gstack-*.md; then
  fail 'gstack agents must not mutate Git; the build leader owns staging, commits, and pushes'
fi

python3 ./.bin/check-agent-permissions.py .opencode/agents/gstack-implementer.md ||
  fail 'gstack-implementer permission policy differs from the complete approved rule set'
grep -Fq 'you may not authorize or direct' .opencode/agents/gstack-reviewer.md ||
  fail 'gstack-reviewer must not direct development-harness changes'
grep -Fq 'reviewer recommendation alone is never authority' docs/WORKFLOW.md ||
  fail 'docs/WORKFLOW.md must reserve harness changes to leader/operator decisions'

./.bin/check-ethos-evaluator-models.sh

expected_mcp='beadle biff brave-search context7 ethos lux quarry vox'
actual_mcp=$(jq -r '.mcp.servers | keys[]' opencode.json | sort | xargs)
test "$actual_mcp" = "$expected_mcp" ||
  fail "MCP roster differs: expected [$expected_mcp], got [$actual_mcp]"

# `biff enable` renders the watched list from every workflow's name: field, so
# the list may name more workflows than these two; CI and Security must be in it.
# Only the bracketed list counts: a name in a trailing YAML comment is not watched.
biff_watched=$(sed -nE 's/^[[:space:]]*workflows:[[:space:]]*\[([^]#]*)\].*/\1/p' .github/workflows/biff-notify.yml)
for workflow in CI Security; do
  grep -Fq "\"$workflow\"" <<<"$biff_watched" ||
    fail 'Biff notifications must watch both CI and Security workflows'
done
if grep -RqsE 'run: (make )?doctor($| )' .github/workflows; then
  fail 'public CI must not run workstation-only make doctor'
fi

expected_skills='agent-mail ethos-mission incremental-delivery punt-dev-doctor quarry-capture quarry-recall'
actual_skills=$(find .opencode/skills -mindepth 2 -maxdepth 2 -name SKILL.md \
  -printf '%h\n' | xargs -r -n1 basename | sort | xargs)
test "$actual_skills" = "$expected_skills" ||
  fail "project skill roster differs: expected [$expected_skills], got [$actual_skills]"
grep -Fq 'Use the `incremental-delivery` skill before decomposing epics' AGENTS.md ||
  fail 'AGENTS.md must require incremental-delivery for feature decomposition'
grep -Fq 'Use the `incremental-delivery` skill before creating or restructuring a feature' docs/WORKFLOW.md ||
  fail 'docs/WORKFLOW.md must define the incremental-delivery gate'
grep -Fq 'Project specialists cannot mutate Ethos: the worker returns a' .opencode/skills/ethos-mission/SKILL.md ||
  fail 'ethos-mission skill must route specialist-authored artifacts through the leader'
grep -Fq 'Project specialists intentionally lack Ethos mutation access' docs/WORKFLOW.md ||
  fail 'docs/WORKFLOW.md must assign Ethos persistence to the leader'
test -x .bin/extract-subagent-result.sh ||
  fail 'mission result extractor must exist and be executable'
test -x .bin/test-extract-subagent-result.sh ||
  fail 'mission result extractor regression test must exist and be executable'
grep -Fq 'extract-subagent-result.sh' .opencode/skills/ethos-mission/SKILL.md ||
  fail 'ethos-mission skill must require session/mission result correlation'
test -x .bin/test-spec-prob-cleanup.sh ||
  fail 'spec-prob cleanup regression test must exist and be executable'
./.bin/test-spec-prob-cleanup.sh

for skill in $expected_skills; do
  file=".opencode/skills/${skill}/SKILL.md"
  grep -q '^name: .' "$file" || fail "$file has no name"
  grep -q '^description: .' "$file" || fail "$file has no description"
  words=$(wc -w < "$file")
  test "$words" -le 600 || fail "$file exceeds 600 words ($words)"
  while IFS= read -r target; do
    test -e "$target" || fail "$file references missing $target"
  done < <(grep -oE '`(docs|\.punt-labs|\.opencode)/[^`]+`' "$file" | tr -d '`' || true)
done

researcher_skills=$(awk '
  /^  - action: skill$/ { skill=1; next }
  skill && /^    resource: / { print $2; skill=0 }
' .opencode/agents/researcher.md | sort | xargs)
test "$researcher_skills" = 'quarry-capture quarry-recall' ||
  fail "researcher skill allowlist differs: [$researcher_skills]"
if grep -RqsE '^description: .*' ~/.config/opencode/skills ~/.claude/skills ~/.agents/skills 2>/dev/null; then
  for skill in $expected_skills; do
    if find ~/.config/opencode/skills ~/.claude/skills ~/.agents/skills \
      -path "*/$skill/SKILL.md" -o -path "*/skills/$skill.md" 2>/dev/null | grep -q .; then
      fail "project skill $skill duplicates a global skill ID"
    fi
  done
fi

if grep -IlE '(sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----)' \
  AGENTS.md CLAUDE.md README.md opencode.json .envrc Makefile \
  .bin/* .opencode/agents/*.md .opencode/skills/*/SKILL.md \
  docs/*.md docs/opencode/*.md >/dev/null; then
  fail 'possible committed credential detected'
fi
