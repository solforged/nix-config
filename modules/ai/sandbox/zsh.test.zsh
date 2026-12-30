#!/usr/bin/env zsh
emulate -L zsh -o err_exit -o no_unset

# Stub abbr so zsh.zsh loads standalone under `zsh -f`.
abbr() { :; }

source "${0:A:h}/zsh.zsh"

assert_eq() {
    local got="$1" want="$2" label="$3"
    if [[ "$got" != "$want" ]]; then
        print -ru2 "FAIL ($label): got '$got', want '$want'"
        exit 1
    fi
}

local REPLY
_my_temenos_toggle_memory_buf ""
assert_eq "$REPLY" "omp --no-memory " "empty prompt seeds omp --no-memory"

_my_temenos_toggle_memory_buf "temenos --net=llm-only"
assert_eq "$REPLY" "temenos --no-memory --net=llm-only" "inserts --no-memory after temenos"

_my_temenos_toggle_memory_buf "temenos --no-memory --net=llm-only"
assert_eq "$REPLY" "temenos --net=llm-only" "removes --no-memory on second press"

_my_temenos_toggle_memory_buf "o --cow"
assert_eq "$REPLY" "omp --no-memory --cow" "expands shorthand o when toggling"

_my_temenos_toggle_memory_buf "omp --resume"
assert_eq "$REPLY" "omp --no-memory --resume" "inserts --no-memory after omp"

_my_temenos_toggle_memory_buf "git status"
assert_eq "$REPLY" "git status" "leaves other commands alone"

print "ok: temenos zsh memory toggle"
