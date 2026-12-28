#!/bin/sh
# Usage: gitleaks.sh <commit>...
# Scans the given commits and their ancestors that are not on any remote for secrets,
# e.g. the commits being pushed (`gitleaks_pre_push.exs` passes those of the pushed refs).
# It only warns if gitleaks is not installed, so that developers without it can still push.

if [ $# -eq 0 ]; then
  exit 0
fi

if ! command -v gitleaks >/dev/null 2>&1; then
  echo "warning: gitleaks is not installed; skipping the secret scan (install it by e.g. 'brew install gitleaks')." >&2
  exit 0
fi

# `gitleaks git` is available since gitleaks 8.19.0.
if ! gitleaks git --help >/dev/null 2>&1; then
  echo "warning: gitleaks is too old (< 8.19.0); skipping the secret scan (upgrade it by e.g. 'brew upgrade gitleaks')." >&2
  exit 0
fi

exec gitleaks git --no-banner --redact --verbose --log-opts="$* --not --remotes" .
