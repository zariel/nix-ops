{
  config,
  lib,
  pkgs,
  ...
}:
let
  addresses = (import ../../../roles/gateway-services/settings.nix).addresses;
  # These daemons bind service addresses and retry a failed bind with backoff.
  loopbackService = {
    wants = [ "gateway-addresses-ready.target" ];
    after = [ "gateway-addresses-ready.target" ];
    startLimitIntervalSec = 0;
    serviceConfig = {
      RestartSec = "1s";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
  };
  # mDNS reflection is granted per service between VLAN pairs. Each grant
  # exposes services advertised on its device VLANs to clients on its client
  # VLANs; queries cross towards the devices and answers come back, and
  # nothing is reflected the other way.
  threadMatter = [
    "bond0.20"
    "br40"
    "br1100"
    "br1101"
  ];
  discovery = [
    {
      # Apple Home hubs, iPhones and Macs on Trusted control HomeKit
      # accessories and AirPlay receivers on AV. They need AirPlay
      # return connections to Trusted, so service discovery stays one way.
      clients = [ "bond0.20" ];
      devices = [ "br40" ];
      services = [
        "_hap._tcp"
        "_hap._udp"
        "_airplay._tcp"
        "_raop._tcp"
        "_ipp._tcp"
        "_printer._tcp"
        "_companion-link._tcp"
      ];
    }
    {
      # Thread border routers, Matter controllers and Matter devices find each
      # other across Trusted, AV and the OTBR and controller VLANs.
      clients = threadMatter;
      devices = threadMatter;
      services = [
        "_meshcop._udp"
        "_matter._tcp"
        "_matterc._udp"
        "_matterd._udp"
      ];
    }
    {
      # The BluOS app on Trusted finds the Bluesound players on ROON. Their
      # Spotify, TIDAL and Qobuz Connect and AirPlay advertisements stay on ROON.
      clients = [ "bond0.20" ];
      devices = [ "bond0.60" ];
      services = [ "_musc._tcp" ];
    }
  ];
  ipv6Only = [
    "br1100"
    "br1101"
  ];
  # netflector takes one mDNS entry per direction, so grants sharing a client
  # and device VLAN merge their services.
  mdnsReflectors = lib.foldl' (
    entries:
    {
      clients,
      devices,
      services,
    }:
    lib.foldl' (
      entries: client:
      lib.foldl' (
        entries: device:
        let
          name = "${client}-to-${device}";
        in
        if client == device then
          entries
        else
          entries
          // {
            ${name} = {
              source_if = client;
              target_if = device;
              mdns = true;
              mdns_services = lib.unique ((entries.${name}.mdns_services or [ ]) ++ services);
              address_family =
                if builtins.elem client ipv6Only || builtins.elem device ipv6Only then "ipv6" else "default";
            };
          }
      ) entries devices
    ) entries clients
  ) { } discovery;
  # Keep SOOD discovery between each client VLAN and ROCK. Replies use
  # the original client address and are filtered by the routed policy.
  roonDiscovery = source_if: {
    inherit source_if;
    target_if = "bond0.60";
    bidirectional = true;
    address_family = "ipv4";
    udp_ports = [ 9003 ];
    udp_broadcast = true;
    udp_groups = [ "239.255.90.90" ];
  };
  reflectors = mdnsReflectors // {
    roon-discovery = roonDiscovery "bond0.20";
    av-roon-discovery = roonDiscovery "br40";
  };
  # Without WAN IPv6, chrony must not settle on the AAAA addresses it cannot reach.
  ipv4Only = lib.optionalString (!(import ./wan-ipv6.nix)) " ipv4";
  netflector = pkgs.callPackage ../../../packages/netflector/package.nix { };
  # netflector exits if an interface is absent at startup, so the reflector is
  # bound to these devices: it stops when one of them goes and starts again when
  # the last of them appears. It follows later address changes itself.
  reflectorLinks = map (interface: "sys-subsystem-net-devices-${interface}.device") (
    lib.unique (
      lib.concatMap (reflector: [
        reflector.source_if
        reflector.target_if
      ]) (builtins.attrValues reflectors)
    )
  );
  # Parsing needs no interfaces, so conflicting entries fail the build.
  reflectorConfig =
    pkgs.runCommand "netflector.toml"
      {
        config = (pkgs.formats.toml { }).generate "netflector.toml" { inherit reflectors; };
      }
      ''
        ${lib.getExe netflector} --check-config "$config"
        cp "$config" "$out"
      '';
