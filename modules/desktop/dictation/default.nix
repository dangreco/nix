{ inputs, ... }:
let
  handyFor =
    pkgs:
    inputs.handy.packages.${pkgs.stdenv.hostPlatform.system}.handy.overrideAttrs (old: {
      # bun2nix's hook replaces patchPhase and ignores `patches`, so apply the
      # patch by hand, before cargoSetupHook validates Cargo.lock.
      prePatch = (old.prePatch or "") + ''
        patch -p1 < ${./_handy/status-bus.patch}
      '';
      cargoDeps = pkgs.rustPlatform.importCargoLock {
        lockFile = ./_handy/Cargo.lock;
        allowBuiltinFetchGit = true;
      };
    });
in
{
  perSystem =
    { pkgs, ... }:
    {
      packages.handy = handyFor pkgs;
    };
}
