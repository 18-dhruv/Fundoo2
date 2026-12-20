#!/usr/bin/env bash
# Interactive: asks for the Postgres and SMTP passwords on the VM, so they are typed only here.
#   sudo PG_HOST=<server>.postgres.database.azure.com PG_USER=<admin> bash set-secrets.sh
# Creates/updates:
#   * k8s secret fundoo/fundoo-secrets (connection strings, JWT key, SMTP, Google SSO placeholders)
#   * Jenkins credential "azure-pg" (via /etc/jenkins-casc.env, applied on Jenkins restart)
#   * k8s secret fundoo/signoz-backend (where the in-cluster OpenTelemetry Collector sends telemetry)
#   * k8s secret fundoo/adx-backend (optional: also export telemetry to Azure Data Explorer)
# Re-run any time to change values; the JWT signing key and internal secret are kept.
# Only (re)point telemetry at SigNoz, without touching the other secrets:
#   sudo SIGNOZ_ONLY=1 bash set-secrets.sh
# Only turn the Azure Data Explorer export on, change it, or turn it off ("off" at the first prompt):
#   sudo ADX_ONLY=1 bash set-secrets.sh
set -euo pipefail
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

# SigNoz backend for deploy/k8s/30-observability.yaml. Not a password, but environment-specific, so it
# lives in a secret next to the others instead of in Git.
#   separate SigNoz VM : <private-ip>:4317, insecure=true, no key
#   SigNoz Cloud       : ingest.<region>.signoz.cloud:443, insecure=false, ingestion key
set_signoz() {
  local cur; cur=$(kubectl -n fundoo get secret signoz-backend -o 'jsonpath={.data.SIGNOZ_OTLP_ENDPOINT}' 2>/dev/null | base64 -d 2>/dev/null || true)
  read -rp  "SigNoz OTLP gRPC endpoint host:port [${cur:-skip}]: " SIGNOZ_EP; SIGNOZ_EP=${SIGNOZ_EP:-$cur}
  [ -n "$SIGNOZ_EP" ] || { echo "SigNoz endpoint not set; telemetry stays in the collector (dropped)."; return 0; }
  read -rp  "Plain-text connection (private network, no TLS)? [Y/n]: " SIGNOZ_PLAIN
  case "${SIGNOZ_PLAIN:-y}" in [Nn]*) SIGNOZ_INSECURE=false;; *) SIGNOZ_INSECURE=true;; esac
  read -rsp "SigNoz ingestion key (SigNoz Cloud only, blank for self-hosted): " SIGNOZ_KEY; echo
  kubectl create namespace fundoo --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n fundoo create secret generic signoz-backend \
    --from-literal=SIGNOZ_OTLP_ENDPOINT="$SIGNOZ_EP" \
    --from-literal=SIGNOZ_INSECURE="$SIGNOZ_INSECURE" \
    --from-literal=SIGNOZ_INGESTION_KEY="$SIGNOZ_KEY" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n fundoo rollout restart deployment otel-collector >/dev/null 2>&1 || true
  echo "k8s secret signoz-backend updated (collector restarting)"
}

# Azure Data Explorer as a second telemetry backend (long-term retention + KQL), next to SigNoz.
# Needs: an ADX cluster and database with the tables from deploy/observability/adx/setup.kql, and an
# Entra app (service principal) with the "Database Ingestor" role on that database. See
# deploy/observability/README.md. Blank keeps the current value; "off" removes the export.
adx_get() { kubectl -n fundoo get secret adx-backend -o "jsonpath={.data.$1}" 2>/dev/null | base64 -d 2>/dev/null || true; }
set_adx() {
  local cur_uri cur_db cur_tenant cur_client cur_secret
  cur_uri=$(adx_get ADX_CLUSTER_URI); cur_db=$(adx_get ADX_DATABASE)
  cur_tenant=$(adx_get ADX_TENANT_ID); cur_client=$(adx_get ADX_CLIENT_ID); cur_secret=$(adx_get ADX_CLIENT_SECRET)
  read -rp "ADX cluster URI, e.g. https://<name>.<region>.kusto.windows.net (\"off\" to disable) [${cur_uri:-skip}]: " ADX_URI
  if [ "$ADX_URI" = off ]; then
    kubectl -n fundoo delete secret adx-backend --ignore-not-found >/dev/null
    kubectl -n fundoo rollout restart deployment otel-collector >/dev/null 2>&1 || true
    echo "ADX export disabled (collector restarting)"; return 0
  fi
  ADX_URI=${ADX_URI:-$cur_uri}
  [ -n "$ADX_URI" ] || { echo "ADX not configured; telemetry goes to SigNoz only."; return 0; }
  case "$ADX_URI" in https://*) ;; *) echo "ADX cluster URI must start with https://"; return 1;; esac
  read -rp  "ADX database [${cur_db:-fundoo_telemetry}]: " ADX_DB; ADX_DB=${ADX_DB:-${cur_db:-fundoo_telemetry}}
  read -rp  "Entra tenant ID [${cur_tenant:-}]: " ADX_TENANT; ADX_TENANT=${ADX_TENANT:-$cur_tenant}
  read -rp  "Entra app (client) ID [${cur_client:-}]: " ADX_CLIENT; ADX_CLIENT=${ADX_CLIENT:-$cur_client}
  read -rsp "Entra app client secret (blank keeps the current one): " ADX_SECRET; echo
  ADX_SECRET=${ADX_SECRET:-$cur_secret}
  [ -n "$ADX_TENANT" ] && [ -n "$ADX_CLIENT" ] && [ -n "$ADX_SECRET" ] \
    || { echo "Tenant ID, client ID and client secret are all required"; return 1; }
  kubectl create namespace fundoo --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n fundoo create secret generic adx-backend \
    --from-literal=TELEMETRY_EXPORTERS="[otlp/signoz, azuredataexplorer]" \
    --from-literal=ADX_CLUSTER_URI="$ADX_URI" \
    --from-literal=ADX_DATABASE="$ADX_DB" \
    --from-literal=ADX_TENANT_ID="$ADX_TENANT" \
    --from-literal=ADX_CLIENT_ID="$ADX_CLIENT" \
    --from-literal=ADX_CLIENT_SECRET="$ADX_SECRET" \
    --dry-run=client -o yaml | kubectl apply -f - >/dev/null
  kubectl -n fundoo rollout restart deployment otel-collector >/dev/null 2>&1 || true
  echo "k8s secret adx-backend updated (collector restarting; check: kubectl -n fundoo logs deploy/otel-collector)"
}

