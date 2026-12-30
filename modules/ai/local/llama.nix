{ pkgs }:
let
  llama = pkgs.llama-cpp.override {
    cudaSupport = true;
    inherit (pkgs) cudaPackages;
  };
  repo = "models--nokeepai--Muse-Glimmer-1.5-30B-Unbound-GGUF";
  file = "Muse-Glimmer-1.5-30B-Unbound-Q8_0.gguf";
in
pkgs.writeShellApplication {
  name = "nix-config-llama";
  meta.mainProgram = "nix-config-llama";
  runtimeInputs = [
    pkgs.coreutils
    pkgs.huggingface-cli
    llama
  ];
  runtimeEnv = {
    LLAMA_REPO = repo;
    LLAMA_REPO_ID = "nokeepai/Muse-Glimmer-1.5-30B-Unbound-GGUF";
    LLAMA_FILE = file;
  };
  text = builtins.readFile ./llama.sh;
}
