# Access VLANs that extend to the Kubernetes nodes. Each is a bridge between the
# physical VLAN and one point-to-point VXLAN per node over the routed transit, so
# the gateway's addresses and policy belong to the bridge, not to the VLAN port.
rec {
  vlans = [
    "40"
    "1100"
    "1101"
  ];
  gateway = "10.254.254.1";
  # In node order: a node's position is the last part of its VNIs.
  nodes = [
    "10.254.1.1"
    "10.254.1.3"
    "10.254.1.5"
  ];
  port = 4789;
  # The interface that carries a VLAN's addresses, firewall zone and services.
  interfaceFor = id: if builtins.elem id vlans then "br${id}" else "bond0.${id}";
}
