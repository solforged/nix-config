#!/usr/bin/env bash
# Evaluate each host, installer, and sandbox image through the flake's eval-*
# checks, or only the names passed. `nix flake check` covers the same outputs;
# this one builds nothing, keeps going after a failure, and prints each root
# error without its trace. It also lists flake.lock inputs that differ from HEAD.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
checks=".#checks.$(nix config show system)"

if [ "$#" -gt 0 ]; then
    names=("$@")
else
    all="$(nix eval --json --no-write-lock-file "$checks" --apply builtins.attrNames)"
    mapfile -t names < <(
        jq -r '.[] | select(startswith("eval-") and (startswith("eval-template-") | not)) | ltrimstr("eval-")' <<<"$all"
    )
fi

status=0
for name in "${names[@]}"; do
    if output="$(nix eval --raw --no-write-lock-file "$checks.eval-$name.drvPath" 2>&1 >/dev/null)"; then
        echo "ok    $name"
    else
        status=1
        echo "FAIL  $name"
        # Nix prints the trace first and the root error last.
        awk '/^ *error:/ { buf = "" } { buf = buf $0 "\n" } END { printf "%s", buf }' <<<"$output"
    fi
done

moved="$(
    jq -rn --slurpfile old <(git show HEAD:flake.lock) --slurpfile new flake.lock '
        def rev: (.locked.rev // .locked.narHash // "none")[0:12];
        $old[0].nodes as $o | $new[0].nodes as $n
        | ($o + $n | keys[]) as $k
        | select($o[$k].locked != $n[$k].locked)
        | "  \($k): \($o[$k] | rev) -> \($n[$k] | rev)"
    '
)"
if [ -n "$moved" ]; then
    printf 'flake.lock inputs moved since HEAD:\n%s\n' "$moved"
else
    echo "flake.lock inputs match HEAD"
fi

exit "$status"
