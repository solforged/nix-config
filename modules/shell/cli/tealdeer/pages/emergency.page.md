# emergency

> Offline triage and recovery reference for fleet hosts.
> Lookup keys: `Alt-T` (inline tldr), `Alt-Shift-H` (man + `&` filter in moor), `Ctrl-G` (navi), `Ctrl-R` (atuin), `hlp <cmd>`.

- Open an offline fleet reference or recovery page:

`tldr --no-auto-update {{nix-config|nix-rollback|fleet-ssh|fleet-signing|temenos|models|summon}}`

- Find which process holds a listening TCP port:

`lsof -iTCP:{{port}} -sTCP:LISTEN -P -n`

- List all listening TCP sockets on the host:

`lsof -iTCP -sTCP:LISTEN -P -n`

- Inspect largest directories in the current path:

`du -sh * | sort -hr | head -n 20`

- Inspect or restart a user LaunchAgent:

`launchctl print gui/$(id -u)/{{label}}; launchctl kickstart -k gui/$(id -u)/{{label}}`

- Check Tailscale status and published TCP/HTTPS services:

`tailscale status && tailscale serve status`

- Diagnose a failing SSH connection with verbose auth/key trace:

`ssh -vvv {{host}}`

- Recover lost Git commits or undo a Jujutsu mistake:

`git reflog; jj op log && jj undo`

- Decrypt fleet secrets using an explicit age identity file:

`FNOX_AGE_KEY_FILE=~/.config/fnox/age.txt fnox exec -- {{command}}`

- Inspect or run an unattended signed-pull update check on `sigil`:

`sudo launchctl print system/org.nixos.nix-config-auto-update && sudo nix-config-auto-update --check-only`
