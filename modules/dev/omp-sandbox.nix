_: {
  perSystem =
    { pkgs, ... }:
    {
      # The jail's host-side launcher (front.sh) against fakes for the jail, the
      # binary and the host helper; the host helper's policy and protocol.
      checks.omp-sandbox =
        pkgs.runCommand "omp-sandbox-tests"
          {
            nativeBuildInputs = with pkgs; [
              bash
              bun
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
            cp -r ${../development/ai/omp/_hostd} _hostd
            chmod -R u+w _sandbox _hostd
            patchShebangs _sandbox
            bash _sandbox/front.test.sh
            export HOME=$TMPDIR
            bun test ./_hostd/*.test.mjs
            touch $out
          '';
    };
}
