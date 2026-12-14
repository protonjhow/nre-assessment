# Copyright 2020 Nokia
# Licensed under the BSD 3-Clause License.
# SPDX-License-Identifier: BSD-3-Clause
#
# Lab control and validation harness for the SR Linux streaming telemetry lab.
#
#   make            list the available targets
#   make deploy     bring the lab up
#   make traffic    start iperf3 between the clients
#   make check      validate the lab against the expected baseline
#
# Every expectation below is a variable, so a task can be graded against a
# different target state with e.g.  make check EXP_LEAF_PEERS=3

SHELL       := bash
.SHELLFLAGS := -o pipefail -c
.ONESHELL:
.DEFAULT_GOAL := help

TOPO    := st.clab.yml
LEAVES  := leaf1 leaf2 leaf3
SPINES  := spine1 spine2
CLIENTS := client1 client2 client3
STACK   := gnmic prometheus grafana alloy loki
NODES   := $(LEAVES) $(SPINES)

C1_IP  ?= 172.17.0.1
C2_IP  ?= 172.17.0.2
C3_IP  ?= 172.17.0.3
C1_IP6 ?= 2002::172:17:0:1
C2_IP6 ?= 2002::172:17:0:2
C3_IP6 ?= 2002::172:17:0:3

PROM  := http://localhost:9090
GRAF  := http://localhost:3000
LOKI  := http://localhost:3100
GNMIC := http://172.80.80.41:9273

# --- expected baseline -------------------------------------------------------
# Comments live on their own lines: an inline comment in make leaves trailing
# whitespace inside the variable, which then shows up in assertion messages.

# cabled ports per node (leaf: 2 uplinks + 1 access, spine: 3 downlinks)
EXP_UP_IFACES      ?= 3
# leaf: 2 eBGP underlay + 2 iBGP overlay
EXP_LEAF_PEERS     ?= 4
# spine: 3 eBGP underlay + 3 dynamic iBGP overlay
EXP_SPINE_PEERS    ?= 6
EXP_SPINE_DYNAMIC  ?= 3
EXP_LEAF_ROUTES    ?= 9
EXP_SPINE_ROUTES   ?= 11
# both remote VTEP loopbacks reachable via both spines
EXP_LEAF_ECMP      ?= 2
EXP_SPINE_ECMP     ?= 1
# 1 locally learnt + 2 via EVPN
EXP_MACS           ?= 3
EXP_LEARNT_MACS    ?= 1
EXP_EVPN_MACS      ?= 2
# remote VXLAN unicast destinations per leaf
EXP_VTEPS          ?= 2
# Largest ICMP payload that crosses the overlay, and the first one that does not.
# 8922 + 8 ICMP + 20 IP = 8950 bytes of inner IP, which is 50 bytes of VXLAN encap
# below the 9000 the underlay carries.
EXP_MTU_OK         ?= 8922
EXP_MTU_FAIL       ?= 8923
# series exported by gnmic
EXP_SERIES_MIN     ?= 1000
# per client pair, on the leaf access port
TRAFFIC_MIN_BPS    ?= 1000000
# per uplink, when ECMP spreads a pair across both spines
TRAFFIC_UPLINK_BPS ?= 300000
# a metric older than this many seconds is treated as stale
FRESH_MAX_AGE      ?= 30
# seconds to keep re-checking telemetry assertions before giving up
RETRY              ?= 40
# seconds "make converge" waits for the fabric to return to the baseline.
# Measured restores after an uplink flap: 56-90s, so leave real headroom.
CONVERGE           ?= 180

# --- link failure simulation -------------------------------------------------
# Which leaf-to-spine link "make fail-link" takes down.
FAIL_LEAF  ?= leaf1
FAIL_SPINE ?= spine1

# Port naming is positional: a leaf always faces spine1 on e1-49 and spine2 on
# e1-50, and a spine always faces leafN on e1-N.
UPLINK_spine1  := ethernet-1/49
UPLINK_spine2  := ethernet-1/50
DOWNLINK_leaf1 := ethernet-1/1
DOWNLINK_leaf2 := ethernet-1/2
DOWNLINK_leaf3 := ethernet-1/3

FAIL_LEAF_PORT  := $(UPLINK_$(FAIL_SPINE))
FAIL_SPINE_PORT := $(DOWNLINK_$(FAIL_LEAF))
# gnmic's rename-srl-interface processor rewrites the label to the short form
FAIL_LEAF_PORT_M  := $(subst ethernet-1/,e1-,$(FAIL_LEAF_PORT))
FAIL_SPINE_PORT_M := $(subst ethernet-1/,e1-,$(FAIL_SPINE_PORT))

# Expected state while the link is down. Measured for leaf1 <-> spine1; the
# spine keeps 5 of its 6 sessions because only the eBGP session runs over the
# failed link - the dynamic iBGP session to the leaf loopback reaches it the
# long way round via another leaf.
FAIL_EXP_IFACES         ?= 2
FAIL_EXP_LEAF_PEERS     ?= 3
FAIL_EXP_SPINE_PEERS    ?= 5
FAIL_EXP_LEAF_ROUTES    ?= 7
FAIL_EXP_SPINE_ROUTES   ?= 9
FAIL_EXP_LEAF_ECMP      ?= 0
FAIL_EXP_PEER_LEAF_ECMP ?= 1
FAIL_EXP_SPINE_ECMP     ?= 2

