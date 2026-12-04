#!/usr/bin/env bash
# RUN ON: WORKSTATION (from the repo root)
# Generates the ACP credentials in a private folder OUTSIDE Git, then seals them
# with the cluster's public Sealed Secrets certificate. Only SealedSecrets land in Git.
#   usage: week4/scripts/make-acp-secrets.sh ~/.config/scc26-secrets/<team>-sealed-secrets.cert
set -euo pipefail
CERT="${1:?path to the sealed-secrets public cert}"
[ -f "$CERT" ] || { echo "cert not found: $CERT"; exit 1; }
command -v kubeseal >/dev/null || { echo "kubeseal missing"; exit 1; }
[ -f gitops/applications/kustomization.yaml ] || { echo "run from the repo root"; exit 1; }
PRIV="$HOME/.config/scc26-secrets/acp"
OUT=gitops/resources/agent-control-plane
# Refuse to regenerate: PostgreSQL keeps the FIRST passwords it was initialised with.
if [ -e "$PRIV" ] || [ -e "$OUT/acp-db-owner-sealed.yaml" ]; then
  echo "ACP secrets already exist ($PRIV or sealed files). Not regenerating."; exit 1
fi
umask 077; mkdir -p "$PRIV"
pw() { python3 -c 'import secrets;print(secrets.token_urlsafe(36))'; }
OWNER=$(pw); APP=$(pw)
HOST="agent-control-plane-postgres.agent-control-plane.svc.cluster.local:5432/agent_control_plane"
openssl genpkey -algorithm ED25519 -out "$PRIV/acp-signing-private.pem"
openssl pkey -in "$PRIV/acp-signing-private.pem" -pubout -out "$PRIV/acp-signing-public.pem"
# Placeholder until the instructor provides the approved model endpoint and key.
echo "placeholder-no-approved-endpoint" > "$PRIV/model-api-key"

secret() { # name namespace key=literal-or-@file ...   (pure Python, no kubectl needed)
  python3 - "$PRIV/$1.yaml" "$@" <<'PY'
import base64, sys, pathlib
out, name, ns, *pairs = sys.argv[1:]
lines = ["apiVersion: v1", "kind: Secret", "type: Opaque",
         "metadata:", f"  name: {name}", f"  namespace: {ns}", "data:"]
for pair in pairs:
    key, val = pair.split("=", 1)
    raw = pathlib.Path(val[1:]).read_bytes() if val.startswith("@") else val.encode()
    lines.append(f"  {key}: {base64.b64encode(raw).decode()}")
pathlib.Path(out).write_text("\n".join(lines) + "\n")
PY
}
secret acp-db-owner agent-control-plane \
  "POSTGRES_PASSWORD=$OWNER" "ACP_MIGRATION_DATABASE_URL=postgresql://acp_owner:$OWNER@$HOST"
secret acp-db-app agent-control-plane \
  "ACP_APP_PASSWORD=$APP" "ACP_DATABASE_URL=postgresql://acp_app:$APP@$HOST"
secret acp-verification agent-control-plane "public.pem=@$PRIV/acp-signing-public.pem"
secret acp-model agent-control-plane "ACP_MODEL_API_KEY=@$PRIV/model-api-key"
# The PRIVATE signing key belongs to the Student Platform side only, never to ACP.
secret acp-signing student-platform "private.pem=@$PRIV/acp-signing-private.pem"

for n in acp-db-owner acp-db-app acp-verification acp-model; do
  kubeseal --cert "$CERT" --format yaml < "$PRIV/$n.yaml" > "$OUT/$n-sealed.yaml"
done
kubeseal --cert "$CERT" --format yaml < "$PRIV/acp-signing.yaml" \
  > gitops/resources/student-platform/acp-signing-sealed.yaml
for f in $OUT/*-sealed.yaml gitops/resources/student-platform/acp-signing-sealed.yaml; do
  grep -q "^kind: SealedSecret" "$f" || { echo "ERROR: $f is not a SealedSecret"; exit 1; }
done
echo "OK: 5 SealedSecrets written. Plaintext stays in $PRIV (mode 700) - never commit it."
