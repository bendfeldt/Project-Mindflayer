#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
EXPECTED_SHELLCHECK_VERSION="0.11.0"
EXPECTED_TOOLKIT_VERSION="$(awk -F '\t' '$1 == "install.sh" {print $3; exit}' "$ROOT/manifest.tsv")"
EXPECTED_POWERSHELL_VERSION="$(awk -F '\t' '$1 == "install.ps1" {print $3; exit}' "$ROOT/manifest.tsv")"
EXPECTED_BOOTSTRAP_VERSION="$(awk -F '\t' '$1 == "bootstrap.sh" {print $3; exit}' "$ROOT/manifest.tsv")"
EXPECTED_POWERSHELL_BOOTSTRAP_VERSION="$(awk -F '\t' '$1 == "bootstrap.ps1" {print $3; exit}' "$ROOT/manifest.tsv")"
case "$(uname -s)" in
  Darwin|Linux) ;;
  *) printf 'error: unsupported test platform\n' >&2; exit 1 ;;
esac
PASS=0
FAIL=0

pass() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }
assert() { local label="$1"; shift; if "$@"; then pass "$label"; else fail "$label"; fi; }
contains() { grep -Fq -- "$2" "$1"; }
not_contains() { ! grep -Fq -- "$2" "$1"; }
checksum() { cksum "$1" | awk '{print $1 ":" $2}'; }
adr_reference_exists() {
  local reference="$1" decision_file
  for decision_file in "$ROOT"/docs/decisions/[0-9][0-9][0-9][0-9]-*.md; do
    grep -Fq "# $reference:" "$decision_file" && return 0
  done
  return 1
}

sandbox=""
original_home="$HOME"
setup() {
  sandbox="$(mktemp -d)"
  export HOME="$sandbox/home"
  mkdir -p "$HOME" "$sandbox/project"
}
teardown() { export HOME="$original_home"; [ -z "$sandbox" ] || rm -rf "$sandbox"; }
trap teardown EXIT
# The interactive picker is exercised explicitly through tests/pty_run.py.
export MINDFLAYER_NONINTERACTIVE=1

run_install() { bash "$ROOT/install.sh" "$@" </dev/null; }

copy_test_bundle() {
  local destination="$1" artifact _type _version _consumers _ownership _platforms
  mkdir -p "$destination"
  while IFS=$'\t' read -r artifact _type _version _consumers _ownership _platforms; do
    case "$artifact" in \#*|'') continue ;; esac
    mkdir -p "$destination/$(dirname "$artifact")"
    cp "$ROOT/$artifact" "$destination/$artifact"
  done < "$ROOT/manifest.tsv"
}

printf '%s\n' '--- static and manifest ---'
assert 'installer version matches manifest' grep -Fqx "VERSION=\"$EXPECTED_TOOLKIT_VERSION\"" "$ROOT/install.sh"
assert 'Bash bootstrap version matches manifest' grep -Fqx "VERSION=\"$EXPECTED_BOOTSTRAP_VERSION\"" "$ROOT/bootstrap.sh"
assert 'installer has no mutable-main fetch path' sh -c "! grep -Eq 'raw\.githubusercontent\.com/.*/main|curl .*manifest' '$ROOT/install.sh'"
assert 'Bash help advertises Windows runtime' sh -c "bash '$ROOT/install.sh' --help | grep -Fq 'PowerShell 7.4+'"
assert 'PowerShell installer distributed' test -n "$EXPECTED_POWERSHELL_VERSION"
assert 'PowerShell installer version matches manifest' grep -Fqx "\$script:Version = '$EXPECTED_POWERSHELL_VERSION'" "$ROOT/install.ps1"
assert 'PowerShell bootstrap version matches manifest' grep -Fqx "\$script:Version = '$EXPECTED_POWERSHELL_BOOTSTRAP_VERSION'" "$ROOT/bootstrap.ps1"
# shellcheck disable=SC2016
assert 'manifest uses six-field schema' awk -F '\t' '$1 !~ /^#/ && NF != 6 {exit 1}' "$ROOT/manifest.tsv"
# shellcheck disable=SC2016
assert 'manifest platform declarations are valid' awk -F '\t' '$1 !~ /^#/ {delete seen; count=split($6, values, ","); for (i=1; i<=count; i++) if (values[i] !~ /^(linux|macos|windows)$/ || seen[values[i]]++) exit 1}' "$ROOT/manifest.tsv"
# shellcheck disable=SC2016
assert 'Bash artifacts are Unix scoped' awk -F '\t' '($1 ~ /^(bootstrap|install)\.sh$/ || $1 ~ /^tools\/.*\.sh$/) && $6 != "linux,macos" {exit 1}' "$ROOT/manifest.tsv"
# shellcheck disable=SC2016
assert 'PowerShell artifacts are Windows scoped' awk -F '\t' '($1 ~ /^(bootstrap|install)\.ps1$/ || $1 ~ /^tools\/.*\.ps1$/) && $6 != "windows" {exit 1}' "$ROOT/manifest.tsv"
assert 'retired AppleScript helper is not distributable' sh -c "! grep -Fq make_outlook_draft.applescript '$ROOT/manifest.tsv'"
assert 'email helper is scoped to every platform' grep -Fqx $'skills/release-notes/scripts/make_email_draft.py\tskill-resource\t2.4.0\tglobal,project:skills\tmanaged-tree\tlinux,macos,windows' "$ROOT/manifest.tsv"
assert 'repository tests are not distributable' sh -c "! grep -Eq 'skills/.*/test_[^[:space:]]+\\.py' '$ROOT/manifest.tsv'"
assert 'system requirements distributed' grep -Fq $'docs/system-requirements.md\tdocument\t1.5.3' "$ROOT/manifest.tsv"
assert 'local mode hidden from public help' sh -c "! bash '$ROOT/install.sh' --help | grep -Fq -- '--local'"
for public_install_file in "$ROOT/README.md" "$ROOT/how-to-guide.md" "$ROOT/skills/setup-repo/SKILL.md"; do
  assert "no public local mode: ${public_install_file##*/}" not_contains "$public_install_file" '--local'
done
assert 'legacy local flag retained as no-op' grep -Fq -- '--local) :' "$ROOT/install.sh"
for script in "$ROOT/bootstrap.sh" "$ROOT/install.sh" "$ROOT"/tools/*.sh "$ROOT"/tests/*.sh; do assert "bash syntax: ${script##*/}" bash -n "$script"; done
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck_version="$(shellcheck --version | awk '$1 == "version:" {print $2}')"
  assert 'shellcheck version' test "$shellcheck_version" = "$EXPECTED_SHELLCHECK_VERSION"
  assert 'shellcheck' shellcheck -x "$ROOT/bootstrap.sh" "$ROOT/install.sh" "$ROOT"/tools/*.sh "$ROOT"/tests/*.sh
else
  fail "shellcheck $EXPECTED_SHELLCHECK_VERSION available"
fi
assert 'python syntax' python3 -c 'import ast, pathlib, sys; [ast.parse(pathlib.Path(p).read_text()) for p in sys.argv[1:]]' "$ROOT"/skills/*/scripts/*.py

manifest_count=0
while IFS=$'\t' read -r artifact artifact_type artifact_version consumers ownership platforms; do
  case "$artifact" in \#*|'') continue ;; esac
  manifest_count=$((manifest_count + 1))
  assert "manifest file: $artifact" test -f "$ROOT/$artifact"
  if [ -n "$artifact_type" ] && [ -n "$artifact_version" ] && [ -n "$consumers" ] && [ -n "$ownership" ] && [ -n "$platforms" ]; then
    pass "complete manifest row: $artifact"
  else
    fail "complete manifest row: $artifact"
  fi
  case "$artifact_type" in
    skill|skill-resource)
      assert "skill capability consumers: $artifact" test "$consumers" = 'global,project:skills'
      ;;
  esac
done < "$ROOT/manifest.tsv"
assert 'manifest has artifacts' test "$manifest_count" -gt 40

skill_count="$(awk -F '\t' '$2 == "skill" {count++} END {print count+0}' "$ROOT/manifest.tsv")"
assert 'twelve public skills' test "$skill_count" -eq 12
for skill_file in "$ROOT"/skills/*/SKILL.md; do
  skill="$(basename "$(dirname "$skill_file")")"
  keys="$(awk '/^---$/{block++; next} block==1 && /^[a-z_]+:/ {sub(/:.*/, ""); print}' "$skill_file")"
  assert "$skill frontmatter" test "$keys" = $'name\ndescription'
  assert "$skill openai metadata" test -f "$ROOT/skills/$skill/agents/openai.yaml"
  assert "$skill metadata interface" contains "$ROOT/skills/$skill/agents/openai.yaml" 'interface:'
done
for decision_file in "$ROOT"/docs/decisions/[0-9][0-9][0-9][0-9]-*.md; do
  filename_id="$(basename "$decision_file")"
  filename_id="${filename_id%%-*}"
  heading_id="$(sed -n 's/^# ADR-\([0-9][0-9][0-9][0-9]\):.*/\1/p' "$decision_file" | head -1)"
  assert "decision filename matches heading: $filename_id" test "$filename_id" = "$heading_id"
done
while IFS= read -r adr_reference; do
  assert "resolved decision reference: $adr_reference" adr_reference_exists "$adr_reference"
done < <(rg -o --no-filename 'ADR-[0-9]{4}' "$ROOT" --glob '!.git/**' --glob '!plan.md' | sort -u)
assert 'retired platform decision tree absent' test ! -e "$ROOT/docs/decisions/platform"
assert 'retired decision templates absent' test ! -e "$ROOT/docs/decisions/templates"
assert 'no skill lifecycle in frontmatter' sh -c "! rg -n '^(version|updated):' '$ROOT/skills' -g 'SKILL.md'"

