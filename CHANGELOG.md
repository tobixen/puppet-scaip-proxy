# Changelog

## [Unreleased]

* The README says when kamailio itself logs the subscriber's number: with
  `debug_level` 3 or higher, and for messages it cannot parse.  The documented
  scale of `debug_level` was wrong; debug is 3, not 9

## [0.2.1] - 2026-12-09

* The default `shm_mem_size` is now 128 MB instead of 64: with the system CA
  bundle, a `tls.reload` ran out of shared memory and failed, leaving the old
  certificate in use.  An explicit `shm_mem_size` of 64 or less has the same
  problem; the README says how a smaller `tls_ca_file` saves memory.
  Upgrading, or changing the value, restarts kamailio
* With `tls_ca_file` set, the server side no longer loads the CA list: it
  verifies no client certificates, and the copy cost shared memory in every
  kamailio process.  Picked up by a `tls.reload`

## [0.2.0] - 2026-11-17

This is the first version that actually works.  I do not deem it important to list up all the changes since the repository was empty - refer to the README to see what the project is supposed to do.

Breaking changes:

* `upstream_host` has no default any more and must be set
* Requests not addressed to the proxy are only routed to a device when they
  come from `upstream_addresses`; everyone else gets `403 Forbidden`.  The
  proxy was an open relay: a `;alias=` in the R-URI can name any address.
  Without `upstream_addresses` no request reaches a device, so set it before
  upgrading

Other changes:

* The `/health`, `/ready` and `/metrics` endpoints now answer ordinary HTTP
  clients; they used to return an empty reply
* New parameter `upstream_addresses`: requests from the upstream addressed to
  the proxy itself are answered and logged instead of being relayed back to it
* New parameter `additional_aliases`: more DNS names the proxy answers to, next
  to `sip_domain`
* The log line of each message routed upstream, and of each status from the
  upstream, carries the SCAIP message type, status code and reference
  (`log_alarm_fields`, default on; the caller id is never logged)
* New parameter `http_listen_address` for the `/health`, `/ready` and
  `/metrics` endpoints
* TCP keepalive timers on SIP connections: first probe after 60 s idle instead
  of the kernel's 7200 s (`tcp_keepidle`, `tcp_keepintvl`, `tcp_keepcnt`;
  `tcp_keepalive: false` turns keepalive off)
* `/metrics` exports kamailio's internal statistics (new parameter
  `metrics_stats`, default `all`)
* New parameter `ctl_enabled` (default on): `kamcmd` works, and a TLS
  configuration change is reloaded without restarting kamailio and dropping
  the device connections; a renewed certificate can be reloaded the same way
  (see the README)
