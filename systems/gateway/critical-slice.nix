# The daemons the gateway needs to route, hold its VIPs, serve DHCP and stay
# administrable run in their own slice, outside system.slice. Under memory
# pressure systemd-oomd and the kernel OOM killer take from everything else
# first, and a busy application cannot starve their CPU or I/O.
{ lib, ... }:
let
  units = [
    "systemd-networkd"
    "keepalived"
    "frr"
    "kea-dhcp4-server"
    "sshd"
  ];
in
{
  systemd.slices.critical.sliceConfig = {
    MemoryLow = "1G";
    CPUWeight = 1000;
    IOWeight = 1000;
    ManagedOOMPreference = "omit";
  };
  systemd.services = lib.genAttrs units (_: {
    serviceConfig = {
      Slice = "critical.slice";
      # Not -1000: a runaway critical daemon may still be killed as a last resort.
      OOMScoreAdjust = -900;
      ManagedOOMPreference = "omit";
    };
  });
  # oomd kills under sustained pressure in system.slice and user sessions; the
  # critical slice is a sibling of both, so it is never a candidate.
  systemd.oomd = {
    enableSystemSlice = true;
    enableUserSlices = true;
  };
}
