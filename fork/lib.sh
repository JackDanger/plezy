# Shared by the fork/ scripts. Source it; do not run it.

set -euo pipefail

FORK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The main checkout: the worktree git lists first.
REPO="${FORK_REPO:-$(git -C "$FORK_DIR" worktree list --porcelain | sed -n '1s/^worktree //p')}"
WT_ROOT="${PLEZY_WT_ROOT:-$HOME/www/plezy-wt}"
UPSTREAM="${PLEZY_UPSTREAM:-upstream/main}"
BUILD_BRANCH="${PLEZY_BUILD_BRANCH:-fork}"
LOCAL_BRANCH="${PLEZY_LOCAL_BRANCH:-local}"
FLUTTER_BIN="${FLUTTER_BIN:-$HOME/sdk/flutter-3.47.1/bin}"
export PATH="$FLUTTER_BIN:$PATH"

say() { printf '\033[1m%s\033[0m\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*" >&2; }
die() {
  printf '\033[31m%s\033[0m\n' "$*" >&2
  exit 1
}

g() { git -C "$REPO" "$@"; }

# Each feature as "name base remote build", in merge order.
features() {
  grep -v '^\s*#' "$FORK_DIR/features" | awk 'NF >= 4 { print $1, $2, $3, $4 }'
}

feature_field() { # name field-number
  features | awk -v n="$1" -v f="$2" '$1 == n { print $f }'
}

base_ref() { # base column -> a ref
  if [ "$1" = upstream ]; then echo "$UPSTREAM"; else echo "pr/$1"; fi
}

# The worktree a branch is checked out in, if any.
worktree_of() { # branch
  g worktree list --porcelain | awk -v b="refs/heads/$1" '
    /^worktree / { w = substr($0, 10) }
    $0 == "branch " b { print w }'
}

is_clean() { # worktree
  [ -z "$(git -C "$1" status --porcelain --untracked-files=no | grep -v ' ios/Podfile.lock$' || true)" ]
}

free_gb() { df -g "$HOME" | awk 'NR == 2 { print $4 }'; }

need_space() { # gigabytes
  local free
  free="$(free_gb)"
  [ "$free" -ge "$1" ] || die "Only ${free} GB free; this needs about $1 GB. Free some space first."
}
