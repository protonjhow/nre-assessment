# Network as a service: tenant provisioning

**Time:** 3-4 hours. **Deliverable:** a tool, its tests, and a short README.

## Background

Today, adding a tenant to this fabric means somebody hand-editing SR Linux configuration on three
leaves and hoping they typed the same VNI three times. We want it to be a self-service API call
instead. Build the first version of that tool.

## What it should do

Given a tenant name, a VLAN ID and a VNI, provision an isolated L2 EVPN service across all three
leaves: a new mac-vrf, a VXLAN interface, the BGP-EVPN and route-target configuration, and a tagged
subinterface on each leaf's client-facing port. Tear it down again cleanly on request.

## How it should behave

* **API-driven.** Configure the devices through gNMI or JSON-RPC, not by scripting the CLI.
* **Idempotent.** Running it twice is a no-op the second time — not an error, not a duplicate.
* **Validating.** Check the fabric is healthy before starting, and verify the service actually works
  afterwards rather than assuming a successful commit means a working service.
* **Safe to fail.** If the third leaf rejects the configuration after the first two accepted it, do
  not leave a half-provisioned fabric behind.
* **Isolated.** Tenants must not be able to reach one another. Show us how you enforce that, and how
  you would prove it to a security reviewer.

## Show it working

Provision tenant `blue` on VLAN 100 / VNI 100, bring up a tagged interface on each client inside it,
and demonstrate that the tenant's servers reach each other while staying isolated from the existing
`vrf-1` service. Then tear it down and show the fabric back at its baseline, with `make check`
passing.

## Deliverables

Python, Go or Rust — your choice. Include tests. Write a README for the tool covering how to run it,
the design decisions you made and why, and what you would do next if this were going to production.

## Notes

* The existing `vrf-1` service in `configs/fabric/leaf1.cfg` is a worked example of the constructs
  you need.
* `ORIGINAL-README.md` documents the lab, the credentials and the harness. `make rollback` resets every
  device.
* Use any documentation, search or AI tooling you like. We will run your tool ourselves at the
  review and ask you about the code, so make sure you can explain all of it.
