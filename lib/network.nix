{
  dnsVip = "10.254.253.53";
  # Keep serving the legacy address until clients outside this repository migrate.
  legacyDnsVip = "172.53.53.53";
  # The core switch's NTP service, which follows the gateway.
  beefchunkNtp = "10.1.254.1";
}
