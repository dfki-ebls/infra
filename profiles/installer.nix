# Installer image reachable over SSH as root with the admin's keys, for
# installing a host as its README section describes.
# It ships the hosts' NVIDIA driver, so `nvidia-smi` lists the GPUs in PCI bus
# order before installing, as the README asks.
{
  inputs,
  modulesPath,
  ...
}:
{
  imports = [
    inputs.determinate.nixosModules.default
    ../options/nvidia.nix
    # Declares `system.installer.channel.enable`, which the image variants
    # otherwise only get through their installation profiles.
    "${modulesPath}/installer/cd-dvd/channel.nix"
  ];

  # Unfree, for the NVIDIA driver.
  nixpkgs.config = inputs.self.nixpkgsConfig;

  services.openssh.enable = true;
  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFT0P6ZLB5QOtEdpPHCF0frL3WJEQQGEpMf2r010gYH3 mlenz@macbook"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIPg/jZmSr0LiCm5FKAcF54UJXK8GNgDO4op0MiASNadb mlenz@iphone"
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHTD8HTidTJM3RLmU+WW7tBlDz6L2x8zoHJhqzA6m3+B mlenz@1password"
  ];

  # Hosts install from the flake, so no channel is needed.
  nix.channel.enable = false;
  system.installer.channel.enable = false;

  # determinate-nixd writes the nix.conf including the nix settings only once
  # its daemon started, which on demand happens after the first client read
  # its config on the fresh live system.
  systemd.services.nix-daemon.wantedBy = [ "multi-user.target" ];
}
