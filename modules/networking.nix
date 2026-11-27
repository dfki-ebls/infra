{ ... }:
{
  networking = {
    useNetworkd = true;
    useHostResolvConf = false;
    firewall.enable = true;
    nftables.enable = true;
  };
}
