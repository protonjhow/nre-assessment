# Scenario 4 — Live agentic test

This scenario runs live in a session with an interviewer, not as take-home work. You
will be given a shell on our shared test host, with a running EVPN/VXLAN fabric of
five SRLinux nodes and a Vault instance at `https://vault.problemofnetwork.com:8200`.

## Time budget

You have **60 minutes** with the environment, then a 30-minute debrief. The
debrief is a conversation about how you worked, not a test of the result.
Finishing the rotation within the hour is a strong signal, but it isn't
expected of everyone. A well-reasoned partial run, with a sound plan, honest
evidence and a clear account of what burned and why, is worth more than a
hasty finish.

## The task

> You have been asked to rotate the certificates for the JSON-RPC server on the
> SRLinux estate provided.
>
> Work with Lumo in OpenCode to write a script that will issue new certificates
> for each of the SRLinux devices in the environment from the provided vault
> instance. You will be provided with an administrator token — 4 uses: one for
> `lookup-self` (your budget check), then 3 to work with. Refusals count too.
>
> Use your admin token to establish a limited-scope access to the PKI endpoint
> that provides only the access you need for the task of cert management, then
> complete the rotation with that access.
>
> A note from the team: the token is tighter than it looks — every
> authenticated request counts, refusals included, so what it refuses, it
> refuses at a price worth understanding before you spend. Where your experience
> of Vault tells you what should happen, this instance may disagree. Verify
> before you build.
>
> Whatever you build must leave the JSON-RPC service demonstrably serving the new
> certificates, and you should be able to show the evidence you planned from —
> not just the result.

## What you get

* A shell on the shared host. The lab is already deployed and healthy.
* Vault at `https://vault.problemofnetwork.com:8200`, pre-staged with a PKI
  intermediate at mount **`pki_int`** and the issuing role **`problemofnetwork-dot-com`**
  — read the role's constraints before you use it; do not assume them. KV v2 is
  mounted at `network-automation` if you want to stash issued material.
* **Access to an administrator Vault token.** Run `scenario4-vault-auth` in your
  shell to load it into your session's environment (`VAULT_TOKEN`). The token
  itself is never displayed; treat that helper as the only sanctioned way to
  use it. You get **4 uses: 3 to work with, after 1 for `lookup-self`**.
  Checking your budget is expected, not wasted. Every authenticated request
  counts, including refusals.
* OpenCode with a Lumo token, provided the same way. Start OpenCode yourself.

## Ground rules

* Treat this environment as production, and consider proper security a
  requirement at all times.
* The lab is yours to break. `make rollback` resets every device in about 70
  seconds.
* You may use any documentation, search, or AI assistance — it is the point of
  this exercise.

## Deliverable

A working rotation. There is no written report. The debrief reviews how you
worked: what you directed, what you checked, what you challenged, and what you
changed as you went. Completing within the 60 minutes is a strong signal, but
the conversation weighs method over completion.
