# Vault instance

A single-node HashiCorp Vault (file storage, UI enabled, plaintext HTTP on
`localhost:8200`) used by assessment scenario 4 for certificate issuance against
the SRLinux estate.

> This is a lab instance for a hiring exercise. It is **not** a production
> pattern: file storage and a single Shamir share exist to keep the scenario
> self-contained. The TLS posture, however, is real: the listener presents a
> certificate from an offline Infra CA and clients validate the full chain —
> no `-k`, no `VAULT_SKIP_VERIFY`.

## Run it

TLS follows the [Securing your Vault instance with TLS](https://www.problemofnetwork.com/posts/securing-your-vault-instance-with-tls/)
post: an **offline certstrap Infra CA** (created on the interviewer machine, not
in the repo or on the Vault host) signs the listener certificate, and client
hosts trust the CA. On a fresh machine:

```bash
make vault-ca           # certstrap CA + server cert into ~/pon-infra-ca (Mac only)
make vault-tls-deploy   # ship certs to VAULT_HOST, trust CA there, recreate + verify
make vault-unseal       # recreate seals vault - unseal from /tmp/vault-init.json
make vault-status       # status + openssl verification: 'Verification: OK'
```

`VAULT_HOST` (default `jhow@192.168.99.247`) and `CA_DEPOT` (default
`~/pon-infra-ca`) are overridable. On the mac you want the browser UI from,
`make vault-trust` adds the CA to the System keychain.

Then the instance lifecycle is plain docker compose:

```bash
cd vault && docker compose up -d
```

First boot initialises a fresh instance backed by `vault/file/`. Capture the
init JSON (unseal keys + root token) — `vault-unseal` expects it at
`/tmp/vault-init.json` on the host. Restarting the container re-seals Vault,
which is the expected behaviour of the file backend + Shamir seal.

Stop with `docker compose down` — the storage directory `vault/file/` persists
the instance between runs, which is what you want once the scenario PKI is
staged. Wipe it (`rm -rf vault/file`) only if you want a completely fresh
initialisation.

## What's in here

| Path | Purpose |
| --- | --- |
| `docker-compose.yaml` | The Vault service definition — TLS-enabled per the [Securing your Vault instance with TLS](https://www.problemofnetwork.com/posts/securing-your-vault-instance-with-tls/) post: `VAULT_ADDR` https, `VAULT_CACERT`, the `certs/` volume and the `extra_hosts` loopback for the in-container CLI |
| `config/config.hcl` | Server config: file storage, UI on, TLS listener on `[::]:8200` with `server.crt`/`server.key` from `certs/` |
| `certs/` | `server.crt` + `server.key` (the Vault listener certificate, signed by the offline **Problem Of Network Infra CA**) and `ca.crt` (the CA cert, trusted by hosts via `update-ca-certificates`). Gitignored — certs are produced by `make vault-ca` / `make vault-tls-deploy` and the CA key never leaves the machine that ran certstrap. This Infra CA is *only* for Vault's own listener; the device-issuing PKI lives inside Vault's `pki_int` mount and is a completely separate authority. |
| `ansible/` | Ansible working examples for reading and writing KV secrets over the HTTP API (`test-uri.yml`) and via the `community.hashi_vault` lookup (`test-module.yml`), with connection settings in `group_vars/all.yml` |

Scenario 4 uses this instance for certificate issuance against the SRLinux
estate. The interviewer-side pre-staging is not distributed with the lab; a
candidate only receives the brief.
