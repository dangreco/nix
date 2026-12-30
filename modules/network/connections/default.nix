{ self, ... }:
{
  # Wi-Fi (and other) connection profiles for every user on the host.
  #
  # secrets/networks.yaml holds `networks:`, a list of NetworkManager keyfiles
  # (.nmconnection text) serialised as strings, so neither SSIDs nor the kind of
  # network (hidden, enterprise, ...) show up outside the encrypted file or in the
  # nix store. Add a network by appending a keyfile string with
  # `sops secrets/networks.yaml`. The profiles go to /run, never to disk.
  #
  # secrets/hosts/<host>.yaml has the same `networks:` list for profiles that only
  # one host may hold, such as its WireGuard key (the `Toronto` VPN).
  flake.modules.nixos.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      # sops secret name -> encrypted file; the host file only where one exists.
      hostFile = self + "/secrets/hosts/${config.networking.hostName}.yaml";
      sources = {
        network-connections = self + "/secrets/networks.yaml";
      }
      // lib.optionalAttrs (builtins.pathExists hostFile) {
        network-connections-host = hostFile;
      };
    in
    {
      options.my.networkConnections.enable = lib.mkEnableOption "NetworkManager profiles from sops";

      config = lib.mkIf config.my.networkConnections.enable {
        # key = "" hands the unit the whole decrypted file.
        sops.secrets = lib.mapAttrs (_: sopsFile: {
          inherit sopsFile;
          key = "";
          restartUnits = [ "network-connections.service" ];
        }) sources;

        systemd.services.network-connections = {
          description = "Install NetworkManager connection profiles from sops";
          wantedBy = [ "multi-user.target" ];
          before = [ "network-online.target" ];
          after = [ "NetworkManager.service" ];
          path = [
            pkgs.coreutils
            pkgs.jq
            pkgs.yq-go
            config.networking.networkmanager.package
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            UMask = "0177";
          };
          script = ''
            dir=/run/NetworkManager/system-connections
            mkdir -p "$dir"
            rm -f "$dir"/sops-*.nmconnection

            # Files are named by content hash so the file names reveal nothing either.
            for src in ${
              lib.escapeShellArgs (lib.mapAttrsToList (name: _: config.sops.secrets.${name}.path) sources)
            }; do
              yq -o=json '.networks' "$src" \
                | jq -r '.[] | @base64' \
                | while read -r entry; do
                    profile=$(printf '%s' "$entry" | base64 -d)
                    name=$(printf '%s' "$profile" | sha256sum | cut -c1-16)
                    printf '%s\n' "$profile" > "$dir/sops-$name.nmconnection"
                  done
            done

            nmcli connection reload
          '';
        };
      };
    };
}
