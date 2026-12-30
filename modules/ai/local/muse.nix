{ pkgs }:
let
  inherit (pkgs) lib python3;
  inherit (pkgs.stdenv.hostPlatform) system;
  name = "nix-config-muse";
  version = "0.1.0rc7";
  cuda = system == "x86_64-linux";
  flag = cond: if cond then "1" else "0";
  cudaLibraries = lib.makeLibraryPath [
    pkgs.stdenv.cc.cc.lib
    pkgs.zlib
  ];

  # Use this generation's loader, not a store path baked into a mutable ELF
  # that would stop working after garbage collection. Keep the wheel's $ORIGIN.
  workerLauncher = pkgs.writeText "muse-cuda-worker" ''
    #!/bin/sh
    exec "$MUSE_ELF_LOADER" "$0.elf" "$@"
  '';
in
pkgs.writeShellApplication {
  inherit name;
  meta.mainProgram = name;
  runtimeInputs = [ pkgs.coreutils ];
  runtimeEnv = {
    MUSE_NAME = name;
    MUSE_VERSION = version;
    MUSE_SYSTEM = system;
    MUSE_SUPPORTED = flag (cuda || system == "aarch64-darwin");
    MUSE_CUDA = flag cuda;
    MUSE_PYTHON = python3.interpreter;
    MUSE_PYTHON_VERSION = python3.pythonVersion;
    MUSE_UV = lib.getExe pkgs.uv;
    MUSE_CHECK_PY = "${./muse/check.py}";
  }
  // lib.optionalAttrs cuda {
    MUSE_CUDA_LIBRARIES = cudaLibraries;
    MUSE_ELF_LOADER = pkgs.stdenv.cc.bintools.dynamicLinker;
    MUSE_WORKER_LAUNCHER = "${workerLauncher}";
  };
  text = builtins.readFile ./muse.sh;
}
