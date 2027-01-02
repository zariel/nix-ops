{ config, pkgs, ... }:
let
  feedHost = "www.spamhaus.org";
  updateDependencies = [
    "spamhaus-drop.service"
    "gateway-dns-ready@${feedHost}.service"
  ];
  command = "${pkgs.python3}/bin/python3 ${./spamhaus-drop.py} ${./spamhaus-drop.nft}";
  stateDirectory = "spamhaus-drop";
  sandbox = (import ./sandbox.nix) // {
    CapabilityBoundingSet = [ "CAP_NET_ADMIN" ];
    RestrictAddressFamilies = [
      "AF_UNIX"
      "AF_INET"
      "AF_INET6"
      "AF_NETLINK"
    ];
    MemoryMax = "256M";
    TasksMax = 64;
  };
in
{
  imports = [ ./wan-ready.nix ];

  assertions = [
    {
      assertion = config.networking.nftables.enable && !config.networking.nftables.flushRuleset;
      message = "Spamhaus DROP requires nftables to preserve independently managed tables.";
    }
  ];

  systemd.services.spamhaus-drop = {
    description = "Restore Spamhaus DROP firewall";
    wantedBy = [ "multi-user.target" ];
    wants = [ "network-pre.target" ];
    after = [
      "local-fs.target"
      "sysinit.target"
    ];
    before = [
      "network-pre.target"
      "shutdown.target"
    ];
    conflicts = [ "shutdown.target" ];
    unitConfig.DefaultDependencies = false;
    reloadIfChanged = true;
    path = [ pkgs.nftables ];
    serviceConfig = sandbox // {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${command} restore";
      ExecReload = "${command} restore";
      ExecStop = "${pkgs.nftables}/bin/nft delete table inet spamhaus_drop";
      StateDirectory = stateDirectory;
      StateDirectoryMode = "0700";
    };
  };

  systemd.services.spamhaus-drop-update = {
    description = "Update Spamhaus DROP lists";
    requires = updateDependencies;
    after = updateDependencies;
    environment.SPAMHAUS_URL_BASE = "https://${feedHost}/drop";
    path = [ pkgs.nftables ];
    serviceConfig = sandbox // {
      Type = "oneshot";
      ExecStart = "${command} update";
      StateDirectory = stateDirectory;
      StateDirectoryMode = "0700";
      TimeoutStartSec = "2min";
    };
  };

  systemd.timers.spamhaus-drop-update = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "1s";
      OnCalendar = "daily";
      Persistent = true;
      # Spread the calendar refresh without delaying first boot on an empty cache.
      RandomizedOffsetSec = "15min";
      AccuracySec = "1s";
    };
  };
}