assert 'Claude repository shim exact import' grep -Fqx '@AGENTS.md' "$ROOT/CLAUDE.md"
assert 'Gemini repository shim exact import' grep -Fqx '@AGENTS.md' "$ROOT/GEMINI.md"
assert 'shim canonical target exists' test -f "$ROOT/AGENTS.md"
assert 'Claude repository shim is one line' test "$(wc -l < "$ROOT/CLAUDE.md" | tr -d ' ')" -eq 1
assert 'Gemini repository shim is one line' test "$(wc -l < "$ROOT/GEMINI.md" | tr -d ' ')" -eq 1
assert 'repository instructions do not import compatibility shims' sh -c "! rg -n '^@(CLAUDE|GEMINI)\\.md$' '$ROOT/AGENTS.md'"
assert 'duplicate Claude template absent' test ! -e "$ROOT/templates/CLAUDE.md"
assert 'duplicate Gemini template absent' test ! -e "$ROOT/templates/GEMINI.md"
assert 'Cursor project shim source absent' test ! -e "$ROOT/settings/cursor/cursor.md"
assert 'Copilot project shim source absent' test ! -e "$ROOT/settings/copilot/copilot-instructions.md"
assert 'Cursor project shim not distributed' sh -c "! grep -Fq 'settings/cursor/cursor.md' '$ROOT/manifest.tsv'"
assert 'Copilot project shim not distributed' sh -c "! grep -Fq 'settings/copilot/copilot-instructions.md' '$ROOT/manifest.tsv'"
for instruction_file in "$ROOT/global/AGENTS.md" "$ROOT/AGENTS.md" "$ROOT/templates/AGENTS.md"; do
  assert "instruction line budget: ${instruction_file##*/}" test "$(wc -l < "$instruction_file")" -lt 200
done
combined_instruction_bytes="$(wc -c < "$ROOT/global/AGENTS.md")"
combined_instruction_bytes=$((combined_instruction_bytes + $(wc -c < "$ROOT/templates/AGENTS.md")))
assert 'combined instruction byte budget' test "$combined_instruction_bytes" -lt 32768
assert 'no runtime discovery scaffolds in manifest' sh -c "! grep -Fq 'settings/claude/scaffold/' '$ROOT/manifest.tsv'"
assert 'composable template inventoried' contains "$ROOT/manifest.tsv" $'templates/AGENTS-composable.md\ttemplate\t5.0.0'
assert 'technology catalog inventoried' contains "$ROOT/manifest.tsv" $'config/technology-catalog.tsv\tregistry\t1.0.0'
assert 'technology policy inventoried' contains "$ROOT/manifest.tsv" $'settings/claude/technology-permissions.tsv\tsetting\t1.0.0'
assert 'all three project types cataloged' sh -c "test \"\$(awk -F '\t' '\$2 == \"project-type\" {count++} END {print count+0}' '$ROOT/config/technology-catalog.tsv')\" -eq 3"
assert 'ambiguous dlt alias absent' sh -c "! awk -F '\t' '\$4 == \"dlt\" {found=1} END {exit found ? 0 : 1}' '$ROOT/config/technology-catalog.tsv'"

printf '%s\n' '--- argument validation ---'
rc=0; run_install --global --project --tools claude --local >/dev/null 2>&1 || rc=$?; assert 'conflicting modes rejected' test "$rc" -ne 0
rc=0; run_install --global --tools unknown --local >/dev/null 2>&1 || rc=$?; assert 'unknown tool rejected' test "$rc" -ne 0
rc=0; run_install --global --tools claude,claude --local >/dev/null 2>&1 || rc=$?; assert 'duplicate tool rejected' test "$rc" -ne 0
rc=0; (cd "$ROOT" && run_install --project --tools claude --profile terraform --client X --prefix x --local) >/dev/null 2>&1 || rc=$?; assert 'root project exemption' test "$rc" -ne 0

setup
rc=0; (cd "$sandbox/project" && run_install --project --tools cursor --project-types infrastructure --client Client --local) >/dev/null 2>&1 || rc=$?; assert 'technologies required for composable install' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools cursor --technologies sql --client Client --local) >/dev/null 2>&1 || rc=$?; assert 'project types required for composable install' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools cursor --profile terraform --project-types infrastructure --technologies terraform --client Client --prefix cl --local) >/dev/null 2>&1 || rc=$?; assert 'legacy and composable flags conflict' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools cursor --project-types Infrastructure --technologies sql --client Client --local) >/dev/null 2>&1 || rc=$?; assert 'uppercase project type rejected' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools cursor --project-types infrastructure --technologies postgresql,postgres --client Client --local) >/dev/null 2>&1 || rc=$?; assert 'alias duplicate rejected' test "$rc" -ne 0
teardown

printf '%s\n' '--- local bundle preflight ---'
setup
bundle="$sandbox/bundle"
copy_test_bundle "$bundle"
printf '%s\n' $'../outside\tdocument\t1.0.0\tglobal\tmanaged-file\tlinux,macos' >> "$bundle/manifest.tsv"
rc=0; HOME="$HOME" bash "$bundle/install.sh" --global --tools codex >/dev/null 2>&1 || rc=$?
assert 'malicious manifest path rejected' test "$rc" -ne 0
assert 'manifest failure precedes target writes' test ! -e "$HOME/.ai-toolkit"
teardown

printf '%s\n' '--- global install and ownership ---'
setup
assert 'global install all tools' run_install --global --tools claude,codex,gemini,cursor,copilot --local
assert 'version written' test "$(cat "$HOME/.ai-toolkit/version")" = "$EXPECTED_TOOLKIT_VERSION"
assert 'manifest installed' test -f "$HOME/.ai-toolkit/manifest.tsv"
assert 'installer stays in the release bundle' test ! -e "$HOME/.ai-toolkit/install.sh"
assert 'bootstrap installed' test -f "$HOME/.ai-toolkit/bootstrap.sh"
assert 'PowerShell bootstrap excluded on macOS' test ! -e "$HOME/.ai-toolkit/bootstrap.ps1"
assert 'shared skill lifecycle installed' test -f "$HOME/.ai-toolkit/skill-lifecycle.sh"
assert 'PowerShell lifecycle excluded on macOS' test ! -e "$HOME/.ai-toolkit/uninstall.ps1"
assert 'ownership state' test -f "$HOME/.ai-toolkit/managed.tsv"
assert 'nested release script' test -f "$HOME/.ai-toolkit/skills/release-notes/scripts/config.py"
assert 'retired AppleScript helper not installed' test ! -e "$HOME/.ai-toolkit/skills/release-notes/scripts/make_outlook_draft.applescript"
assert 'portable email helper installed' test -f "$HOME/.ai-toolkit/skills/release-notes/scripts/make_email_draft.py"
assert 'repository test modules excluded' sh -c "! find '$HOME/.ai-toolkit/skills' -type f -name 'test_*.py' | grep -q ."
cp "$ROOT/bootstrap.ps1" "$HOME/.ai-toolkit/bootstrap.ps1"
printf '%s\tfile\t%s\n' "$HOME/.ai-toolkit/bootstrap.ps1" "$(checksum "$HOME/.ai-toolkit/bootstrap.ps1")" >> "$HOME/.ai-toolkit/managed.tsv"
mkdir -p "$HOME/.ai-toolkit/skills/release-notes/scripts"
cp "$ROOT/skills/release-notes/scripts/test_tasks.py" "$HOME/.ai-toolkit/skills/release-notes/scripts/test_tasks.py"
printf '%s\tfile\t%s\n' "$HOME/.ai-toolkit/skills/release-notes/scripts/test_tasks.py" "$(checksum "$HOME/.ai-toolkit/skills/release-notes/scripts/test_tasks.py")" >> "$HOME/.ai-toolkit/managed.tsv"
run_install --global --tools claude,codex,copilot --local >/dev/null
assert 'verified wrong-platform artifact removed' test ! -e "$HOME/.ai-toolkit/bootstrap.ps1"
assert 'verified retired test artifact removed' test ! -e "$HOME/.ai-toolkit/skills/release-notes/scripts/test_tasks.py"
mkdir -p "$HOME/.ai-toolkit/docs"
printf 'retired managed document\n' > "$HOME/.ai-toolkit/docs/retired.md"
printf '%s\tfile\t%s\n' "$HOME/.ai-toolkit/docs/retired.md" "$(checksum "$HOME/.ai-toolkit/docs/retired.md")" >> "$HOME/.ai-toolkit/managed.tsv"
printf 'unowned cache\n' > "$HOME/.ai-toolkit/docs/local.cache"
run_install --global --tools codex --local >/dev/null
assert 'verified retired global artifact removed' test ! -e "$HOME/.ai-toolkit/docs/retired.md"
assert 'unowned global noise preserved' test -f "$HOME/.ai-toolkit/docs/local.cache"
cp "$ROOT/bootstrap.ps1" "$HOME/.ai-toolkit/bootstrap.ps1"
printf '%s\tfile\t%s\n' "$HOME/.ai-toolkit/bootstrap.ps1" "$(checksum "$HOME/.ai-toolkit/bootstrap.ps1")" >> "$HOME/.ai-toolkit/managed.tsv"
printf '\nuser modification\n' >> "$HOME/.ai-toolkit/bootstrap.ps1"
run_install --global --tools claude,codex,copilot --local >/dev/null 2>&1
assert 'modified wrong-platform artifact preserved' test -f "$HOME/.ai-toolkit/bootstrap.ps1"
assert 'nested skill metadata' test -f "$HOME/.ai-toolkit/skills/adr/agents/openai.yaml"
assert 'nested auditor reference' test -f "$HOME/.ai-toolkit/skills/engineering-auditor/references/output-format.md"
assert 'nested auditor script' test -f "$HOME/.ai-toolkit/skills/engineering-auditor/scripts/validate_audit_report.py"
for skill_root in "$HOME/.claude/skills" "$HOME/.agents/skills" "$HOME/.copilot/skills"; do
  assert "skill symlink target: $skill_root" test "$(readlink "$skill_root/adr")" = "$HOME/.ai-toolkit/skills/adr"
  assert "auditor symlink target: $skill_root" test "$(readlink "$skill_root/engineering-auditor")" = "$HOME/.ai-toolkit/skills/engineering-auditor"
