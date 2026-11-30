# Everything Hivegent reaches and is reached by.
# Inbound only through the Caddy vhost, as the backend listens on loopback.
# The backend reaches loopback and pythia alone, Rauthy via the split-horizon
# in `../rauthy.nix`, and Postgres via its unix socket.
# The web tools and their egress proxy stay off, while `hivegent-fetch`
# downloads the models from public addresses alone.
{ config, inputs, ... }:
let
  vhost = config.services.caddy.virtualHosts.hivegent;
  pythiaVhost = inputs.self.nixosConfigurations.pythia.config.services.caddy.virtualHosts.root;
  # Use the same address for name resolution and the systemd network policy.
  pythiaAddress = "136.199.45.191";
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
}
