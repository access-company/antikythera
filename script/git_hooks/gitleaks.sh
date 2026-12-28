#!/bin/sh
# Usage: gitleaks.sh <commit>...
# Scans the given commits and their ancestors that are not on any remote for secrets with gitleaks,
# and fails if any are found, e.g. for the commits being pushed (`gitleaks_pre_push.exs` passes those of the pushed refs).
# See "Secret scanning" in CONTRIBUTING.md.
set -eu

if [ "${GITLEAKS_SKIP:-}" = 1 ]; then
  echo 'pre-push: GITLEAKS_SKIP=1 is set; skipping the gitleaks secret scan.' >&2
  exit 0
fi

# `--diff-merges=remerge` (git 2.36+) shows what a merge commit adds on top of the automatic merge, e.g. conflict
# resolutions, which plain `git log -p` does not show.
log_opts='--diff-merges=remerge'

# Exit code of gitleaks when it finds leaks. Any other non-zero exit code means gitleaks itself failed.
leaks_exit_code=2

# Fails unless gitleaks and git can scan $1 (a pushed commit).
check_tools() {
  if ! command -v gitleaks >/dev/null 2>&1; then
    echo 'pre-push: gitleaks is not installed, so the push is aborted.' >&2
    echo 'pre-push: Install it (e.g. `brew install gitleaks`) and push again.' >&2
    exit 1
  fi
  # gitleaks scans nothing when git log fails, so check that git accepts $log_opts.
  if ! git log -n 1 --format= $log_opts "$1" >/dev/null 2>&1; then
    echo "pre-push: \`git log ${log_opts}\` failed (it needs git 2.36+), so the push is aborted." >&2
    exit 1
  fi
}

tools_checked=
status=0
for sha in "$@"; do
  # Scan only the commits that are not on any remote-tracking branch, i.e. that no remote has yet.
  # This keeps findings in old history from blocking pushes, and also works for new branches.
  if ! new_commit=$(git rev-list -n 1 "$sha" --not --remotes); then
    echo "pre-push: Failed to list the commits of ${sha} to push, so the push is aborted." >&2
    exit 1
  fi
  if [ -z "$new_commit" ]; then
    continue
  fi
  # Check the tools only before the first scan.
  if [ -z "$tools_checked" ]; then
    check_tools "$sha"
    tools_checked=1
  fi
  echo "pre-push: Scanning the commits of ${sha} to push with gitleaks." >&2
  result=0
  gitleaks git --no-banner --redact --verbose --exit-code "$leaks_exit_code" \
    --log-opts="$log_opts $sha --not --remotes" . </dev/null || result=$?
  if [ "$result" -eq "$leaks_exit_code" ]; then
    status=1
  elif [ "$result" -ne 0 ]; then
    echo "pre-push: gitleaks failed with exit code ${result}, so the push is aborted." >&2
    echo 'pre-push: gitleaks before 8.19 has no `gitleaks git`; if so, upgrade it (e.g. `brew upgrade gitleaks`).' >&2
    exit 1
  fi
done

if [ "$status" -ne 0 ]; then
  echo 'pre-push: gitleaks found possible secrets, so the push is aborted.' >&2
  echo 'pre-push: Remove the secret from the commits (e.g. `git commit --amend` or `git rebase`), and revoke it if it is real.' >&2
  echo 'pre-push: For a false positive, see "Secret scanning" in CONTRIBUTING.md.' >&2
fi
exit "$status"
