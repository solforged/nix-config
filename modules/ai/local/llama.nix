{ pkgs }:
let
  llama = pkgs.llama-cpp.override {
    cudaSupport = true;
    inherit (pkgs) cudaPackages;
  };
  repo = "models--AtomicChat--Muse-Glimmer-1.5-30B-Uncensored-GGUF";
  file = "Muse-Glimmer-1.5-30B-Uncensored-Q8_0.gguf";
in
pkgs.writeShellApplication {
  name = "nix-config-llama";
  meta.mainProgram = "nix-config-llama";
  runtimeInputs = [
    pkgs.coreutils
    llama
  ];
  runtimeEnv = {
    LLAMA_REPO = repo;
    LLAMA_FILE = file;
  };
  text = builtins.readFile ./llama.sh;
}
