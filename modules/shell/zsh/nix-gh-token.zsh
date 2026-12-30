# Pass the logged-in gh token to nix and nh without exporting it into the
# ambient shell environment or adding shell startup latency. Subcommands that
# start a program of their own go without: it would inherit the token.
_my_nix_with_gh_token() {
    local cmd=$1
    shift
    if [[ ${NIX_CONFIG:-} != *access-tokens* ]] &&
        (( ! ${@[(I)(develop|dev-shell|shell|run|app|fmt)]} && $+commands[gh] )); then
        local token
        if token=$(gh auth token 2>/dev/null) && [[ -n $token ]]; then
            local cfg="access-tokens = github.com=${token}"
            if [[ -n ${NIX_CONFIG:-} ]]; then
                cfg="${NIX_CONFIG}"$'\n'"${cfg}"
            fi
            NIX_CONFIG=$cfg command "$cmd" "$@"
            return
        fi
    fi
    command "$cmd" "$@"
}

nix() { _my_nix_with_gh_token nix "$@"; }
nh() { _my_nix_with_gh_token nh "$@"; }
