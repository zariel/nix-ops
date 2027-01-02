# The full gateway system with a Trusted/core client (lan) and an ISP, shared by
# the VM checks that boot the production service set.
{ pkgs, sopsModule }:
let
  keys = import (pkgs.path + "/nixos/tests/ssh-keys.nix") pkgs;
  qemuNicMac =
    (import (pkgs.path + "/nixos/lib/qemu-common.nix") {
      inherit (pkgs) lib stdenv;
    }).qemuNicMac;
  # The keys a .link file's [Match] section accepts; udev ignores the whole file on any other key.
  linkMatchKeys = [
    "MACAddress"
    "PermanentMACAddress"
    "OriginalName"
    "Path"
    "Driver"
    "Type"
    "Property"
    "Host"
    "Virtualization"
    "KernelCommandLine"
    "KernelVersion"
    "Architecture"
    "Firmware"
    "Credential"
    "ConditionFirmware"
  ];
  linkMatchAssertion = config: {
    assertion = pkgs.lib.all (
      link: pkgs.lib.all (key: pkgs.lib.elem key linkMatchKeys) (pkgs.lib.attrNames link.matchConfig)
    ) (pkgs.lib.attrValues config.systemd.network.links);
    message = "Fixture systemd.network.links may match only on keys valid in a .link [Match] section.";
  };
  collector = pkgs.writeText "gateway-log-collector.py" ''
    import socket
    server = socket.socket()
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("10.45.0.2", 6001))
    server.listen()
    while True:
        connection, _ = server.accept()
        with connection:
            while data := connection.recv(65536):
                with open("/run/log-collector/messages", "ab") as output:
                    output.write(data)
  '';
  # Stands in for Vector's gateway netconsole source.
  netconsoleCollector = pkgs.writeText "gateway-netconsole-collector.py" ''
    import socket
    server = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    server.bind(("10.45.0.2", 6667))
    while True:
        data, _ = server.recvfrom(65536)
        with open("/run/log-collector/netconsole", "ab") as output:
            output.write(data)
  '';
  # Stands in for api.cloudflare.com so the test observes ddclient's requests.
  cloudflareTls = pkgs.runCommand "fake-cloudflare-tls" { nativeBuildInputs = [ pkgs.openssl ]; } ''
    mkdir $out
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 36500 \
      -subj /CN=198.18.0.1 -addext subjectAltName=IP:198.18.0.1 \
      -keyout $out/key.pem -out $out/cert.pem
  '';
  cloudflare = pkgs.writeText "fake-cloudflare.py" ''
    import http.server, json, ssl
    RECORDS = {
        "/client/v4/zones/?name=cbannister.casa": [{"name": "cbannister.casa", "id": "zone1"}],
        "/client/v4/zones/zone1/dns_records?type=A&name=ipv4.cbannister.casa":
            [{"name": "ipv4.cbannister.casa", "id": "record1", "content": "192.0.2.1"}],
    }
    class Handler(http.server.BaseHTTPRequestHandler):
        def reply(self, result):
            body = json.dumps({"success": result is not None, "result": result}).encode()
            self.send_response(200 if result is not None else 404)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        def record(self, body):
            with open("/run/fake-cloudflare/requests", "a") as log:
                log.write(json.dumps({"method": self.command, "path": self.path,
                    "authorization": self.headers.get("Authorization"), "body": body}) + "\n")
        def do_GET(self):
            self.record(None)
            self.reply(RECORDS.get(self.path))
        def do_PATCH(self):
            body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            self.record(body)
            ok = self.path == "/client/v4/zones/zone1/dns_records/record1"
            self.reply({"content": body["content"]} if ok else None)
    server = http.server.HTTPServer(("198.18.0.1", 443), Handler)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain("${cloudflareTls}/cert.pem", "${cloudflareTls}/key.pem")
    server.socket = context.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
  '';
  build = pkgs.writeText "gateway-build.nix" ''
    derivation {
      name = "gateway-sandbox-check";
      system = "x86_64-linux";
      builder = (builtins.storePath "${pkgs.busybox}") + "/bin/sh";
      args = [ "-c" "echo sandbox-build > $out" ];
    }
  '';
