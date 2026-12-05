{
  systemd.network.links."10-rescue0" = {
    matchConfig.PermanentMACAddress = "50:9a:4c:4b:f6:0c";
    linkConfig.Name = "rescue0";
  };
  systemd.network.networks."30-rescue0" = {
    matchConfig.Name = "rescue0";
    address = [ "10.1.254.50/24" ];
    routes = [ { Gateway = "10.1.254.1"; } ];
    networkConfig = {
      DHCP = "no";
      LinkLocalAddressing = "no";
      IPv6AcceptRA = false;
      IPv4Forwarding = false;
    };
    linkConfig.RequiredForOnline = "no";
  };
}
