# Postmortems

Blameless postmortems of drills with user-visible impact. Written after the drill, from its
evidence, using [TEMPLATE.md](TEMPLATE.md).

| Postmortem | From drill | Status |
|---|---|---|
| [0001: Canary paused instead of aborting](0001-canary-paused-instead-of-aborting.md) | [Drill 1](../drills/01-bad-release.md), attempt 1 | written 2026-12-19 |
| [0002: Lost worker blackholes a third of traffic for 48 s](0002-worker-loss-blackhole.md) | [Drill 2](../drills/02-node-loss.md) | written 2026-12-19 |

Blameless means the document explains how the system allowed the event, not who caused it:
every "someone should have" becomes "the system did not prevent or detect".
