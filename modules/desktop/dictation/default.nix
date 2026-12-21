{ inputs, ... }:
let
  handyFor = pkgs: inputs.handy.packages.${pkgs.stdenv.hostPlatform.system}.handy;
in
{
  perSystem =
    { pkgs, ... }:
    {
      packages.handy = handyFor pkgs;
    };
}
