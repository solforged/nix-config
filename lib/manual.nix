{ pkgs, self }:
let
  # Document declarations, not live config. These hosts import the full option
  # tree for each platform, including features they leave disabled.
  sourceFile =
    path:
    let
      relative = pkgs.lib.removePrefix "${self}/" path;
    in
    if pkgs.lib.hasSuffix ".nix" relative then relative else "${relative}/default.nix";
  reference =
    host:
    pkgs.nixosOptionsDoc {
      options = { inherit (host.options) my; };
      transformOptions =
        option:
        option
        // {
          declarations = map sourceFile option.declarations;
        };
    };
  darwin = reference self.darwinConfigurations.hyperion;
  nixos = reference self.nixosConfigurations.amarna;
in
pkgs.runCommand "fleet-manual" { nativeBuildInputs = [ pkgs.jq ]; } ''
  dir=$out/share/doc/nix-config
  mkdir -p "$dir"
  cp ${../docs}/*.md "$dir/"
  cp ${darwin.optionsJSON}/share/doc/nixos/options.json "$dir/darwin.json"
  cp ${nixos.optionsJSON}/share/doc/nixos/options.json "$dir/nixos.json"

  # The upstream CommonMark renderer escapes dots and links relative source
  # paths to Nixpkgs. Keep names searchable in a pager and paths local.
  for platform in darwin nixos; do
    jq -r --arg platform "$platform" '
      def show:
        if ._type == "literalMD" then .text else "\n\n```nix\n\(.text)\n```" end;
      "# Fleet options (\($platform))\n",
      (to_entries[] |
        "## `\(.key)`\n",
        .value.description,
        "\nType: \(.value.type)",
        (if .value.default then "\nDefault: \(.value.default | show)" else empty end),
        (if .value.example then "\nExample: \(.value.example | show)" else empty end),
        "\nDeclared in: `\(.value.declarations | join("`, `"))`\n")
    ' "$dir/$platform.json" > "$dir/$platform.md"
  done
''
