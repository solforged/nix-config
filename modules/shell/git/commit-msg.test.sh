#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
hook="$script_dir/commit-msg"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

export HOME="$tmp/home"
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export AWK
AWK="$(command -v awk)"
mkdir -p "$HOME"

repo="$tmp/repo"
git init -q -b main "$repo"

subject50="$(printf 'A%.0s' $(seq 1 50))"
body72="$(printf 'b%.0s' $(seq 1 72))"
subject51="$(printf 'A%.0s' $(seq 1 51))"
body73="$(printf 'b%.0s' $(seq 1 73))"

run_hook() {
    local dir="$1"
    local message="$2"
    local msg_file="$tmp/message.txt"
    printf '%s' "$message" >"$msg_file"
    (cd "$dir" && sh "$hook" "$msg_file")
}

# 1. Exact 50-column subject and 72-column body line pass.
run_hook "$repo" "$subject50"$'\n\n'"$body72"$'\n'
printf 'ok 1: boundary-length message passes\n'

# 2. Subject over 50 columns is rejected.
if err="$(run_hook "$repo" "$subject51"$'\n\nbody\n' 2>&1)"; then
    printf 'FAIL 2: overlong subject unexpectedly passed\n' >&2
    exit 1
fi
grep -q "subject is 51 columns" <<<"$err"
printf 'ok 2: overlong subject rejected\n'

# 3. Subject with a trailing period is rejected.
if err="$(run_hook "$repo" "Add commit hook."$'\n\nbody\n' 2>&1)"; then
    printf 'FAIL 3: subject with trailing period unexpectedly passed\n' >&2
    exit 1
fi
grep -q "must not end with a period" <<<"$err"
printf 'ok 3: trailing period rejected\n'

# 4. Body line over 72 columns is rejected.
if err="$(run_hook "$repo" "Add commit hook"$'\n\n'"$body73"$'\n' 2>&1)"; then
    printf 'FAIL 4: overlong body line unexpectedly passed\n' >&2
    exit 1
fi
grep -q "body line 3 is 73 columns" <<<"$err"
printf 'ok 4: overlong body line rejected\n'

# 5. Missing blank line between subject and body is rejected.
if err="$(run_hook "$repo" "Add commit hook"$'\nbody\n' 2>&1)"; then
    printf 'FAIL 5: missing blank line unexpectedly passed\n' >&2
    exit 1
fi
grep -q "blank line between the subject and body" <<<"$err"
printf 'ok 5: missing blank line rejected\n'

# 6. Comment lines are ignored by git stripspace.
run_hook "$repo" "Add commit hook"$'\n\nbody\n\n# comment line that is far longer than seventy-two columns is ignored\n'
printf 'ok 6: comment lines ignored\n'

# 7. Autosquash and revert subjects are exempt from the subject rules.
run_hook "$repo" "fixup! $subject51"$'\n'
run_hook "$repo" "squash! $subject51"$'\n'
run_hook "$repo" "Revert \"$subject51\""$'\n'
printf 'ok 7: generated subject prefixes pass\n'

# 8. Merge and rebase commits skip validation.
: >"$repo/.git/MERGE_HEAD"
run_hook "$repo" "$subject51"$'\n\nbody\n'
rm "$repo/.git/MERGE_HEAD"
mkdir "$repo/.git/rebase-merge"
run_hook "$repo" "$subject51"$'\n\nbody\n'
rmdir "$repo/.git/rebase-merge"
printf 'ok 8: merge and rebase commits skip validation\n'

printf 'PASS: all 8 commit-msg tests passed\n'
