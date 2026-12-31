{ config, lib, ... }:
let
  ipv6WanEnabled = import ./wan-ipv6.nix;
  accessVxlan = import ./access-vxlan.nix;
  # One VNI per node keeps the tunnels separate ports, so the bridge can forward
  # between nodes: VLAN ID times 100 plus the node's index.
  accessTunnels = lib.concatMap (
    id:
    lib.imap0 (index: node: rec {
      inherit id node;
      vni = lib.toInt id * 100 + index;
      name = "vxlan${toString vni}";
    }) accessVxlan.nodes
  ) accessVxlan.vlans;
  vlans = {
    "10" = {
      addresses = [ "10.1.1.5/32" ];
      mtu = 9000;
    };
    "20" = {
      addresses = [
        "10.1.2.5/32"
        "fd74:f571:d3bd:20::1/64"
      ];
      mtu = 1500;
    };
    "30" = {
      addresses = [ "192.168.2.1/24" ];
      mtu = 1500;
    };
    "31" = {
      addresses = [ "10.1.31.1/24" ];
      mtu = 1500;
    };
    "50" = {
      addresses = [ "10.1.50.1/24" ];
      mtu = 1500;
    };
    "40" = {
      addresses = [
        "10.1.3.1/24"
        "fd74:f571:d3bd:40::1/64"
      ];
      mtu = 1500;
    };
    "60" = {
      addresses = [ "10.1.4.1/24" ];
      mtu = 1500;
    };
    "100" = {
      addresses = [ "10.1.0.1/24" ];
      mtu = 1500;
    };
    "1100" = {
      addresses = [ "fd74:f571:d3bd:1060::1/64" ];
      mtu = 1500;
    };
    "1101" = {
      addresses = [ "fd74:f571:d3bd:1061::1/64" ];
      mtu = 1500;
    };
    "3001" = {
      addresses = [ "10.254.0.0/31" ];
      mtu = 9000;
    };
  };
  # VLANs whose gateway address is a VRRP VIP: the on-link route that keeps the
  # standby reachable, and the node address it prefers as source.
  vrrpRoutes = {
    "10" = {
      Destination = "10.1.1.0/24";
      PreferredSource = "10.1.1.5";
    };
    "20" = {
      Destination = "10.1.2.0/24";
      PreferredSource = "10.1.2.5";
    };
  };
  macs = {
    lan0 = "08:c0:eb:0f:e4:30";
    lan1 = "08:c0:eb:0f:e4:31";
    spare0 = "a0:36:9f:a9:0d:3a";
    wan0 = "a0:36:9f:a9:0d:3b";
  };
