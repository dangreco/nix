_: {
  # CLIProxyAPI (ds00, reached through the Cloudflare tunnel) as omp's model
  # provider, with role assignments and fallback chains. Each user brings its own
  # client key from sops; everything else is shared.
  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      ...
    }:
    let
      cfg = config.my.omp.llm;

      # One provider; Claude speaks the Messages wire.
      llmModel =
        api: id: name: contextWindow: maxTokens: input: thinking: extra:
        {
          inherit
            api
            id
            name
            contextWindow
            maxTokens
            input
            thinking
            ;
          reasoning = true;
        }
        // extra;
      claude = llmModel "anthropic-messages";

      vision = [
        "text"
        "image"
      ];
      efforts = mode: efforts: { inherit mode efforts; };
      # Claude 5.x: adaptive thinking; summarized display returns the text.
      adaptive =
        efforts "anthropic-adaptive" [
          "low"
          "medium"
          "high"
          "xhigh"
          "max"
        ]
        // {
          supportsDisplay = true;
        };
      legacyBudget = efforts "budget" [
        "minimal"
        "low"
        "medium"
        "high"
        "xhigh"
      ];

      # Upstream accounts behind the proxy, and which one serves a model id.
      accounts = [ "anthropic" ];
      # "llm/opus:high" -> "llm/opus"
      modelOf = selector: lib.head (lib.splitString ":" selector);
      accountOf =
        model:
        let
          id = lib.removePrefix "llm/" model;
        in
        if
          lib.hasPrefix "claude-" id
          || builtins.elem id [
            "fable"
            "opus"
            "sonnet"
            "haiku"
          ]
        then
          "anthropic"
        else
          throw "my.omp.llm: unknown upstream account for ${model}";
    in
    {
      options.my.omp.llm = {
        enable = lib.mkEnableOption "CLIProxyAPI as omp's model provider";

        apiKeySecret = lib.mkOption {
          type = lib.types.str;
          example = "users/dan/home/omp/llm-api-key";
          description = ''
            Name of the sops secret (in the user's default sops file) holding this
            user's CLIProxyAPI client key. Each user gets its own key so it can be
            revoked on its own.
          '';
        };
      };

      config = lib.mkIf cfg.enable {
        sops.secrets.${cfg.apiKeySecret} = { };

        # All entries smoke-tested directly and through omp on 2026-11-21.
        # Retirement-filtered catalog: 14 chat models. Excludes announced
        # shutdowns through 2027-02-19, not mere "not sooner than" lifecycle dates.
        # Sonnet 4.5 retires 2026-11-30:
        # https://platform.claude.com/docs/en/about-claude/model-deprecations
        # Roles below stay conservative; premium models are selectable too.
        # Limits: https://github.com/router-for-me/models/blob/main/models.json
        # capped by omp's catalog where smaller.
        # Advertised but unavailable (not selectable):
        # - 404/retired: claude-3-5-haiku-20241022, claude-3-7-sonnet-20250219,
        #   claude-opus-4-1-20250805, claude-opus-4-20250514, claude-sonnet-4-20250514.
        my.omp.models.providers.llm = {
          baseUrl = "https://llm.dangre.co/v1";
          apiKey = config.sops.placeholder.${cfg.apiKeySecret};
          # Plain API-key shaping on Messages: the proxy applies its own Claude Code cloak.
          auth = "apiKey";
          models = [
            # Anthropic subscription.
            # Proxy alias for the newest Fable; resolved to claude-fable-5-2 on 2027-01-01.
            (claude "fable" "Claude Fable" 1000000 128000 vision adaptive { })
            (claude "claude-fable-5" "Claude Fable 5" 1000000 128000 vision adaptive { })
            (claude "claude-fable-5-1" "Claude Fable 5.1" 1000000 128000 vision adaptive { })
            # Proxy aliases for the newest models; resolved to the 5.5 ids on 2026-12-21.
            (claude "opus" "Claude Opus" 1000000 128000 vision adaptive { })
            (claude "claude-opus-5" "Claude Opus 5" 1000000 128000 vision adaptive { })
            (claude "claude-opus-4-8" "Claude Opus 4.8" 1000000 128000 vision adaptive { })
            (claude "claude-opus-4-7" "Claude Opus 4.7" 1000000 128000 vision adaptive { })
            (claude "claude-opus-4-6" "Claude Opus 4.6" 1000000 128000 vision (efforts "anthropic-adaptive" [
              "low"
              "medium"
              "high"
              "max"
            ]) { })
            (claude "claude-opus-4-5-20251101" "Claude Opus 4.5" 200000 64000 vision (
              legacyBudget // { mode = "anthropic-budget-effort"; }
            ) { })
            (claude "sonnet" "Claude Sonnet" 1000000 128000 vision adaptive { })
            (claude "claude-sonnet-5" "Claude Sonnet 5" 1000000 128000 vision adaptive { })
            (claude "claude-sonnet-4-6" "Claude Sonnet 4.6" 200000 64000 vision (efforts "anthropic-adaptive" [
              "low"
              "medium"
              "high"
            ]) { })
            (claude "haiku" "Claude Haiku" 1000000 128000 vision adaptive { })
            (claude "claude-haiku-4-5-20251001" "Claude Haiku 4.5" 200000 64000 vision legacyBudget { })
          ];
        };

        # Claude subscription carries the main work; Haiku handles small/background
        # roles.
        # mkDefault: a user may re-point a role.
        my.omp.settings.modelRoles = lib.mapAttrs (_: lib.mkDefault) {
          default = "llm/opus:high";
          slow = "llm/opus:xhigh";
          plan = "llm/opus:high";
          advisor = "llm/opus:xhigh";
          task = "llm/sonnet:medium";
          smol = "llm/haiku:low";
          vision = "llm/sonnet:medium";
          commit = "llm/haiku:low";
          tiny = "llm/haiku:low";
          memory = "llm/haiku:low";
        };

        my.omp.settings.retry = {
          enabled = lib.mkDefault true;
          modelFallback = lib.mkDefault true;
          fallbackOn = lib.mkDefault "any";
        };

        # Every chat model crosses every other upstream account (none while the
        # proxy serves only Anthropic). Prefer the same policy tier, then stronger
        # tiers, then weaker tiers when an account has no equivalent. Keep image
        # support and prefer enough context; OMP owns runtime capacity checks,
        # cooldowns and retry/fallback restoration.
        my.omp.settings.retry.fallbackChains =
          let
            profiles = (builtins.fromJSON (builtins.readFile ./_router/profiles.json)).models;
            tiers = [
              "genius"
              "smart"
              "average"
              "dumb"
            ];
            chatModels = builtins.filter (
              model: (model.kind or "chat") == "chat"
            ) config.my.omp.models.providers.llm.models;
            tierOf = model: profiles.${model.id}.tier or "smart";
            rank = tier: lib.lists.findFirstIndex (value: value == tier) 1 tiers;
            tierDistance =
              source: candidate:
              let
                delta = rank (tierOf candidate) - rank (tierOf source);
              in
              if delta == 0 then
                0
              else if delta < 0 then
                -delta
              else
                4 + delta;
            score =
              source: candidate:
              100 * tierDistance source candidate
              + (if candidate.contextWindow >= source.contextWindow then 0 else 10);
            targets =
              source:
              map (
                account:
                let
                  candidates = builtins.filter (
                    candidate:
                    accountOf "llm/${candidate.id}" == account
                    && (!(builtins.elem "image" source.input) || builtins.elem "image" candidate.input)
                  ) chatModels;
                  ordered = lib.sort (a: b: score source a < score source b) candidates;
                in
                if ordered == [ ] then
                  throw "my.omp.llm: no compatible fallback on ${account} for ${source.id}"
                else
                  lib.head ordered
              ) (builtins.filter (account: account != accountOf "llm/${source.id}") accounts);
            effortFor =
              model:
              let
                preferred =
                  {
                    genius = "high";
                    smart = "high";
                    average = "medium";
                    dumb = "low";
                  }
                  .${tierOf model};
                supported = model.thinking.efforts;
              in
              if builtins.elem preferred supported then preferred else lib.head supported;
          in
          lib.listToAttrs (
            map (
              source:
              lib.nameValuePair "llm/${source.id}" (
                lib.mkDefault (
                  map (target: "llm/${target.id}:${effortFor target}") (
                    lib.sort (a: b: score source a < score source b) (targets source)
                  )
                )
              )
            ) chatModels
          );

        # Native judges are separate. Check every selectable proxy chat model,
        # not merely the current role assignments, so dynamic routing is covered.
        assertions = lib.mkIf (config.my.omp.enable && osConfig.my.omp.enable) (
          let
            chatModels = builtins.filter (
              model: (model.kind or "chat") == "chat"
            ) config.my.omp.models.providers.llm.models;
            chains = config.my.omp.settings.retry.fallbackChains or { };
            missing =
              model:
              let
                primary = "llm/${model.id}";
                chain = chains.${primary} or [ ];
                covered = lib.unique (map (s: accountOf (modelOf s)) ([ primary ] ++ chain));
              in
              lib.subtractLists covered accounts;
          in
          map (model: {
            assertion = missing model == [ ];
            message = "my.omp.llm: model `${model.id}` has no fallback on: ${lib.concatStringsSep ", " (missing model)}";
          }) chatModels
        );
      };
    };
}