# -----------------------------------------------------------------------------
# shell helpers injected into every recipe
# -----------------------------------------------------------------------------
define HELPERS
FAILS=0
if [ -t 1 ]; then G=$$'\033[32m'; R=$$'\033[31m'; Y=$$'\033[33m'; B=$$'\033[1m'; D=$$'\033[2m'; N=$$'\033[0m'; else G=; R=; Y=; B=; D=; N=; fi
hdr(){ printf '%s%s%s\n' "$$B" "$$1" "$$N"; }
pass(){ printf '  %s PASS %s %s\n' "$$G" "$$N" "$$1"; }
fail(){ printf '  %s FAIL %s %s\n' "$$R" "$$N" "$$1"; FAILS=$$((FAILS+1)); }
skip(){ printf '  %s SKIP %s %s\n' "$$Y" "$$N" "$$1"; }
note(){ printf '       %s%s%s\n' "$$D" "$$1" "$$N"; }
eq(){ if [ "$$2" = "$$3" ]; then pass "$$1: $$3"; else fail "$$1: expected $$2, got $$3"; fi; }
atleast(){ if awk -v a="$$3" -v b="$$2" 'BEGIN{exit !(a>=b)}' 2>/dev/null; then pass "$$1: $$3 (>= $$2)"; else fail "$$1: expected >= $$2, got $$3"; fi; }
ok(){ if "$$@" >/dev/null 2>&1; then return 0; else return 1; fi; }
retry(){ local t=$$1; shift; local end=$$((SECONDS+t)); while :; do if "$$@"; then return 0; fi; if [ $$SECONDS -ge $$end ]; then return 1; fi; sleep 2; done; }
prom(){ curl -sf --max-time 5 -G --data-urlencode "query=$$1" $(PROM)/api/v1/query 2>/dev/null | jq -r '.data.result[0].value[1] // "none"'; }
promby(){ curl -sf --max-time 5 -G --data-urlencode "query=$$1" $(PROM)/api/v1/query 2>/dev/null | jq -r --arg s "$$2" '[.data.result[]|select(.metric.source==$$s)][0].value[1] // "none"'; }
srl(){ docker exec "$$1" sr_cli -d "$$2" 2>/dev/null; }
prime(){ docker exec client1 ping -c1 -W2 $(C2_IP) >/dev/null 2>&1; docker exec client1 ping -c1 -W2 $(C3_IP) >/dev/null 2>&1; docker exec client2 ping -c1 -W2 $(C3_IP) >/dev/null 2>&1; return 0; }
summary(){ printf '\n'; if [ $$FAILS -eq 0 ]; then printf '%s%s: all checks passed%s\n' "$$G" "$$1" "$$N"; else printf '%s%s: %d check(s) failed%s\n' "$$R" "$$1" "$$FAILS" "$$N"; fi; exit $$FAILS; }
endef

# =============================================================================
# help
# =============================================================================
.PHONY: help
help:
	@$(HELPERS)
	hdr "SR Linux telemetry lab"
	printf '\n'
	printf '  %-22s %s\n' \
	  "make deploy"          "deploy the lab (containerlab deploy --reconfigure)" \
	  "make destroy"         "tear the lab down and remove clab-st/" \
	  "make redeploy"        "destroy then deploy" \
	  "make status"          "container and endpoint overview" \
	  "" "" \
	  "make traffic"         "start iperf3 on both client pairs" \
	  "make traffic-12"      "start iperf3 client2 -> client1" \
	  "make traffic-13"      "start iperf3 client3 -> client1" \
	  "make traffic-stop"    "stop all generators" \
	  "make traffic-status"  "show which generators are running" \
	  "" "" \
	  "make check"           "run every validation below" \
	  "make check-stack"     "containers, gnmic, prometheus, grafana, loki" \
	  "make check-fabric"    "interfaces, BGP sessions, route counts" \
	  "make check-evpn"      "mac-vrf, MAC table, VXLAN destinations, ECMP" \
	  "make check-dataplane" "client-to-client reachability, v4 + v6 + HTTP" \
	  "make check-mtu"       "overlay MTU ceiling and the silent-drop behaviour" \
	  "make check-traffic"   "traffic rates (needs 'make traffic' first)" \
	  "make check-full"      "start traffic, run everything, leave traffic running" \
	  "make converge"        "poll until the fabric is back at the baseline" \
	  "make prime"           "ping every client pair to repopulate the mac-vrf" \
	  "" "" \
	  "make fail-link"       "disable a leaf-to-spine link (FAIL_LEAF, FAIL_SPINE)" \
	  "make check-failure"   "assert the failure signature reached prometheus" \
	  "make restore-link"    "re-enable the link and wait for convergence" \
	  "make rollback"        "revert every node to checkpoint 0 (clab-initial)" \
	  "make scenario-link-failure" "baseline -> fail -> verify -> restore -> verify" \
	  "" "" \
	  "make baseline"        "print observed values without asserting" \
	  "make mtu-probe"       "binary-search the real client-to-client MTU"
	printf '\n'
	note "expectations are overridable: make check EXP_LEAF_PEERS=3"
	printf '\n'

# =============================================================================
# lifecycle
# =============================================================================
.PHONY: deps deploy destroy redeploy status
deps:
	@$(HELPERS)
	for t in docker containerlab curl jq awk; do
	  command -v $$t >/dev/null 2>&1 || fail "missing required tool: $$t"
	done
	[ $$FAILS -eq 0 ] || { printf '\n'; exit 1; }

deploy: deps
	containerlab deploy -t $(TOPO) --reconfigure

destroy:
	containerlab destroy -t $(TOPO) --cleanup

redeploy: destroy deploy

status:
	@$(HELPERS)
	hdr "containers"
	docker ps --filter label=containerlab=st --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null \
	  || docker ps --format 'table {{.Names}}\t{{.Status}}'
	printf '\n'
	hdr "endpoints"
	printf '  grafana     %s\n  prometheus  %s\n  loki        %s\n  alloy       %s\n  gnmic       %s\n' \
	  "$(GRAF)" "$(PROM)" "$(LOKI)" "http://localhost:12345" "$(GNMIC)/metrics"

# =============================================================================
# traffic generation (replaces traffic.sh)
#
# client1 runs the iperf3 servers (started by st.clab.yml at deploy time):
#   :5201 for client2, :5202 for client3
# client2 and client3 each run /config/iperf.sh: 8 IPv6 TCP streams at 200 Kbit/s.
# =============================================================================
.PHONY: traffic traffic-start traffic-12 traffic-13 traffic-stop traffic-status
traffic traffic-start: traffic-12 traffic-13