done
assert 'Codex nested skill resource visible' test -f "$HOME/.agents/skills/release-notes/scripts/config.py"

printf 'user config\n' > "$HOME/.codex/AGENTS.md"
run_install --global --tools codex --local >/dev/null
assert 'existing config preserved by default' contains "$HOME/.codex/AGENTS.md" 'user config'
run_install --global --tools codex --force --local >/dev/null
assert 'authorized replacement applied' contains "$HOME/.codex/AGENTS.md" 'Portable Data-Consulting'
backup_count="$(find "$HOME/.codex" -name 'AGENTS.md.bak.*' | wc -l | tr -d ' ')"
assert 'authorized replacement backed up' test "$backup_count" -ge 1

printf 'changed\n' >> "$HOME/.codex/AGENTS.md"
bash "$ROOT/tools/uninstall.sh" --global --confirm >/dev/null
assert 'modified managed file preserved' test -f "$HOME/.codex/AGENTS.md"
assert 'ownership retained for modified file' test -f "$HOME/.ai-toolkit/managed.tsv"
assert 'verified skill symlink removed' test ! -L "$HOME/.claude/skills/adr"
assert 'verified Codex skill symlink removed' test ! -L "$HOME/.agents/skills/adr"
teardown

printf '%s\n' '--- Codex global symlink replacement safety ---'
setup
mkdir -p "$HOME/.agents/skills" "$sandbox/wrong-target"
ln -s "$sandbox/wrong-target" "$HOME/.agents/skills/adr"
run_install --global --tools codex --local >/dev/null
assert 'wrong Codex symlink preserved by default' test "$(readlink "$HOME/.agents/skills/adr")" = "$sandbox/wrong-target"
run_install --global --tools codex --force --local >/dev/null
assert 'wrong Codex symlink replaced with verified target' test "$(readlink "$HOME/.agents/skills/adr")" = "$HOME/.ai-toolkit/skills/adr"
assert 'wrong Codex symlink backed up' sh -c "find '$HOME/.agents/skills' -name 'adr.bak.*' -type l | grep -q ."
teardown

printf '%s\n' '--- project combinations and nested drift ---'
for tools in claude codex gemini cursor copilot claude,codex,gemini,cursor,copilot; do
  setup
  assert "project install: $tools" sh -c "cd '$sandbox/project' && HOME='$HOME' bash '$ROOT/install.sh' --project --tools '$tools' --profile terraform --client Client --prefix cl --local >/dev/null"
  assert "project agents: $tools" test -f "$sandbox/project/AGENTS.md"
  for skill_mapping in 'claude:.claude/skills' 'codex:.agents/skills' 'copilot:.claude/skills'; do
    skill_tool="${skill_mapping%%:*}"
    skill_root="${skill_mapping#*:}"
    case ",$tools," in
      *",$skill_tool,"*)
        assert "nested skill: $tools -> $skill_root" test -f "$sandbox/project/$skill_root/release-notes/scripts/config.py"
        assert "nested auditor: $tools -> $skill_root" test -f "$sandbox/project/$skill_root/engineering-auditor/scripts/repository_inventory.py"
        assert "project tests excluded: $tools -> $skill_root" sh -c "! find '$sandbox/project/$skill_root' -type f -name 'test_*.py' | grep -q ."
        assert "project AppleScript retired: $tools -> $skill_root" test ! -e "$sandbox/project/$skill_root/release-notes/scripts/make_outlook_draft.applescript"
        assert "project portable email helper: $tools -> $skill_root" test -f "$sandbox/project/$skill_root/release-notes/scripts/make_email_draft.py"
        ;;
    esac
  done
  if [ "$tools" = codex ]; then
    assert 'Codex-only install omits Claude settings' test ! -e "$sandbox/project/.claude/settings.json"
    assert 'Codex-only install omits Claude skill root' test ! -d "$sandbox/project/.claude/skills"
  fi
  teardown
done

printf '%s\n' '--- composable project classification ---'
setup
all_types='infrastructure,data-platform,data-engineering'
mixed_technologies='databricks,dabs,microsoft-fabric,snowflake,postgres,terraform,dbt,dlthub,podman,py,sql'
(cd "$sandbox/project" && run_install --project --tools claude,codex,gemini,cursor,copilot \
  --project-types data-engineering,infrastructure,data-platform \
  --technologies "$mixed_technologies" --client Client --local) >/dev/null
assert 'all project types canonicalized' contains "$sandbox/project/AGENTS.md" '**project types:** infrastructure, data-platform, data-engineering'
assert 'technologies canonicalized' contains "$sandbox/project/AGENTS.md" '**technologies:** databricks, databricks:asset-bundles, fabric, snowflake, postgresql, terraform, dbt, dlthub, podman, python, sql'
assert 'optional prefix omitted' not_contains "$sandbox/project/AGENTS.md" '**resource prefix:**'
assert 'composed settings valid JSON' sh -c "python3 -m json.tool '$sandbox/project/.claude/settings.json' >/dev/null"
assert 'composed settings deduplicated and deny-disjoint' python3 -c 'import json,sys; p=json.load(open(sys.argv[1]))["permissions"]; assert len(p["allow"]) == len(set(p["allow"])); assert len(p["deny"]) == len(set(p["deny"])); assert not set(p["allow"]) & set(p["deny"])' "$sandbox/project/.claude/settings.json"
assert 'Databricks allows require profile' python3 -c 'import json,sys; a=json.load(open(sys.argv[1]))["permissions"]["allow"]; assert all("--profile " in rule for rule in a if "databricks " in rule)' "$sandbox/project/.claude/settings.json"
assert 'Snowflake allows require connection when present' python3 -c 'import json,sys; a=json.load(open(sys.argv[1]))["permissions"]["allow"]; assert all("--connection " in rule or " -c " in rule for rule in a if "snow " in rule)' "$sandbox/project/.claude/settings.json"

mkdir -p "$sandbox/project-reordered"
(cd "$sandbox/project-reordered" && run_install --project --tools claude \
  --project-types "$all_types" \
  --technologies sql,python,podman,dlthub,dbt,terraform,postgresql,snowflake,fabric,databricks:asset-bundles,databricks \
  --client Client --local) >/dev/null
assert 'project metadata input-order invariant' cmp "$sandbox/project/AGENTS.md" "$sandbox/project-reordered/AGENTS.md"
assert 'composed settings input-order invariant' cmp "$sandbox/project/.claude/settings.json" "$sandbox/project-reordered/.claude/settings.json"

agents_checksum_before="$(checksum "$sandbox/project/AGENTS.md")"
(cd "$sandbox/project" && run_install --project --tools claude --local) >/dev/null
assert 'composable join preserves AGENTS' test "$(checksum "$sandbox/project/AGENTS.md")" = "$agents_checksum_before"
rc=0; (cd "$sandbox/project" && run_install --project --tools claude --project-types infrastructure --technologies "$mixed_technologies" --local) >/dev/null 2>&1 || rc=$?; assert 'composable join rejects mismatched project types' test "$rc" -ne 0
teardown

printf '%s\n' '--- all project type combinations ---'
setup
for project_types in \
  infrastructure data-platform data-engineering \
  infrastructure,data-platform infrastructure,data-engineering data-platform,data-engineering \
  infrastructure,data-platform,data-engineering; do
  project_path="$sandbox/project-${project_types//,/-}"
  mkdir -p "$project_path"
  assert "project types: $project_types" sh -c "cd '$project_path' && HOME='$HOME' bash '$ROOT/install.sh' --project --tools cursor --project-types '$project_types' --technologies sql --client Client --local >/dev/null"
done
assert 'non-Claude composable install omits settings' test ! -e "$sandbox/project-infrastructure/.claude/settings.json"
teardown

printf '%s\n' '--- component permissions and composable ownership ---'
setup
(cd "$sandbox/project" && run_install --project --tools claude \
  --project-types data-platform --technologies databricks:asset-bundles \
  --client Client --local) >/dev/null
assert 'component permission included' contains "$sandbox/project/.claude/settings.json" 'Bash(databricks bundle validate *--profile *)'
assert 'component does not inherit parent permission' not_contains "$sandbox/project/.claude/settings.json" 'Bash(databricks * list *--profile *)'
printf '\n{"user":"change"}\n' >> "$sandbox/project/.claude/settings.json"
(cd "$sandbox/project" && run_install --project --tools claude --local) >/dev/null
assert 'modified composed settings preserved by default' contains "$sandbox/project/.claude/settings.json" '"user":"change"'
(cd "$sandbox/project" && run_install --project --tools claude --force --local) >/dev/null
assert 'composed settings restored with force' sh -c "python3 -m json.tool '$sandbox/project/.claude/settings.json' >/dev/null"
assert 'composed settings replacement backed up' sh -c "find '$sandbox/project/.claude' -name 'settings.json.bak.*' -type f | grep -q ."
(cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm) >/dev/null
assert 'verified composed settings removed' test ! -e "$sandbox/project/.claude/settings.json"
assert 'verified composable AGENTS removed' test ! -e "$sandbox/project/AGENTS.md"
teardown

printf '%s\n' '--- partial composable join metadata ---'
setup
printf '%s\n' '# Project Instructions' '<!-- template: AGENTS | version: 5.0.0 -->' '- **project types:** data-engineering' > "$sandbox/project/AGENTS.md"
rc=0; (cd "$sandbox/project" && run_install --project --tools cursor --local) >/dev/null 2>&1 || rc=$?; assert 'partial composable metadata rejected' test "$rc" -ne 0
teardown

printf '%s\n' '--- legacy profile equivalence and join ---'
for legacy_profile in terraform databricks fabric; do
  setup
  (cd "$sandbox/project" && run_install --project --tools claude --profile "$legacy_profile" --client Client --prefix cl --local) >/dev/null
  assert "legacy settings unchanged: $legacy_profile" cmp "$sandbox/project/.claude/settings.json" "$ROOT/settings/claude/settings-$legacy_profile.json"
  legacy_agents_checksum="$(checksum "$sandbox/project/AGENTS.md")"
  (cd "$sandbox/project" && run_install --project --tools claude --local) >/dev/null
  assert "legacy join preserves AGENTS: $legacy_profile" test "$(checksum "$sandbox/project/AGENTS.md")" = "$legacy_agents_checksum"
  teardown
