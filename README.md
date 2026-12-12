# Linux ops toolkit

Four small Bash tools for the first minutes of an incident and for routine checks on Linux
hosts. Tested with [bats](https://github.com/bats-core/bats-core) on Ubuntu, Debian, Rocky Linux
and Alpine in GitHub Actions.

| Tool | Answers | Typical use |
|---|---|---|
| [`certcheck.sh`](bin/certcheck.sh) | Which TLS certificates expire soon, are expired, or do not cover the host name? | daily systemd timer, before a renewal |
| [`httpcheck.sh`](bin/httpcheck.sh) | Do these endpoints answer with the right status, fast enough? | after a deploy, from a bastion |
| [`hostcheck.sh`](bin/hostcheck.sh) | Is this box short of disk, inodes or memory, overloaded, missing a listener, or carrying failed units? | first command after `ssh` |
| [`logscan.sh`](bin/logscan.sh) | What does the access log say: error rate, slow requests, which paths and clients? | during an incident |

All four exit with Nagios-style codes, so cron, systemd or a monitoring agent can act on them:
**0** OK, **1** warning, **2** critical, **3** usage error. Each prints its help with `-h`.

## Examples

Real output from the CI `demo` job (12 December 2026); badssl.com serves broken certificates on purpose:

```console
$ bin/certcheck.sh github.com expired.badssl.com wrong.host.badssl.com
STATUS    TARGET                  DAYS_LEFT  NOT_AFTER            SUBJECT       ISSUER                                          NOTE
OK        github.com                     46  2027-01-27 23:59:59  github.com    Sectigo Public Server Authentication CA DV E36
CRITICAL  expired.badssl.com          -4262  2015-04-12 23:59:59  *.badssl.com  COMODO RSA Domain Validation Secure Server CA   expired
CRITICAL  wrong.host.badssl.com          79  2027-03-01 20:02:52  *.badssl.com  YR2                                             certificate does not cover wrong.host.badssl.com
$ echo $?
2
```

On the GitHub Actions runner itself, `hostcheck.sh` found a failed systemd unit:

```console
$ bin/hostcheck.sh -p 22
STATUS    CHECK                   DETAIL
OK        disk /                  40% used (/dev/root)
OK        disk /boot              10% used (/dev/sda13)
OK        disk /boot/efi          7% used (/dev/sda15)
OK        memory                  94% available (15084 of 15983 MiB)
OK        load                    2.87 0.64 0.21 on 4 CPUs (0.72 per CPU over 1 min)
WARNING   systemd                 failed units: mnt.mount
OK        port 22                 listening
```

The rest use the test fixtures:

```console
$ bin/logscan.sh -s '2026-10-10 13:55' /var/log/nginx/access.log.1.gz
Requests:       13
Unparsed lines: 1
Time range:     2026-10-10 13:55 to 2026-10-10 13:58

Status classes:
  2xx         7   53.8%
  3xx         1    7.7%
  4xx         2   15.4%
  5xx         3   23.1%
5xx rate:       23.1%
Busiest minute: 2026-10-10 13:55 (7 requests)

Latency (seconds, 13 timed requests):
  p50  0.020
  p95  2.010
  p99  2.010
  max  2.010
  slower than 0.5s: 4 (30.8%)

Top paths returning 5xx:
         3  /api/transfers
...
```

```console
$ bin/hostcheck.sh -p 22,443        # with the fake /proc from test/hostcheck.bats
STATUS    CHECK                   DETAIL
WARNING   disk /                  90% used (/dev/sda1)
CRITICAL  inodes /                96% of inodes used: many small files (logs? sessions? cache?)
WARNING   memory                  7% available (585 of 7812 MiB)
WARNING   load                    12.00 9.00 4.00 on 4 CPUs (3.00 per CPU over 1 min)
OK        port 22                 listening
CRITICAL  port 443                nothing listening
```

```console
$ bin/httpcheck.sh -r 3 -m 100 http://app/ok http://app/flaky http://app/slow http://app/gone=404
STATUS    HTTP     TIME_MS  ATTEMPTS  URL
OK        200            6  1         http://app/ok
OK        200           21  3         http://app/flaky
WARNING   200          303  1         http://app/slow  (slower than 100 ms)
OK        404           18  1         http://app/gone
```

## Design notes

- **Portable on purpose.** The scripts use plain POSIX awk (no gawk extensions such as `asort`
  or `mktime`), so they run with mawk on Debian/Ubuntu and BusyBox awk on Alpine. Dates go
  through `openssl -dateopt iso_8601` because BusyBox `date` cannot parse OpenSSL's default format.
  The CI matrix proves it on four distributions.
- **hostcheck reads `/proc` directly**: memory from `MemAvailable` (what can be used without
  swapping; `MemFree` alone ignores reclaimable page cache), load divided by CPU count, listening
  sockets from `/proc/net/tcp` (state `0A`), so it works in minimal images without `procps` or
  `ss`. It checks inodes as well as space: a disk can be "full" with gigabytes free.
- **certcheck** also fails certificates that do not cover the host name (`openssl x509 -checkhost`)
  and treats "cannot connect" as critical rather than silently skipping. `-n` sends a different
  SNI name, for checking a backend by IP.
- **logscan** splits lines on double quotes instead of spaces, so user agents with spaces do not
  shift the fields; it drops query strings so `/x?a=1` and `/x?a=2` count together, and counts
  lines it cannot parse instead of hiding them.
- **httpcheck** retries with exponential backoff (1 s, 2 s, 4 s), so one dropped packet does not
  page anyone, but reports how many attempts it took.

## Running on a schedule

[`examples/systemd`](examples/systemd) has a service and timer that run `certcheck.sh` daily as
an unprivileged, sandboxed unit. A warning marks the unit failed, so it shows in
`systemctl --failed`, and `hostcheck.sh` reports failed units.

## Tests

```bash
git clone --depth 1 https://github.com/bats-core/bats-core.git /tmp/bats
/tmp/bats/bin/bats test/
```

The tests build their own fixtures: certificates that are valid, about to expire, expired (signed
by a throwaway CA with dates in 2020) or issued for the wrong host; a live `openssl s_server`; a
small HTTP server with slow and flaky endpoints; and a fake `/proc` and `df` output for
`hostcheck.sh`.

## License

MIT
