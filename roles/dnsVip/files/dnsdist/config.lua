-- IPv4 UDP/TCP listeners are configured by the NixOS service.

-- Health check listener on localhost - used by healthcheck service to verify dnsdist
-- functionality without depending on VIP state (port 5380 to avoid mDNS conflict on 5353)
addLocal("127.0.0.1:5380", {})
addLocal("[fd74:f571:d3bd:53::53]", {reusePort=true})

-- disable security status polling via DNS
setSecurityPollSuffix("")
setVerboseHealthChecks(true)

-- Restrict to home networks only
addACL('fd74:f571:d3bd::/48')
addACL('10.0.0.0/8')
addACL('192.168.0.0/16')
addACL('127.0.0.0/8')
addACL('172.20.0.0/16')

-- Expose Prometheus metrics to the node-local scraper.
webserver("127.0.0.1:5383")
setWebserverConfig({
    statsRequireAuthentication = false,
    acl = "127.0.0.1/32"
})
setAPIWritable(false)

-- Local Bind
newServer({
    address = "127.0.53.10:53",
    pool = "bind",
    reconnectOnUp = true,
    healthCheckMode = "lazy",
    checkInterval = 1,
    lazyHealthCheckFailedInterval = 30,
    rise = 2,
    maxCheckFailures = 3,
    checkType = 'SOA',
    checkName = 'cbannister.casa.',
    mustResolve = true,
    lazyHealthCheckThreshold = 30,
    lazyHealthCheckSampleSize = 100,
    lazyHealthCheckMinSampleCount = 10
})

-- K8s Bind
newServer({
    address = "10.45.0.55",
    pool = "k8s",
    reconnectOnUp = true,
    healthCheckMode = "lazy",
    checkInterval = 1,
    lazyHealthCheckFailedInterval = 30,
    rise = 2,
    maxCheckFailures = 3,
    checkType = 'SOA',
    checkName = @KUBERNETES_HEALTH_CHECK_DOMAIN@,
    mustResolve = true,
    lazyHealthCheckThreshold = 30,
    lazyHealthCheckSampleSize = 100,
    lazyHealthCheckMinSampleCount = 10
})

-- Local Blocky
newServer({
    address = "127.0.53.20:53",
    pool = "blocky",
    udpTimeout = 7,
    tcpRecvTimeout = 7,
    reconnectOnUp = true,
    healthCheckMode = "lazy",
    checkInterval = 5,
    maxCheckFailures = 3,
    lazyHealthCheckFailedInterval = 5,
    rise = 2,
    checkType = 'A',
    -- This name is in Blocky's local denylist, so the check validates the
    -- filtering path without depending on Internet or upstream DNS health.
    checkName = 'blocky-healthcheck.invalid.',
    mustResolve = true,
    lazyHealthCheckThreshold = 30,
    lazyHealthCheckSampleSize = 100,
    lazyHealthCheckMinSampleCount = 10,
    useClientSubnet = true
})
-- Pass the actual client address to Blocky, replacing any client-supplied ECS.
setECSSourcePrefixV4(32)
setECSSourcePrefixV6(128)
setECSOverride(true)

-- Local recursion for clients exempt from Blocky filtering.
newServer({
    address = "@RESOLVER_ADDRESS@:53",
    pool = "recursive",
    udpTimeout = 6,
    tcpRecvTimeout = 6,
    healthCheckMode = "lazy",
    checkInterval = 5,
    maxCheckFailures = 3,
    lazyHealthCheckFailedInterval = 30,
    rise = 2,
    checkType = 'A',
    checkName = 'localhost.',
    mustResolve = true
})

-- Leave recursive caching to Knot so every filtered query reaches Blocky.

-- addAction(AllRule(), LogAction("", false, false, true, false, false))
-- addResponseAction(AllRule(), LogResponseAction("", false, true, false, false))

-- Return NODATA for DDR discovery (RFC 9462) so clients cannot discover
-- upstream encrypted resolvers that bypass Blocky.
addAction(QNameSuffixRule('resolver.arpa'), RCodeAction(DNSRCode.NOERROR))
addAction(QNameSuffixRule('mask.icloud.com'), ERCodeAction(DNSRCode.NXDOMAIN))
addAction(QNameSuffixRule('mask-h2.icloud.com'), ERCodeAction(DNSRCode.NXDOMAIN))

-- Appliances have no access to private zones or split-horizon answers.
addAction({"10.1.31.0/24", "10.1.50.0/24"}, PoolAction("recursive"))

-- Lease names and reverse zones are answered from this node's local replicas.
addAction(@DHCP_ZONES@, PoolAction('bind'))

-- OOB devices are statically addressed; their reverse zone is static in bind.
addAction('254.1.10.in-addr.arpa', PoolAction('bind'))

-- ROCK mounts its music share by the NAS's private DNS name.
addAction(
    AndRule({NetmaskGroupRule('10.1.4.10/32'), QNameRule('nas.cbannister.casa.')}),
    PoolAction('bind')
)

-- Guest and Roon bypass the private application zones.
addAction({"192.168.2.0/24", "10.1.4.0/24"}, PoolAction("recursive"))

-- Authoritative zones, including the cluster's split-horizon records.
addAction('unifi', PoolAction('bind'))
addAction(@KUBERNETES_DOMAINS@, PoolAction('k8s'))
addAction('cbannister.casa', PoolAction('bind'))

local blockySubnets = {
    "10.1.2.0/24",             -- trusted
    "fd74:f571:d3bd:20::/64",  -- trusted v6
    "10.0.11.0/24",            -- wireguard
    "127.0.0.2/32"             -- node-local filtered DNS monitoring
}
-- Send the localhost health probe through the same availability and filtering
-- rules as trusted clients. Always ask Blocky itself, even with a warm cache.
local blockyHealthName = QNameRule("blocky-healthcheck.invalid.")
local blockyClientRule = OrRule({
    NetmaskGroupRule(blockySubnets),
    AndRule({NetmaskGroupRule("127.0.0.1/32", false), blockyHealthName})
})
addAction(blockyHealthName, SetSkipCacheAction())

addAction(
    AndRule({blockyClientRule, PoolAvailableRule("blocky")}),
    PoolAction("blocky")
)
addAction(
    AndRule({blockyClientRule, NotRule(PoolAvailableRule("blocky"))}),
    RCodeAction(DNSRCode.SERVFAIL)
)

-- AV uses split DNS above and unfiltered recursion for other names.
addAction({
    "10.1.3.0/24",
    "fd74:f571:d3bd:40::/64",
}, PoolAction("recursive"))

addAction("10.1.0.0/24", PoolAction("recursive")) -- lan
addAction({"10.1.1.0/24", "10.254.1.0/24"},  PoolAction("recursive"))     -- servers
addAction({'10.42.0.0/16', '172.20.0.0/16'}, PoolAction('recursive'))

addAction('127.0.0.1', PoolAction('recursive'))

-- log queries from unknown subnets
addAction(AllRule(), LogAction('', true, false, true, false))

-- default pool for unmatched queries (including from VIP itself)
addAction(AllRule(), PoolAction("recursive"))
