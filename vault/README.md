# Vault instance

A single-node HashiCorp Vault (file storage, UI enabled, plaintext HTTP on
`localhost:8200`) used by assessment scenario 4 for certificate issuance against
the SRLinux estate.

> This is a lab instance for a hiring exercise. It is **not** a production
> pattern: file storage, no TLS on the listener, and a single Shamir share all
> exist to keep the scenario self-contained.

## Run it

```bash
cd vault
docker compose up -d
```

First boot initialises and unseals a fresh instance backed by `vault/file/`.
Capture the initial root token from the logs (`docker logs vault 2>&1 | grep
'Initial Root Token' -A1`), or set it aside for the interviewer pre-staging
steps. Restarting the container keeps the same storage, so the token survives
restarts.

Stop with `docker compose down` — the storage directory `vault/file/` persists
the instance between runs, which is what you want once the scenario PKI is
staged. Wipe it (`rm -rf vault/file`) only if you want a completely fresh
initialisation.

## What's in here

| Path | Purpose |
| --- | --- |
| `docker-compose.yaml` | The Vault service definition (image `hashicorp/vault`, port 8200, `IPC_LOCK`) |
| `config/config.hcl` | Server config: file storage, UI on, listener on `[::]:8200` with TLS disabled |
| `ansible/` | Ansible working examples for reading and writing KV secrets over the HTTP API (`test-uri.yml`) and via the `community.hashi_vault` lookup (`test-module.yml`), with connection settings in `group_vars/all.yml` |

Scenario 4 uses this instance for certificate issuance against the SRLinux
estate. The interviewer-side pre-staging (PKI role, KV mount, and the restricted
admin token) is described in `assessment/interviewer/scenario-4-agentic.md`,
which is not distributed with the lab.
