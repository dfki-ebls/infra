{
  lib,
  config,
  inputs,
  ...
}:
let
  vhost = config.services.caddy.virtualHosts.hivegent;
  hivegentUrl = vhost.url;
  inherit (config.custom.rauthy) issuer origin;

  # Every OIDC client whose tokens the API accepts, matched exactly, since a
  # prefix would admit any client an IdP admin later names alike. The SPA one
  # is the backend's default `auth.frontend_client_id`.
  spaClient = "hivegent-spa";
  integrationClient = "hivegent-integration";

  # The models and the watermark detector are served by pythia's llmhop, which
  # authenticates Hivegent with the key of its client `hivegent`, the
  # credential `hivegent.LLM__PROVIDERS__PYTHIA__API_KEY`, see README.
  pythia = inputs.self.nixosConfigurations.pythia.config;
  pythiaVhost = pythia.services.caddy.virtualHosts.root;
  # Use the same address for name resolution and the systemd network policy.
  pythiaAddress = "136.199.45.191";
  inherit (pythia.services.llmhop.vllm) models detectors;
  chatModel = "qwen3.8-27b";
  auxModel = "qwen3.6-35b-a3b";
  ocrModel = "lightonocr-3-4b";
  # The task of the embedding queries and the reranker.
  retrievalTask = "Given a question, retrieve passages that answer it";
  # The model's own limit, since it rejects a request over it.
  maxImages = model: models.${model}.settings.limit-mm-per-prompt.image.count;
  withTransparency = lib.mkIf (detectors ? watermark);
  workerProcesses = 8;
  # 32 random bytes in hex.
  secret = "od -An -N32 -tx1 /dev/urandom | tr -d ' \\n'";

  # Web search and fetching follow the local SearXNG below.
  withWeb = lib.mkIf config.services.searx.enable;
