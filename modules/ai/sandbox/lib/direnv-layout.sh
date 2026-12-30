# shellcheck shell=bash
# Added to a session's direnvrc. A project's .direnv is the host's: direnv there runs what it
# finds in it, so sessions keep theirs elsewhere.
direnv_layout_dir() {
    echo "$TEMENOS_DIRENV_DIR/$(printf %s "$PWD" | sha1sum | head -c 40)"
}
