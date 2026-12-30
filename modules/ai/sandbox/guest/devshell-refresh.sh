#!/usr/bin/env bash
# Runs detached beside omp to build or refresh a project's nix-direnv cache and
# atomically publish temenos-env.sh so subsequent shell commands pick it up.
set -euo pipefail

export TEMENOS_IN_DEVSHELL_REFRESH=1
unset BASH_ENV DIRENV_DIR DIRENV_FILE DIRENV_DIFF DIRENV_WATCHES

state_dir="${TEMENOS_DEVSHELL_STATE:?missing TEMENOS_DEVSHELL_STATE}"
layout_dir="${TEMENOS_DEVSHELL_DIR:?missing TEMENOS_DEVSHELL_DIR}"
project_cwd="${TEMENOS_DEVSHELL_CWD:?missing TEMENOS_DEVSHELL_CWD}"
base_env="${TEMENOS_DEVSHELL_BASE_ENV:-}"

mkdir -p "$state_dir" "$layout_dir"
pid_file="$state_dir/refresh.pid"
err_file="$state_dir/refresh.err"
log_file="$state_dir/refresh.log"

cleanup() {
    if [ -f "$pid_file" ] && [ "$(cat "$pid_file" 2>/dev/null || true)" = "$$" ]; then
        rm -f "$pid_file"
    fi
}
trap cleanup EXIT
printf '%s\n' "$$" >"$pid_file"

if [ -n "$base_env" ] && [ -f "$base_env" ]; then
    # shellcheck disable=SC1090
    . "$base_env"
fi

# Serialize concurrent refreshes of the same project directory without losing
# wait visibility for the second session.
exec 9>"$layout_dir/refresh.lock"
flock 9

cd "$project_cwd"
out_tmp="$(mktemp "$layout_dir/temenos-env.XXXXXX")"
if exported="$(direnv export bash 2>"$log_file")"; then
    gen="$(date +%s%N)"
    {
        printf '# temenos-devshell-gen: %s\n' "$gen"
        printf 'export TEMENOS_DEVSHELL_GEN=%q\n' "$gen"
        printf '%s\n' "$exported"
        printf 'unset DIRENV_DIR DIRENV_FILE DIRENV_DIFF DIRENV_WATCHES\n'
    } >"$out_tmp"
    mv -f "$out_tmp" "$layout_dir/temenos-env.sh"
    rm -f "$err_file"
else
    rm -f "$out_tmp"
    {
        if [ -s "$layout_dir/nix-output.log" ]; then
            tail -n 3 "$layout_dir/nix-output.log"
        elif [ -s "$log_file" ]; then
            tail -n 3 "$log_file"
        else
            printf 'direnv export bash failed for %s\n' "$project_cwd"
        fi
    } >"$err_file"
fi
