_: {
  # Medialine: shows currently playing media in the top bar.
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      uuid = "medialine@funinkina.co.in";
      medialine = pkgs.stdenvNoCC.mkDerivation {
        pname = "gnome-shell-extension-medialine";
        version = "13";

        # Medialine is not available in the pinned nixpkgs extension set.
        src = pkgs.fetchurl {
          name = "medialine-13.zip";
          url = "https://extensions.gnome.org/download-extension/${uuid}.shell-extension.zip?version_tag=76423";
          hash = "sha256-PM9GPmHGpMG9u+PFnaV18rJ3WQsM0VQQU+F0bWazCs8=";
        };
        nativeBuildInputs = [
          pkgs.unzip
          pkgs.glib
        ];
        sourceRoot = ".";
        buildPhase = ''
          runHook preBuild
          glib-compile-schemas --strict schemas
          runHook postBuild
        '';
        installPhase = ''
          runHook preInstall
          extensionDir="$out/share/gnome-shell/extensions/${uuid}"
          mkdir -p "$extensionDir"
          cp -r . "$extensionDir"
          runHook postInstall
        '';

        passthru.extensionUuid = uuid;
        meta = {
          description = "Shows currently playing media in the GNOME top bar";
          homepage = "https://extensions.gnome.org/extension/10076/medialine/";
          license = lib.licenses.mit;
          platforms = lib.platforms.linux;
        };
      };
    in
    lib.mkIf config.programs.gnome-shell.enable {
      programs.gnome-shell.extensions = [ { package = medialine; } ];
      dconf.settings."org/gnome/shell/extensions/medialine" = {
        # Left side of the top bar, just right of the Activities button.
        panel-position = "left";
        panel-index = 1;
      };
    };
}
