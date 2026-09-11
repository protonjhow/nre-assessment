# Proton NRE Assessment

Welcome, and thank you for taking the time.

This repository is the first practical stage of our hiring process for the Network Reliability Engineer
role (see [`job-description.md`](job-description.md)). It gives you a real, running EVPN/VXLAN
fabric with a real telemetry stack attached, and asks you to do a piece of work on it that looks
like the work we actually do.

We are not looking for a perfect answer. We are looking at how you approach an unfamiliar network,
what you choose to verify, how you structure a change, and whether you can explain your reasoning
afterwards. Partial work you can defend beats a complete answer you cannot.

## Credit and thanks

The lab itself — the topology, the fabric configuration, the gNMIc/Prometheus/Grafana/Loki stack and
the Grafana dashboards — is the work of the very smart and good looking **Nokia SR Linux team** and 
the containerlab community, published as [srl-labs/srl-telemetry-lab](https://github.com/srl-labs/srl-telemetry-lab) 
under the BSD 3-Clause licence.

It is an excellent piece of open-source engineering and it saved us building an entire fabric from
scratch just to ask you a question. Our thanks to Roman Dodin and everyone who contributed to it. If
you find the lab useful beyond this assessment, go and star the upstream repository.

Their original documentation is preserved verbatim as
[`ORIGINAL-README.md`](ORIGINAL-README.md) — it is the reference for the topology, credentials,
access details and telemetry stack, and you should read it. Our additions are the `Makefile`
validation harness and the [`assessment/`](assessment/) directory.

## Setting up your working copy

Take this repository as a **tarball** rather than forking or cloning it, so that your work lives in
your own namespace with its own clean history, and we can review it as a normal pull request.

### 1. Download and extract it

On GitHub, use **Code → Download ZIP**, or grab the tarball directly:

```bash
curl -L https://github.com/protonjhow/nre-assessment/archive/refs/heads/main.tar.gz \
  | tar -xz --strip-components=1 --one-top-level=nre-assessment
cd nre-assessment
```

### 2. Make it a git repository

```bash
git init -b main
git add -A
git commit -m "Initial import of Proton NRE assessment lab"
```

### 3. Create a **private** repository under your own GitHub account

With the [GitHub CLI](https://cli.github.com/):

```bash
gh repo create nre-assessment --private --source=. --remote=origin --push
```

Or through the web UI:

1. Go to <https://github.com/new>.
2. Name it `nre-assessment`, set the visibility to **Private**, and do **not** initialise it with a
   README, `.gitignore` or licence.
3. Create the repository, then push your local copy:

   ```bash
   git remote add origin git@github.com:<your-handle>/nre-assessment.git
   git push -u origin main
   ```

**Please keep the repository private.** The lab is public, but your solution should not be — other
candidates are given the same two scenarios.

### 4. Invite us as a collaborator

Add the GitHub user **`protonjhow`** with write access, so we can see your branch and comment on
your pull request.

```bash
gh api --method PUT repos/<your-handle>/nre-assessment/collaborators/protonjhow -f permission=write
```

Or through the web UI: **Settings → Collaborators → Add people →** `protonjhow` **→ Write**.

Do this at the start, not at the end — if the invite is missing when the clock runs out, we cannot
see your work.

## Choose one scenario

There are two briefs in [`assessment/briefs/`](assessment/briefs/). **Pick only one.** They are weighted
equally; choose the one that better shows what you are good at.

| | Scenario | In short |
| --- | --- | --- |
| **1** | [Network as a service: tenant provisioning](assessment/briefs/scenario-1-automation.md) | Write a tool that provisions and tears down an isolated L2 EVPN tenant across all three leaves over gNMI or JSON-RPC — idempotent, validating, and safe to fail halfway. A coding and automation exercise. |
| **2** | [Closing a telemetry gap: per-neighbour BGP visibility](assessment/briefs/scenario-2-telemetry.md) | The stack can tell you a leaf lost a BGP session but not *which* one. Collect per-neighbour state, get it into Prometheus usefully, add Alertmanager and a rule that survives a reconvergence, and prove it fires. An observability and operations exercise. |

Read the brief you choose in full — each one states its own deliverables and how to demonstrate it
working.

## How to work, and what to deliver

* **Time:** you have **three days** from receiving this repository. The work itself is scoped at
  **around three hours**; each brief gives its own estimate. If you run out of time, stop and write
  down what you would have done next — we would rather see that than an unexplained gap.
* **Branch:** do your work on a branch off `main`, not on `main` itself.
* **Commit often**, in small reviewable steps with meaningful messages. The shape of your history is
  part of what we look at — it tells us how you work, not just what you produced.
* **Deliverable:** an **open pull request** (a merge request, in GitLab terms) from your branch into
  `main` on your own repository. Leave it open — do not merge it. Its description should be the
  summary you would give a colleague picking up the change.
* **Use whatever tooling you like** — documentation, search, AI assistants. We use them too. The only
  requirement is that you can explain and defend every line at the review.

## The lab and the Makefile

The lab runs under [containerlab](https://containerlab.dev) and needs Docker, `containerlab`,
`curl`, `jq` and `awk`. Run `make` on its own for the full list of targets. The essentials:

**Lifecycle**

```bash
make deploy      # containerlab deploy --reconfigure
make status      # container and endpoint overview (grafana, prometheus, loki, gnmic)
make destroy     # tear the lab down
```

**Validation** — `make check` asserts the whole lab against a known baseline and exits non-zero if
anything is off. It is a smoke test after `make deploy`, and it is also how we will grade a fabric
you have changed.

| Target | Asserts |
| --- | --- |
| `make check` | everything below, in the right order |
| `make check-stack` | all 13 containers up, gNMIc exporting, Prometheus fresh, Grafana provisioned, Loki receiving |
| `make check-fabric` | interfaces up, BGP session counts, IPv4 route counts |
| `make check-evpn` | `vrf-1` up, MAC table, VXLAN destinations, ECMP |
| `make check-dataplane` | client reachability over IPv4, IPv6 and HTTP |
| `make check-mtu` | end-to-end MTU behaviour across the overlay |
| `make check-traffic` | traffic on the access ports, spread over both uplinks, no errors |

**Traffic** — `make traffic` starts iperf3 between the client pairs, `make traffic-stop` stops it,
`make traffic-status` shows what is running.

**Breaking things on purpose**

```bash
make fail-link       # disable a leaf uplink (FAIL_LEAF=leaf1 FAIL_SPINE=spine1 by default)
make check-failure   # assert the failure signature reached prometheus and loki
make restore-link    # re-enable it and wait for convergence
make rollback        # revert every device to its deploy-time config - the general reset
make scenario-link-failure   # the whole exercise end to end, always restores
```

`make rollback` is the right way to reset between attempts: about 70s, against roughly two minutes
for a full redeploy.

**Investigating** — `make baseline` prints observed values without asserting, `make converge` polls
until the fabric is back at baseline instead of you guessing a `sleep`, `make prime` repopulates the
MAC table, `make mtu-probe` binary-searches the real path MTU.

Every expectation is an overridable variable, so if your work legitimately changes the target state
you can still grade against it:

```bash
make check EXP_LEAF_PEERS=3 EXP_LEAF_ROUTES=7
```

**Two timing characteristics worth knowing before you write any check or alert threshold:**

1. A 5s gNMI sample interval plus a 5s Prometheus scrape means a change takes **10-15s** to become
   visible. `make converge` exists for this.
2. MACs age out of the bridge table after **300s**, so an idle lab correctly ends up with an empty
   `mac-vrf` and no EVPN type-2 routes. Prime it yourself with `make prime` before asserting on MAC
   counts.

[`ORIGINAL-README.md`](ORIGINAL-README.md) has the full detail on the topology, the credentials and
the telemetry pipeline.

## The review

Once your pull request is open, we will meet to go through it together — roughly an hour, walking
your changes, running what you built, and talking about the decisions behind it: what you chose,
what you rejected, what you would do differently with more time, and what you would want in place
before this ran in production.

It is a conversation between engineers about a piece of work, not an exam. Come ready to disagree
with us.

Good luck — we are looking forward to seeing what you do with it.
