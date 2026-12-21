{
  lib,
  config,
  pkgs,
  utils,
  ...
}:
let
  smi = lib.getExe' config.hardware.nvidia.package.bin "nvidia-smi";

  # One call per option, whose failure (`-`) does not skip the others.
  smiCalls = lib.concatLists (
    lib.mapAttrsToList (
      device: settings:
      lib.mapAttrsToList (
        name: value:
        "-"
        + utils.escapeSystemdExecArgs (
          [ smi ]
          ++ lib.cli.toCommandLineGNU { } {
            id = device;
            ${name} = value;
          }
        )
      ) settings
    ) config.custom.nvidiaSmi
  );
in
{
  options.custom = {
    enableNvidia = lib.mkEnableOption "NVIDIA drivers for GPU support" // {
      default = true;
    };

    nvidiaSmi = lib.mkOption {
      type = with lib.types; attrsOf (attrsOf (either ints.positive str));
      default = { };
      example."00000000:F1:00.0" = {
        power-limit = 450;
        lock-gpu-clocks = "210,2400";
      };
      description = ''
        Long `nvidia-smi` options by GPU PCI bus ID, UUID or index, applied
        at boot and held by the persistence daemon. The driver restores the
        defaults when it unloads, so a removed entry takes effect on the
        next reboot.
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

    systemd.services.nvidia-smi = {
      description = "NVIDIA GPU settings";
      wantedBy = [ "multi-user.target" ];
      requires = [ "nvidia-persistenced.service" ];
      after = [ "nvidia-persistenced.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        # ECC on every GPU, which the inforom keeps across reboots.
        # A change is pending until the next reboot or GPU reset.
        ExecStart = [
          (utils.escapeSystemdExecArgs [
            smi
            "--ecc-config=1"
          ])
        ]
        ++ smiCalls;
      };
    };
  };
}
