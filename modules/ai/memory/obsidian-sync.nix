# Continuous headless Obsidian Sync for one vault that `ob sync-setup` has linked.
{
  lib,
  pkgs,
  package,
  vault,
  # Cross-device vault settings. Community plugins, and which ones are on, sync
  # so that Titulus reaches the phone; workspace layout never syncs via ob.
  configs ? "app,appearance,appearance-data,hotkey,core-plugin,core-plugin-data,community-plugin,community-plugin-data",
}:
pkgs.writeShellApplication {
  name = "nix-config-obsidian-sync";
  runtimeInputs = [
    package
    pkgs.jq
  ];
  text = ''
    vault=${lib.escapeShellArg vault}
    if [[ ! -d "$vault" ]] || ! status=$(ob sync-status --path "$vault" --json 2>/dev/null); then
      exit 0
    fi

    # JSON and JSONL belong to "unsupported". --file-types replaces the whole list.
    types=$(jq -er '.fileTypes | if index("unsupported") then "" else . + ["unsupported"] | join(",") end' <<<"$status")
    if [[ -n "$types" ]]; then
      ob sync-config --path "$vault" --file-types "$types"
    fi

    configs=${lib.escapeShellArg configs}
    current=$(jq -r '.configs // [] | join(",")' <<<"$status")
    if [[ "$current" != "$configs" ]]; then
      ob sync-config --path "$vault" --configs "$configs"
    fi
    exec ob sync --path "$vault" --continuous
  '';
}