in
{
  networking.hosts.${pythiaAddress} = [ pythiaVhost.domain ];

  services.hivegent = {
    enable = true;

    postgresql.createLocally = true;
    searxng.createLocally = config.services.searx.enable;

    # Rauthy is reached via split-horizon and Postgres via its unix socket, so
    # pythia is the only endpoint beyond loopback.
    allowedAddresses = [ pythiaAddress ];

    # Docling's layout and table models run on the dedicated RTX PRO 4500,
    # unless the driver is off, as in the VM.
    cuda = config.custom.enableNvidia;

    # The token left in the credential store by the host's former vLLM, so the
    # hub serves the downloads of `hivegent-fetch` at authenticated rate limits.
    hfTokenCredential = "huggingface.token";

    settings = {
      auth = {
        inherit issuer;
        audience = [
          spaClient
          integrationClient
        ];
      };

      # 32-core, 128 GB host shared with Postgres, Rauthy, and RAGold.
      compute = {
        # Each worker converts one document at a time and holds its own models
        # on the GPU, so 8 share its 32 GB.
        worker_processes = workerProcesses;
        # Total budget split across the workers (3 each) for parsing and
        # rendering pages, while the rest stays with Postgres and the other
        # services.
        num_threads = 24;
      };

      # Twice the workers, so the pool stays busy while documents wait on
      # pythia's models for their pages and images.
      jobs.max_concurrency = 2 * workerProcesses;

      # Short-lived pdfium paging processes, light next to the pool.
      isolation.max_workers = 4;

      conversion = {
        # The corpus is German-only; each extra OCR language widens
        # Tesseract's beam search (~25% slower with deu+eng).
        ocr.languages = [ "deu" ];
        # Scanned PDFs and images go to pythia's GPU, page by page, in place
        # of Tesseract.
        ocr.model = {
          endpoint = "pythia";
          model = ocrModel;
          preset = "lightonocr3_4b";
          # The pages the model serves at once, for each document, since vLLM
          # queues the rest rather than preempting.
          concurrency = models.${ocrModel}.settings.max-num-seqs;
        };
      };

      llm = {
        default = chatModel;
        aux = auxModel;
        # The images of a document described at once, which the auxiliary
        # model batches rather than any rate limit refusing them.
        caption_concurrency = 16;
        providers.pythia = {
          base_url = "${pythiaVhost.url}/v1";
          inference_provider = "vllm";
        };
        models = {
          ${chatModel} = {
            provider = "pythia";
            model = chatModel;
            vision = true;
            max_images = maxImages chatModel;
            # Qwen3.8 implements `xhigh` in place of `high`.
            reasoning_overrides.high = "xhigh";
          };
          # Only fills the aux role, with reasoning off.
          ${auxModel} = {
            provider = "pythia";
            model = auxModel;
            vision = true;
            max_images = maxImages auxModel;
            chat = false;
          };
        };
      };

      # A change of model or dimension re-embeds every chunk at boot.
      embedding = {
        # Use the OpenAI-compatible embeddings API served by pythia's vLLM.
        provider = "openai";
        endpoint = "pythia";
        model = "qwen3-embedding-0.6b";
        # The model's native size.
        dimension = 1024;
        # Qwen3-Embedding instructs queries, while documents take no prefix.
        query_prefix = "Instruct: ${retrievalTask}\nQuery:";
        # Requests in flight per document or page of a re-embedding, queued by vLLM.
        concurrency = 16;
        # vLLM truncates over-long chunks rather than refusing them.
        request.extra_body.truncate_prompt_tokens = -1;
      };

      # Rescores the hybrid candidates of every search on pythia.
      rerank = {
        provider = "http";
        endpoint = "pythia";
        model = "qwen3-reranker-0.6b";
        instruction = retrievalTask;
        # vLLM truncates a chunk over `max-model-len` rather than failing the search.
        request.truncate_prompt_tokens = -1;
      };

      # Lets web_fetch open any public page the user or a search named, but no
      # vhost of this host, which trust its egress address on the allowlist.
      security = withWeb {
        web_urls = {
          allow_hosts = [ "*" ];
          deny_hosts = [ config.custom.rootDomain ];
        };
      };

      # Advertised in web_fetch's User-Agent for traffic questions.
      network.contact_email = config.custom.admin.mail;

      transparency = withTransparency {
        endpoint = "pythia";
        detector_path = "/llmhop/proxy/${detectors.watermark.name}/detect";
        report_issuer = hivegentUrl;
        contact_email = config.custom.admin.mail;
      };
    };

    caddy = {
      enable = true;
      hostName = vhost.address;
      hsts = config.custom.enableCertificates;
      # The SPA's Content-Security-Policy lets it reach and frame Rauthy for
      # the sign-in and session restoration.
      idpOrigins = [ origin ];
    };
  };

  custom.credstore = lib.mkMerge [
    (withTransparency {
      "hivegent.TRANSPARENCY__SECRET_KEY" = secret;
    })
    (withWeb {
      "searx.secret-key" = secret;
    })
  ];

  # Web search through a local SearXNG and fetching of the pages it or the
  # user names, off until the shared instance should reach the web.
  services.searx = {
    enable = false;
    settings = {
      # Substituted by searx-init when it renders the settings.
      server.secret_key = "$SEARX_SECRET_KEY";
      # The corpus is German, so a search naming no language finds German pages.
      search.default_lang = "de";
    };
  };

  systemd.services.searx-init = withWeb {
    serviceConfig.ImportCredential = "searx.secret-key";
    script = lib.mkBefore ''
      SEARX_SECRET_KEY=$(< "$CREDENTIALS_DIRECTORY/searx.secret-key")
      export SEARX_SECRET_KEY
    '';
  };

  # Bootstrap only the SPA client, public without a secret, so Rauthy enforces
  # S256 PKCE. Rauthy emits roles without a dedicated scope, while groups need
  # the groups scope.
  custom.rauthy.bootstrap.clients = [
    rec {
      id = spaClient;
      name = "Hivegent";
      client_uri = hivegentUrl;
      contacts = [ config.custom.admin.mail ];
      redirect_uris = [ "${hivegentUrl}/" ];
      post_logout_redirect_uris = redirect_uris;
      allowed_origins = [ hivegentUrl ];
      enabled = true;
      flows_enabled = [
        "authorization_code"
        "refresh_token"
      ];
      access_token_alg = "EdDSA";
      id_token_alg = "EdDSA";
      auth_code_lifetime = 60;
      access_token_lifetime = 1800;
      scopes = [
        "openid"
        "profile"
        "email"
        "groups"
      ];
      default_scopes = scopes;
      force_mfa = false;
    }
  ];

  # The module's site body brings its own security headers.
  services.caddy.virtualHosts.hivegent = {
    subdomain = "hivegent";
    vpnOnly = true;
    geoblock = true;
    scannerHoneypots = true;
    securityHeaders.enable = false;
  };

  systemd.services.hivegent = {
    # Discovery from the public issuer goes through Caddy to Rauthy at startup.
    # Ordering only, since Caddy restarts on every vhost change here and a
    # requirement would restart the backend and reload its models with it.
    after = [
      "caddy.service"
      "rauthy.service"
    ];
  };
}