in
{
  nodes = {
    gateway = { config, lib, ... }: {
      imports = [
        sopsModule
        ../../roles/base
        ../systems/gateway
        ./dhcp-dns-secret.nix
      ];
      disabledModules = [ ../systems/gateway/hardware.nix ];
      # hardware.nix, which enables boot counting, is disabled in the tests, so
      # this starts boot-complete.target as the real boot does.
      systemd.targets.boot-complete.wantedBy = [ "multi-user.target" ];
      # The test framework pins eth1 and eth2 in the initrd, which postpones the
      # .link renames to stage 2. Production renames its NICs in the initrd, so
      # their devices never appear as new to stage 2's systemd.
      boot.initrd.services.udev.rules = lib.mkForce "";
      virtualisation.memorySize = 3072;
      # virtio-net reports no link speed or duplex, and bonding in 802.3ad mode cannot aggregate a
      # port whose speed and duplex are unknown, so LACP would never come up. Real NICs report both.
      virtualisation.qemu.options = [
        "-global virtio-net-pci.speed=10000"
        "-global virtio-net-pci.duplex=full"
      ];
      virtualisation.vlans = [
        1
        2
      ];
      # Matched by the MAC the test driver gives each NIC (VLAN, then node number), as production matches its hardware.
      systemd.network.links = {
        "10-lan0".matchConfig = lib.mkForce {
          PermanentMACAddress = qemuNicMac 1 config.virtualisation.test.nodeNumber;
        };
        "10-wan0".matchConfig = lib.mkForce {
          PermanentMACAddress = qemuNicMac 2 config.virtualisation.test.nodeNumber;
        };
        "10-rescue0".matchConfig = lib.mkForce {
          PermanentMACAddress = qemuNicMac 3 config.virtualisation.test.nodeNumber;
        };
      };
      # The production hardware links are the 10-* ones; nixpkgs' wake-on-LAN links for the test interfaces are not checked.
      assertions = [
        {
          assertion = lib.all (link: !(link.matchConfig ? OriginalName)) (
            lib.attrValues (lib.filterAttrs (name: _: lib.hasPrefix "10-" name) config.systemd.network.links)
          );
          message = "Gateway test links must match by MAC, as production does, not by kernel name.";
        }
        (linkMatchAssertion config)
      ];
      # The all-zero TSIG fixture would disable WireGuard's private key.
      sops.secrets.gateway-wireguard.sopsFile = lib.mkForce ./fixtures/gateway-wireguard.yaml;
      sops.secrets.gateway-cloudflare = {
        sopsFile = lib.mkForce ./fixtures/dhcp-dns-secret.yaml;
        key = lib.mkForce "tsig_secret";
      };
      sops.secrets.vpn-ddns.sopsFile = lib.mkForce ./fixtures/vpn-ddns.yaml;
      services.ddclient.server = "198.18.0.1/client/v4";
      security.pki.certificateFiles = [ "${cloudflareTls}/cert.pem" ];
      # The test runs the update once the WAN lease is in place.
      systemd.services.ddclient.wantedBy = lib.mkForce [ ];
      systemd.timers.ddclient.wantedBy = lib.mkForce [ ];
      systemd.services.spamhaus-drop-update.wantedBy = lib.mkForce [ ];
      systemd.timers.spamhaus-drop-update.wantedBy = lib.mkForce [ ];
      users.users.chris.openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
      environment.systemPackages = [
        pkgs.curl
        pkgs.python3
        pkgs.util-linux
      ];
      systemd.tmpfiles.rules = [
        "f /var/lib/gateway/matchbox/assets/probe 0644 root root - hardened-boot-assets"
        "f /var/lib/tftpboot/probe 0644 root root - hardened-tftp"
      ];
      environment.etc."gateway-build.nix".source = build;
    };
    lan = { config, lib, ... }: {
      virtualisation.vlans = [
        1
        4
      ];
      # The LACP partner needs the same speed and duplex as the gateway's port to aggregate it.
      virtualisation.qemu.options = [
        "-global virtio-net-pci.speed=10000"
        "-global virtio-net-pci.duplex=full"
      ];
      networking.useDHCP = false;
      networking.firewall.enable = false;
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [ ];
      assertions = [ (linkMatchAssertion config) ];
      systemd.network = {
        enable = true;
        wait-online.enable = false;
        netdevs = {
          # The gateway's bond is 802.3ad, so its LACP partner must speak LACP too.
          # Bonding this way also exercises the carrier behaviour of a real bond.
          "20-bond0" = {
            netdevConfig = {
              Name = "bond0";
              Kind = "bond";
            };
            bondConfig = {
              Mode = "802.3ad";
              TransmitHashPolicy = "layer3+4";
              LACPTransmitRate = "fast";
              MIIMonitorSec = "100ms";
            };
          };
          "20-core" = {
            netdevConfig = {
              Name = "core";
              Kind = "vlan";
            };
            vlanConfig.Id = 3001;
          };
          "20-fabric".netdevConfig = {
            Name = "fabric";
            Kind = "bridge";
          };
        };
        networks = {
          "10-eth1" = {
            matchConfig.Name = "eth1";
            networkConfig.Bond = "bond0";
          };
          "10-bond0" = {
            matchConfig.Name = "bond0";
            networkConfig.Bridge = "fabric";
          };
          "10-backup-port" = {
            matchConfig.MACAddress = qemuNicMac 4 config.virtualisation.test.nodeNumber;
            networkConfig.Bridge = "fabric";
          };
          "10-fabric" = {
            matchConfig.Name = "fabric";
            vlan = [ "core" ];
          };
          "20-core" = {
            matchConfig.Name = "core";
            address = [ "10.254.0.1/31" ];
          };
          "10-loopback" = {
            matchConfig.Name = "lo";
            address = [ "10.45.0.2/32" ];
          };
        };
      };
      # frr is ordered before network.target but not after systemd-networkd, so bgpd
      # can start before bond0 and core exist; the first connect to the gateway may fail.
      services.frr = {
        bgpd.enable = true;
        config = ''
          frr defaults traditional
          router bgp 65001
           bgp router-id 10.254.0.1
           no bgp ebgp-requires-policy
           neighbor 10.254.0.0 remote-as 65000
           address-family ipv4 unicast
            network 10.45.0.2/32
           exit-address-family
          exit
        '';
      };
      systemd.services.log-collector = {
        wantedBy = [ "multi-user.target" ];
        after = [ "systemd-networkd-wait-online@lo.service" ];
        requires = [ "systemd-networkd-wait-online@lo.service" ];
        serviceConfig = {
          ExecStart = "${pkgs.python3}/bin/python3 ${collector}";
          RuntimeDirectory = "log-collector";
        };
      };
      systemd.services.netconsole-collector = {
        wantedBy = [ "multi-user.target" ];
        after = [
          "systemd-networkd-wait-online@lo.service"
          "log-collector.service"
        ];
        requires = [
          "systemd-networkd-wait-online@lo.service"
          "log-collector.service"
        ];
        serviceConfig.ExecStart = "${pkgs.python3}/bin/python3 ${netconsoleCollector}";
      };
      environment.systemPackages = [
        pkgs.curl
        pkgs.python3
        pkgs.busybox
        pkgs.openssh
      ];
      environment.etc."gateway-dhcp.py".source = ./gateway-dhcp.py;
      environment.etc."test-ssh-key" = {
        source = keys.snakeOilEd25519PrivateKey;
        mode = "0600";
      };
    };
    isp = { lib, ... }: {
      virtualisation.vlans = [ 2 ];
      networking.useDHCP = false;
      networking.firewall.enable = false;
      networking.interfaces.eth1.ipv4.addresses = lib.mkForce [
        {
          address = "198.18.0.1";
          prefixLength = 24;
        }
      ];
      services.dnsmasq = {
        enable = true;
        settings = {
          interface = "eth1";
          bind-interfaces = true;
          dhcp-range = "198.18.0.100,198.18.0.200,255.255.255.0,1h";
          dhcp-option = [ "option:router,198.18.0.1" ];
        };
      };
      systemd.services.fake-cloudflare = {
        wantedBy = [ "multi-user.target" ];
        after = [ "network-online.target" ];
        wants = [ "network-online.target" ];
        serviceConfig = {
          ExecStart = "${pkgs.python3.interpreter} ${cloudflare}";
          RuntimeDirectory = "fake-cloudflare";
          Restart = "on-failure";
        };
      };
    };
  };

  # The shared helpers come first, so each test script sees them as module-level names.
  testScript = file: builtins.readFile ./gateway-helpers.py + "\n" + builtins.readFile file;

  # The standby's trunk joins the fabric independently of the LACP link
  # to the primary, so clients can still reach the standby when it is down.
  backup =
    { ... }:
    {
      virtualisation.vlans = [ 4 ];
      networking.useDHCP = false;
      networking.firewall.enable = false;
      systemd.network = {
        enable = true;
        wait-online.enable = false;
        netdevs = {
          "20-trusted" = {
            netdevConfig = {
              Name = "trusted";
              Kind = "vlan";
            };
            vlanConfig.Id = 20;
          };
          "20-servers" = {
            netdevConfig = {
              Name = "servers";
              Kind = "vlan";
            };
            vlanConfig.Id = 10;
          };
          # Tracked by both instances; a dummy link stays up while the test runs.
          "20-transit" = {
            netdevConfig = {
              Name = "transit";
              Kind = "dummy";
            };
          };
        };
        networks = {
          "10-eth1" = {
            matchConfig.Name = "eth1";
            vlan = [
              "trusted"
              "servers"
            ];
          };
          "10-trusted" = {
            matchConfig.Name = "trusted";
            address = [ "10.1.2.6/32" ];
            networkConfig = {
              DHCP = "no";
              IPv6AcceptRA = false;
              LinkLocalAddressing = "no";
              # Keep networkd from removing keepalived's gateway address on reload.
              KeepConfiguration = "static";
            };
            # Standby needs on-link ARP/replies, without originating the subnet.
            routes = [
              {
                Destination = "10.1.2.0/24";
                Scope = "link";
                PreferredSource = "10.1.2.6";
                Metric = 100;
              }
            ];
          };
          "10-servers" = {
            matchConfig.Name = "servers";
            address = [ "10.1.1.6/32" ];
            networkConfig = {
              DHCP = "no";
              IPv6AcceptRA = false;
              LinkLocalAddressing = "no";
              # Keep networkd from removing keepalived's gateway address on reload.
              KeepConfiguration = "static";
            };
            # As for trusted: on-link replies while standing by, never originated.
            routes = [
              {
                Destination = "10.1.1.0/24";
                Scope = "link";
                PreferredSource = "10.1.1.6";
                Metric = 100;
              }
            ];
          };
          "10-transit" = {
            matchConfig.Name = "transit";
            address = [ "10.254.0.8/31" ];
            networkConfig = {
              DHCP = "no";
              IPv6AcceptRA = false;
              LinkLocalAddressing = "no";
            };
          };
        };
      };

      services.keepalived = {
        enable = true;
        vrrpInstances.TRUSTED = {
          interface = "trusted";
          state = "BACKUP";
          virtualRouterId = 20;
          priority = 100;
          noPreempt = true;
          unicastSrcIp = "10.1.2.6";
          unicastPeers = [ "10.1.2.5" ];
          virtualIps = [
            {
              addr = "10.1.2.1/24";
              dev = "trusted";
            }
          ];
          trackInterfaces = [ "transit" ];
          extraConfig = ''
            version 2
            advert_int 1
            check_unicast_src
            unicast_fault_no_peer
          '';
        };
        vrrpInstances.SERVERS = {
          interface = "servers";
          state = "BACKUP";
          virtualRouterId = 10;
          priority = 100;
          noPreempt = true;
          unicastSrcIp = "10.1.1.6";
          unicastPeers = [ "10.1.1.5" ];
          virtualIps = [
            {
              addr = "10.1.1.1/24";
              dev = "servers";
            }
          ];
          trackInterfaces = [ "transit" ];
          extraConfig = ''
            version 2
            advert_int 1
            check_unicast_src
            unicast_fault_no_peer
          '';
        };
        extraGlobalDefs = ''
          vrrp_startup_delay 10
        '';
        extraConfig = ''
          vrrp_sync_group GATEWAY {
            group {
              TRUSTED
              SERVERS
            }
          }
        '';
      };
      systemd.services.keepalived.reloadIfChanged = true;
    };
}