in
{
  imports = [ ./rescue-link.nix ];

  networking.useDHCP = false;
  networking.networkmanager.enable = false;
  networking.nameservers = [ "1.1.1.1" ] ++ lib.optional ipv6WanEnabled "2606:4700:4700::1111";
  services.resolved.enable = true;
  boot.kernel.sysctl = {
    # Forwarding is static: the packet filter alone decides what is routed. The
    # per-link IPv4Forwarding=no settings below are defence in depth for the
    # ports that must never route.
    "net.ipv4.conf.all.forwarding" = 1;
    "net.ipv6.conf.all.forwarding" = 1;
    "net.ipv4.conf.all.accept_redirects" = 0;
    "net.ipv4.conf.default.accept_redirects" = 0;
    "net.ipv6.conf.all.accept_redirects" = 0;
    "net.ipv6.conf.default.accept_redirects" = 0;
    "net.ipv4.conf.all.rp_filter" = 0;
    "net.ipv4.conf.default.rp_filter" = 0;
    "net.ipv4.conf.all.send_redirects" = 0;
    "net.ipv4.conf.default.send_redirects" = 0;
    "net.ipv4.ip_forward_use_pmtu" = 1;
    "net.ipv4.tcp_mtu_probing" = 1;
    # sshd listens in the default VRF; this lets it accept connections that
    # arrive through vrf-oob, and replies leave through the VRF.
    "net.ipv4.tcp_l3mdev_accept" = 1;
  };
  systemd.network = {
    enable = true;
    # Unplugged spare interfaces and absent WAN must not stall boot.
    wait-online.enable = false;
    config.networkConfig = {
      ManageForeignRoutes = false;
      ManageForeignRoutingPolicyRules = false;
      ManageForeignNextHops = false;
    };
    links = lib.mapAttrs' (
      name: mac:
      lib.nameValuePair "10-${name}" {
        matchConfig.PermanentMACAddress = mac;
        linkConfig = {
          Name = name;
        }
        # VyOS disables flow control on the bond members and the WAN port.
        //
          lib.optionalAttrs
            (lib.elem name [
              "lan0"
              "lan1"
              "wan0"
            ])
            {
              RxFlowControl = false;
              TxFlowControl = false;
              AutoNegotiationFlowControl = false;
            };
      }
    ) macs;
    netdevs = {
      "20-bond0" = {
        netdevConfig = {
          Name = "bond0";
          Kind = "bond";
          MACAddress = macs.lan0;
          MTUBytes = "9000";
        };
        bondConfig = {
          Mode = "802.3ad";
          TransmitHashPolicy = "layer3+4";
          LACPTransmitRate = "fast";
          MIIMonitorSec = "100ms";
        };
      };
      "20-dum99".netdevConfig = {
        Name = "dum99";
        Kind = "dummy";
      };
      "20-ifb0".netdevConfig = {
        Name = "ifb0";
        Kind = "ifb";
      };
      "20-vrf-oob" = {
        netdevConfig = {
          Name = "vrf-oob";
          Kind = "vrf";
        };
        vrfConfig.Table = 1254;
      };
      "20-wg01" = {
        netdevConfig = {
          Name = "wg01";
          Kind = "wireguard";
          MTUBytes = "1420";
        };
        wireguardConfig = {
          ListenPort = 51820;
          # PrivateKeyFile is supplied by secrets.nix through sops-nix.
        };
        wireguardPeers = [
          {
            PublicKey = "0wrH9QqKMRbcnMc41xzwEvLX9xyKY/mB1no94woOAhQ=";
            AllowedIPs = [ "10.0.11.4/32" ];
            PersistentKeepalive = 15;
          }
          {
            PublicKey = "2KZXlj9e++YZEnD8HNp66lWB0oJ4I9kBxNv69llEu3Q=";
            AllowedIPs = [ "10.0.11.5/32" ];
            PersistentKeepalive = 15;
          }
          {
            PublicKey = "8GJVX0GvW7BE8n+G1+Be/IlvJx5rMQyno5bG8iIK1EY=";
            AllowedIPs = [ "10.0.11.6/32" ];
            PersistentKeepalive = 15;
          }
        ];
      };
    }
    // lib.mapAttrs' (
      id: vlan:
      lib.nameValuePair "30-vlan${id}" {
        netdevConfig = {
          Name = "bond0.${id}";
          Kind = "vlan";
          MTUBytes = toString vlan.mtu;
        };
        vlanConfig.Id = lib.toInt id;
      }
    ) vlans
    // lib.listToAttrs (
      map (
        id:
        lib.nameValuePair "30-br${id}" {
          netdevConfig = {
            Name = "br${id}";
            Kind = "bridge";
            # Fixed, so the link-local address does not depend on which port joins first.
            MACAddress = macs.lan0;
            MTUBytes = toString vlans.${id}.mtu;
          };
          # Matter, Thread and mDNS multicast must reach every port.
          bridgeConfig.MulticastSnooping = false;
        }
      ) accessVxlan.vlans
      ++ map (
        tunnel:
        lib.nameValuePair "30-${tunnel.name}" {
          netdevConfig = {
            Name = tunnel.name;
            Kind = "vxlan";
            # Transit's 9000-byte MTU leaves room for the encapsulation.
            MTUBytes = toString vlans.${tunnel.id}.mtu;
          };
          vxlanConfig = {
            VNI = tunnel.vni;
            Local = accessVxlan.gateway;
            Remote = tunnel.node;
            DestinationPort = accessVxlan.port;
            # Follows the routed transit rather than one underlying link.
            Independent = true;
          };
        }
      ) accessTunnels
    );
    networks = {
      "10-loopback" = {
        matchConfig.Name = "lo";
        address = [ "10.254.254.1/32" ];
      };
      "20-bond-members" = {
        matchConfig.Name = "lan0 lan1";
        networkConfig = {
          Bond = "bond0";
          LinkLocalAddressing = "no";
        };
        linkConfig = {
          MTUBytes = "9000";
          RequiredForOnline = "no";
        };
      };
      "30-bond" = {
        matchConfig.Name = "bond0";
        vlan = map (id: "bond0.${id}") (builtins.attrNames vlans);
        networkConfig = {
          LinkLocalAddressing = "ipv6";
          IPv6AcceptRA = false;
        };
      };
      "30-wan" = {
        matchConfig.Name = "wan0";
        # gateway-wan.service raises the link once the guard is loaded, so wan0
        # cannot carry traffic before a packet filter exists.
        linkConfig.ActivationPolicy = "manual";
        networkConfig = {
          DHCP = if ipv6WanEnabled then "yes" else "ipv4";
          IPv6AcceptRA = ipv6WanEnabled;
          # A networkd restart must not release the lease and renumber the WAN.
          KeepConfiguration = "dynamic-on-stop";
          IgnoreCarrierLoss = "3s";
        };
        linkConfig.RequiredForOnline = "routable";
        dhcpV4Config = {
          UseHostname = false;
          UseDNS = false;
          UseNTP = false;
          ClientIdentifier = "mac";
          RouteMetric = 100;
        };
        dhcpV6Config = {
          UseDNS = false;
          UseNTP = false;
          PrefixDelegationHint = "::/56";
          WithoutRA = "solicit";
          RapidCommit = true;
        };
        ipv6AcceptRAConfig = {
          UseDNS = false;
          UseDomains = false;
        };
      };
      "30-spares" = {
        matchConfig.Name = "spare0";
        networkConfig = {
          DHCP = "no";
          LinkLocalAddressing = "no";
          IPv6AcceptRA = false;
          # This port never routes.
          IPv4Forwarding = false;
        };
        linkConfig.RequiredForOnline = "no";
      };
      # The onboard NIC is the gateway's out-of-band port: a host on the OOB
      # network, cabled only for cutover and maintenance. Its VRF keeps the OOB
      # routes out of the main table; the firewall admits only SSH through it
      # and forwards nothing to or from it.
      "30-rescue0".networkConfig.VRF = "vrf-oob";
      "30-vrf-oob" = {
        matchConfig.Name = "vrf-oob";
        networkConfig = {
          ConfigureWithoutCarrier = true;
          LinkLocalAddressing = "no";
          # This VRF never routes.
          IPv4Forwarding = false;
        };
        linkConfig.RequiredForOnline = "no";
      };
      "30-wg01" = {
        matchConfig.Name = "wg01";
        address = [ "10.0.11.1/24" ];
        networkConfig = {
          ConfigureWithoutCarrier = true;
          IPv6AcceptRA = false;
        };
      };
      "30-dum99" = {
        matchConfig.Name = "dum99";
        networkConfig = {
          DHCPPrefixDelegation = ipv6WanEnabled;
          ConfigureWithoutCarrier = true;
          IPv6AcceptRA = false;
        };
        dhcpPrefixDelegationConfig = {
          UplinkInterface = "wan0";
          SubnetId = "0x63";
          Announce = false;
          Assign = true;
          Token = "::1";
        };
      };
      "30-ifb0" = {
        matchConfig.Name = "ifb0";
        networkConfig = {
          ConfigureWithoutCarrier = true;
          LinkLocalAddressing = "no";
        };
      };
    }
    // lib.listToAttrs (
      map
        (
          port:
          lib.nameValuePair "35-port-${port.name}" {
            matchConfig.Name = port.name;
            networkConfig = {
              Bridge = "br${port.id}";
              ConfigureWithoutCarrier = true;
              LinkLocalAddressing = "no";
              IPv6AcceptRA = false;
            };
            linkConfig.RequiredForOnline = "no";
          }
        )
        (
          map (id: {
            inherit id;
            name = "bond0.${id}";
          }) accessVxlan.vlans
          ++ accessTunnels
        )
    )
    // lib.mapAttrs' (
      id: vlan:
      lib.nameValuePair "40-vlan${id}" (
        {
          matchConfig.Name = accessVxlan.interfaceFor id;
          address = builtins.filter (a: !(lib.hasInfix ":" a)) vlan.addresses;
          # A tentative duplicate-address-detection address would block the link
          # from counting as configured.
          addresses = map (a: {
            Address = a;
            DuplicateAddressDetection = "none";
          }) (builtins.filter (lib.hasInfix ":") vlan.addresses);
          networkConfig = {
            # The VLAN rides a bond that has no carrier until its switch is up.
            # networkd must still configure it so the services bound to it start,
            # and keepalived and Kea retry on their own.
            ConfigureWithoutCarrier = true;
            IPv6AcceptRA = id == "1100";
            IPv6SendRA = builtins.elem id [
              "20"
              "40"
              "1100"
            ];
          }
          // lib.optionalAttrs (builtins.hasAttr id vrrpRoutes) {
            # Keepalived owns the floating /24; networkd owns only the node /32.
            KeepConfiguration = "static";
          }
          //
            lib.optionalAttrs
              (builtins.elem id [
                "31"
                "50"
                "60"
              ])
              {
                # IPv4-only access VLANs: no link-local address and no IPv6 forwarding.
                LinkLocalAddressing = "no";
                IPv6Forwarding = false;
              };
          linkConfig.RequiredForOnline = "no-carrier";
        }
        // lib.optionalAttrs (builtins.hasAttr id vrrpRoutes) {
          # Standby still needs direct ARP and replies without a connected /24.
          routes = [
            (
              vrrpRoutes.${id}
              // {
                Scope = "link";
                Metric = 100;
              }
            )
          ];
        }
        // lib.optionalAttrs (id == "1100") {
          # Learn OMR reachability without accepting OTBR as a default router,
          # address allocator, DNS server or authority over the link MTU.
          ipv6AcceptRAConfig = {
            RouterAllowList = "fe80::892:17ff:febd:446e";
            RouteAllowList = "fd42:dfb5:24e4:1::/64";
            UseRoutePrefix = true;
            UseGateway = false;
            UseAutonomousPrefix = false;
            UseOnLinkPrefix = false;
            UseMTU = false;
            UseDNS = false;
            UseDomains = false;
            DHCPv6Client = false;
            UseRedirect = false;
          };
          ipv6SendRAConfig = {
            RouterLifetimeSec = "0";
            EmitDNS = false;
          };
          ipv6Prefixes = [ { Prefix = "fd74:f571:d3bd:1060::/64"; } ];
          ipv6RoutePrefixes = [
            { Route = "fd74:f571:d3bd:1061::/64"; }
            { Route = "fd74:f571:d3bd:20::/64"; }
          ];
        }
        //
          lib.optionalAttrs
            (builtins.elem id [
              "20"
              "40"
            ])
            {
              ipv6SendRAConfig = {
                # Advertise internal routes without claiming Internet reachability.
                RouterLifetimeSec = if ipv6WanEnabled then "30min" else "0";
                RouterPreference = "high";
                # The DNS VIP needs IPv6 routing through the ICX before use.
                EmitDNS = false;
                DNS = [ "fd74:f571:d3bd:53::53" ];
              };
              ipv6Prefixes = [ { Prefix = "fd74:f571:d3bd:${id}::/64"; } ];
              ipv6RoutePrefixes = [
                { Route = "fd74:f571:d3bd::/48"; }
                # The Thread border router uses a separate ULA prefix.
                { Route = "fd42:dfb5:24e4:1::/64"; }
              ];
            }
      )
    ) vlans;
  };
  # Raises wan0 only behind a loaded guard. It is bound to the wan0 device, so a
  # late or re-plugged NIC is raised as soon as it appears. It requires the guard
  # rather than the full policy, so wan0 stays down if the guard failed. It has no
  # stop action, so stopping it never takes wan0 down, and it never touches
  # forwarding, which is static in sysctl. networkctl fails until networkd has
  # enumerated the link, which the retry covers.
  #
  # The NIC normally appears and is renamed in the initrd, so in stage 2 its device
  # is already active and never triggers this unit. networkd's start covers that
  # boot; the device covers a NIC that appears later. Pulling the unit in from a
  # target instead would make the target wait for a missing NIC.
  systemd.services.gateway-wan = {
    description = "wan0 is administratively up behind a loaded guard";
    bindsTo = [ "sys-subsystem-net-devices-wan0.device" ];
    after = [
      "sys-subsystem-net-devices-wan0.device"
      "systemd-networkd.service"
      "gateway-guard.service"
    ];
    wantedBy = [
      "sys-subsystem-net-devices-wan0.device"
      "systemd-networkd.service"
    ];
    wants = [ "systemd-networkd.service" ];
    requires = [ "gateway-guard.service" ];
    restartIfChanged = false;
    startLimitIntervalSec = 0;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${config.systemd.package}/bin/networkctl up wan0";
      Restart = "on-failure";
      RestartSec = "2s";
    };
  };
  # networkd restarts with backoff and never gives up, so a transient failure
  # cannot leave the gateway without its links.
  systemd.services.systemd-networkd = {
    startLimitIntervalSec = 0;
    serviceConfig = {
      # Restated from the upstream unit so the lifecycle lint, which sees only this
      # drop-in, can check it.
      Restart = "on-failure";
      RestartSec = "1s";
      RestartSteps = 5;
      RestartMaxDelaySec = "30s";
    };
  };
}