done

setup
(cd "$sandbox/project" && run_install --project --tools claude,codex,gemini,cursor,copilot --profile databricks --client Client --prefix cl --local) >/dev/null
assert 'Claude project shim installed' grep -Fqx '@AGENTS.md' "$sandbox/project/CLAUDE.md"
assert 'Gemini project shim installed' grep -Fqx '@AGENTS.md' "$sandbox/project/GEMINI.md"
assert 'Codex uses native AGENTS without shim' test ! -e "$sandbox/project/codex.md"
assert 'Cursor uses native AGENTS without shim' test ! -e "$sandbox/project/.cursor/rules/project.md"
assert 'Copilot uses native AGENTS without shim' test ! -e "$sandbox/project/.github/copilot-instructions.md"
assert 'Claude runtime scaffold README absent' test ! -e "$sandbox/project/.claude/rules/README.md"
assert 'shared project root recorded once' test "$(grep -Fc $'.claude/skills/adr/SKILL.md\t' "$sandbox/project/.mindflayer-managed.tsv")" -eq 1
export MINDFlAYER_HOME="$ROOT"
assert 'full directory initially synced' sh -c "cd '$sandbox/project' && '$ROOT/tools/check-skills-update.sh' >/dev/null"
printf 'drift\n' >> "$sandbox/project/.agents/skills/adr/agents/openai.yaml"
rc=0; (cd "$sandbox/project" && "$ROOT/tools/check-skills-update.sh" >/dev/null) || rc=$?
assert 'Codex nested drift detected' test "$rc" -ne 0
(cd "$sandbox/project" && "$ROOT/tools/sync-skills.sh" --force >/dev/null)
assert 'Codex nested drift repaired' sh -c "cd '$sandbox/project' && '$ROOT/tools/check-skills-update.sh' >/dev/null"
printf 'drift\n' >> "$sandbox/project/.claude/skills/adr/agents/openai.yaml"
rc=0; (cd "$sandbox/project" && "$ROOT/tools/check-skills-update.sh" >/dev/null) || rc=$?
assert 'Claude nested drift detected' test "$rc" -ne 0
(cd "$sandbox/project" && "$ROOT/tools/sync-skills.sh" --force >/dev/null)
assert 'all managed roots repaired' sh -c "cd '$sandbox/project' && '$ROOT/tools/check-skills-update.sh' >/dev/null"
unset MINDFlAYER_HOME
teardown

printf '%s\n' '--- lifecycle ignores unmanifested runtime artifacts ---'
setup
(cd "$sandbox/project" && run_install --project --tools codex --profile databricks --client Client --prefix cl --local) >/dev/null
toolkit_fixture="$sandbox/toolkit"
mkdir -p "$toolkit_fixture" "$toolkit_fixture/skills/adr/__pycache__" "$sandbox/project/.agents/skills/adr/__pycache__"
cp "$ROOT/manifest.tsv" "$toolkit_fixture/manifest.tsv"
cp -R "$ROOT/skills/." "$toolkit_fixture/skills/"
printf 'source cache\n' > "$toolkit_fixture/skills/adr/__pycache__/source.pyc"
printf 'target cache\n' > "$sandbox/project/.agents/skills/adr/__pycache__/target.pyc"
export MINDFlAYER_HOME="$toolkit_fixture"
assert 'unmanifested caches do not report drift' sh -c "cd '$sandbox/project' && '$ROOT/tools/check-skills-update.sh' >/dev/null"
printf 'retired owned file\n' > "$sandbox/project/.agents/skills/adr/retired.md"
printf '%s\tfile\t%s\n' '.agents/skills/adr/retired.md' "$(checksum "$sandbox/project/.agents/skills/adr/retired.md")" >> "$sandbox/project/.mindflayer-managed.tsv"
rc=0; (cd "$sandbox/project" && "$ROOT/tools/check-skills-update.sh" >/dev/null 2>&1) || rc=$?
assert 'owned obsolete skill file reports drift' test "$rc" -ne 0
(cd "$sandbox/project" && "$ROOT/tools/sync-skills.sh" >/dev/null)
assert 'owned obsolete skill file removed' test ! -e "$sandbox/project/.agents/skills/adr/retired.md"
assert 'unowned cache survives obsolete reconciliation' test -f "$sandbox/project/.agents/skills/adr/__pycache__/target.pyc"
printf 'drift\n' >> "$sandbox/project/.agents/skills/adr/agents/openai.yaml"
(cd "$sandbox/project" && "$ROOT/tools/sync-skills.sh" --force >/dev/null)
assert 'sync does not copy source cache' test ! -e "$sandbox/project/.agents/skills/adr/__pycache__/source.pyc"
assert 'sync preserves unmanifested target cache' test -f "$sandbox/project/.agents/skills/adr/__pycache__/target.pyc"
assert 'manifested drift repaired with caches present' sh -c "cd '$sandbox/project' && '$ROOT/tools/check-skills-update.sh' >/dev/null"
unset MINDFlAYER_HOME
teardown

printf '%s\n' '--- project compatibility migration ---'
setup
mkdir -p \
  "$sandbox/project/.claude/rules" \
  "$sandbox/project/.claude/commands" \
  "$sandbox/project/.claude/agents" \
  "$sandbox/project/.claude/hooks" \
  "$sandbox/project/.cursor/rules" \
  "$sandbox/project/.github"
ownership_file="$sandbox/project/.mindflayer-managed.tsv"
for legacy_path in \
  codex.md \
  gemini.md \
  .claude/rules/README.md \
  .claude/commands/README.md \
  .claude/agents/README.md \
  .claude/hooks/README.md \
  .cursor/rules/project.md; do
  printf 'legacy managed artifact\n' > "$sandbox/project/$legacy_path"
  printf '%s\tfile\t%s\n' "$legacy_path" "$(checksum "$sandbox/project/$legacy_path")" >> "$ownership_file"
done
printf 'user modification\n' >> "$sandbox/project/.claude/rules/README.md"
ln -s ../AGENTS.md "$sandbox/project/.github/copilot-instructions.md"
printf '%s\tsymlink\t%s\n' '.github/copilot-instructions.md' '../AGENTS.md' >> "$ownership_file"
(cd "$sandbox/project" && run_install --project --tools claude,codex,gemini,cursor,copilot --profile terraform --client Client --prefix cl --local) >/dev/null
assert 'legacy Codex shim removed' test ! -e "$sandbox/project/codex.md"
assert 'legacy Gemini shim replaced with native casing' test "$(find "$sandbox/project" -maxdepth 1 -name 'GEMINI.md' -print | wc -l | tr -d ' ')" -eq 1
assert 'legacy lowercase Gemini entry removed' test "$(find "$sandbox/project" -maxdepth 1 -name 'gemini.md' -print | wc -l | tr -d ' ')" -eq 0
assert 'unchanged Claude command scaffold removed' test ! -e "$sandbox/project/.claude/commands/README.md"
assert 'unchanged Claude agent scaffold removed' test ! -e "$sandbox/project/.claude/agents/README.md"
assert 'unchanged Claude hook scaffold removed' test ! -e "$sandbox/project/.claude/hooks/README.md"
assert 'modified Claude rule scaffold preserved' contains "$sandbox/project/.claude/rules/README.md" 'user modification'
assert 'unchanged Cursor shim removed' test ! -e "$sandbox/project/.cursor/rules/project.md"
assert 'unchanged Copilot symlink removed' test ! -e "$sandbox/project/.github/copilot-instructions.md"
assert 'Cursor ownership record removed' not_contains "$ownership_file" '.cursor/rules/project.md'
assert 'Copilot ownership record removed' not_contains "$ownership_file" '.github/copilot-instructions.md'
teardown

printf '%s\n' '--- modified legacy shim preservation ---'
setup
mkdir -p "$sandbox/project/.cursor/rules" "$sandbox/project/.github"
ownership_file="$sandbox/project/.mindflayer-managed.tsv"
printf 'legacy managed Cursor shim\n' > "$sandbox/project/.cursor/rules/project.md"
printf '%s\tfile\t%s\n' '.cursor/rules/project.md' "$(checksum "$sandbox/project/.cursor/rules/project.md")" >> "$ownership_file"
printf 'user modification\n' >> "$sandbox/project/.cursor/rules/project.md"
ln -s ../AGENTS.md "$sandbox/project/.github/copilot-instructions.md"
printf '%s\tsymlink\t%s\n' '.github/copilot-instructions.md' '../AGENTS.md' >> "$ownership_file"
ln -sfn ../OTHER.md "$sandbox/project/.github/copilot-instructions.md"
(cd "$sandbox/project" && run_install --project --tools cursor,copilot --profile terraform --client Client --prefix cl --local) >/dev/null
assert 'modified Cursor shim preserved' contains "$sandbox/project/.cursor/rules/project.md" 'user modification'
assert 'modified Cursor ownership retained' contains "$ownership_file" '.cursor/rules/project.md'
assert 'changed Copilot symlink preserved' test "$(readlink "$sandbox/project/.github/copilot-instructions.md")" = '../OTHER.md'
assert 'changed Copilot ownership retained' contains "$ownership_file" '.github/copilot-instructions.md'
teardown

printf '%s\n' '--- missing legacy ownership cleanup ---'
setup
ownership_file="$sandbox/project/.mindflayer-managed.tsv"
printf '%s\tfile\t%s\n' '.cursor/rules/project.md' 'missing-proof' > "$ownership_file"
printf '%s\tsymlink\t%s\n' '.github/copilot-instructions.md' '../AGENTS.md' >> "$ownership_file"
(cd "$sandbox/project" && run_install --project --tools cursor,copilot --profile terraform --client Client --prefix cl --local) >/dev/null
assert 'missing Cursor ownership forgotten' not_contains "$ownership_file" '.cursor/rules/project.md'
assert 'missing Copilot ownership forgotten' not_contains "$ownership_file" '.github/copilot-instructions.md'
teardown