traffic-12:
	@$(HELPERS)
	if docker exec client2 pgrep -x iperf3 >/dev/null 2>&1; then
	  note "client2 -> client1 already running"
	else
	  docker exec -d client2 bash /config/iperf.sh
	  pass "started client2 -> client1 (port 5201, 8 streams x 200 Kbit/s, IPv6)"
	fi

traffic-13:
	@$(HELPERS)
	if docker exec client3 pgrep -x iperf3 >/dev/null 2>&1; then
	  note "client3 -> client1 already running"
	else
	  docker exec -d client3 bash /config/iperf.sh
	  pass "started client3 -> client1 (port 5202, 8 streams x 200 Kbit/s, IPv6)"
	fi

traffic-stop:
	@$(HELPERS)
	for c in client2 client3; do
	  if docker exec $$c pkill -x iperf3 >/dev/null 2>&1; then
	    pass "stopped generator on $$c"
	  else
	    note "no generator running on $$c"
	  fi
	done
	note "iperf3 servers on client1 are left running"

traffic-status:
	@$(HELPERS)
	hdr "iperf3 processes"
	for c in $(CLIENTS); do
	  out=$$(docker exec $$c pgrep -a iperf3 2>/dev/null)
	  if [ -n "$$out" ]; then
	    printf '  %s:\n' "$$c"; printf '%s\n' "$$out" | sed 's/^/    /' 
	  else
	    printf '  %s: none\n' "$$c"
	  fi
	done

# =============================================================================
# validation
# =============================================================================
# MACs age out of the bridge table after 300s. On an idle lab the leaves
# correctly converge on an empty mac-vrf, EVPN withdraws the type-2 routes and
# any assertion about MAC counts then fails for the wrong reason. Send one
# packet between every pair of clients first: check-evpn does this itself, and
# "make check" runs check-dataplane before check-evpn for the same reason.
.PHONY: prime
prime:
	@$(HELPERS)
	prime
	pass "pinged every client pair - bridge domain repopulated"

.PHONY: check check-full
check: deps
	@rc=0
	for t in check-stack check-fabric check-dataplane check-evpn check-mtu; do
	  $(MAKE) --no-print-directory $$t || rc=1
	  printf '\n'
	done
	if docker exec client2 pgrep -x iperf3 >/dev/null 2>&1 || docker exec client3 pgrep -x iperf3 >/dev/null 2>&1; then
	  $(MAKE) --no-print-directory check-traffic || rc=1
	else
	  printf 'traffic checks skipped - run "make traffic" then "make check-traffic"\n'
	fi
	exit $$rc

check-full: traffic
	@sleep 20
	$(MAKE) --no-print-directory check

# Poll until the fabric is back at its expected baseline. Use this after a
# config change instead of guessing a sleep: a link flap takes ~45s to show up
# as converged, because BGP reconvergence is followed by a 5s gNMI sample and a
# 5s prometheus scrape.
.PHONY: converge
converge:
	@$(HELPERS)
	hdr "waiting up to $(CONVERGE)s for the fabric to reach the baseline"
	end=$$((SECONDS+$(CONVERGE)))
	while :; do
	  if $(MAKE) --no-print-directory check-fabric check-evpn >/dev/null 2>&1; then
	    pass "converged after $${SECONDS}s"
	    exit 0
	  fi
	  if [ $$SECONDS -ge $$end ]; then
	    fail "not converged after $${SECONDS}s - remaining differences:"
	    $(MAKE) --no-print-directory check-fabric check-evpn 2>&1 | grep FAIL
	    exit 1
	  fi
	  sleep 5
	done

# -----------------------------------------------------------------------------
.PHONY: check-stack
check-stack:
	@$(HELPERS)
	hdr "stack"
	for c in $(NODES) $(CLIENTS) $(STACK); do
	  state=$$(docker inspect -f '{{.State.Status}}' $$c 2>/dev/null || echo absent)
	  if [ "$$state" = "running" ]; then pass "container $$c running"; else fail "container $$c: $$state"; fi
	done
	if ok curl -sf --max-time 5 $(PROM)/-/healthy; then pass "prometheus healthy"; else fail "prometheus not healthy at $(PROM)"; fi
	health=$$(curl -sf --max-time 5 $(PROM)/api/v1/targets 2>/dev/null | jq -r '[.data.activeTargets[]|select(.labels.job=="gnmic")][0].health // "none"')
	eq "prometheus target gnmic" "up" "$$health"
	eq "up{job=gnmic}" "1" "$$(prom 'up{job="gnmic"}')"
	series=$$(curl -sf --max-time 5 $(GNMIC)/metrics 2>/dev/null | grep -vc '^#' || echo 0)
	atleast "gnmic exported series" "$(EXP_SERIES_MIN)" "$$series"
	age=$$(prom 'time() - timestamp(up{job="gnmic"})')
	if [ "$$age" = "none" ]; then
	  fail "prometheus holds no samples for job gnmic"
	elif awk -v a="$$age" -v m=$(FRESH_MAX_AGE) 'BEGIN{exit !(a<=m)}'; then
	  pass "$$(printf 'newest sample is %.0fs old (max %ss)' "$$age" "$(FRESH_MAX_AGE)")"
	else
	  fail "$$(printf 'newest sample is %.0fs old (max %ss) - telemetry is stale' "$$age" "$(FRESH_MAX_AGE)")"
	fi
	eq "grafana database" "ok" "$$(curl -sf --max-time 5 $(GRAF)/api/health 2>/dev/null | jq -r '.database // "none"')"
	dash=$$(curl -sf --max-time 5 "$(GRAF)/api/search?query=Network%20Telemetry" 2>/dev/null | jq -r 'length // 0')
	atleast "grafana provisioned dashboards" "1" "$$dash"
	srcs=$$(curl -sf --max-time 5 $(LOKI)/loki/api/v1/label/source/values 2>/dev/null | jq -r '[.data[]]|length // 0')
	eq "loki log sources" "5" "$$srcs"
	summary "stack"

