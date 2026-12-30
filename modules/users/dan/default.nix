{ config, self, ... }:
let
  master = config.keys.master;

  git = {
    name = "Dan Greco";
    email = "git@dangre.co";
  };

  githubHostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
in
{
  keys.users.dan = "age1z623ah3syzzae9lauvukws96w3lsr99tq2a05cc8w7ktnv7mv3lq2sj50p";

  # System-wide git identity and GitHub host key for the installer ISO, where root is
  # the only user. Not imported by `dan`: /etc/gitconfig is every user's fallback, so
  # it would author other users' (work's) commits as dan; dan's identity is set in his
  # own Home Manager config below.
  flake.modules.nixos.dan-git = {
    programs.git = {
      enable = true;
      config.user = git;
    };
    programs.ssh.knownHosts."github.com".publicKey = githubHostKey;
  };

  flake.modules.nixos.dan =
    { config, ... }:
    {
      programs.git.enable = true;
      programs.ssh.knownHosts."github.com".publicKey = githubHostKey;

      my.users = [ "dan" ];
      my.githubUsers.dan = "dangreco";

      sops.secrets."users/dan/password" = {
        sopsFile = self + "/secrets/users/dan.yaml";
        neededForUsers = true;
      };
      sops.secrets."users/dan/age-key" = {
        sopsFile = self + "/secrets/users/dan.yaml";
        owner = "dan";
      };

      users.users.dan = {
        isNormalUser = true;
        uid = 1000;
        description = "Dan Greco";
        extraGroups = [
          "wheel"
          "networkmanager"
        ];
        hashedPasswordFile = config.sops.secrets."users/dan/password".path;
        openssh.authorizedKeys.keys = [ master ];
      };

      home-manager.users.dan = { config, lib, ... }: {
        # Features; each also needs the host side on (my.<feature>.enable) to apply.
        my = {
          gnome.enable = true;
          onepassword.enable = true;
          devTools.enable = true;
          zed.enable = true;
          croc.enable = true;
          omp.enable = true;
          dictation.enable = true;
        };

        my.omp.llm = {
          enable = true;
          apiKeySecret = "users/dan/home/omp/llm-api-key";
        };

        # Native calibrated judgments, separate from the subscription-backed proxy.
        # Requires omp 19.1.0+ for google-decisions; no text tokens are generated.
        # https://aistudio.google.com/docs/models/gemini-decision-1
        my.omp.models.providers.gemini-decisions = {
          baseUrl = "https://generativelanguage.googleapis.com/v1beta";
          api = "google-decisions";
          apiKey = config.sops.placeholder."users/dan/home/omp/gemini-decisions-api-key";
          auth = "apiKey";
          models = [
            {
              id = "gemini-decision-1";
              name = "Gemini Decision 1";
              kind = "judge";
              reasoning = false;
              input = [
                "text"
                "image"
              ];
              contextWindow = 262144;
            }
          ];
        };
        my.omp.settings.modelRoles.judge = lib.mkDefault "gemini-decisions/gemini-decision-1";

        programs.git = {
          enable = true;
          settings = {
            user = git // {
              signingkey = "key::${master}";
            };
            gpg = {
              format = "ssh";
              ssh.program = "/run/current-system/sw/bin/op-ssh-sign";
            };
            commit.gpgsign = true;
            tag.gpgsign = true;
          };
        };

        # Homelab keys live in 1Password (the global IdentityAgent); naming the public
        # half makes ssh offer exactly that agent key, so the private files can go.
        programs.ssh.settings = {
          "192.168.20.20" = {
            IdentityFile = [
              "~/.ssh/ha_config.pub"
              "~/.ssh/opi5plus.pub"
            ];
            IdentitiesOnly = "yes";
          };
          "192.168.20.30 192.168.20.88" = {
            IdentityFile = "~/.ssh/opi5plus.pub";
            IdentitiesOnly = "yes";
          };
        };

        sops = {
          age.keyFile = "/run/secrets/users/dan/age-key";
          defaultSopsFile = self + "/secrets/users/dan.yaml";
          secrets = {
            "users/dan/home/smoke" = { };
            "users/dan/home/omp/gemini-decisions-api-key" = { };
          };
        };

        home.persistence."/persist".directories = [
          "Documents"
          "Downloads"
          "Music"
          "Pictures"
          "Videos"
          "projects"
          {
            directory = ".ssh";
            mode = "0700";
          }
        ];
      };
    };
}
