# Everything Hivegent reaches and is reached by.
# Inbound only through the Caddy vhost, as the backend listens on loopback.
# The backend reaches loopback and pythia alone, Rauthy via the split-horizon
# in `../rauthy.nix`, and Postgres via its unix socket.
# The model reaches the public web through the egress proxy while SearXNG runs,
# which itself keeps the host's network, as does `hivegent-fetch`.
{
  lib,
  config,
  inputs,
  ...
}:
let
  vhost = config.services.caddy.virtualHosts.hivegent;
  pythiaVhost = inputs.self.nixosConfigurations.pythia.config.services.caddy.virtualHosts.root;
  # Use the same address for name resolution and the systemd network policy.
  pythiaAddress = "136.199.45.191";
  withWeb = lib.mkIf config.services.searx.enable;
in
{
  # The module's site body brings its own security headers.
  services.caddy.virtualHosts.hivegent = {
    subdomain = "hivegent";
    vpnOnly = true;
    geoblock = true;
    scannerHoneypots = true;
    securityHeaders.enable = false;
  };

  services.hivegent.caddy = {
    enable = true;
    hostName = vhost.address;
    hsts = config.custom.enableCertificates;
  };

  networking.hosts.${pythiaAddress} = [ pythiaVhost.domain ];
  services.hivegent.allowedAddresses = [ pythiaAddress ];

  services.hivegent.searxng.createLocally = config.services.searx.enable;

  services.hivegent.settings = {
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
  };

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

  custom.credstore = withWeb {
    "searx.secret-key" = "od -An -N32 -tx1 /dev/urandom | tr -d ' \\n'";
  };

  systemd.services.searx-init = withWeb {
    serviceConfig.ImportCredential = "searx.secret-key";
    script = lib.mkBefore ''
      SEARX_SECRET_KEY=$(< "$CREDENTIALS_DIRECTORY/searx.secret-key")
      export SEARX_SECRET_KEY
    '';
  };
}