if [ "${SIGNOZ_ONLY:-}" = 1 ]; then set_signoz; exit 0; fi
if [ "${ADX_ONLY:-}" = 1 ]; then set_adx; exit 0; fi

: "${PG_HOST:?PG_HOST is required}" "${PG_USER:?PG_USER is required}"

read -rsp "Postgres password for $PG_USER: " PG_PASS; echo
case "$PG_PASS" in *"'"*) echo "Password must not contain a single quote"; exit 1;; esac
read -rp  "SMTP host [smtp.gmail.com]: " SMTP_HOST; SMTP_HOST=${SMTP_HOST:-smtp.gmail.com}
read -rp  "SMTP port [587]: " SMTP_PORT; SMTP_PORT=${SMTP_PORT:-587}
read -rp  "SMTP username (e.g. you@gmail.com): " SMTP_USER
read -rsp "SMTP password (Gmail: an App Password): " SMTP_PASS; echo
read -rp  "Sender email [$SMTP_USER]: " SMTP_FROM; SMTP_FROM=${SMTP_FROM:-$SMTP_USER}

echo "Checking Postgres and creating databases if missing..."
for db in fundoo_users fundoo_notes; do
  docker run --rm -e PGPASSWORD="$PG_PASS" -e PGSSLMODE=require postgres:16-alpine \
    psql -h "$PG_HOST" -U "$PG_USER" -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='$db'" | grep -q 1 \
  || docker run --rm -e PGPASSWORD="$PG_PASS" -e PGSSLMODE=require postgres:16-alpine \
    psql -h "$PG_HOST" -U "$PG_USER" -d postgres -c "CREATE DATABASE $db"
done
echo "Postgres OK (fundoo_users, fundoo_notes)"

keep() { kubectl -n fundoo get secret fundoo-secrets -o "jsonpath={.data.$1}" 2>/dev/null | base64 -d 2>/dev/null || true; }
JWT=$(keep Jwt__SigningKey);               JWT=${JWT:-$(openssl rand -base64 48)}
INTERNAL=$(keep InternalService__SharedSecret); INTERNAL=${INTERNAL:-$(openssl rand -base64 48)}

CS="Host=$PG_HOST;Port=5432;Username=$PG_USER;Password='$PG_PASS';Ssl Mode=Require"
kubectl create namespace fundoo --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n fundoo create secret generic fundoo-secrets \
  --from-literal=ConnectionStrings__UserDb="$CS;Database=fundoo_users" \
  --from-literal=ConnectionStrings__NotesDb="$CS;Database=fundoo_notes" \
  --from-literal=Jwt__SigningKey="$JWT" \
  --from-literal=InternalService__SharedSecret="$INTERNAL" \
  --from-literal=EmailSettings__Host="$SMTP_HOST" --from-literal=EmailSettings__Port="$SMTP_PORT" \
  --from-literal=EmailSettings__SenderEmail="$SMTP_FROM" --from-literal=EmailSettings__SenderName=Fundoo \
  --from-literal=EmailSettings__Username="$SMTP_USER" --from-literal=EmailSettings__Password="$SMTP_PASS" \
  --from-literal=Authentication__Google__ClientId= --from-literal=Authentication__Google__ClientSecret= \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null
echo "k8s secret fundoo-secrets updated"

# Jenkins "azure-pg" credential (JCasC reads it from this env file at startup).
if [ -f /etc/jenkins-casc.env ]; then
  grep -v '^PG_PASS=\|^PG_USER=' /etc/jenkins-casc.env > /etc/jenkins-casc.env.new
  printf 'PG_USER=%s\nPG_PASS=%s\n' "$PG_USER" "$PG_PASS" >> /etc/jenkins-casc.env.new
  install -m 600 -o root -g root /etc/jenkins-casc.env.new /etc/jenkins-casc.env && rm /etc/jenkins-casc.env.new
  systemctl restart jenkins
  echo "Jenkins credential azure-pg updated (Jenkins restarting)"
fi

set_signoz
set_adx

# Restart running services so they pick up the new secret (no-op before the first deploy).
kubectl -n fundoo rollout restart deployment user-api notes-api notification-api >/dev/null 2>&1 || true
echo "Done."
