# NVIDIA's Multi-Process Service (MPS v3), through which the CUDA processes of
# chosen units share GPUs concurrently instead of time-slicing between their
# contexts.
# https://docs.nvidia.com/deploy/mps/latest/mpsv3-interface.html
{
  lib,
  config,
  pkgs,
  utils,
  ...
}:
let
  cfg = config.custom.mps;
  toml = pkgs.formats.toml { };
  nvidia = config.hardware.nvidia.package;
  control = lib.getExe' nvidia.bin "nvidia-cuda-mps-control";
  smi = lib.getExe' nvidia.bin "nvidia-smi";
  runtimeDirectory = "nvidia-mps";

  computeMode =
    mode:
    map (
      device:
      utils.escapeSystemdExecArgs [
        smi
        "--id=${device}"
        "--compute-mode=${mode}"
      ]
    ) cfg.devices;
in
{
  options.custom.mps = {
    enable = lib.mkEnableOption "NVIDIA MPS v3 for the units of `custom.mps.units`";

    devices = lib.mkOption {
      type = lib.types.nonEmptyListOf lib.types.str;
      example = [ "1" ];
      description = ''
        GPUs that MPS owns, by index in PCI bus order or UUID, which run in
        exclusive-process mode, so that only its servers use them.
      '';
    };

    settings = lib.mkOption {
      inherit (toml) type;
      default = { };
      example.servers.vllm = {
        uid = 1000;
        allowed_devices = "1";
      };
      description = ''
        Configuration of the control daemon, such as its servers.
        https://docs.nvidia.com/deploy/mps/latest/mpsv3-configuration-file.html
      '';
    };

    units = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example."vllm-embed" = "vllm";
      description = "Units, by service name, whose CUDA processes join the server of the given name.";
    };
  };

  config = lib.mkIf cfg.enable {
    custom.mps.settings.schema_version = "1.0";

    systemd.services = {
      nvidia-mps = {
        description = "NVIDIA Multi-Process Service";
        wantedBy = [ "multi-user.target" ];
        after = [ "nvidia-persistenced.service" ];
        # The daemon starts its servers on demand.
        path = [ nvidia.bin ];
        environment = {
          # The indices of `devices`, as `nvidia-smi` counts them.
          CUDA_DEVICE_ORDER = "PCI_BUS_ID";
          CUDA_MPS_PIPE_DIRECTORY = "/run/${runtimeDirectory}";
          CUDA_MPS_LOG_DIRECTORY = "/var/log/${runtimeDirectory}";
        };
        serviceConfig = {
          ExecStartPre = computeMode "EXCLUSIVE_PROCESS";
          ExecStart = utils.escapeSystemdExecArgs [
            control
            "--foreground"
            "--protocol"
            "3"
            "--apply"
            (toml.generate "mps.toml" cfg.settings)
          ];
          ExecStop = utils.escapeSystemdExecArgs [
            control
            "--quit"
          ];
          ExecStopPost = computeMode "DEFAULT";
          RuntimeDirectory = runtimeDirectory;
          RuntimeDirectoryMode = "0755";
          LogsDirectory = runtimeDirectory;
          Restart = "on-failure";
        };
      };
    }
    # A unit restarts with the daemon, since a process connects only when CUDA starts.
    // lib.mapAttrs (_: server: {
      environment = {
        CUDA_MPS_PIPE_DIRECTORY = "/run/${runtimeDirectory}/${server}";
        # The server renumbers its allowed devices from 0 for its clients.
        CUDA_VISIBLE_DEVICES = lib.mkForce null;
      };
      requires = [ "nvidia-mps.service" ];
      after = [ "nvidia-mps.service" ];
    }) cfg.units;
  };
}