printf '%s\n' '--- unowned legacy shim preservation ---'
setup
mkdir -p "$sandbox/project/.cursor/rules" "$sandbox/project/.github"
printf 'unowned Cursor guidance\n' > "$sandbox/project/.cursor/rules/project.md"
printf 'unowned Copilot guidance\n' > "$sandbox/project/.github/copilot-instructions.md"
(cd "$sandbox/project" && run_install --project --tools cursor,copilot --profile terraform --client Client --prefix cl --local) >/dev/null
assert 'unowned Cursor shim preserved' contains "$sandbox/project/.cursor/rules/project.md" 'unowned Cursor guidance'
assert 'unowned Copilot shim preserved' contains "$sandbox/project/.github/copilot-instructions.md" 'unowned Copilot guidance'
teardown

printf '%s\n' '--- project entrypoint uninstall ---'
setup
(cd "$sandbox/project" && run_install --project --tools claude,codex,gemini,cursor,copilot --profile fabric --client Client --prefix cl --local) >/dev/null
(cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm) >/dev/null
assert 'Claude project shim removed' test ! -e "$sandbox/project/CLAUDE.md"
assert 'Gemini project shim removed' test ! -e "$sandbox/project/GEMINI.md"
assert 'Cursor project shim remains absent' test ! -e "$sandbox/project/.cursor/rules/project.md"
assert 'Copilot project shim remains absent' test ! -e "$sandbox/project/.github/copilot-instructions.md"
teardown

printf '%s\n' '--- ownership ledger containment ---'
setup
printf 'outside data\n' > "$sandbox/outside.txt"
printf '%s\tfile\t%s\n' '../outside.txt' "$(checksum "$sandbox/outside.txt")" > "$sandbox/project/.mindflayer-managed.tsv"
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm >/dev/null 2>&1) || rc=$?
assert 'uninstall rejects relative ledger escape' test "$rc" -ne 0
assert 'relative ledger escape target preserved' test -f "$sandbox/outside.txt"
mkdir -p "$sandbox/outside-directory"
printf 'symlink escape data\n' > "$sandbox/outside-directory/victim.txt"
ln -s "$sandbox/outside-directory" "$sandbox/project/escape"
printf '%s\tfile\t%s\n' 'escape/victim.txt' "$(checksum "$sandbox/outside-directory/victim.txt")" > "$sandbox/project/.mindflayer-managed.tsv"
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm >/dev/null 2>&1) || rc=$?
assert 'uninstall rejects symlinked parent escape' test "$rc" -ne 0
assert 'symlinked parent escape target preserved' test -f "$sandbox/outside-directory/victim.txt"
teardown

setup
printf 'AGENTS.md\tfile\tproof\n' > "$sandbox/external-state.tsv"
ln -s "$sandbox/external-state.tsv" "$sandbox/project/.mindflayer-managed.tsv"
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm >/dev/null 2>&1) || rc=$?
assert 'uninstall rejects symlink ownership state' test "$rc" -ne 0
assert 'symlink ownership state target preserved' test -f "$sandbox/external-state.tsv"
teardown

setup
printf 'outside data\n' > "$sandbox/outside.txt"
printf '%s\tfile\t%s\n' '../outside.txt' "$(checksum "$sandbox/outside.txt")" > "$sandbox/project/.mindflayer-managed.tsv"
rc=0; (cd "$sandbox/project" && run_install --project --tools cursor --profile terraform --client Client --prefix cl --local >/dev/null 2>&1) || rc=$?
assert 'installer rejects unsafe existing ledger' test "$rc" -ne 0
assert 'unsafe ledger rejected before project writes' test ! -e "$sandbox/project/AGENTS.md"
assert 'installer preserves escaped ledger target' test -f "$sandbox/outside.txt"
teardown

printf '%s\n' '--- lifecycle ownership boundaries ---'
setup
mkdir -p "$sandbox/project/.agents/skills/adr"
printf 'user skill\n' > "$sandbox/project/.agents/skills/adr/SKILL.md"
export MINDFLAYER_HOME="$ROOT"
rc=0; (cd "$sandbox/project" && "$ROOT/tools/check-skills-update.sh" >/dev/null 2>&1) || rc=$?
assert 'check rejects unmanaged skill root' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && "$ROOT/tools/sync-skills.sh" --force >/dev/null 2>&1) || rc=$?
assert 'sync rejects unmanaged skill root' test "$rc" -ne 0
assert 'unmanaged skill remains unchanged' contains "$sandbox/project/.agents/skills/adr/SKILL.md" 'user skill'
unset MINDFLAYER_HOME
teardown

setup
printf '%s\tfile\tproof\n' \
  '/tmp/outside/skills/adr/SKILL.md' \
  '../outside/skills/adr/SKILL.md' > "$sandbox/project/.mindflayer-managed.tsv"
export MINDFLAYER_HOME="$ROOT"
rc=0; (cd "$sandbox/project" && "$ROOT/tools/check-skills-update.sh" >/dev/null 2>&1) || rc=$?
assert 'check rejects unsafe ownership paths' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && "$ROOT/tools/sync-skills.sh" --force >/dev/null 2>&1) || rc=$?
assert 'sync rejects unsafe ownership paths' test "$rc" -ne 0
unset MINDFLAYER_HOME
teardown

setup
printf '%s\n' '# user rules' '.claude/settings.local.json' > "$sandbox/project/.gitignore"
mkdir -p "$sandbox/project/docs/adr"
(cd "$sandbox/project" && run_install --project --tools codex --profile terraform --client Client --prefix cl --local) >/dev/null
(cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm) >/dev/null
assert 'Codex project skills removed' test ! -e "$sandbox/project/.agents/skills/adr/SKILL.md"
assert 'empty Codex managed directories removed' test ! -d "$sandbox/project/.agents"
assert 'Codex project shim remains absent' test ! -e "$sandbox/project/codex.md"
assert 'pre-existing gitignore line preserved' contains "$sandbox/project/.gitignore" '.claude/settings.local.json'
assert 'toolkit gitignore line removed' not_contains "$sandbox/project/.gitignore" 'CLAUDE.local.md'
assert 'pre-existing docs/adr preserved' test -d "$sandbox/project/docs/adr"
teardown

printf '%s\n' '--- project skill selection ---'
tree_checksum() { (cd "$1" && find . -type f ! -name '.mindflayer-managed.tsv' -print | LC_ALL=C sort | xargs cksum | cksum); }
pty_install() {
  local keys="$1"; shift
  env -u MINDFLAYER_NONINTERACTIVE -u CI TERM=dumb python3 "$ROOT/tests/pty_run.py" --timeout 60 --input "$keys" -- "$@"
}
new_selected_project() {
  (cd "$sandbox/project" && run_install --project --tools claude,codex --project-types infrastructure \
    --technologies terraform --client Client "$@")
}

setup
new_selected_project --skills smart-commit,adr >/dev/null
assert 'selected skills installed in every root' sh -c "test -f '$sandbox/project/.claude/skills/adr/SKILL.md' && test -f '$sandbox/project/.agents/skills/smart-commit/SKILL.md'"
assert 'unselected skills not installed' test ! -e "$sandbox/project/.claude/skills/release-notes"
assert 'selection recorded in manifest order' grep -Fqx -- '- **skills:** adr, smart-commit' "$sandbox/project/AGENTS.md"
assert 'selection line in repository identity section' awk '/^## Repository identity/{s=1} /^## Project contract/{exit !(found)} s && /^- \*\*skills:\*\*/{found=1}' "$sandbox/project/AGENTS.md"
assert 'ownership limited to selected skills' sh -c "! grep -F 'skills/release-notes/' '$sandbox/project/.mindflayer-managed.tsv'"
before="$(tree_checksum "$sandbox/project")"
status_output="$(cd "$sandbox/project" && run_install --project --tools claude,codex --skills-status 2>&1)"; rc=$?
assert 'skills status succeeds' test "$rc" -eq 0
assert 'skills status writes nothing' test "$before" = "$(tree_checksum "$sandbox/project")"
assert 'skills status reports selection' sh -c "printf '%s' \"\$1\" | grep -Fq 'Selected in AGENTS.md: adr, smart-commit'" _ "$status_output"
assert 'skills status marks up to date and not installed' sh -c "printf '%s' \"\$1\" | grep -Eq '\[x\] adr +up to date' && printf '%s' \"\$1\" | grep -Eq '\[ \] release-notes +not installed'" _ "$status_output"
assert 'piped output has no color codes' sh -c "! printf '%s' \"\$1\" | grep -q \"\$(printf '\\033')\"" _ "$status_output"
(cd "$sandbox/project" && run_install --project --tools claude,codex) >/dev/null
assert 'join keeps stored selection' test ! -e "$sandbox/project/.claude/skills/release-notes"
teardown

setup
new_selected_project --skills adr --prefix cl >/dev/null
(cd "$sandbox/project" && run_install --project --tools claude,codex --skills all) >/dev/null
assert 'selecting all removes the skills line' not_contains "$sandbox/project/AGENTS.md" '**skills:**'
assert 'selecting all installs every skill' test -f "$sandbox/project/.agents/skills/release-notes/scripts/config.py"
mkdir -p "$sandbox/default"
(cd "$sandbox/default" && run_install --project --tools claude,codex --project-types infrastructure --technologies terraform --client Client --prefix cl) >/dev/null
assert 'all-skills AGENTS.md equals default install' cmp -s "$sandbox/project/AGENTS.md" "$sandbox/default/AGENTS.md"
(cd "$sandbox/project" && run_install --project --tools claude,codex --skills none) >/dev/null
assert 'none records an explicit empty selection' grep -Fqx -- '- **skills:** none' "$sandbox/project/AGENTS.md"
assert 'none removes unchanged skill files and directories' sh -c "! find '$sandbox/project/.claude/skills' '$sandbox/project/.agents/skills' -type f 2>/dev/null | grep -q ."
teardown

