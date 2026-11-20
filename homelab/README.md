# Homelab fork of Securo

This fork is upstream [securo-finance/securo](https://github.com/securo-finance/securo)
plus a few homelab commits on the **`homelab`** branch:

| Commit | What | Drop it when |
|---|---|---|
| `feat(currencies): add Bangladeshi Taka` | BDT (৳) in the backend currency list, the frontend picker and formatting (narrow symbols) | upstream ships BDT |
| `feat(fx): fall back to free FX sources` | `FallbackFxRateProvider`: OpenExchangeRates if a key is set, else open.er-api.com / currency-api | upstream gets a key-less FX source |
| `ci: homelab images` | this folder + `.github/workflows/homelab-images.yml` | never |

`main` mirrors upstream and is never committed to. Every push to `homelab`
builds `ghcr.io/mdifte/securo-backend:homelab` and `securo-frontend:homelab`
(also tagged `homelab-<short sha>` for pinning/rollback).

## Updating to a new Securo release

On a PC with this repo cloned (remotes: `origin` = this fork, `upstream` = securo-finance):

```bash
git fetch upstream --tags
git checkout homelab
git rebase --onto vX.Y.Z $(git merge-base homelab upstream/main) homelab   # replay the homelab commits on the new release
# fix any conflicts, then
git push --force-with-lease origin homelab
```

Wait for the **Homelab images** workflow to go green (Actions tab), then on the server:

```bash
~/securo-homelab/update.sh
```

`update.sh` backs up the database and volumes, pulls the new images, dry-runs
the migrations on a copy of the backup, and only then recreates the stack,
checking that account/transaction counts and the transaction total are
unchanged. Backups live in `~/securo-backups/<timestamp>` (last 10 kept).

## Rolling back

```bash
~/securo-homelab/restore.sh ~/securo-backups/<timestamp>
```

then pin the images in the Portainer stack to the matching
`:rollback-<timestamp>` (local) or `:homelab-<sha>` (GHCR) tag and redeploy.

## Secrets

The Portainer stack (with `SECRET_KEY`, DB password, MCP JWT secret) lives
only in Portainer. Never commit a compose file with real values here: this
repository is public.