# -----------------------------------------------------------------------------
.PHONY: check-fabric
check-fabric:
	@$(HELPERS)
	hdr "fabric"
	for n in $(NODES); do
	  eq "$$n interfaces up" "$(EXP_UP_IFACES)" "$$(promby 'count by (source) (interface_oper_state == 1)' $$n)"
	done
	for n in $(LEAVES); do
	  eq "$$n bgp peers configured" "$(EXP_LEAF_PEERS)" "$$(promby 'network_instance_protocols_bgp_statistics_total_peers{network_instance_name="default"}' $$n)"
	  eq "$$n bgp peers established" "$(EXP_LEAF_PEERS)" "$$(promby 'network_instance_protocols_bgp_statistics_up_peers{network_instance_name="default"}' $$n)"
	  eq "$$n ipv4 active routes" "$(EXP_LEAF_ROUTES)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes{network_instance_name="default"}' $$n)"
	done
	for n in $(SPINES); do
	  eq "$$n bgp peers established" "$(EXP_SPINE_PEERS)" "$$(promby 'network_instance_protocols_bgp_statistics_up_peers{network_instance_name="default"}' $$n)"
	  eq "$$n dynamic overlay peers" "$(EXP_SPINE_DYNAMIC)" "$$(promby 'network_instance_protocols_bgp_statistics_dynamic_peers{network_instance_name="default"}' $$n)"
	  eq "$$n ipv4 active routes" "$(EXP_SPINE_ROUTES)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes{network_instance_name="default"}' $$n)"
	done
	for n in $(NODES); do
	  eq "$$n disabled bgp peers" "0" "$$(promby 'network_instance_protocols_bgp_statistics_disabled_peers{network_instance_name="default"}' $$n)"
	done
	summary "fabric"

# -----------------------------------------------------------------------------
.PHONY: check-evpn
check-evpn:
	@$(HELPERS)
	hdr "evpn / vxlan"
	prime
	macs_ready(){
	  for n in $(LEAVES); do
	    if [ "$$(promby 'network_instance_bridge_table_statistics_active_entries{network_instance_name="vrf-1"}' $$n)" != "$(EXP_MACS)" ]; then return 1; fi
	  done
	  return 0
	}
	if retry $(RETRY) macs_ready; then
	  note "bridge domain primed - all leaves reporting $(EXP_MACS) MACs"
	else
	  note "bridge domain not showing $(EXP_MACS) MACs after $(RETRY)s - reporting what is there"
	fi
	for n in $(LEAVES); do
	  eq "$$n vrf-1 oper-state up" "1" "$$(promby 'network_instance_oper_state{network_instance_name="vrf-1"}' $$n)"
	  eq "$$n vrf-1 mac entries" "$(EXP_MACS)" "$$(promby 'network_instance_bridge_table_statistics_active_entries{network_instance_name="vrf-1"}' $$n)"
	  eq "$$n ecmp routes" "$(EXP_LEAF_ECMP)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes_with_ecmp{network_instance_name="default"}' $$n)"
	  mac=$$(srl $$n 'show network-instance vrf-1 bridge-table mac-table all')
	  eq "$$n locally learnt macs" "$(EXP_LEARNT_MACS)" "$$(printf '%s' "$$mac" | awk -F: '/Total Learnt Macs/{split($$2,a," ");print a[1]}')"
	  eq "$$n evpn learnt macs" "$(EXP_EVPN_MACS)" "$$(printf '%s' "$$mac" | awk -F: '/Total Evpn Macs/{split($$2,a," ");print a[1]}')"
	  vtep=$$(srl $$n 'show tunnel-interface vxlan1 vxlan-interface 1 bridge-table unicast-destinations destination')
	  eq "$$n vxlan unicast destinations" "$(EXP_VTEPS)" "$$(printf '%s' "$$vtep" | awk '/unicast-destinations,/{print $$1}')"
	  down=$$(printf '%s' "$$vtep" | awk -F'|' '/^\| 10\./ && $$6 !~ /up/' | wc -l)
	  eq "$$n vxlan nexthops down" "0" "$$down"
	done
	for n in $(SPINES); do
	  eq "$$n ecmp routes" "$(EXP_SPINE_ECMP)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes_with_ecmp{network_instance_name="default"}' $$n)"
	done
	summary "evpn / vxlan"