setup
(cd "$sandbox/project" && run_install --project --tools claude --profile terraform --client Client --prefix cl --skills terraform-scaffold) >/dev/null
assert 'legacy template records selection after metadata' sh -c "grep -A1 -F -- '- **resource prefix:**' '$sandbox/project/AGENTS.md' | grep -Fqx -- '- **skills:** terraform-scaffold'"
printf '%s\n' "$(sed 's/^- \*\*skills:\*\*.*/- **skills:** terraform-scaffold, retired-skill/' "$sandbox/project/AGENTS.md")" > "$sandbox/project/AGENTS.md"
output="$(cd "$sandbox/project" && run_install --project --tools claude 2>&1)"; rc=$?
assert 'unknown stored skill needs migration' test "$rc" -eq 2
assert 'unknown stored skill is reported' sh -c "printf '%s' \"\$1\" | grep -Fq \"selects skill 'retired-skill'\"" _ "$output"
assert 'unknown stored skill is listed for migration' sh -c "printf '%s' \"\$1\" | grep -Fq 'The skills line in AGENTS.md is invalid'" _ "$output"
assert 'invalid skills line is kept as written' grep -Fqx -- '- **skills:** terraform-scaffold, retired-skill' "$sandbox/project/AGENTS.md"
assert 'valid skills of an invalid line stay installed' test -f "$sandbox/project/.claude/skills/terraform-scaffold/SKILL.md"
teardown

setup
new_selected_project --skills adr,kimball-model >/dev/null
printf '%s\n' "$(sed 's/^- \*\*skills:\*\*.*/- **skills:** adr, kimbal-model/' "$sandbox/project/AGENTS.md")" > "$sandbox/project/AGENTS.md"
rc=0; (cd "$sandbox/project" && run_install --project --tools claude,codex) >/dev/null 2>&1 || rc=$?
assert 'misspelled skill needs migration' test "$rc" -eq 2
assert 'misspelled skill is not removed by install' test -f "$sandbox/project/.claude/skills/kimball-model/SKILL.md"
printf '%s\n' "$(sed 's/^- \*\*skills:\*\*.*/- **skills:**/' "$sandbox/project/AGENTS.md")" > "$sandbox/project/AGENTS.md"
rc=0; (cd "$sandbox/project" && run_install --project --tools claude,codex) >/dev/null 2>&1 || rc=$?
assert 'empty skills line needs migration' test "$rc" -eq 2
assert 'empty skills line removes nothing' sh -c "test -f '$sandbox/project/.claude/skills/adr/SKILL.md' && test -f '$sandbox/project/.agents/skills/kimball-model/SKILL.md'"
status_output="$(cd "$sandbox/project" && run_install --project --tools claude,codex --skills-status 2>&1)"
assert 'skills status reports an invalid line' sh -c "printf '%s' \"\$1\" | grep -Fq 'invalid skills line'" _ "$status_output"
teardown

setup
for bad in bogus adr,adr all,adr ''; do
  rc=0; new_selected_project --skills "$bad" >/dev/null 2>&1 || rc=$?
  assert "invalid --skills rejected: '$bad'" test "$rc" -ne 0
done
assert 'invalid selection wrote nothing' test ! -e "$sandbox/project/AGENTS.md"
output="$(new_selected_project --skills bogus 2>&1)"
assert 'unknown skill error lists available skills' sh -c "printf '%s' \"\$1\" | grep -Fq 'available skills: adr, branch-cleanup'" _ "$output"
rc=0; run_install --global --tools claude --skills adr >/dev/null 2>&1 || rc=$?
assert '--skills rejected for global install' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools claude --skills-status --force) >/dev/null 2>&1 || rc=$?
assert '--skills-status rejects --force' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools gemini --skills adr --project-types infrastructure --technologies terraform --client Client) >/dev/null 2>&1 || rc=$?
assert '--skills needs a tool with a skill root' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools claude --interactive --project-types infrastructure --technologies terraform --client Client) >/dev/null 2>&1 || rc=$?
assert '--interactive needs a terminal' test "$rc" -ne 0
rc=0; (cd "$sandbox/project" && run_install --project --tools claude --interactive --skills adr --project-types infrastructure --technologies terraform --client Client) >/dev/null 2>&1 || rc=$?
assert '--skills and --interactive conflict' test "$rc" -eq 1
teardown

setup
new_selected_project --skills adr >/dev/null
mv "$sandbox/project/AGENTS.md" "$sandbox/outside-AGENTS.md"
ln -s "$sandbox/outside-AGENTS.md" "$sandbox/project/AGENTS.md"
outside_before="$(checksum "$sandbox/outside-AGENTS.md")"
rc=0; (cd "$sandbox/project" && run_install --project --tools claude,codex --skills adr,smart-pr) >/dev/null 2>&1 || rc=$?
assert 'symlinked AGENTS.md selection change refused' test "$rc" -eq 1
assert 'symlinked AGENTS.md target unchanged' test "$outside_before" = "$(checksum "$sandbox/outside-AGENTS.md")"
assert 'refused selection change installs nothing' test ! -e "$sandbox/project/.claude/skills/smart-pr"
teardown

printf '%s\n' '--- release updates, local changes, and migration ---'
setup
bundle="$sandbox/bundle"
copy_test_bundle "$bundle"
(cd "$sandbox/project" && bash "$bundle/install.sh" --project --tools claude,codex --project-types infrastructure --technologies terraform --client Client --skills adr,smart-commit </dev/null) >/dev/null
printf 'Release line added upstream.\n' >> "$bundle/skills/adr/SKILL.md"
printf 'my local customization\n' >> "$sandbox/project/.claude/skills/smart-commit/SKILL.md"
printf 'Release change to smart-commit.\n' >> "$bundle/skills/smart-commit/SKILL.md"
status_output="$(cd "$sandbox/project" && bash "$bundle/install.sh" --project --tools claude,codex --skills-status </dev/null 2>&1)"
assert 'status shows update available' sh -c "printf '%s' \"\$1\" | grep -Eq '\[x\] adr +update available'" _ "$status_output"
assert 'status shows local changes' sh -c "printf '%s' \"\$1\" | grep -Eq '\[x\] smart-commit +local changes'" _ "$status_output"
assert 'status diff shows release line' sh -c "printf '%s' \"\$1\" | grep -Fqx '+Release line added upstream.'" _ "$status_output"
output="$(cd "$sandbox/project" && bash "$bundle/install.sh" --project --tools claude,codex </dev/null 2>&1)"; rc=$?
assert 'local changes exit with migration status 2' test "$rc" -eq 2
assert 'release update applied without --force' cmp -s "$bundle/skills/adr/SKILL.md" "$sandbox/project/.claude/skills/adr/SKILL.md"
assert 'release update diff labels installed and release' sh -c "printf '%s' \"\$1\" | grep -Fq -- '--- .claude/skills/adr/SKILL.md (installed)'" _ "$output"
assert 'release update recorded new ownership proof' grep -Fq ".claude/skills/adr/SKILL.md"$'\t'"file"$'\t'"$(checksum "$sandbox/project/.claude/skills/adr/SKILL.md")" "$sandbox/project/.mindflayer-managed.tsv"
assert 'locally changed file kept' contains "$sandbox/project/.claude/skills/smart-commit/SKILL.md" 'my local customization'
assert 'unchanged copy in other root updated' cmp -s "$bundle/skills/smart-commit/SKILL.md" "$sandbox/project/.agents/skills/smart-commit/SKILL.md"
assert 'local diff flags migration' sh -c "printf '%s' \"\$1\" | grep -Fq 'LOCAL CHANGES - migration required'" _ "$output"
assert 'local diff shows the local line as removed' sh -c "printf '%s' \"\$1\" | grep -Fqx -- '-my local customization'" _ "$output"
assert 'migration summary lists kept file' sh -c "printf '%s' \"\$1\" | grep -Fq '! .claude/skills/smart-commit/SKILL.md  (release: smart-commit'" _ "$output"
output="$(cd "$sandbox/project" && bash "$bundle/install.sh" --project --tools claude,codex --force </dev/null 2>&1)"; rc=$?
assert 'forced replacement completes' test "$rc" -eq 0
assert 'forced replacement applies release' cmp -s "$bundle/skills/smart-commit/SKILL.md" "$sandbox/project/.claude/skills/smart-commit/SKILL.md"
assert 'forced replacement keeps a backup' sh -c "grep -Fq 'my local customization' '$sandbox/project/.claude/skills/smart-commit/'SKILL.md.bak.*"
assert 'forced replacement reports the backup' sh -c "printf '%s' \"\$1\" | grep -Fq 'your previous version was saved'" _ "$output"
printf 'edited before removal\n' >> "$sandbox/project/.agents/skills/smart-commit/agents/openai.yaml"
output="$(cd "$sandbox/project" && bash "$bundle/install.sh" --project --tools claude,codex --skills adr </dev/null 2>&1)"; rc=$?
assert 'deselecting an edited skill needs migration' test "$rc" -eq 2
assert 'deselection removes unchanged files' test ! -e "$sandbox/project/.agents/skills/smart-commit/SKILL.md"
assert 'deselection keeps edited files' contains "$sandbox/project/.agents/skills/smart-commit/agents/openai.yaml" 'edited before removal'
assert 'deselection removes empty directories' test ! -e "$sandbox/project/.claude/skills/smart-commit/agents"
assert 'deselection is reported' sh -c "printf '%s' \"\$1\" | grep -Fq '(deselected)'" _ "$output"
teardown

