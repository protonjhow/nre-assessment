# Closing a telemetry gap: per-neighbour BGP visibility

**Time:** 2-3 hours. **Deliverable:** a branch we can review, plus a short write-up.

## Background

This fabric streams telemetry over gNMI into Prometheus and Grafana, and syslog into Loki. It works,
but it has a gap that bit us during a recent incident.

When a BGP session drops, our dashboards can tell us that leaf1 has 3 of its 4 sessions up. They
cannot tell us **which** session, because we only collect the aggregate counters under
`/network-instance[name=*]/protocols/bgp/statistics`. During an incident that means somebody has to
log in to a device to find out something we already had the data to know.

## What we would like you to do

1. **Collect per-neighbour BGP session state**, so we can see for each device and each peer whether
   the session is established.
2. **Get it into Prometheus in a shape we can actually use** — think about what you will need to
   alert on and group by.
3. **Add alerting.** There is none in this stack at all today. Get an Alertmanager into the
   topology, wire Prometheus to it, and write a rule that fires when a session has been down long
   enough to matter, without firing during a routine reconvergence.
4. **Add a Grafana panel** that makes per-peer state obvious at a glance.
5. **Prove it works.** Break a session — `make fail-link` will do it — and show the alert firing and
   then clearing.

## Write-up

In `docs/bgp-session-telemetry.md`, cover what you chose to collect and why, how you designed the
labels, what thresholds you picked and your reasoning, and what you would do differently with more
time. Commit in reviewable steps rather than one large drop.

## Notes

* `ORIGINAL-README.md` documents the stack and the harness. `make check` validates the fabric, `make
  fail-link` and `make restore-link` break and repair a spine link, `make rollback` resets the
  devices.
* Two timing characteristics of this lab are documented in the README and are worth reading before
  you choose a threshold.
* Use any documentation, search or AI tooling you like. We will discuss your decisions at the
  walkthrough, so make sure you can defend them.
