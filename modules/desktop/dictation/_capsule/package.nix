{
  lib,
  stdenvNoCC,
  glib,
}:
let
  uuid = "dictation-capsule@dangre.co";
in
stdenvNoCC.mkDerivation {
  pname = "gnome-shell-extension-dictation-capsule";
  version = "1";

  src = lib.cleanSourceWith {
    src = ./.;
    filter =
      path: _type: !(lib.hasSuffix ".test.mjs" (baseNameOf path)) && baseNameOf path != "package.nix";
  };

  nativeBuildInputs = [ glib ];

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
    description = "GNOME top bar capsule showing Handy dictation state";
    license = lib.licenses.mit;
    platforms = lib.platforms.linux;
  };
}