printf '%s\n' '--- interactive skill picker ---'
setup
if python3 -c 'import pty' >/dev/null 2>&1; then
  output="$(cd "$sandbox/project" && pty_install $'n\n1 3\nzz 99\n\ny\n' bash "$ROOT/install.sh" --project --tools claude --project-types infrastructure --technologies terraform --client Client)"; rc=$?
  assert 'picker install succeeds' test "$rc" -eq 0
  assert 'picker selection recorded' grep -Fqx -- '- **skills:** adr, engineering-auditor' "$sandbox/project/AGENTS.md"
  assert 'picker explains ignored input' sh -c "printf '%s' \"\$1\" | grep -Fq \"Ignored 'zz'\"" _ "$output"
  assert 'picker lists descriptions' sh -c "printf '%s' \"\$1\" | grep -Fq 'Create or revise an architecture decision record'" _ "$output"
  assert 'picker summarizes planned changes' sh -c "printf '%s' \"\$1\" | grep -Eq '\\+ install +engineering-auditor'" _ "$output"
  assert 'TERM=dumb disables color' sh -c "! printf '%s' \"\$1\" | grep -q \"\$(printf '\\033')\\[3\"" _ "$output"
  mkdir -p "$sandbox/cancelled"
  rc=0; (cd "$sandbox/cancelled" && pty_install $'q\n' bash "$ROOT/install.sh" --project --tools claude --project-types infrastructure --technologies terraform --client Client) >/dev/null || rc=$?
  assert 'picker cancel exits non-zero' test "$rc" -ne 0
  assert 'picker cancel writes nothing' sh -c "test -z \"\$(ls -A '$sandbox/cancelled')\""
  export MINDFLAYER_HOME="$ROOT"
  output="$(cd "$sandbox/project" && pty_install $'smart-pr\n\n' bash "$ROOT/tools/sync-skills.sh" --add)"; rc=$?
  assert 'sync --add picker succeeds' test "$rc" -eq 0
  assert 'sync --add picker lists only unselected skills' sh -c "! printf '%s' \"\$1\" | grep -Eq '^  \[.\] +[0-9]+ adr '" _ "$output"
  assert 'sync --add picker records selection' grep -Fqx -- '- **skills:** adr, engineering-auditor, smart-pr' "$sandbox/project/AGENTS.md"
  assert 'sync --add picker installs skill' test -f "$sandbox/project/.claude/skills/smart-pr/SKILL.md"
  unset MINDFLAYER_HOME
else
  printf 'SKIP interactive picker tests (python3 pty unavailable)\n'
fi
teardown

printf '%s\n' '--- selection-aware lifecycle ---'
setup
bundle="$sandbox/bundle"
copy_test_bundle "$bundle"
(cd "$sandbox/project" && bash "$bundle/install.sh" --project --tools claude --project-types infrastructure --technologies terraform --client Client --skills adr </dev/null) >/dev/null
export MINDFLAYER_HOME="$bundle"
output="$(cd "$sandbox/project" && bash "$ROOT/tools/check-skills-update.sh" 2>&1)"; rc=$?
assert 'check passes with unselected skills' test "$rc" -eq 0
assert 'check lists unselected skills as available' sh -c "printf '%s' \"\$1\" | grep -Eq '^release-notes +available \(not selected\)'" _ "$output"
printf 'Upstream change.\n' >> "$bundle/skills/adr/SKILL.md"
output="$(cd "$sandbox/project" && bash "$ROOT/tools/check-skills-update.sh" 2>&1)"; rc=$?
assert 'check reports update available' sh -c "printf '%s' \"\$1\" | grep -Eq '^adr +UPDATE AVAILABLE'" _ "$output"
assert 'check fails when an update is available' test "$rc" -eq 1
output="$(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --dry-run 2>&1)"; rc=$?
assert 'sync dry run shows diff' sh -c "printf '%s' \"\$1\" | grep -Fqx '+Upstream change.'" _ "$output"
assert 'sync dry run writes nothing' not_contains "$sandbox/project/.claude/skills/adr/SKILL.md" 'Upstream change.'
(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh") >/dev/null; rc=$?
assert 'sync applies release update without --force' contains "$sandbox/project/.claude/skills/adr/SKILL.md" 'Upstream change.'
assert 'sync release update exits 0' test "$rc" -eq 0
printf 'local\n' >> "$sandbox/project/.claude/skills/adr/references/promotion.md"
printf 'Another upstream change.\n' >> "$bundle/skills/adr/references/promotion.md"
output="$(cd "$sandbox/project" && bash "$ROOT/tools/check-skills-update.sh" 2>&1)"
assert 'check reports local changes' sh -c "printf '%s' \"\$1\" | grep -Eq '^adr +LOCAL CHANGES'" _ "$output"
output="$(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" 2>&1)"; rc=$?
assert 'sync keeps local changes with status 2' test "$rc" -eq 2
assert 'sync lists migration' sh -c "printf '%s' \"\$1\" | grep -Fq 'Migration required'" _ "$output"
assert 'sync keeps locally changed file' contains "$sandbox/project/.claude/skills/adr/references/promotion.md" 'local'
output="$(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --force 2>&1)"; rc=$?
assert 'forced sync completes' test "$rc" -eq 0
assert 'forced sync applies the release' contains "$sandbox/project/.claude/skills/adr/references/promotion.md" 'Another upstream change.'
assert 'forced sync backs up the single file' sh -c "grep -qx 'local' '$sandbox/project/.claude/skills/adr/references/'promotion.md.bak.*"
assert 'forced sync creates no discoverable skill backup' sh -c "! ls -d '$sandbox/project/.claude/skills/'adr.bak.* 2>/dev/null | grep -q ."
assert 'forced sync reports the backup' sh -c "printf '%s' \"\$1\" | grep -Fq 'promotion.md.bak.'" _ "$output"
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add </dev/null) >/dev/null 2>&1 || rc=$?
assert 'sync --add without names needs a terminal' test "$rc" -ne 0
output="$(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add </dev/null 2>&1)"
assert 'sync --add without terminal lists available skills' sh -c "printf '%s' \"\$1\" | grep -Fq 'Available: branch-cleanup'" _ "$output"
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add bogus) >/dev/null 2>&1 || rc=$?
assert 'sync --add rejects unknown skill' test "$rc" -ne 0
(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add kimball-model --dry-run) >/dev/null
assert 'sync --add dry run does not change selection' grep -Fqx -- '- **skills:** adr' "$sandbox/project/AGENTS.md"
(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add kimball-model) >/dev/null
assert 'sync --add records selection' grep -Fqx -- '- **skills:** adr, kimball-model' "$sandbox/project/AGENTS.md"
assert 'sync --add installs skill' test -f "$sandbox/project/.claude/skills/kimball-model/references/modeling.md"
assert 'sync --add keeps AGENTS.md ownership proof current' grep -Fq "AGENTS.md"$'\t'"file"$'\t'"$(checksum "$sandbox/project/AGENTS.md")" "$sandbox/project/.mindflayer-managed.tsv"
unset MINDFLAYER_HOME
teardown

printf '%s\n' '--- lifecycle edge cases ---'
setup
export MINDFLAYER_HOME="$ROOT"
new_selected_project --skills none >/dev/null
assert 'skill roots are recorded before any skill' sh -c "head -2 '$sandbox/project/.mindflayer-managed.tsv' | cut -f1,3 | sort | tr '\t\n' ' ' | grep -Fqx '.agents/skills skill-root .claude/skills skill-root '"
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/check-skills-update.sh") >/dev/null 2>&1 || rc=$?
assert 'check works with no skills installed' test "$rc" -eq 0
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add adr,kimball-model) >/dev/null 2>&1 || rc=$?
assert 'sync --add works after selecting none' test "$rc" -eq 0
assert 'sync --add installs into every recorded root' sh -c "test -f '$sandbox/project/.claude/skills/adr/SKILL.md' && test -f '$sandbox/project/.agents/skills/kimball-model/SKILL.md'"

sed_agents() { printf '%s\n' "$(sed "$1" "$sandbox/project/AGENTS.md")" > "$sandbox/project/AGENTS.md"; }
sed_agents 's/^- \*\*skills:\*\*.*/- **skills:** adr, kimbal-model/'
output="$(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" 2>&1)"; rc=$?
assert 'sync with a misspelled skill needs migration' test "$rc" -eq 2
assert 'sync never removes a misspelled skill' test -f "$sandbox/project/.claude/skills/kimball-model/references/modeling.md"
assert 'sync explains the invalid line' sh -c "printf '%s' \"\$1\" | grep -Fq 'The skills line in AGENTS.md is invalid'" _ "$output"
output="$(cd "$sandbox/project" && bash "$ROOT/tools/check-skills-update.sh" 2>&1)"; rc=$?
assert 'check reports an invalid selection' sh -c "printf '%s' \"\$1\" | grep -Eq '^AGENTS.md +INVALID SELECTION'" _ "$output"
assert 'check fails on an invalid selection' test "$rc" -eq 1
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add smart-pr) >/dev/null 2>&1 || rc=$?
assert 'sync --add refuses an invalid selection' test "$rc" -eq 1
assert 'refused --add keeps the line as written' grep -Fqx -- '- **skills:** adr, kimbal-model' "$sandbox/project/AGENTS.md"
sed_agents 's/^- \*\*skills:\*\*.*/- **skills:**/'
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh") >/dev/null 2>&1 || rc=$?
assert 'sync with an empty skills line needs migration' test "$rc" -eq 2
assert 'sync with an empty skills line removes nothing' sh -c "test -f '$sandbox/project/.claude/skills/adr/SKILL.md' && test -f '$sandbox/project/.claude/skills/kimball-model/SKILL.md'"

