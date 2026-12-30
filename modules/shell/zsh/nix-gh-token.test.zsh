#!/usr/bin/env zsh
# Behavioral tests for modules/shell/zsh/nix-gh-token.zsh.
emulate -L zsh
setopt errexit nounset pipefail

local script_dir=${0:A:h}
source "$script_dir/nix-gh-token.zsh"

local -i pass=0 fail=0
assert_eq() {
    local name=$1 got=$2 want=$3
    if [[ $got == "$want" ]]; then
        ((++pass))
    else
        print -u2 -r -- "FAIL [$name]: got '$got', want '$want'"
        ((++fail))
    fi
}

local tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

cat >"$tmp/bin/nix" <<'EOF'
#!/bin/sh
printf 'NIX_CONFIG=%s|ARGS=%s\n' "${NIX_CONFIG:-}" "$*"
EOF
cat >"$tmp/bin/nh" <<'EOF'
#!/bin/sh
printf 'NH_CONFIG=%s|ARGS=%s\n' "${NIX_CONFIG:-}" "$*"
EOF
cat >"$tmp/bin/gh" <<'EOF'
#!/bin/sh
if [ "${FAKE_GH_FAIL:-0}" = "1" ]; then
    echo "not logged in" >&2
    exit 1
fi
echo "test-token-value"
EOF
chmod +x "$tmp/bin/nix" "$tmp/bin/nh" "$tmp/bin/gh"

local old_path=$PATH
PATH="$tmp/bin:$old_path"
rehash

# 1. Injects access-tokens for nix and nh without polluting ambient NIX_CONFIG.
assert_eq "nix injects token" "$(unset NIX_CONFIG; nix flake check)" \
    "NIX_CONFIG=access-tokens = github.com=test-token-value|ARGS=flake check"
assert_eq "nh injects token" "$(unset NIX_CONFIG; nh darwin switch)" \
    "NH_CONFIG=access-tokens = github.com=test-token-value|ARGS=darwin switch"
assert_eq "ambient env stays unset" "${NIX_CONFIG:-}" ""

# 2. Appends to existing NIX_CONFIG without clobbering other settings.
assert_eq "appends to existing NIX_CONFIG" \
    "$(NIX_CONFIG='warn-dirty = false' nix eval)" \
    $'NIX_CONFIG=warn-dirty = false\naccess-tokens = github.com=test-token-value|ARGS=eval'

# 3. Respects caller-supplied access-tokens.
assert_eq "preserves explicit access-tokens" \
    "$(NIX_CONFIG='access-tokens = github.com=explicit' nix eval)" \
    "NIX_CONFIG=access-tokens = github.com=explicit|ARGS=eval"

# 4. Falls back cleanly when gh is not logged in.
assert_eq "falls back when gh fails" \
    "$(unset NIX_CONFIG; FAKE_GH_FAIL=1 nix eval)" \
    "NIX_CONFIG=|ARGS=eval"

# 5. Withholds the token from subcommands that start other programs.
local sub
for sub in develop shell run fmt 'env shell' 'formatter run' '--offline develop'; do
    assert_eq "no token for nix $sub" "$(unset NIX_CONFIG; nix ${=sub} .#x)" \
        "NIX_CONFIG=|ARGS=$sub .#x"
done
assert_eq "keeps the caller's NIX_CONFIG for nix run" \
    "$(NIX_CONFIG='warn-dirty = false' nix run .#x)" \
    "NIX_CONFIG=warn-dirty = false|ARGS=run .#x"
assert_eq "still injects for a flake output named like a subcommand" \
    "$(unset NIX_CONFIG; nix build .#run)" \
    "NIX_CONFIG=access-tokens = github.com=test-token-value|ARGS=build .#run"

PATH=$old_path
rehash

if (( fail > 0 )); then
    print -u2 -r -- "nix-gh-token.test.zsh: $pass passed, $fail failed"
    exit 1
fi
print -r -- "nix-gh-token.test.zsh: $pass passed"
