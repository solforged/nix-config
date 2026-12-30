# shellcheck shell=sh
# Sourced by bash (via BASH_ENV) and zsh (via ~/.zshenv) inside a temenos session.
# Picks up a newly refreshed project dev shell automatically, and on a cold repo
# waits for the in-flight initial build (Ctrl+C runs with base tools).

if [ -z "${TEMENOS_IN_DEVSHELL_REFRESH:-}" ] && [ -n "${TEMENOS_DEVSHELL_DIR:-}" ]; then
    _temenos_env_file="$TEMENOS_DEVSHELL_DIR/temenos-env.sh"
    _temenos_pid_file="${TEMENOS_DEVSHELL_STATE:-/run/box-devshell}/refresh.pid"
    _temenos_nix_log="$TEMENOS_DEVSHELL_DIR/nix-output.log"

    if [ ! -f "$_temenos_env_file" ] && [ -f "$_temenos_pid_file" ]; then
        _temenos_pid="$(cat "$_temenos_pid_file" 2>/dev/null || true)"
        if [ -n "$_temenos_pid" ] && kill -0 "$_temenos_pid" 2>/dev/null; then
            printf 'temenos: waiting for project dev shell (Ctrl+C runs with base tools)...\n' >&2
            _temenos_skip=0
            trap '_temenos_skip=1' INT
            _temenos_ticks=0
            while [ "$_temenos_skip" -eq 0 ] && [ ! -f "$_temenos_env_file" ] && kill -0 "$_temenos_pid" 2>/dev/null; do
                sleep 0.2
                _temenos_ticks=$((_temenos_ticks + 1))
                if [ $((_temenos_ticks % 15)) -eq 0 ] && [ -s "$_temenos_nix_log" ]; then
                    _temenos_line="$(tail -n 1 "$_temenos_nix_log" 2>/dev/null || true)"
                    [ -n "$_temenos_line" ] && printf 'temenos: %s\n' "$_temenos_line" >&2
                fi
            done
            trap - INT
        fi
    fi

    if [ -f "$_temenos_env_file" ]; then
        _temenos_head=""
        IFS= read -r _temenos_head <"$_temenos_env_file" 2>/dev/null || true
        _temenos_gen="${_temenos_head#\# temenos-devshell-gen: }"
        if [ -n "$_temenos_gen" ] && [ "$_temenos_gen" != "$_temenos_head" ] && [ "$_temenos_gen" != "${TEMENOS_DEVSHELL_GEN:-}" ]; then
            _temenos_prev_bash_env="${BASH_ENV:-}"
            unset BASH_ENV
            # shellcheck disable=SC1090
            . "$_temenos_env_file" 2>/dev/null || true
            if [ -n "$_temenos_prev_bash_env" ]; then
                export BASH_ENV="$_temenos_prev_bash_env"
            fi
        fi
    fi

    unset _temenos_env_file _temenos_pid_file _temenos_nix_log _temenos_pid _temenos_skip _temenos_ticks _temenos_line _temenos_head _temenos_gen _temenos_prev_bash_env
fi
