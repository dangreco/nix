_: {
  perSystem =
    { pkgs, ... }:
    {
      checks.dictation =
        pkgs.runCommand "dictation-tests"
          {
            nativeBuildInputs = [
              pkgs.bash
              pkgs.coreutils
              pkgs.jq
              pkgs.bun
            ];
          }
          ''
            mkdir dictation
            cp ${../desktop/dictation/_settings.jq} dictation/_settings.jq
            cp ${../desktop/dictation/_settings-sync.sh} dictation/_settings-sync.sh
            cp ${../desktop/dictation/_settings.test.sh} dictation/_settings.test.sh
            chmod -R u+w dictation
            cd dictation
            export HOME=$TMPDIR
            bash ./_settings.test.sh
            touch $out
          '';
    };
}
