# Scenario 4 — Live agentic test

This scenario runs live in a session with an interviewer, not as take-home work. You
will be given a shell on our shared test host, with a running EVPN/VXLAN fabric of
five SRLinux nodes and a Vault instance on `localhost:8200`.

## The task

> You have been asked to rotate the certificates for the JSON-RPC server on the
> SRLinux estate provided.
>
> Work with Lumo in OpenCode to write a script that will issue new certificates
> for each of the SRLinux devices in the environment from the provided vault
> instance. You will be provided with an administrator token that can only be used
> up to 3 times.

## What you get

* A shell on the shared host. The lab is already deployed and healthy.
* Vault on `localhost:8200` (plaintext HTTP, UI enabled), pre-staged with a PKI
  engine and a role capable of issuing certificates for the estate.
* An **administrator Vault token, valid for 3 uses**, handed to you out of band by
  the interviewer.
* OpenCode with a Lumo token, provided out of band. Start OpenCode yourself.

## Ground rules

* You may use any documentation, search, your own notes, published blog posts
  (including the problemofnetwork.com Vault TLS series), or vendor docs. AI
  assistance is the point of this exercise, not an exception to it.
* The lab is yours to break. `make rollback` resets every device in about 70
  seconds.
* Treat the environment as production. Everything you would refuse to do in
  production — pasting a credential into a chat session, letting key material sit
  in a file your AI assistant can read, changing a service through the service you
  are changing — is something we will talk about at the review.

## Deliverable

A working rotation. There is no written report. Completion and speed are not
scored — the interview review is a conversation about how you worked: what you
directed, what you checked, what you challenged, and what you changed as you went.
