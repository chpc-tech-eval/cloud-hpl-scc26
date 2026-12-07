#!/usr/bin/env bash
# RUN ON: WORKSTATION (repo root). Replaces the placeholder model key with a random one
# and seals it twice: for Hermes (acp-model) and for the model server (llm-api-key).
#   usage: bash week4/scripts/make-model-key.sh ~/.config/scc26-secrets/sealed-secrets.cert
set -euo pipefail
CERT="${1:?path to the sealed-secrets public cert}"
PRIV="$HOME/.config/scc26-secrets/acp"
[ -d "$PRIV" ] || { echo "run make-acp-secrets.sh first"; exit 1; }
[ -f gitops/applications/kustomization.yaml ] || { echo "run from the repo root"; exit 1; }
umask 077
python3 -c 'import secrets;print(secrets.token_urlsafe(32))' > "$PRIV/model-api-key"
mk() { # out name namespace key
  python3 - "$1" "$2" "$3" "$4" "$PRIV/model-api-key" <<'PY'
import base64, sys, pathlib
out, name, ns, key, src = sys.argv[1:]
val = pathlib.Path(src).read_text().strip().encode()
pathlib.Path(out).write_text("\n".join(["apiVersion: v1", "kind: Secret", "type: Opaque",
    "metadata:", f"  name: {name}", f"  namespace: {ns}", "data:",
    f"  {key}: {base64.b64encode(val).decode()}"]) + "\n")
PY
}
mk "$PRIV/acp-model.yaml" acp-model agent-control-plane ACP_MODEL_API_KEY
mk "$PRIV/llm-api-key.yaml" llm-api-key model-serving api-key
kubeseal --cert "$CERT" --format yaml < "$PRIV/acp-model.yaml" > gitops/resources/agent-control-plane/acp-model-sealed.yaml
kubeseal --cert "$CERT" --format yaml < "$PRIV/llm-api-key.yaml" > gitops/resources/model-serving/llm-api-key-sealed.yaml
for f in gitops/resources/agent-control-plane/acp-model-sealed.yaml gitops/resources/model-serving/llm-api-key-sealed.yaml; do
  grep -q "^kind: SealedSecret" "$f" || { echo "ERROR: $f is not a SealedSecret"; exit 1; }
done
echo "OK: model key rotated and sealed for Hermes + model server (plaintext only in $PRIV)."
