#!/bin/bash
set -euo pipefail

# Determine whether any changed file can affect Xcode builds, Swift tests, or CI scripts.
# Uses an explicit allowlist of non-app paths so any unknown or root config file defaults to running Xcode CI.
is_non_app_path() {
  local path="$1"
  case "$path" in
    *.md) return 0 ;;
    User_docs/*) return 0 ;;
    .agents/*) return 0 ;;
    .claude/*) return 0 ;;
    .workbuddy/*) return 0 ;;
    .github/ISSUE_TEMPLATE/*) return 0 ;;
    .github/PULL_REQUEST_TEMPLATE.md) return 0 ;;
    .github/workflows/docs-check.yml) return 0 ;;
    .github/scripts/check-markdown-sync.mjs) return 0 ;;
    assets/*) return 0 ;;
    sponsors.json) return 0 ;;
    *) return 1 ;;
  esac
}

mode="${1:-push}"
base_ref="${2:-}"
head_ref="${3:-HEAD}"

if [[ -z "$base_ref" || "$base_ref" == "0000000000000000000000000000000000000000" ]] \
  || ! git cat-file -e "${base_ref}^{commit}" 2>/dev/null \
  || ! git cat-file -e "${head_ref}^{commit}" 2>/dev/null; then
  echo "Base or head commit unavailable for diff (${base_ref}..${head_ref}); defaulting to run_app=true." >&2
  echo "run_app=true"
  exit 0
fi

diff_range="$base_ref $head_ref"
if [[ "$mode" == "pr" ]]; then
  diff_range="${base_ref}...${head_ref}"
fi

run_app="false"
saw_file="false"
while IFS= read -r -d '' file; do
  saw_file="true"
  if ! is_non_app_path "$file"; then
    echo "App-impacting file changed: $file" >&2
    run_app="true"
    break
  fi
done < <(git -c core.quotePath=false diff -z --name-only $diff_range)

if [[ "$saw_file" == "false" ]]; then
  echo "No changed files detected; defaulting to run_app=true." >&2
  echo "run_app=true"
  exit 0
fi

if [[ "$run_app" == "false" ]]; then
  echo "All changed files are documentation/notes/assets; skipping macOS Xcode jobs." >&2
fi
echo "run_app=$run_app"
