{ config, ... }:
{
  boot.loader = {
    efi.canTouchEfiVariables = true;
    systemd-boot = {
      editor = false;
      configurationLimit = 10;
      bootCounting = {
        enable = true;
        # A single power loss during the first boot must not discard a good generation.
        tries = 2;
      };
    };
  };

  # Only trial boots pull in boot-complete.target through systemd-bless-boot,
  # so a hung or unreachable new generation reboots and uses up its tries,
  # instead of waiting for a power cycle after an unattended upgrade.
  systemd.targets.boot-complete.unitConfig = {
    JobTimeoutSec = "5min";
    JobTimeoutAction = "reboot-force";
  };

  systemd.services.boot-check-sshd = {
    description = "Check SSH before accepting a new generation";
    requiredBy = [ "boot-complete.target" ];
    before = [ "boot-complete.target" ];
    after = [ "sshd.service" ];
    restartIfChanged = false;
    unitConfig.FailureAction = "reboot";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${config.systemd.package}/bin/systemctl is-active sshd.service";
    };
  };
}
