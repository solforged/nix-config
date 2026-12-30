# Interactive options and key bindings, sourced before the widgets that bind
# into this keymap (lookup.zsh, abbr.zsh).
setopt AUTO_CD AUTO_PUSHD PUSHD_IGNORE_DUPS PUSHD_SILENT
setopt INTERACTIVE_COMMENTS HIST_REDUCE_BLANKS HIST_VERIFY

# Emacs keys even when EDITOR names vi; ^W and Alt-Backspace stop at / and =.
bindkey -e
WORDCHARS=${WORDCHARS//[\/=]/}

# Up and Down search history for lines starting with what is typed.
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
bindkey '^[[A' up-line-or-beginning-search '^[OA' up-line-or-beginning-search
bindkey '^[[B' down-line-or-beginning-search '^[OB' down-line-or-beginning-search

# Alt-E / ^X^E edits the command line in $EDITOR; Alt-Shift-H opens
# run-help (freeing Alt-H for Tern pane focus); Alt-T opens inline
# offline tldr/emergency lookup.
autoload -Uz edit-command-line
zle -N edit-command-line
bindkey '^X^E' edit-command-line '^[e' edit-command-line
alias run-help >/dev/null && unalias run-help
autoload -Uz run-help run-help-git run-help-openssl run-help-sudo
bindkey -r '^[h'
bindkey '^[H' run-help
