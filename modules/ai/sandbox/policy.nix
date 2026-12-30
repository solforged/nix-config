# Shared host-credential deny policy consumed by Claude Code guardrails, by temenos
# (paths it refuses to share or copy in), and by its native --darwin (nono) fallback.
{ host, lib }:
{
  secretFiles = [
    "~/.config/git/github-readonly-token"
    "~/.ssh/id_*"
  ];

  secretDirs = [
    "~/.config/age"
    "~/.config/fnox"
    "~/.config/gh"
    "~/.config/git/guard"
  ]
  ++ lib.optionals host.isDarwin [
    "~/.obsidian-headless"
    "~/Library/Application Support/BraveSoftware"
    "~/Library/Application Support/Chromium"
    "~/Library/Application Support/Google/Chrome"
    "~/Library/Application Support/Signal"
    "~/Library/Group Containers/2BUA8C4S2C.com.1password"
  ]
  ++ lib.optionals host.isNixos [
    "~/.config/1Password"
    "~/.config/BraveSoftware"
    "~/.config/Signal"
    "~/.config/chromium"
    "~/.config/google-chrome"
    "~/.config/obsidian-headless"
    "~/.gnupg"
    "~/.local/share/gnupg"
    "~/.local/share/keyrings"
  ];
}
