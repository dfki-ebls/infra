# Sign-in through the host's Rauthy.
{ config, ... }:
let
  hivegentUrl = config.services.caddy.virtualHosts.hivegent.url;
  inherit (config.custom.rauthy) issuer origin;

  # Every OIDC client whose tokens the API accepts, matched exactly, since a
  # prefix would admit any client an IdP admin later names alike. The SPA one
  # is the backend's default `auth.frontend_client_id`.
  spaClient = "hivegent-spa";
  integrationClient = "hivegent-integration";
in
{
  services.hivegent = {
    settings.auth = {
      inherit issuer;
      audience = [
        spaClient
        integrationClient
      ];
    };

    # The SPA's Content-Security-Policy lets it reach and frame Rauthy for
    # the sign-in and session restoration.
    caddy.idpOrigins = [ origin ];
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
