# Timer-driven consumers request these checks on each run. Keeping them out
# of multi-user.target lets the router boot even during an ISP outage.
{ pkgs, ... }:
let
  # A lease can disappear after the link was configured, including while
  # a DNS query was pending. Check the route immediately before returning.
  hasRoute = "${pkgs.iproute2}/bin/ip -4 route show default dev wan0 | grep -q '^default '";
  probe = {
    startLimitIntervalSec = 0;
    serviceConfig = {
      Type = "oneshot";
      TimeoutStartSec = "infinity";
    };
  };
in
{
  systemd.services.gateway-wan-ready = probe // {
    description = "Wait for an IPv4 default route on the gateway WAN";
    wants = [ "link-configured@wan0.service" ];
    after = [ "link-configured@wan0.service" ];
    script = ''
      until ${hasRoute}; do
        sleep 2
      done
    '';
  };

  systemd.services."gateway-dns-ready@" = probe // {
    description = "Wait for the gateway to resolve %I over IPv4";
    requires = [ "gateway-wan-ready.service" ];
    after = [
      "gateway-wan-ready.service"
      "nss-lookup.target"
    ];
    # Test the consumer's destination through the same resolver as the application.
    scriptArgs = "%I";
    script = ''
      until ${pkgs.getent}/bin/getent ahostsv4 "$1" > /dev/null && ${hasRoute}; do
        sleep 5
      done
    '';
  };
}
