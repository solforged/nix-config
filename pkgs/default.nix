# Custom packages overlay applied to every host via modules/base/nixpkgs.nix.
final: prev:
let
  prose = import ../lib/vale.nix { pkgs = final; };
in
{
  # Two upstream fakeredis 2.41.0 tests fail unreliably on Python 3.14:
  # one depends on a 10 ms sleep margin, the other compares float deltas
  # for exact equality. Keep the rest of the suite running.
  pythonPackagesExtensions = prev.pythonPackagesExtensions ++ [
    (
      _pyFinal: pyPrev:
      final.lib.optionalAttrs (pyPrev ? fakeredis) {
        fakeredis = pyPrev.fakeredis.overridePythonAttrs (old: {
          disabledTests = (old.disabledTests or [ ]) ++ [
            "test_hash_fields_expire_in_order_and_once"
            "test_increx_byfloat_bounds"
          ];
        });
      }
    )
  ];

  nix-config-fnox = final.callPackage ./fnox.nix { };
  nix-config-ovnfs = final.callPackage ./ovnfs.nix { };
  nix-config-tern = final.callPackage ./tern.nix { };
  nix-config-vale = prose.vale;
  vale-style-llmtics = prose.style;
}
// prev.lib.optionalAttrs prev.stdenv.hostPlatform.isDarwin {
  # GEOS 3.14.1's unit-geom-Envelope fails under optimized Clang 23 on Darwin
  # with FE_INVALID set by NaN comparisons; upstream skips the check (GH-1555).
  geos = prev.geos.overrideAttrs (old: {
    patches = (old.patches or [ ]) ++ [ ./patches/geos-envelope-clang-fe-invalid.patch ];
  });
}
