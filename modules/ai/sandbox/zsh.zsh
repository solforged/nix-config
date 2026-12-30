# Temenos abbreviations and Alt-M memory toggle widget (sourced after abbr.zsh).
abbr o='omp'
abbr onm='omp --no-memory'
abbr onw='omp --net=llm-only'
abbr oq='omp --no-memory --net=llm-only'
# Glimmer only: every role in the glimmer preset, guest egress off, no memory or GitHub.
# The host bridge still serves the local model under net=off; only the local model runs.
abbr og='omp --preset glimmer --model muse-inference/glimmer_1_5 --net=off --github=off --no-memory --offline --no-judge --no-spotlight'
abbr ogu='omp --preset glimmer-uncensored --model llama-glimmer/glimmer_1_5_uncensored --net=off --github=off --no-memory --offline --no-judge --no-spotlight'
abbr oi='omp --isolated'
abbr omb='omp --blind'
abbr omc='omp --cow'
abbr omd='omp --darwin'
abbr a='omp-host'
abbr tin='temenos in'
abbr tnet='temenos net'
abbr tsh='temenos shell'
abbr tst='temenos status'

# Pure buffer transform: toggles `--no-memory` on an omp or temenos command line, or
# pre-fills `omp --no-memory ` on an empty prompt.
_my_temenos_toggle_memory_buf() {
    emulate -L zsh
    local buf="$1"
    if [[ -z ${buf//[[:space:]]/} ]]; then
        REPLY='omp --no-memory '
        return 0
    fi
    if [[ $buf == *'--no-memory'* ]]; then
        local stripped="${buf// --no-memory/}"
        stripped="${stripped#--no-memory }"
        stripped="${stripped#--no-memory}"
        REPLY="$stripped"
        return 0
    fi
    case "$buf" in
        omp|omp\ *|temenos|temenos\ *)
            REPLY="${buf%% *} --no-memory${buf#${buf%% *}}"
            ;;
        o|o\ *)
            REPLY="omp --no-memory${buf#o}"
            ;;
        *)
            REPLY="$buf"
            ;;
    esac
}

# ZLE widget bound to Alt-M to flip memory opt-out before launching temenos.
my-temenos-memory-widget() {
    emulate -L zsh
    local REPLY
    _my_temenos_toggle_memory_buf "$BUFFER"
    BUFFER="$REPLY"
    CURSOR=${#BUFFER}
}

if [[ -o zle ]]; then
    zle -N my-temenos-memory-widget
    bindkey -M emacs '^[m' my-temenos-memory-widget
    bindkey -M viins '^[m' my-temenos-memory-widget
fi
