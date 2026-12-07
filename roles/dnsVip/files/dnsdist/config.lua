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

-- enable prometheus
webserver("0.0.0.0:5383")
setWebserverConfig({
    statsRequireAuthentication = false,
    acl = "10.0.0.0/8, 172.20.0.0/16"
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
    reconnectOnUp = true,
    healthCheckMode = "lazy",
    checkInterval = 5,
    maxCheckFailures = 3,
    lazyHealthCheckFailedInterval = 30,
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
-- Blocky will be given requester IP
setECSSourcePrefixV4(32)

-- CloudFlare DNS over TLS
newServer({
    address = "1.1.1.1:853",
    tls = "openssl",
    reconnectOnUp = true,
    subjectName = "cloudflare-dns.com",
    validateCertificates = true,
    healthCheckMode = "lazy",
    checkInterval = 10,
    checkTimeout = 2000,
    checkType = 'A',
    checkName = 'cloudflare-dns.com.',
    mustResolve = true,
    rise = 2,
    maxCheckFailures = 3,
    lazyHealthCheckFailedInterval = 30,
    lazyHealthCheckThreshold = 30,
    lazyHealthCheckSampleSize = 100,
    lazyHealthCheckMinSampleCount = 10,
    pool = "cloudflare"
})
newServer({
    address = "1.0.0.1:853",
    tls = "openssl",
    reconnectOnUp = true,
    subjectName = "cloudflare-dns.com",
    validateCertificates = true,
    healthCheckMode = "lazy",
    checkInterval = 10,
    checkTimeout = 2000,
    checkType = 'A',
    checkName = 'cloudflare-dns.com.',
    mustResolve = true,
    rise = 2,
    maxCheckFailures = 3,
    lazyHealthCheckFailedInterval = 30,
    lazyHealthCheckThreshold = 30,
    lazyHealthCheckSampleSize = 100,
    lazyHealthCheckMinSampleCount = 10,
    pool = "cloudflare"
})

-- Keep filtered and unfiltered answers in separate caches. Blocky's cache is
-- ECS-aware because Blocky uses the client address for attribution and policy.
blockyCache = newPacketCache(1000000, {
    maxTTL = 86400,
    minTTL = 0,
    temporaryFailureTTL = 60,
    staleTTL = 60,
    dontAge = false,
    parseECS = true
})
cloudflareCache = newPacketCache(1000000, {
    maxTTL = 86400,
    minTTL = 0,
    temporaryFailureTTL = 60,
    staleTTL = 60,
    dontAge = false
})
getPool("blocky"):setCache(blockyCache)
getPool("cloudflare"):setCache(cloudflareCache)

-- addAction(AllRule(), LogAction("", false, false, true, false, false))
-- addResponseAction(AllRule(), LogResponseAction("", false, true, false, false))

-- Return NODATA for DDR discovery (RFC 9462) so clients cannot discover
-- upstream encrypted resolvers that bypass Blocky.
addAction(QNameSuffixRule('resolver.arpa'), RCodeAction(DNSRCode.NOERROR))
addAction(QNameSuffixRule('mask.icloud.com'), ERCodeAction(DNSRCode.NXDOMAIN))
addAction(QNameSuffixRule('mask-h2.icloud.com'), ERCodeAction(DNSRCode.NXDOMAIN))

-- send anything from k8s to cloudflare


-- Reverse DNS zones to bind
addAction({
    '0.1.10.in-addr.arpa',    -- LAN reverse
    '1.1.10.in-addr.arpa',    -- SERVERS reverse
    '2.1.10.in-addr.arpa',    -- TRUSTED reverse
    '3.1.10.in-addr.arpa',    -- IOT reverse
    '4.1.10.in-addr.arpa',    -- ROON reverse
    '8.1.10.in-addr.arpa',    -- K8S reverse
    '254.1.10.in-addr.arpa',  -- OOB reverse
    '2.168.192.in-addr.arpa'  -- GUEST reverse
}, PoolAction('bind'))

-- ROCK mounts its music share by the NAS's private DNS name.
addAction(
    AndRule({NetmaskGroupRule('10.1.4.10/32'), QNameRule('nas.cbannister.casa.')}),
    PoolAction('bind')
)

-- guest, iot and roon straight to cloudflare
addAction({"192.168.2.0/24", "10.1.3.0/24", "10.1.4.0/24"}, PoolAction("cloudflare"))

-- addAction('plex.cbannister.xyz', SpoofAction('10.45.0.20'))

-- this will send this domain to the bind server
addAction('unifi', PoolAction('bind'))
addAction(@KUBERNETES_DOMAINS@, PoolAction('k8s'))
addAction('cbannister.casa', PoolAction('bind'))

local blockySubnets = {
    "10.1.2.0/24",             -- trusted
    "fd74:f571:d3bd:20::/64",  -- trusted v6
    "10.0.11.0/24"             -- wireguard
}
local blockyClientRule = NetmaskGroupRule(blockySubnets)

addAction(
    AndRule({blockyClientRule, PoolAvailableRule("blocky")}),
    PoolAction("blocky")
)
addAction(
    AndRule({blockyClientRule, NotRule(PoolAvailableRule("blocky"))}),
    RCodeAction(DNSRCode.SERVFAIL)
)

-- iot
addAction({
    "10.1.3.0/24",
    "fd74:f571:d3bd:40::/64",
}, PoolAction("cloudflare"))

addAction("10.1.0.0/24", PoolAction("cloudflare")) -- lan
addAction({"10.1.1.0/24", "10.254.1.0/24"},  PoolAction("cloudflare"))     -- servers
addAction({'10.42.0.0/16', '172.20.0.0/16'}, PoolAction('cloudflare'))

addAction('127.0.0.1', PoolAction('cloudflare'))

-- log queries from unknown subnets
addAction(AllRule(), LogAction('', true, false, true, false))

-- default pool for unmatched queries (including from VIP itself)
addAction(AllRule(), PoolAction("cloudflare"))
