-- Lease names and reverse zones are answered from this node's local replicas.
addAction(@DHCP_ZONES@, PoolAction('bind'))

-- OOB devices are statically addressed; their reverse zone is static in bind.
addAction('254.1.10.in-addr.arpa', PoolAction('bind'))
