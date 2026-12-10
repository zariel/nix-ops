{ ... }:
{
  networking.hostName = "dns-3";
  networking.useDHCP = false;

  systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Name = "ens*";
      address = [ "10.254.53.4/31" ];
      gateway = [ "10.254.53.5" ];
      dhcpV6Config.UseDNS = false;
      ipv6AcceptRAConfig.UseDNS = false;

      networkConfig = {
        IPv6AcceptRA = true;
      };
    };
  };

  services.qemuGuest.enable = true;
}