in
{
  imports = [
    ./service-addresses.nix
    ./wan-ready.nix
  ];
  services.frr = {
    bgpd.enable = true;
    pimd.enable = true;
    pim6d.enable = true;
    config = builtins.readFile ./frr.conf;
  };
  services.prometheus.exporters.node = {
    listenAddress = addresses.metrics;
    # Reports failed units, such as nftables or spamhaus-drop.
    enabledCollectors = [ "systemd" ];
  };
  systemd.services.chronyd = loopbackService;
  systemd.services.prometheus-node-exporter = loopbackService;
  # FRR follows links and addresses itself and restarts with backoff without
  # giving up, so it takes no readiness dependencies beyond nftables.
  systemd.services.frr = {
    after = [ "nftables.service" ];
    startLimitIntervalSec = lib.mkForce 0;
    serviceConfig = {
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
  };
  services.openssh.settings = {
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
    # Deploys log in as chris and use sudo.
    PermitRootLogin = "no";
  };
  # Administration must come back by itself after any failure.
  systemd.services.sshd = lib.mkIf config.services.openssh.enable {
    startLimitIntervalSec = 0;
    serviceConfig.RestartSec = "1s";
  };
  # Break-glass login on the PiKVM and serial consoles, and for emergency mode,
  # must not depend on the network or on sops. The password is the 1Password
  # item "gateway root console".
  users.users.root.hashedPassword = "$y$j9T$9wOEd71.O5C7fN/7kEx3C0$ZlAJ.Z1vpQAk71.3ARUGCDkwbwHillePGC0xVECO8yB";
  # The same password unlocks the initrd's emergency shell, so a boot that fails
  # before the root filesystem mounts can still be repaired at the console.
  boot.initrd.systemd.emergencyAccess = config.users.users.root.hashedPassword;
  # Accounts are exactly what the configuration declares, so a changed password
  # or key applies on deploy instead of only to new accounts.
  users.mutableUsers = false;
  services.chrony = {
    enable = true;
    # The module can only mark every source as NTS or none, so extraConfig lists them.
    servers = [ ];
    # With NTS sources configured, chrony selects the unauthenticated pool only while
    # an NTS source is usable, so keep several independent NTS operators.
    extraConfig = ''
      ${lib.concatMapStringsSep "\n" (server: "server ${server} iburst nts${ipv4Only}") [
        "ptbtime1.ptb.de"
        "ptbtime2.ptb.de"
        "ptbtime3.ptb.de"
        "sth1.nts.netnod.se"
        "sth2.nts.netnod.se"
        "time.cloudflare.com"
      ]}
      pool uk.pool.ntp.org iburst${ipv4Only}
      ntsdumpdir ${config.services.chrony.directory}
      bindaddress ${addresses.ntp}
      allow 127.0.0.0/8
      allow 10.0.0.0/8
      allow 172.16.0.0/12
      allow 192.168.0.0/16
    '';
  };
  services.journald.settings.Journal.ForwardToSyslog = false;
  services.rsyslogd = {
    enable = true;
    extraParams = [
      "-i"
      "/run/rsyslog/rsyslogd.pid"
    ];
    defaultConfig = ""; # journald remains the local log store
    extraConfig = ''
      $WorkDirectory /var/lib/rsyslog
      module(load="imjournal" StateFile="/var/lib/rsyslog/imjournal.state")
      # Firewall drop logs, logins, sudo and daemon state changes leave the box,
      # so a local root cannot erase the record of how it got there.
      kern.warning;auth,authpriv.*;daemon.notice action(type="omfwd" target="10.45.0.2" port="6001"
        protocol="tcp" TCP_Framing="octet-counted" template="RSYSLOG_SyslogProtocol23Format"
        action.resumeRetryCount="-1" queue.type="LinkedList" queue.size="10000")
    '';
  };
  # netconsole sends kernel messages at console level (errors and worse, which
  # includes panics and oopses) straight from the driver, so they leave the box
  # even when userspace, rsyslog or nftables cannot; netpoll bypasses netfilter.
  # Vector receives them on its own port. The target needs the core's MAC,
  # which this unit resolves, and re-arms netconsole whenever it changes.
  boot.kernelModules = [ "netconsole" ];
  systemd.services.gateway-netconsole = {
    description = "Send kernel messages to Vector by netconsole";
    wantedBy = [ "sys-subsystem-net-devices-bond0.3001.device" ];
    bindsTo = [ "sys-subsystem-net-devices-bond0.3001.device" ];
    wants = [ "sys-kernel-config.mount" ];
    after = [
      "sys-subsystem-net-devices-bond0.3001.device"
      "sys-kernel-config.mount"
    ];
    path = [
      pkgs.iproute2
      pkgs.iputils
      pkgs.jq
    ];
    script = ''
      target=/sys/kernel/config/netconsole/vector
      armed=
      while :; do
        mac=$(ip -j neigh show 10.254.0.1 dev bond0.3001 | jq -r 'map(select(.lladdr)) | .[0].lladdr // empty')
        if [ -z "$mac" ]; then
          ping -c 1 -W 1 -I bond0.3001 10.254.0.1 >/dev/null 2>&1 || true
          sleep 5
          continue
        fi
        if [ "$mac" != "$armed" ]; then
          if [ -d "$target" ]; then echo 0 > "$target/enabled"; else mkdir "$target"; fi
          echo bond0.3001 > "$target/dev_name"
          echo 10.254.0.0 > "$target/local_ip"
          echo 10.45.0.2 > "$target/remote_ip"
          echo 6667 > "$target/remote_port"
          echo "$mac" > "$target/remote_mac"
          echo 1 > "$target/enabled"
          armed=$mac
          echo "netconsole armed towards 10.45.0.2:6667 via $mac"
        fi
        sleep 60
      done
    '';
    postStop = ''
      target=/sys/kernel/config/netconsole/vector
      if [ -d "$target" ]; then
        echo 0 > "$target/enabled" || true
        rmdir "$target"
      fi
    '';
    unitConfig.StartLimitIntervalSec = 0;
    serviceConfig = {
      # The netconsole module can register its configfs directory after
      # the mount job finishes. Retry until it can accept a target.
      ExecStartPre = "${pkgs.coreutils}/bin/test -d /sys/kernel/config/netconsole";
      Restart = "always";
      RestartSec = "5s";
    };
  };
  # netflector captures and re-emits mDNS and Roon discovery through packet
  # sockets, which bypass nftables; it binds no IP port. Routed unicast replies
  # are filtered normally.
  systemd.services.discovery-reflector = {
    description = "mDNS and Roon discovery reflection between VLANs";
    bindsTo = reflectorLinks;
    after = reflectorLinks;
    wantedBy = reflectorLinks;
    startLimitIntervalSec = 0;
    serviceConfig = (import ./sandbox.nix) // {
      ExecStart = "${lib.getExe netflector} ${reflectorConfig}";
      DynamicUser = true;
      AmbientCapabilities = [ "CAP_NET_RAW" ];
      CapabilityBoundingSet = [ "CAP_NET_RAW" ];
      RestrictAddressFamilies = [
        "AF_UNIX"
        "AF_INET"
        "AF_INET6"
        "AF_NETLINK"
        "AF_PACKET"
      ];
      SocketBindDeny = "any";
      IPAddressDeny = "any";
      MemoryHigh = "64M";
      MemoryMax = "128M";
      TasksMax = 64;
      Restart = "always";
      RestartSec = "1s";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
  };
  # Resolved must not answer or join mDNS on the reflected VLANs.
  services.resolved.settings.Resolve = {
    MulticastDNS = false;
    LLMNR = false;
  };
  # Start from the timer so a missing WAN lease cannot delay local boot.
  # The internal VPN update must still run if Cloudflare DNS is unavailable.
  systemd.services.ddclient = {
    wantedBy = lib.mkForce [ ];
    requires = [ "gateway-wan-ready.service" ];
    after = [ "gateway-wan-ready.service" ];
  };
  systemd.timers.ddclient.timerConfig.OnBootSec = lib.mkForce "1s";

  # WireGuard clients find the WAN address through this DNS-only record.
  services.ddclient = {
    enable = true;
    protocol = "cloudflare";
    zone = "cbannister.casa";
    domains = [ "ipv4.cbannister.casa" ];
    # Host-scoped options keep the internal update independent of Cloudflare.
    extraConfig = ''
      protocol=nsupdate, server=10.254.53.0, zone=vpn.cbannister.casa, ttl=300, \
      login=${pkgs.dnsutils}/bin/nsupdate, password=/run/credentials/ddclient.service/vpn-ddns.key vpn.cbannister.casa
    '';
    username = "token";
    # Read by the privileged pre-start step, which fills in the runtime config.
    passwordFile = "$CREDENTIALS_DIRECTORY/cloudflare-api-token";
    usev4 = "ifv4, ifv4=wan0";
    usev6 = "";
    interval = "5min";
  };

  environment.systemPackages = with pkgs; [
    tcpdump
    conntrack-tools
    wireguard-tools
  ];
}
