#!/usr/bin/env bash
# Create and seal everything the LiteLLM deploy needs. Run once, with kubectl access to the cluster
# (kubeseal only fetches the public certificate), from the root of this repo, then commit the result.
#
#   - flux/apps/litellm-secrets.sealedsecret.yaml    generated passwords/keys + the provider keys
#   - flux/apps/authentik-oidc-clients.sealedsecret.yaml   gains LITELLM_OIDC_CLIENT_SECRET (merged in
#                                                    without touching the existing keys)
#
# ANTHROPIC_API_KEY and MTPLX_API_KEY are read from the environment, or prompted for. Re-running makes a
# new LITELLM_SALT_KEY and Postgres password, which breaks an existing database: first install only.
set -euo pipefail
cd "$(dirname "$0")/.."

out=flux/apps/litellm-secrets.sealedsecret.yaml
[ ! -e "$out" ] || { echo "$out exists; refusing to replace the salt key and DB password" >&2; exit 1; }

seal() { kubeseal --controller-namespace flux-system --controller-name sealed-secrets-controller --format yaml "$@"; }
umask 077
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT

anthropic=${ANTHROPIC_API_KEY:-}
[ -n "$anthropic" ] || { read -r -s -p "ANTHROPIC_API_KEY: " anthropic; echo; }
mtplx=${MTPLX_API_KEY:-}
[ -n "$mtplx" ] || { read -r -s -p "API key for the mtplx server on jonathans-mac-studio: " mtplx; echo; }
[ -n "$anthropic" ] && [ -n "$mtplx" ] || { echo "both keys are required" >&2; exit 1; }

pg=$(openssl rand -hex 24)
oidc=$(openssl rand -hex 32)
cat > "$tmp" <<ENV
POSTGRES_PASSWORD=$pg
DATABASE_URL=postgresql://litellm:$pg@litellm-postgres.litellm.svc.cluster.local:5432/litellm
LITELLM_MASTER_KEY=sk-$(openssl rand -hex 32)
LITELLM_SALT_KEY=sk-$(openssl rand -hex 32)
ANTHROPIC_API_KEY=$anthropic
MTPLX_API_KEY=$mtplx
GENERIC_CLIENT_SECRET=$oidc
ENV
kubectl create secret generic litellm-secrets -n litellm --from-env-file="$tmp" --dry-run=client -o yaml \
  | seal > "$out"

printf 'LITELLM_OIDC_CLIENT_SECRET=%s\n' "$oidc" > "$tmp"
kubectl create secret generic authentik-oidc-clients -n authentik --from-env-file="$tmp" --dry-run=client -o yaml \
  | seal --merge-into flux/apps/authentik-oidc-clients.sealedsecret.yaml

echo "Sealed. Review 'git status', commit both files, and push."
