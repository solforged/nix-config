# shellcheck shell=bash
# Added to a session's direnvrc. A project's .direnv is the host's: direnv there runs what it
# finds in it, so sessions keep theirs elsewhere.
direnv_layout_dir() {
    echo "$TEMENOS_DIRENV_DIR/$(printf %s "$PWD" | sha1sum | head -c 40)"
}

# The host builds a dev shell only when asked, because a session can rewrite the flake. A
# --darwin session reads the host's direnvrc before this, and has nobody to ask.
_nix_direnv_manual_reload=0