# -----------------------------------------------------------------------------
.PHONY: check-dataplane
check-dataplane:
	@$(HELPERS)
	hdr "data plane"
	if ok docker exec client1 ping -c2 -W2 $(C2_IP); then pass "client1 -> client2 ipv4"; else fail "client1 -> client2 ipv4"; fi
	if ok docker exec client1 ping -c2 -W2 $(C3_IP); then pass "client1 -> client3 ipv4"; else fail "client1 -> client3 ipv4"; fi
	if ok docker exec client2 ping -c2 -W2 $(C3_IP); then pass "client2 -> client3 ipv4"; else fail "client2 -> client3 ipv4"; fi
	if ok docker exec client1 ping6 -c2 -W2 $(C2_IP6); then pass "client1 -> client2 ipv6"; else fail "client1 -> client2 ipv6"; fi
	if ok docker exec client1 ping6 -c2 -W2 $(C3_IP6); then pass "client1 -> client3 ipv6"; else fail "client1 -> client3 ipv6"; fi
	code=$$(docker exec client2 curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://$(C1_IP)/ 2>/dev/null)
	eq "client2 -> client1 http" "200" "$$code"
	for c in $(CLIENTS); do
	  n=$$(docker exec $$c sh -c 'ip -4 -o addr show dev eth1 | wc -l' 2>/dev/null)
	  eq "$$c eth1 ipv4 configured" "1" "$$n"
	  n=$$(docker exec $$c sh -c 'ip -6 -o addr show dev eth1 scope global | wc -l' 2>/dev/null)
	  eq "$$c eth1 ipv6 configured" "1" "$$n"
	done
	n=$$(docker exec client1 pgrep -c -x iperf3 2>/dev/null || echo 0)
	eq "client1 iperf3 servers listening" "2" "$$n"
	summary "data plane"

# -----------------------------------------------------------------------------
# The overlay carries 8950 bytes of IP, not the 9500 the client NIC advertises:
# VXLAN encapsulation costs 50 bytes on top of the underlay's own limit. Nothing
# on a bridged path returns "fragmentation needed", so oversized frames disappear
# without any signal to the sender - that silent drop is the interesting part.
# -----------------------------------------------------------------------------
.PHONY: check-mtu mtu-probe
check-mtu:
	@$(HELPERS)
	hdr "overlay mtu"
	# Probe every client pair, not just one. Each pair traverses a different set
	# of interfaces, so a path MTU problem can affect some pairs and not others -
	# testing a single pair will miss it.
	for pair in "client1 $(C2_IP) client2" "client1 $(C3_IP) client3" "client2 $(C3_IP) client3"; do
	  set -- $$pair
	  if ok docker exec $$1 ping -M do -c1 -W2 -s $(EXP_MTU_OK) $$2; then
	    pass "$$1 -> $$3: $(EXP_MTU_OK)-byte payload crosses (IP MTU $$(( $(EXP_MTU_OK) + 28 )))"
	  else
	    fail "$$1 -> $$3: $(EXP_MTU_OK)-byte payload dropped - path MTU is smaller than expected"
	  fi
	done
	out=$$(docker exec client1 ping -M do -c1 -W2 -s $(EXP_MTU_FAIL) $(C2_IP) 2>&1)
	if printf '%s' "$$out" | grep -q 'bytes from'; then
	  fail "$(EXP_MTU_FAIL)-byte payload got through - overlay MTU is larger than expected"
	else
	  pass "$(EXP_MTU_FAIL)-byte payload does not cross the overlay"
	fi
	if printf '%s' "$$out" | grep -qi 'frag needed\|Message too long\|Packet too big'; then
	  fail "an ICMP/local error was returned - path MTU discovery would work here"
	  note "$$(printf '%s' "$$out" | grep -i 'frag needed\|Message too long\|Packet too big' | head -1)"
	else
	  pass "oversized frames are dropped silently (no ICMP frag-needed)"
	  note "clients cannot discover this - senders must clamp to $$(( $(EXP_MTU_OK) + 28 ))"
	fi
	summary "overlay mtu"

mtu-probe:
	@$(HELPERS)
	hdr "probing client1 -> client2 path mtu"
	lo=1000; hi=9500
	if ! ok docker exec client1 ping -M do -c1 -W2 -s $$lo $(C2_IP); then
	  fail "baseline $$lo-byte ping failed - fix reachability first"; exit 1
	fi
	while [ $$((hi-lo)) -gt 1 ]; do
	  mid=$$(( (lo+hi)/2 ))
	  if ok docker exec client1 ping -M do -c1 -W2 -s $$mid $(C2_IP); then lo=$$mid; else hi=$$mid; fi
	done
	printf '  largest ICMP payload : %s\n  effective IP MTU     : %s\n  ethernet frame       : %s\n' \
	  "$$lo" "$$((lo+28))" "$$((lo+42))"
	note "expected 8922 / 8950 / 8964 on a healthy fabric"

# -----------------------------------------------------------------------------
.PHONY: check-traffic
check-traffic:
	@$(HELPERS)
	hdr "traffic"
	running=0
	for c in client2 client3; do
	  if docker exec $$c pgrep -x iperf3 >/dev/null 2>&1; then pass "generator running on $$c"; running=1
	  else fail "no generator on $$c - run 'make traffic'"; fi
	done
	if [ $$running -eq 0 ]; then summary "traffic"; fi
	above(){ awk -v a="$$(promby "$$1" "$$2")" -v b="$$3" 'BEGIN{exit !(a+0>=b+0)}'; }
	for pair in "leaf2 client2" "leaf3 client3"; do
	  set -- $$pair
	  if docker exec $$2 pgrep -x iperf3 >/dev/null 2>&1; then
	    if retry $(RETRY) above 'interface_traffic_rate_in_bps{interface_name="e1-1"}' "$$1" $(TRAFFIC_MIN_BPS); then
	      pass "$$1 e1-1 ingress $$(promby 'interface_traffic_rate_in_bps{interface_name="e1-1"}' "$$1") bps (>= $(TRAFFIC_MIN_BPS))"
	    else
	      fail "$$1 e1-1 ingress $$(promby 'interface_traffic_rate_in_bps{interface_name="e1-1"}' "$$1") bps (< $(TRAFFIC_MIN_BPS))"
	    fi
	    for u in e1-49 e1-50; do
	      v=$$(promby "interface_traffic_rate_out_bps{interface_name=\"$$u\"}" "$$1")
	      atleast "$$1 $$u egress (ecmp)" "$(TRAFFIC_UPLINK_BPS)" "$$v"
	    done
	  fi
	done
	if retry $(RETRY) above 'interface_traffic_rate_out_bps{interface_name="e1-1"}' leaf1 $(TRAFFIC_MIN_BPS); then
	  pass "leaf1 e1-1 egress $$(promby 'interface_traffic_rate_out_bps{interface_name="e1-1"}' leaf1) bps (traffic reaching client1)"
	else
	  fail "leaf1 e1-1 egress below $(TRAFFIC_MIN_BPS) bps - traffic is not reaching client1"
	fi
	for n in $(LEAVES); do
	  eq "$$n e1-1 input errors" "0" "$$(promby 'interface_statistics_in_error_packets{interface_name="e1-1"}' $$n)"
	  eq "$$n e1-1 discards" "0" "$$(promby 'interface_statistics_in_discarded_packets{interface_name="e1-1"}' $$n)"
	done
	summary "traffic"

# =============================================================================
# link failure simulation
#
# Takes one leaf-to-spine link down, checks that the failure is visible in
# prometheus (and in loki), then puts it back. The fabric is dual-homed, so the
# data plane has to survive - that is the point of the exercise.
#
#   make fail-link                      leaf1 <-> spine1 (default)
#   make fail-link FAIL_SPINE=spine2    leaf1 <-> spine2
#   make fail-link FAIL_LEAF=leaf3      leaf3 <-> spine1
#   make check-failure                  assert it shows up in the telemetry
#   make restore-link                   undo it
#
# The injection uses a plain commit rather than "commit confirmed": a pending
# confirmed commit blocks every later commit on that node with "there is a
# commit already in progress", which is a confusing state to leave a lab in.
# Rollback is explicit instead - restore-link for this change, or rollback for
# everything.
# =============================================================================
.PHONY: fail-link check-failure restore-link rollback scenario-link-failure

fail-link:
	@$(HELPERS)
	if [ -z "$(FAIL_LEAF_PORT)" ] || [ -z "$(FAIL_SPINE_PORT)" ]; then
	  fail "unknown link: FAIL_LEAF=$(FAIL_LEAF) FAIL_SPINE=$(FAIL_SPINE)"
	  note "FAIL_LEAF must be one of: $(LEAVES)"
	  note "FAIL_SPINE must be one of: $(SPINES)"
	  exit 1
	fi
	hdr "failing $(FAIL_LEAF):$(FAIL_LEAF_PORT) <-> $(FAIL_SPINE):$(FAIL_SPINE_PORT)"
	out=$$(printf 'enter candidate\nset / interface $(FAIL_LEAF_PORT) admin-state disable\ncommit now\nquit\n' | docker exec -i $(FAIL_LEAF) sr_cli 2>&1)
	if printf '%s' "$$out" | grep -q 'All changes have been committed'; then
	  pass "$(FAIL_LEAF) $(FAIL_LEAF_PORT) admin-state disable committed"
	else
	  fail "commit failed on $(FAIL_LEAF)"
	  printf '%s\n' "$$out" | sed 's/^/       /'
	  exit 1
	fi
	note "the far end $(FAIL_SPINE):$(FAIL_SPINE_PORT) loses carrier with it"
	note "verify with 'make check-failure', undo with 'make restore-link'"

check-failure:
	@$(HELPERS)
	hdr "failure signature: $(FAIL_LEAF):$(FAIL_LEAF_PORT_M) <-> $(FAIL_SPINE):$(FAIL_SPINE_PORT_M)"
	# Wait for the whole signature to settle, not just for the interfaces to go
	# down. The two ends drop within a scrape or two, but BGP withdrawal on the
	# *other* leaves lands later, and /statistics can trail /oper-state by a
	# cycle even though they share a subscription. Polling the individual
	# assertions instead would report a half-converged fabric as a failure.
	# Route counts in particular dip below their settled value: the leaf drops
	# the spine loopback when the direct session goes, then relearns it the long
	# way round via another leaf a moment later (9 -> 6 -> 7, not 9 -> 7).
	upq='network_instance_protocols_bgp_statistics_up_peers{network_instance_name="default"}'
	ecmpq='network_instance_route_table_ipv4_unicast_statistics_active_routes_with_ecmp{network_instance_name="default"}'
	rtq='network_instance_route_table_ipv4_unicast_statistics_active_routes{network_instance_name="default"}'
	ctq='increase(interface_statistics_carrier_transitions{interface_name="$(FAIL_SPINE_PORT_M)"}[10m])'
	failure_converged(){
	  [ "$$(promby 'interface_oper_state{interface_name="$(FAIL_LEAF_PORT_M)"}' $(FAIL_LEAF))" = "0" ] || return 1
	  [ "$$(promby 'interface_oper_state{interface_name="$(FAIL_SPINE_PORT_M)"}' $(FAIL_SPINE))" = "0" ] || return 1
	  [ "$$(promby "$$upq" $(FAIL_LEAF))" = "$(FAIL_EXP_LEAF_PEERS)" ] || return 1
	  [ "$$(promby "$$upq" $(FAIL_SPINE))" = "$(FAIL_EXP_SPINE_PEERS)" ] || return 1
	  [ "$$(promby "$$rtq" $(FAIL_LEAF))" = "$(FAIL_EXP_LEAF_ROUTES)" ] || return 1
	  [ "$$(promby "$$rtq" $(FAIL_SPINE))" = "$(FAIL_EXP_SPINE_ROUTES)" ] || return 1
	  [ "$$(promby "$$ecmpq" $(FAIL_LEAF))" = "$(FAIL_EXP_LEAF_ECMP)" ] || return 1
	  for n in $(LEAVES); do
	    if [ "$$n" != "$(FAIL_LEAF)" ]; then
	      [ "$$(promby "$$ecmpq" $$n)" = "$(FAIL_EXP_PEER_LEAF_ECMP)" ] || return 1
	    fi
	  done
	  awk -v a="$$(promby "$$ctq" $(FAIL_SPINE))" 'BEGIN{exit !(a+0>=0.5)}' || return 1
	  return 0
	}
	if retry $(CONVERGE) failure_converged; then
	  pass "failure signature visible in prometheus after $${SECONDS}s"
	else
	  note "signature incomplete after $(CONVERGE)s - asserting current values"
	fi
	eq "$(FAIL_LEAF) $(FAIL_LEAF_PORT_M) oper-state" "0" "$$(promby 'interface_oper_state{interface_name="$(FAIL_LEAF_PORT_M)"}' $(FAIL_LEAF))"
	eq "$(FAIL_SPINE) $(FAIL_SPINE_PORT_M) oper-state" "0" "$$(promby 'interface_oper_state{interface_name="$(FAIL_SPINE_PORT_M)"}' $(FAIL_SPINE))"
	ct=$$(promby "$$ctq" $(FAIL_SPINE))
	if awk -v a="$$ct" 'BEGIN{exit !(a+0>=0.5)}'; then
	  pass "$(FAIL_SPINE) $(FAIL_SPINE_PORT_M) carrier transitions in the last 10m: $$ct"
	else
	  fail "$(FAIL_SPINE) $(FAIL_SPINE_PORT_M) logged no carrier transition (got $$ct)"
	fi
	eq "$(FAIL_LEAF) interfaces up" "$(FAIL_EXP_IFACES)" "$$(promby 'count by (source) (interface_oper_state == 1)' $(FAIL_LEAF))"
	eq "$(FAIL_SPINE) interfaces up" "$(FAIL_EXP_IFACES)" "$$(promby 'count by (source) (interface_oper_state == 1)' $(FAIL_SPINE))"
	eq "$(FAIL_LEAF) bgp peers established" "$(FAIL_EXP_LEAF_PEERS)" "$$(promby 'network_instance_protocols_bgp_statistics_up_peers{network_instance_name="default"}' $(FAIL_LEAF))"
	eq "$(FAIL_SPINE) bgp peers established" "$(FAIL_EXP_SPINE_PEERS)" "$$(promby 'network_instance_protocols_bgp_statistics_up_peers{network_instance_name="default"}' $(FAIL_SPINE))"
	eq "$(FAIL_LEAF) ipv4 active routes" "$(FAIL_EXP_LEAF_ROUTES)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes{network_instance_name="default"}' $(FAIL_LEAF))"
	eq "$(FAIL_SPINE) ipv4 active routes" "$(FAIL_EXP_SPINE_ROUTES)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes{network_instance_name="default"}' $(FAIL_SPINE))"
	eq "$(FAIL_LEAF) ecmp routes (lost its second path)" "$(FAIL_EXP_LEAF_ECMP)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes_with_ecmp{network_instance_name="default"}' $(FAIL_LEAF))"
	for n in $(LEAVES); do
	  if [ "$$n" != "$(FAIL_LEAF)" ]; then
	    eq "$$n ecmp routes (one path to $(FAIL_LEAF) left)" "$(FAIL_EXP_PEER_LEAF_ECMP)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes_with_ecmp{network_instance_name="default"}' $$n)"
	  fi
	done
	eq "$(FAIL_SPINE) ecmp routes" "$(FAIL_EXP_SPINE_ECMP)" "$$(promby 'network_instance_route_table_ipv4_unicast_statistics_active_routes_with_ecmp{network_instance_name="default"}' $(FAIL_SPINE))"
	logs=$$(curl -sf --max-time 5 -G $(LOKI)/loki/api/v1/query_range \
	  --data-urlencode 'query={source="$(FAIL_LEAF)"} |= "$(FAIL_LEAF_PORT)"' \
	  --data-urlencode 'limit=5' 2>/dev/null | jq '[.data.result[].values[]] | length' 2>/dev/null)
	atleast "loki captured a log line naming $(FAIL_LEAF_PORT)" "1" "$${logs:-0}"
	prime
	if ok docker exec client1 ping -c2 -W2 $(C2_IP); then
	  pass "data plane survived - client1 -> client2 still reachable"
	else
	  fail "data plane broken by a single link failure - the fabric should reroute"
	fi
	summary "failure signature"

restore-link:
	@$(HELPERS)
	hdr "restoring $(FAIL_LEAF):$(FAIL_LEAF_PORT)"
	out=$$(printf 'enter candidate\nset / interface $(FAIL_LEAF_PORT) admin-state enable\ncommit now\nquit\n' | docker exec -i $(FAIL_LEAF) sr_cli 2>&1)
	if printf '%s' "$$out" | grep -q 'All changes have been committed'; then
	  pass "$(FAIL_LEAF) $(FAIL_LEAF_PORT) admin-state enable committed"
	else
	  fail "commit failed on $(FAIL_LEAF)"
	  printf '%s\n' "$$out" | sed 's/^/       /'
	  exit 1
	fi
	$(MAKE) --no-print-directory converge

# Undo everything, not just the simulated failure: every node goes back to the
# config containerlab committed at deploy time. Much faster than a redeploy,
# and the right reset between candidate attempts.
rollback:
	@$(HELPERS)
	hdr "reverting every node to checkpoint 0 (clab-initial)"
	for n in $(NODES); do
	  if srl $$n 'tools system configuration checkpoint 0 revert' | grep -q 'Reverting to checkpoint 0'; then
	    pass "$$n reverted"
	  else
	    fail "$$n could not be reverted"
	  fi
	done
	[ $$FAILS -eq 0 ] || exit $$FAILS
	$(MAKE) --no-print-directory converge

# The whole exercise end to end. Always restores, even when a check fails.
scenario-link-failure:
	@rc=0
	$(MAKE) --no-print-directory check-fabric || rc=1
	printf '\n'
	$(MAKE) --no-print-directory fail-link || exit 1
	printf '\n'
	$(MAKE) --no-print-directory check-failure || rc=1
	printf '\n'
	$(MAKE) --no-print-directory restore-link || rc=1
	printf '\n'
	$(MAKE) --no-print-directory check-fabric check-evpn || rc=1
	exit $$rc

# =============================================================================
# observed state, no assertions - use this to re-derive the baseline
# =============================================================================
.PHONY: baseline
baseline:
	@$(HELPERS)
	row(){ printf '  %-34s' "$$1"; shift; for n in "$$@"; do printf '%-10s' "$$n"; done; printf '\n'; }
	vals(){ q=$$1; shift; out=(); for n in "$$@"; do out+=("$$(promby "$$q" "$$n")"); done; printf '%s\n' "$${out[*]}"; }
	hdr "observed baseline"
	printf '  %-34s' ""; for n in $(NODES); do printf '%-10s' "$$n"; done; printf '\n'
	for spec in \
	  "interfaces up|count by (source) (interface_oper_state == 1)" \
	  "bgp peers total|network_instance_protocols_bgp_statistics_total_peers{network_instance_name=\"default\"}" \
	  "bgp peers up|network_instance_protocols_bgp_statistics_up_peers{network_instance_name=\"default\"}" \
	  "bgp peers dynamic|network_instance_protocols_bgp_statistics_dynamic_peers{network_instance_name=\"default\"}" \
	  "ipv4 active routes|network_instance_route_table_ipv4_unicast_statistics_active_routes{network_instance_name=\"default\"}" \
	  "ipv4 ecmp routes|network_instance_route_table_ipv4_unicast_statistics_active_routes_with_ecmp{network_instance_name=\"default\"}" \
	  "vrf-1 mac entries|network_instance_bridge_table_statistics_active_entries{network_instance_name=\"vrf-1\"}" \
	  "e1-1 in bps|interface_traffic_rate_in_bps{interface_name=\"e1-1\"}" \
	  "e1-1 out bps|interface_traffic_rate_out_bps{interface_name=\"e1-1\"}" ; do
	  label=$${spec%%|*}; query=$${spec#*|}
	  printf '  %-34s' "$$label"
	  for n in $(NODES); do v=$$(promby "$$query" "$$n"); printf '%-10s' "$${v/none/-}"; done
	  printf '\n'
	done
	printf '\n'
	hdr "clients"
	for c in $(CLIENTS); do
	  printf '  %-10s %s\n' "$$c" "$$(docker exec $$c sh -c 'ip -br addr show eth1' 2>/dev/null | tr -s ' ')"
	done

# =============================================================================
# vault instance lifecycle (scenario 4)
# =============================================================================
# The vault/ directory runs a single-node Vault for the scenario. TLS follows
# the problemofnetwork.com "Securing your Vault instance with TLS" post: an
# OFFLINE certstrap Infra CA (kept out of the repo, on the interviewer machine
# in ~/pon-infra-ca) signs the server cert; the host trusts the CA; Vault's own
# PKI engine is reserved for device certificates and never issues for itself.
.PHONY: vault-ca vault-tls-deploy vault-up vault-unseal vault-status vault-trust

VAULT_HOST ?= jhow@192.168.99.247
VAULT_DIR  ?= ~/git/nre-assessment/vault
CA_CN      ?= Problem Of Network Infra CA
VAULT_FQDN ?= vault.problemofnetwork.com
CA_DEPOT   ?= $(HOME)/pon-infra-ca

vault-ca:
	@$(HELPERS)
	hdr "creating offline Infra CA + Vault server cert with certstrap"
	command -v certstrap >/dev/null 2>&1 || fail "certstrap not found - go install github.com/square/certstrap@latest"
	mkdir -p $(CA_DEPOT)
	cd $(CA_DEPOT) && certstrap init --common-name "$(CA_CN)" --expires "10 years" --passphrase ""
	cd $(CA_DEPOT) && certstrap request-cert --common-name $(VAULT_FQDN) --domain $(VAULT_FQDN) --passphrase ""
	cd $(CA_DEPOT) && certstrap sign $(VAULT_FQDN) --CA "$(CA_CN)" --expires "1 year" --passphrase ""
	cd $(CA_DEPOT) && openssl verify -CAfile out/$(CA_CN).crt out/$(VAULT_FQDN).crt >/dev/null \
	  && pass "server cert verifies against $(CA_CN)" \
	  || fail "chain verification failed"
	note "CA depot: $(CA_DEPOT)/out - the CA key NEVER leaves this machine"

vault-tls-deploy:
	@$(HELPERS)
	hdr "shipping certs to $(VAULT_HOST) and trusting the CA there"
	[ -f $(CA_DEPOT)/out/$(VAULT_FQDN).crt ] || { fail "no certs in $(CA_DEPOT)/out - run make vault-ca"; exit 1; }
	scp -q $(CA_DEPOT)/out/$(VAULT_FQDN).crt  $(VAULT_HOST):$(VAULT_DIR)/certs/server.crt
	scp -q $(CA_DEPOT)/out/$(VAULT_FQDN).key  $(VAULT_HOST):$(VAULT_DIR)/certs/server.key
	scp -q "$(CA_DEPOT)/out/$(CA_CN).crt"     $(VAULT_HOST):$(VAULT_DIR)/certs/ca.crt
	ssh $(VAULT_HOST) "sudo chown 100:100 $(VAULT_DIR)/certs/server.key && sudo chmod 400 $(VAULT_DIR)/certs/server.key"
	ssh $(VAULT_HOST) "sudo cp $(VAULT_DIR)/certs/ca.crt /usr/local/share/ca-certificates/pon-infra-ca.crt && sudo update-ca-certificates"
	ssh $(VAULT_HOST) "cd $(VAULT_DIR) && sudo docker compose up -d --force-recreate"
	ssh $(VAULT_HOST) "curl -sS https://$(VAULT_FQDN):8200/v1/sys/health >/dev/null && pass 'TLS handshake with full chain validation OK' || { fail 'handshake failed - is the host CA trust updated?'; exit 1; }"
	note "vault is sealed after recreate - run: make vault-unseal VAULT_ADDR_FILE=<init json>"

vault-up:
	@$(HELPERS)
	hdr "starting the vault instance on $(VAULT_HOST)"
	ssh $(VAULT_HOST) "cd $(VAULT_DIR) && sudo docker compose up -d"
	ssh $(VAULT_HOST) "curl -s https://$(VAULT_FQDN):8200/v1/sys/health | jq -c '{initialized, sealed, version}'"

vault-unseal:
	@$(HELPERS)
	hdr "unsealing vault (reads unseal key from /tmp/vault-init.json on the host)"
	ssh $(VAULT_HOST) 'export VAULT_ADDR=https://$(VAULT_FQDN):8200; \
	  KEY=$$(jq -r ".unseal_keys_b64[0]" /tmp/vault-init.json); \
	  [ "$$KEY" != "null" ] || { echo "no /tmp/vault-init.json on $(VAULT_HOST)"; exit 1; }; \
	  vault operator unseal "$$KEY" 2>&1 | grep -E "Sealed"'

vault-status:
	@$(HELPERS)
	hdr "vault status over fully-validated TLS"
	ssh $(VAULT_HOST) 'export VAULT_ADDR=https://$(VAULT_FQDN):8200; vault status; \
	  openssl s_client -brief -connect $(VAULT_FQDN):8200 </dev/null 2>&1 | grep -E "Verification|Peer certificate"'

vault-trust:
	@$(HELPERS)
	hdr "trusting the Infra CA on THIS mac (for the vault UI in a browser)"
	[ -f "$(CA_DEPOT)/out/$(CA_CN).crt" ] || { fail "no CA cert at $(CA_DEPOT)/out/$(CA_CN).crt"; exit 1; }
	sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$(CA_DEPOT)/out/$(CA_CN).crt"
	pass "$(CA_CN) trusted in the macOS System keychain"
