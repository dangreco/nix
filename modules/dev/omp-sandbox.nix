_: {
  perSystem =
    { pkgs, ... }:
    {
      # The jail's host-side launcher (front.sh) against fakes for the jail, the
      # binary and the host helper.
      checks.omp-sandbox =
        pkgs.runCommand "omp-sandbox-tests"
          {
            nativeBuildInputs = with pkgs; [
              bash
              coreutils
              gawk
              git
              gnugrep
              gnused
              procps
              python3
              util-linux
            ];
          }
          ''
            cp -r ${../development/ai/omp/_sandbox} _sandbox
            chmod -R u+w _sandbox
            patchShebangs _sandbox
            bash _sandbox/front.test.sh
            touch $out
          '';
    };
}