sed_agents 's/^- \*\*skills:\*\*.*/- **skills:** adr/'
(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh") >/dev/null 2>&1
assert 'deselection removes empty skill directories' test ! -e "$sandbox/project/.claude/skills/kimball-model"

sed_agents 's/^- \*\*skills:\*\*.*/- **skills:** adr, kimball-model/'
(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh") >/dev/null 2>&1
mkdir -p "$sandbox/outside"
rm -rf "$sandbox/project/.claude/skills/kimball-model"
ln -s "$sandbox/outside" "$sandbox/project/.claude/skills/kimball-model"
output="$(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" 2>&1)"; rc=$?
assert 'linked skill directory is kept for migration' test "$rc" -eq 2
assert 'linked skill directory is reported' sh -c "printf '%s' \"\$1\" | grep -Fq 'a link or file replaces the skill directory'" _ "$output"
assert 'other skills still sync next to a linked skill' test -f "$sandbox/project/.agents/skills/kimball-model/SKILL.md"
assert 'sync never writes through a skill link' sh -c "! find '$sandbox/outside' -type f | grep -q ."
output="$(cd "$sandbox/project" && bash "$ROOT/tools/check-skills-update.sh" 2>&1)"
assert 'check reports a linked skill as local changes' sh -c "printf '%s' \"\$1\" | grep -Eq '^kimball-model +LOCAL CHANGES'" _ "$output"
rc=0; (cd "$sandbox/project" && bash "$ROOT/install.sh" --project --tools claude,codex </dev/null) >/dev/null 2>&1 || rc=$?
assert 'install keeps a linked skill for migration' test "$rc" -eq 2
assert 'install never writes through a skill link' sh -c "! find '$sandbox/outside' -type f | grep -q ."
rc=0; (cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --force) >/dev/null 2>&1 || rc=$?
assert 'forced sync replaces a linked skill' test "$rc" -eq 0
assert 'forced sync installs a real skill directory' sh -c "test -d '$sandbox/project/.claude/skills/kimball-model' && test ! -L '$sandbox/project/.claude/skills/kimball-model'"
assert 'forced sync keeps the link as a backup' sh -c "ls -d '$sandbox/project/.claude/skills/'kimball-model.bak.* >/dev/null 2>&1"
assert 'forced sync leaves the link target untouched' sh -c "! find '$sandbox/outside' -type f | grep -q ."
rm -f "$sandbox/project/.claude/skills/"kimball-model.bak.*

mkdir -p "$sandbox/project/.claude/skills/my-own-skill"
printf 'mine\n' > "$sandbox/project/.claude/skills/my-own-skill/SKILL.md"
rm -f "$sandbox/project/.claude/skills/adr/agents/openai.yaml"
(cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm --force) >/dev/null 2>&1; rc=$?
assert 'uninstall succeeds next to user skills and deleted files' test "$rc" -eq 0
assert 'uninstall keeps user skills' test -f "$sandbox/project/.claude/skills/my-own-skill/SKILL.md"
assert 'uninstall removes toolkit skills' test ! -e "$sandbox/project/.claude/skills/adr"
assert 'skill root marker does not retain the ownership record' test ! -e "$sandbox/project/.mindflayer-managed.tsv"
teardown

setup
new_selected_project --skills adr >/dev/null
printf '%s' "$(sed 's/$/\r/' "$sandbox/project/AGENTS.md")" > "$sandbox/project/AGENTS.md"; printf '\r\n' >> "$sandbox/project/AGENTS.md"
(cd "$sandbox/project" && bash "$ROOT/tools/sync-skills.sh" --add smart-pr) >/dev/null 2>&1
assert 'sync --add keeps CRLF line endings' sh -c "! grep -v \"\$(printf '\r')\$\" '$sandbox/project/AGENTS.md' | grep -q ."
assert 'sync --add records the selection in a CRLF file' grep -Fq -- '- **skills:** adr, smart-pr' "$sandbox/project/AGENTS.md"
unset MINDFLAYER_HOME
teardown

printf '%s\n' '--- global upgrade without --force ---'
record_file() { printf '%s\tfile\t%s\n' "$1" "$(checksum "$1")" >> "$HOME/.ai-toolkit/managed.tsv"; }
setup
old_bundle="$sandbox/old-bundle"
copy_test_bundle "$old_bundle"
for artifact in global/AGENTS.md docs/architecture.md docs/operating-standards.md; do
  printf '\nold release\n' >> "$old_bundle/$artifact"
done
bash "$old_bundle/install.sh" --global --tools claude,gemini </dev/null >/dev/null
cp "$ROOT/install.sh" "$HOME/.ai-toolkit/install.sh"
record_file "$HOME/.ai-toolkit/install.sh"
printf 'user note\n' >> "$HOME/.ai-toolkit/docs/operating-standards.md"
output="$(run_install --global --tools claude 2>&1)"
assert 'unedited toolkit file updated without force' cmp -s "$ROOT/docs/architecture.md" "$HOME/.ai-toolkit/docs/architecture.md"
assert 'unedited consumer guidance updated without force' cmp -s "$ROOT/global/AGENTS.md" "$HOME/.claude/CLAUDE.md"
assert 'updated file recorded with its new fingerprint' grep -Fqx "$HOME/.claude/CLAUDE.md"$'\tfile\t'"$(checksum "$HOME/.claude/CLAUDE.md")" "$HOME/.ai-toolkit/managed.tsv"
assert 'updating unedited files leaves no backups' test -z "$(find "$HOME" -name '*.bak.*')"
assert 'edited toolkit file kept without force' contains "$HOME/.ai-toolkit/docs/operating-standards.md" 'user note'
assert 'only the edited file reported as preserved' test "$(grep -c 'preserved' <<< "$output")" -eq 1
assert 'unedited installer from an earlier release removed' test ! -e "$HOME/.ai-toolkit/install.sh"
run_install --global --tools claude --force >/dev/null 2>&1
assert 'edited toolkit file replaced with force' cmp -s "$ROOT/docs/operating-standards.md" "$HOME/.ai-toolkit/docs/operating-standards.md"
assert 'edited toolkit file backed up with force' test -n "$(find "$HOME/.ai-toolkit/docs" -name 'operating-standards.md.bak.*')"
cp "$ROOT/install.sh" "$HOME/.ai-toolkit/install.sh"
record_file "$HOME/.ai-toolkit/install.sh"
printf '\n# user edit\n' >> "$HOME/.ai-toolkit/install.sh"
run_install --global --tools claude >/dev/null 2>&1
assert 'edited installer from an earlier release kept' contains "$HOME/.ai-toolkit/install.sh" '# user edit'
teardown

setup
run_install --global --tools gemini >/dev/null
run_install --global --tools cursor >/dev/null
assert 'another tool keeps its global guidance' test -f "$HOME/.gemini/GEMINI.md"
assert 'another tool keeps its global templates' test -f "$HOME/.ai-toolkit/templates/gemini/settings.json"
teardown

printf '%s\n' '--- gitignore line endings and uninstall leftovers ---'
setup
printf 'node_modules/\nprivate.txt' > "$sandbox/project/.gitignore"
chmod 644 "$sandbox/project/.gitignore"
(cd "$sandbox/project" && run_install --project --tools claude --project-types infrastructure --technologies python --client Client --skills adr) >/dev/null
assert 'unterminated gitignore line kept intact' grep -Fqx 'private.txt' "$sandbox/project/.gitignore"
assert 'toolkit gitignore line on its own line' grep -Fqx '.claude/settings.local.json' "$sandbox/project/.gitignore"
(cd "$sandbox/project" && bash "$ROOT/tools/uninstall.sh" --project --confirm) >/dev/null
assert 'uninstall keeps gitignore permissions' test -n "$(find "$sandbox/project/.gitignore" -perm 644)"
run_install --global --tools claude >/dev/null
rm "$HOME/.claude/skills/adr"
bash "$ROOT/tools/uninstall.sh" --global --confirm >/dev/null
assert 'deleted link does not block uninstall' test ! -e "$HOME/.ai-toolkit"
run_install --global --tools claude >/dev/null
rm "$HOME/.claude/skills/adr"
ln -s "$sandbox/project" "$HOME/.claude/skills/adr"
bash "$ROOT/tools/uninstall.sh" --global --confirm >/dev/null
assert 'redirected link preserved' test "$(readlink "$HOME/.claude/skills/adr")" = "$sandbox/project"
assert 'redirected link keeps the ownership record' test -f "$HOME/.ai-toolkit/managed.tsv"
teardown

printf '%s\n' '--- template check ---'
for template in AGENTS.md AGENTS-composable.md; do
  setup
  cp "$ROOT/templates/$template" "$sandbox/project/AGENTS.md"
  rc=0; (cd "$sandbox/project" && MINDFLAYER_HOME="$ROOT" bash "$ROOT/tools/check-template-update.sh") >/dev/null || rc=$?
  assert "current template accepted: $template" test "$rc" -eq 0
  sed 's/\(template: AGENTS | version: \)[^ ]*/\10.0.1/' "$ROOT/templates/$template" > "$sandbox/project/AGENTS.md"
  rc=0; (cd "$sandbox/project" && MINDFLAYER_HOME="$ROOT" bash "$ROOT/tools/check-template-update.sh") >/dev/null || rc=$?
  assert "outdated template reported: $template" test "$rc" -eq 1
  teardown
done

printf '%s\n' '--- stores and release notes fixtures ---'
setup
mkdir -p "$HOME/.ai-toolkit"
printf 'stores:\n' > "$HOME/.ai-toolkit/stores.yml"
cp "$ROOT/stores.yml" "$sandbox/project/stores.yml"
fakebin="$sandbox/bin"; mkdir -p "$fakebin"
printf '#!/usr/bin/env bash\nprintf '\''{"tag_name":"v0.0.0"}'\''\n' > "$fakebin/curl"; chmod +x "$fakebin/curl"
output="$(cd "$sandbox/project" && PATH="$fakebin:$PATH" bash "$ROOT/tools/check-stores.sh" 2>&1 || true)"
assert 'store check prefers checkout' sh -c "printf '%s' '$output' | grep -Fq 'Registry: ./stores.yml'"
printf '3.6.0\n' > "$HOME/.ai-toolkit/version"
output="$(PATH="$fakebin:$PATH" bash "$ROOT/tools/check-update.sh")"
assert 'update check names the bootstrap command' grep -Fq 'releases/latest/download/bootstrap.sh | bash -s -- --global --tools <tools>' <<< "$output"
assert 'release remote fixtures' sh -c "cd '$ROOT/skills/release-notes/scripts' && python3 test_remote.py >/dev/null"
assert 'release task planning' sh -c "cd '$ROOT/skills/release-notes/scripts' && python3 test_tasks.py >/dev/null"
assert 'release email drafts' sh -c "cd '$ROOT/skills/release-notes/scripts' && python3 test_email_draft.py >/dev/null"
teardown

printf '\nPASS: %d  FAIL: %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
