#!/usr/bin/env bash
# The repository's lint rules, in one place. `lint` (dev shell) checks changed
# files, or the files passed; `lint --all` checks the whole tree and is what
# `nix flake check` runs, from a store copy of the repository without .git.
set -euo pipefail

files=()
if [ "${1:-}" = --all ]; then
    if repo_root="$(git rev-parse --show-toplevel 2>/dev/null)"; then
        cd "$repo_root"
        mapfile -t files < <(git ls-files --cached --others --exclude-standard)
    else
        mapfile -t files < <(find . -path ./.git -prune -o -type f -print | sed 's|^\./||' | sort)
    fi
else
    repo_root="$(git rev-parse --show-toplevel)"
    if [ "$#" -gt 0 ]; then
        for arg in "$@"; do
            if [ -e "$arg" ]; then
                files+=("$(realpath --relative-to="$repo_root" "$arg")")
            else
                files+=("$arg")
            fi
        done
        cd "$repo_root"
    else
        cd "$repo_root"
        mapfile -t files < <(
            {
                git diff --name-only --diff-filter=ACMR HEAD 2>/dev/null ||
                    git diff --name-only --cached --diff-filter=ACMR
                git ls-files --others --exclude-standard
            } | sort -u
        )
    fi
fi

existing=()
nix_files=()
nix_lint_files=()
md_files=()
prose_files=()
zsh_files=()
other_files=()
sh_files=()

for f in "${files[@]}"; do
    [ -f "$f" ] || continue
    existing+=("$f")
    case "$f" in
        *.nix)
            nix_files+=("$f")
            case "$f" in
                # nixos-generate-config writes these. `nix fmt` formats them;
                # regenerating one shouldn't mean hand-fixing lints.
                hosts/*/hardware-configuration.nix) ;;
                *) nix_lint_files+=("$f") ;;
            esac
            ;;
        *.md)
            md_files+=("$f")
            case "$f" in
                # LLMTics fixtures are meant to trip the prose rules.
                styles/tests/*) ;;
                *) prose_files+=("$f") ;;
            esac
            ;;
        *.zsh)
            zsh_files+=("$f")
            ;;
        *)
            other_files+=("$f")
            ;;
    esac
done

if [ "${#existing[@]}" -eq 0 ]; then
    echo "lint: no matching files to check"
    exit 0
fi

# shfmt -f keeps the shell scripts, found by extension and shebang.
if [ "${#other_files[@]}" -gt 0 ]; then
    mapfile -t sh_files < <(shfmt -f "${other_files[@]}")
fi

status=0
if [ "${#nix_files[@]}" -gt 0 ]; then
    nixfmt --check "${nix_files[@]}" || status=1
fi
if [ "${#nix_lint_files[@]}" -gt 0 ]; then
    for f in "${nix_lint_files[@]}"; do
        statix check "$f" || status=1
    done
    deadnix --fail "${nix_lint_files[@]}" || status=1
fi
if [ "${#md_files[@]}" -gt 0 ]; then
    rumdl check --config .rumdl.toml --no-cache "${md_files[@]}" || status=1
fi
# Vale fails only on error-level alerts (chat residue); warnings print.
if [ "${#prose_files[@]}" -gt 0 ]; then
    vale --config=.vale.ini --no-wrap "${prose_files[@]}" || status=1
fi
for f in "${zsh_files[@]}"; do
    zsh -n "$f" || status=1
done
for f in "${sh_files[@]}"; do
    shellcheck "$f" || status=1
    shfmt -i 4 -ci -d "$f" || status=1
done
# --force-exclude applies .typos.toml's excludes to explicitly listed files.
typos --isolated --force-exclude --config .typos.toml "${existing[@]}" || status=1

exit "$status"
