# Only Caddy faces clients. Rauthy resolves locally via `../rauthy.nix`.
{ config, inputs, ... }:
let
  vhost = config.services.caddy.virtualHosts.hivegent;
  pythiaVhost = inputs.self.nixosConfigurations.pythia.config.services.caddy.virtualHosts.root;
  pythiaAddress = "136.199.45.191";
in
{
  services = {
    # The module's site body brings its own security headers.
    caddy.virtualHosts.hivegent = {
      subdomain = "hivegent";
      vpnOnly = true;
      geoblock = true;
      scannerHoneypots = true;
      securityHeaders.enable = false;
    };

    hivegent = {
      web = {
        enable = true;
        hostName = vhost.address;
        hsts = config.custom.enableCertificates;
      };

      # All backend endpoints resolve from /etc/hosts.
      network.operator = {
        hostResolver = false;
        allowedAddresses = [ pythiaAddress ];
      };
    };
  };

  networking.hosts.${pythiaAddress} = [ pythiaVhost.domain ];
}
