# Nokia SR Linux Streaming Telemetry Lab

[![Discord][discord-svg]][discord-url] [![DevPod][devpod-svg]][devpod-url] [![Codespaces][codespaces-svg]][codespaces-url]  
![w212][w212][Learn more](https://containerlab.dev/macos/#devpod) ![w90][w90][Learn more](https://containerlab.dev/manual/codespaces)

[discord-svg]: https://gitlab.com/rdodin/pics/-/wikis/uploads/b822984bc95d77ba92d50109c66c7afe/join-discord-btn.svg
[discord-url]: https://discord.gg/tZvgjQ6PZf
[devpod-svg]: https://gitlab.com/rdodin/pics/-/wikis/uploads/dfc36636ecaa60f3e70340686d5800db/open-in-devpod-btn.svg
[devpod-url]: https://devpod.sh/open#https://github.com/srl-labs/srl-telemetry-lab
[codespaces-svg]: https://gitlab.com/rdodin/pics/-/wikis/uploads/80546a8c7cda8bb14aa799d26f55bd83/run-codespaces-btn.svg
[codespaces-url]: https://codespaces.new/srl-labs/srl-telemetry-lab?quickstart=1&devcontainer_path=.devcontainer%2Fdocker-in-docker%2Fdevcontainer.json
[w212]: https://gitlab.com/rdodin/pics/-/wikis/uploads/718a32dfa2b375cb07bcac50ae32964a/w212h1.svg
[w90]: https://gitlab.com/rdodin/pics/-/wikis/uploads/bf1b8ea28b4528eb1b66567355a13c5c/w90h1.svg

SR Linux has first-class Streaming Telemetry support thanks to [100% YANG coverage](https://learn.srlinux.dev/yang/) of state and config data. The holistic coverage enables SR Linux users to stream **any** data off of the NOS with on-change, sample, or target-defined support. A discrepancy in visibility across APIs is not about SR Linux.

This lab represents a small Clos fabric with [Nokia SR Linux](https://learn.srlinux.dev/) switches running as containers. The lab topology consists of a Clos topology, plus a Streaming Telemetry stack comprised of [gnmic](https://gnmic.openconfig.net), prometheus and grafana applications.

---

![pic1](https://gitlab.com/rdodin/pics/-/wikis/uploads/0784c31d48ec18fd24111ad8d73478b0/image.png)

In addition to the telemetry stack, the lab also includes a modern logging stack comprised of [Grafana Alloy](https://grafana.com/docs/alloy/latest/) and [loki](https://grafana.com/oss/loki/).

Goals of this lab:

1. Demonstrate how a telemetry stack can be incorporated into the containerlab topology file.
2. Explain SR Linux holistic telemetry support.
3. Provide practical configuration examples for the gnmic collector to subscribe to fabric nodes and export metrics to Prometheus TSDB.
4. Introduce advanced Grafana dashboarding with [FlowPlugin](https://grafana.com/grafana/plugins/andrewbmchugh-flow-panel/) plugin rendering port speeds and statuses.
5. Give a sneak peek of the modern logging telemetry stack with Loki and Promtail to consume Syslog data from SR Linux nodes.

## Deploying the lab

The lab is deployed with the [containerlab](https://containerlab.dev) project, where [`st.clab.yml`](st.clab.yml) file declaratively describes the lab topology.

```bash
# change into the cloned directory
# and execute
containerlab deploy --reconfigure
```

To remove the lab:

```bash
containerlab destroy --cleanup
```

A `Makefile` wraps the lab lifecycle, traffic generation and validation. Run `make` on its own to
see every target:

```bash
make deploy     # containerlab deploy --reconfigure
make destroy    # containerlab destroy --cleanup
make status     # container and endpoint overview
```

## Accessing the network elements

Once the lab has been deployed, the different SR Linux nodes can be accessed via SSH through their management IP address, given in the summary displayed after the execution of the deploy command. It is also possible to reach those nodes directly via their hostname, defined in the topology file. Linux clients cannot be reached via SSH, as it is not enabled, but it is possible to connect to them with a docker exec command.

```bash
# reach a SR Linux leaf or a spine via SSH
ssh admin@leaf1
ssh admin@spine1

# reach a Linux client via Docker
docker exec -it client1 bash
```

## Fabric configuration

The DC fabric used in this lab consists of three leaves and two spines interconnected as shown in the diagram.

![pic](https://gitlab.com/rdodin/pics/-/wikis/uploads/14c768a04fc30e09b0bf5cf0b57b5b63/image.png)

Leaves and spines use Nokia SR Linux IXR-D2 and IXR-D3L chassis respectively. Each network element of this topology is equipped with a [startup configuration file](configs/fabric/) that is applied at the node's startup.

Once booted, network nodes will come up with interfaces, underlay protocols and overlay service configured. The fabric is running Layer 2 EVPN service between the leaves.

### Verifying the underlay and overlay status

The underlay network runs eBGP, while iBGP is used for the overlay network. The Layer 2 EVPN service is configured as explained in this comprehensive tutorial: [L2EVPN on Nokia SR Linux](https://learn.srlinux.dev/tutorials/l2evpn/intro/).

By connecting via SSH to one of the leaves, we can verify the status of those BGP sessions.

```
A:leaf1# show network-instance default protocols bgp neighbor
------------------------------------------------------------------------------------------------------------------
BGP neighbor summary for network-instance "default"
Flags: S static, D dynamic, L discovered by LLDP, B BFD enabled, - disabled, * slow

+-----------+---------------+---------------+-------+----------+-------------+--------------+--------------+---------------+
| Net-Inst  |     Peer      |     Group     | Flags | Peer-AS  |   State     |    Uptime    |   AFI/SAFI   | Rx/Active/Tx] |
+===========+===============+===============+=======+==========+=============+==============+==============+===============+
| default   | 10.0.2.1      | iBGP-overlay  | S     | 100      | established | 0d:0h:0m:27s | evpn         | [4/4/2]       |
| default   | 10.0.2.2      | iBGP-overlay  | S     | 100      | established | 0d:0h:0m:28s | evpn         | [4/0/2]       |
| default   | 192.168.11.1  | eBGP          | S     | 201      | established | 0d:0h:0m:34s | ipv4-unicast | [3/3/2]       |
| default   | 192.168.12.1  | eBGP          | S     | 202      | established | 0d:0h:0m:33s | ipv4-unicast | [3/3/4]       |
+-----------+---------------+---------------+-------+----------+-------------+--------------+--------------+---------------+
```

## Telemetry stack

As the lab name suggests, telemetry is at its core. The following telemetry stack is used in this lab:

| Role                | Software                              |
| ------------------- | ------------------------------------- |
| Telemetry collector | [gnmic](https://gnmic.openconfig.net) |
| Time-Series DB      | [prometheus](https://prometheus.io)   |
| Visualization       | [grafana](https://grafana.com)        |

### gnmic

[gnmic](https://gnmic.openconfig.net) is an Openconfig project that allows to subscribe to streaming telemetry data from network devices and export it to a variety of destinations. In this lab, gnmic is used to subscribe to the telemetry data from the fabric nodes and export it to the prometheus time-series database.

The gnmic configuration file - [configs/gnmic/gnmic-config.yml](./configs/gnmic/gnmic-config.yml) - is applied to the gnmic container at the startup and instructs it to subscribe to the telemetry data and export it to the prometheus time-series database.

### Prometheus

[Prometheus](https://prometheus.io) is a popular open-source time-series database. It is used in this lab to store the telemetry data exported by gnmic. The prometheus configuration file - [configs/prometheus/prometheus.yml](configs/prometheus/prometheus.yml) - has a minimal configuration and instructs prometheus to scrape the data from the gnmic collector with a 5s interval.

### Grafana

Grafana is another key component of this lab as it provides the visualisation for the collected telemetry data. Lab's topology file includes grafana node and configuration parameters such as dashboards, datasources and required plugins.

Grafana dashboard provided by this repository provides multiple views on the collected real-time data. Powered by [flow plugin](https://grafana.com/grafana/plugins/andrewbmchugh-flow-panel/) it overlays telemetry sourced data over graphics such as topology and front panel views:

![pic3](https://gitlab.com/rdodin/pics/-/wikis/uploads/919092da83782779b960eeb4b893fb4a/image.png)

Using the flow plugin and real telemetry data users can create interactive topology maps (aka weathermap) with a visual indication of link rate/utilization.

![pic2](https://gitlab.com/rdodin/pics/-/wikis/uploads/12f154dafca1270f7a1628c1ed3ab77a/image.png)

The panels for the flow plugin has been autocreated by the [clab-io-draw](https://github.com/srl-labs/clab-io-draw) tool

### Access details

Using containerlab's ability to expose ports of the containers to the host, the following services are available on the host machine:

* Grafana: <http://localhost:3000>. Anonymous access is enabled; no credentials are required. If you want to act as an admin, use `admin/admin` credentials.
* Prometheus: <http://localhost:9090/graph>

## Logging stack

The logging stack leverages the Alloy->Loki pipeline, where Alloy receives syslog messages, transforms labels, and ships logs to Loki, a log aggregation system.

The logging infrastructure logs every message from SR Linux that is above Info level. This includes all the BGP messages, all the system messages, all the interface state changes, etc. The dashboard provides a view on the collected logs and allows filtering on a per-application level.

## Traffic generation

When the lab is started no traffic is running between the clients. Traffic is controlled through the `Makefile`:

* `make traffic` - start traffic on both client pairs
* `make traffic-12` - start traffic between client1 and client2
* `make traffic-13` - start traffic between client1 and client3
* `make traffic-stop` - stop all generators
* `make traffic-status` - show which generators are running

Each pair runs eight parallel IPv6 TCP streams at 200 Kbit/s (1.6 Mbit/s per pair), and the resulting rates show up on the grafana dashboard. The iperf3 servers on client1 are started at deploy time and are left running by `make traffic-stop`.

<https://github.com/srl-labs/srl-telemetry-lab/assets/5679861/158914fc-9100-416b-8b0f-cde932895cec>

## Validating the lab

`make check` asserts that the lab matches its expected baseline and exits non-zero if anything is
off, which makes it usable both as a smoke test after `make deploy` and as a grading harness.

| Target | What it asserts |
| --- | --- |
| `make check-stack` | all 13 containers running; gnmic exporting; prometheus scraping and fresh; grafana provisioned; loki receiving from all five nodes |
| `make check-fabric` | three interfaces up per node; 4 BGP sessions per leaf, 6 per spine (3 of them dynamic); expected IPv4 route counts |
| `make check-evpn` | `vrf-1` up with 3 MACs (1 local, 2 via EVPN); 2 VXLAN destinations per leaf, all next-hops up; ECMP route counts |
| `make check-dataplane` | client-to-client reachability over IPv4, IPv6 and HTTP; client addressing; iperf3 servers listening |
| `make check-mtu` | end-to-end MTU behaviour across the overlay |
| `make check-traffic` | traffic present on the access ports, spread across both uplinks, with no errors or discards (needs `make traffic` first) |

### Simulating a failure

A dual-homed fabric should survive losing one spine link. `make scenario-link-failure` runs that
whole exercise - baseline, break it, prove the break is visible in the telemetry, put it back,
prove it recovered - and always restores the link even if a check fails:

```bash
make scenario-link-failure                            # leaf1 <-> spine1
make scenario-link-failure FAIL_LEAF=leaf3 FAIL_SPINE=spine2
```

The steps are also available individually:

* `make fail-link` - disable the leaf's uplink towards `FAIL_SPINE`
* `make check-failure` - assert the failure signature: both ends down, the far-end carrier-transition counter incremented, BGP sessions and route counts reduced, ECMP paths lost on the affected leaf and reduced on the others, a matching log line in loki, and the data plane still working
* `make restore-link` - re-enable the link and wait for convergence
* `make rollback` - revert every node to checkpoint 0, the config containerlab committed at deploy time

`rollback` is the general reset: it recovers an injected failure without needing to know which link
was broken, and it is the right way to reset between attempts. It takes about 70s, against roughly
two minutes for a full redeploy.

The expected failure state is a set of variables too (`FAIL_EXP_LEAF_PEERS` and friends), so a task
that changes the fabric can still be graded with the same scenario.

Supporting targets:

* `make prime` - ping every client pair to repopulate the mac-vrf
* `make converge` - poll until the fabric is back at the baseline after a change, instead of guessing a sleep
* `make baseline` - print the observed values without asserting anything
* `make mtu-probe` - binary-search the real client-to-client MTU

Every expectation is a variable, so the same harness can be pointed at a different target state:

```bash
make check EXP_LEAF_PEERS=3 EXP_LEAF_ROUTES=7
```

Two timing details are worth knowing:

* A gNMI sample interval of 5s plus a prometheus scrape interval of 5s means a change takes 10-15s
  to become visible to the checks. `make converge` exists for exactly that.
* MACs age out of the bridge table after 300s, so an idle lab correctly ends up with an empty
  mac-vrf and no EVPN type-2 routes. `check-evpn` pings every client pair before it looks, and
  `make check` runs `check-dataplane` first for the same reason - but if you are writing your own
  checks, prime the bridge domain yourself with `make prime`.
