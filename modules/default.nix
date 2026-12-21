{
  config,
  lib,
  lib',
  inputs,
  ...
}:
{
  imports = [
    inputs.determinate.nixosModules.default
    inputs.disko.nixosModules.default
    inputs.llmhop.nixosModules.default
  ]
  ++ lib'.flocken.getModules ./.;

  i18n.defaultLocale = "en_US.UTF-8";
  time.timeZone = "Europe/Berlin";
  documentation.man.cache.enable = false;

  security = {
    lockKernelModules = true;
    protectKernelImage = true;
    sudo-rs = {
      enable = true;
      execWheelOnly = true;
    };
  };

  environment = {
    enableAllTerminfo = true;
    variables.BROWSER = "echo";
  };

  boot.loader.efi.canTouchEfiVariables = true;
  # On disk rather than tmpfs, whose pages would compete with the memory that
  # services such as vLLM claim up front.
  boot.tmp.cleanOnBoot = true;

  zramSwap = {
    enable = true;
    memoryPercent = 50;
  };

  # The coredump socket of systemd-coredumpd needs kernel 6.19, and upstream asks to
  # disable the unit where such a kernel is unavailable. Otherwise it skips itself on
  # every activation, failing systemd-coredump-register, which it upholds. Coredumps
  # then use the per-crash `systemd-coredump@.service`.
  systemd.services.systemd-coredumpd.enable = lib.versionAtLeast config.boot.kernelPackages.kernel.version "6.19";

  # Kills the most pressured service or session once memory pressure stays
  # above 80%, before the kernel OOM killer would, which only acts after the
  # system froze, while systemd restarts killed services as configured.
  systemd.oomd = {
    enableRootSlice = true;
    enableSystemSlice = true;
    enableUserSlices = true;
  };

  systemd.sleep.settings.Sleep = {
    AllowSuspend = "no";
    AllowHibernation = "no";
    AllowSuspendThenHibernate = "no";
    AllowHybridSleep = "no";
  };
}
