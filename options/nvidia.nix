{
  lib,
  config,
  pkgs,
  utils,
  ...
}:
let
  powerLimits = config.custom.nvidiaPowerLimits;
in
{
  options.custom = {
    enableNvidia = lib.mkEnableOption "NVIDIA drivers for GPU support" // {
      default = true;
    };

    nvidiaPowerLimits = lib.mkOption {
      type = lib.types.attrsOf lib.types.ints.positive;
      default = { };
      example."00000000:F1:00.0" = 450;
      description = ''
        Power limits in watts by GPU PCI bus ID, UUID or index, applied at
        boot and held by the persistence daemon. The driver restores the
        default limit when it unloads, so a removed entry takes effect on
        the next reboot.
      '';
    };
  };

  config = lib.mkIf config.custom.enableNvidia {
    services.xserver.videoDrivers = [ "nvidia" ];
    hardware.nvidia = {
      branch = "latest";
      open = true;
      nvidiaPersistenced = true;
      nvidiaSettings = false;
      modesetting.enable = true;
    };
    # Load at boot, `security.lockKernelModules` blocks on-demand loading later.
    boot.kernelModules = [
      "nvidia"
      "nvidia_modeset"
      "nvidia_drm"
      "nvidia_uvm"
    ];
    hardware.nvidia-container-toolkit.enable = true;
    nixpkgs.config.cudaSupport = true;
    environment.systemPackages = with pkgs; [
      python3Packages.gpustat
      nvtop
    ];

    systemd.services.nvidia-power-limits = lib.mkIf (powerLimits != { }) {
      description = "NVIDIA GPU power limits";
      wantedBy = [ "multi-user.target" ];
      requires = [ "nvidia-persistenced.service" ];
      after = [ "nvidia-persistenced.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = lib.mapAttrsToList (
          device: watts:
          utils.escapeSystemdExecArgs [
            (lib.getExe' config.hardware.nvidia.package.bin "nvidia-smi")
            "--id=${device}"
            "--power-limit=${toString watts}"
          ]
        ) powerLimits;
      };
    };
  };
}
