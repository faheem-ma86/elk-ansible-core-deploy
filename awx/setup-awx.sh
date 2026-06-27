#!/usr/bin/env bash
# ============================================================================
# AWX Resource Provisioning Script
# ============================================================================
# Prerequisites:
#   pip install awxkit
#   export TOWER_HOST=https://awx.example.com
#   export TOWER_USERNAME=admin
#   export TOWER_PASSWORD=<password>
#   (or) export TOWER_OAUTH_TOKEN=<token>
#
# Usage:
#   chmod +x awx/setup-awx.sh
#   ./awx/setup-awx.sh
# ============================================================================

set -euo pipefail

# --- Configuration (EDIT THESE) ---
ORG="Default"
PROJECT_NAME="ELK Stack Deployment"
SCM_URL="https://github.com/<org>/elk-ansible.git"   # ← CHANGE
SCM_BRANCH="main"
INVENTORY_NAME="ELK Production"
EE_NAME="ELK Execution Environment"
EE_IMAGE="<registry>/elk-ee:latest"                   # ← CHANGE
CREDENTIAL_SSH="ELK SSH Key"
CREDENTIAL_ELK="ELK Stack Passwords"
WORKFLOW_NAME="ELK Full Stack Deploy"

# Colors
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info()  { echo -e "${GREEN}[✓]${NC} $*"; }
warn()  { echo -e "${YELLOW}[!]${NC} $*"; }
step()  { echo -e "\n${GREEN}[$1/9]${NC} $2"; }

echo "============================================"
echo " AWX Resource Setup — ELK Stack"
echo "============================================"

# -------------------------------------------------------
# 1. Execution Environment
# -------------------------------------------------------
step 1 "Creating Execution Environment..."
awx execution_environments create \
  --name "${EE_NAME}" \
  --image "${EE_IMAGE}" \
  --pull "missing" \
  --description "Custom EE with ansible.posix, community.general, cryptography" \
  2>/dev/null && info "Created." || warn "Already exists, skipping."

# -------------------------------------------------------
# 2. Custom Credential Type
# -------------------------------------------------------
step 2 "Creating Custom Credential Type..."

# Write inputs and injectors to temp files to avoid stdin collision
INPUTS_FILE=$(mktemp)
INJECTORS_FILE=$(mktemp)
trap 'rm -f ${INPUTS_FILE} ${INJECTORS_FILE}' EXIT

cat > "${INPUTS_FILE}" << 'INPUTS_JSON'
{
  "fields": [
    {"id": "es_elastic_password",  "type": "string", "label": "Elastic Superuser Password",  "secret": true, "help_text": "Password for the elastic superuser account"},
    {"id": "es_kibana_password",   "type": "string", "label": "Kibana System Password",      "secret": true, "help_text": "Password for the kibana_system service account"},
    {"id": "es_logstash_password", "type": "string", "label": "Logstash System Password",    "secret": true, "help_text": "Password for the logstash_internal service account"}
  ],
  "required": ["es_elastic_password", "es_kibana_password", "es_logstash_password"]
}
INPUTS_JSON

cat > "${INJECTORS_FILE}" << 'INJECTORS_JSON'
{
  "extra_vars": {
    "es_elastic_password":  "{{ es_elastic_password }}",
    "es_kibana_password":   "{{ es_kibana_password }}",
    "es_logstash_password": "{{ es_logstash_password }}"
  }
}
INJECTORS_JSON

awx credential_types create \
  --name "ELK Stack Passwords" \
  --kind "cloud" \
  --inputs @"${INPUTS_FILE}" \
  --injectors @"${INJECTORS_FILE}" \
  2>/dev/null && info "Created." || warn "Already exists, skipping."

# -------------------------------------------------------
# 3. Credentials
# -------------------------------------------------------
step 3 "Creating Credentials..."

awx credentials create \
  --name "${CREDENTIAL_SSH}" \
  --organization "${ORG}" \
  --credential_type "Machine" \
  --inputs '{"username": "ubuntu"}' \
  2>/dev/null && info "SSH credential created." || warn "SSH credential exists."

echo "  → Set the private key in AWX UI: Credentials → '${CREDENTIAL_SSH}' → Edit"

awx credentials create \
  --name "${CREDENTIAL_ELK}" \
  --organization "${ORG}" \
  --credential_type "ELK Stack Passwords" \
  --inputs '{"es_elastic_password": "CHANGE_IN_UI", "es_kibana_password": "CHANGE_IN_UI", "es_logstash_password": "CHANGE_IN_UI"}' \
  2>/dev/null && info "ELK credential created." || warn "ELK credential exists."

echo "  → Set passwords in AWX UI: Credentials → '${CREDENTIAL_ELK}' → Edit"

# -------------------------------------------------------
# 4. Project (SCM)
# -------------------------------------------------------
step 4 "Creating Project..."
awx projects create \
  --name "${PROJECT_NAME}" \
  --organization "${ORG}" \
  --scm_type "git" \
  --scm_url "${SCM_URL}" \
  --scm_branch "${SCM_BRANCH}" \
  --scm_update_on_launch true \
  --default_environment "${EE_NAME}" \
  --description "ELK 8.x Ansible deployment — tiered data architecture" \
  2>/dev/null && info "Created." || warn "Already exists."

echo "  → Syncing project..."
awx projects update "${PROJECT_NAME}" --wait 2>/dev/null || warn "Sync may require manual trigger."

# -------------------------------------------------------
# 5. Inventory (SCM-sourced)
# -------------------------------------------------------
step 5 "Creating Inventory..."
awx inventory create \
  --name "${INVENTORY_NAME}" \
  --organization "${ORG}" \
  --description "ELK 8.x cluster nodes (SCM-sourced)" \
  2>/dev/null && info "Created." || warn "Already exists."

awx inventory_sources create \
  --name "elk-hosts-from-scm" \
  --inventory "${INVENTORY_NAME}" \
  --source "scm" \
  --source_project "${PROJECT_NAME}" \
  --source_path "inventories/production/hosts.yml" \
  --update_on_project_update true \
  --overwrite true \
  --overwrite_vars true \
  2>/dev/null && info "Inventory source created." || warn "Inventory source exists."

# -------------------------------------------------------
# 6. Job Templates
# -------------------------------------------------------
step 6 "Creating Job Templates..."

declare -a JT_ORDER=(
  "ELK - 01 - OS Baseline"
  "ELK - 02 - TLS Certificates"
  "ELK - 03 - ES Masters"
  "ELK - 04 - ES Data Nodes"
  "ELK - 05 - Logstash"
  "ELK - 06 - Kibana"
  "ELK - 07 - Post Deploy"
  "ELK - 08 - Verify Cluster"
  "ELK - Full Deploy"
  "ELK - Rolling Restart"
  "ELK - Health Check"
)

declare -A JT_PLAYBOOKS=(
  ["ELK - 01 - OS Baseline"]="playbooks/01-os-baseline.yml"
  ["ELK - 02 - TLS Certificates"]="playbooks/02-tls-certificates.yml"
  ["ELK - 03 - ES Masters"]="playbooks/03-es-masters.yml"
  ["ELK - 04 - ES Data Nodes"]="playbooks/04-es-data-nodes.yml"
  ["ELK - 05 - Logstash"]="playbooks/05-logstash.yml"
  ["ELK - 06 - Kibana"]="playbooks/06-kibana.yml"
  ["ELK - 07 - Post Deploy"]="playbooks/07-post-deploy.yml"
  ["ELK - 08 - Verify Cluster"]="playbooks/08-verify-cluster.yml"
  ["ELK - Full Deploy"]="site.yml"
  ["ELK - Rolling Restart"]="playbooks/09-rolling-restart.yml"
  ["ELK - Health Check"]="playbooks/10-health-check.yml"
)

for JT_NAME in "${JT_ORDER[@]}"; do
  PLAYBOOK="${JT_PLAYBOOKS[$JT_NAME]}"
  echo "  → ${JT_NAME} (${PLAYBOOK})"
  awx job_templates create \
    --name "${JT_NAME}" \
    --project "${PROJECT_NAME}" \
    --playbook "${PLAYBOOK}" \
    --inventory "${INVENTORY_NAME}" \
    --execution_environment "${EE_NAME}" \
    --become_enabled true \
    --ask_variables_on_launch true \
    --description "ELK deployment — ${PLAYBOOK}" \
    2>/dev/null || true

  # Attach both credentials
  awx job_templates associate "${JT_NAME}" --credential "${CREDENTIAL_SSH}" 2>/dev/null || true
  awx job_templates associate "${JT_NAME}" --credential "${CREDENTIAL_ELK}" 2>/dev/null || true
done
info "All job templates created."

# -------------------------------------------------------
# 7. Survey on Full Deploy template
# -------------------------------------------------------
step 7 "Attaching survey to 'ELK - Full Deploy'..."
awx job_templates survey "ELK - Full Deploy" --spec @awx/survey-spec.json 2>/dev/null || true
awx job_templates modify "ELK - Full Deploy" --survey_enabled true 2>/dev/null || true
info "Survey attached."

# -------------------------------------------------------
# 8. Workflow Template
# -------------------------------------------------------
step 8 "Creating Workflow Template..."
awx workflow_job_templates create \
  --name "${WORKFLOW_NAME}" \
  --organization "${ORG}" \
  --inventory "${INVENTORY_NAME}" \
  --survey_enabled false \
  --allow_simultaneous false \
  --ask_variables_on_launch true \
  --description "Full ELK 8.x deployment — 8 sequential stages with failure gates" \
  2>/dev/null && info "Created." || warn "Already exists."

# Build the workflow chain: 01→02→03→04→05→06→07→08
echo "  → Building workflow node chain..."

PREV_NODE=""
for JT_NAME in "${JT_ORDER[@]}"; do
  # Skip the monolithic "Full Deploy" — it's not part of the workflow
  [[ "${JT_NAME}" == "ELK - Full Deploy" ]] && continue

  NODE_ID=$(awx workflow_job_template_nodes create \
    --workflow_job_template "${WORKFLOW_NAME}" \
    --unified_job_template "${JT_NAME}" \
    -f json 2>/dev/null | python3 -c "import sys,json; print(json.load(sys.stdin)['id'])" 2>/dev/null || echo "")

  if [[ -z "${NODE_ID}" ]]; then
    warn "Could not create node for '${JT_NAME}' — may already exist. Configure manually."
    break
  fi

  echo "    Node ${NODE_ID}: ${JT_NAME}"

  if [[ -n "${PREV_NODE}" ]]; then
    awx workflow_job_template_nodes add_success_node "${PREV_NODE}" "${NODE_ID}" 2>/dev/null || true
  fi

  PREV_NODE="${NODE_ID}"
done

info "Workflow chain: 01→02→03→04→05→06→07→08"

# -------------------------------------------------------
# 9. Attach notifications (optional)
# -------------------------------------------------------
step 9 "Notification templates..."
warn "Slack/Email/Webhook notifications are defined in awx/notification-templates.yml"
warn "Create them manually in AWX UI: Administration → Notification Templates"

echo ""
echo "============================================"
echo " AWX Setup Complete"
echo "============================================"
echo ""
echo " MANUAL STEPS REMAINING:"
echo ""
echo "  1. SSH Private Key:"
echo "     AWX UI → Credentials → '${CREDENTIAL_SSH}'"
echo "     → Edit → paste your Ubuntu SSH private key"
echo ""
echo "  2. ELK Passwords:"
echo "     AWX UI → Credentials → '${CREDENTIAL_ELK}'"
echo "     → Edit → set all 3 passwords"
echo ""
echo "  3. SCM URL:"
echo "     If not set: edit SCM_URL at top of this script"
echo ""
echo "  4. Custom Execution Environment:"
echo "     ansible-builder build -t elk-ee:latest -f execution-environment.yml"
echo "     podman push elk-ee:latest ${EE_IMAGE}"
echo ""
echo "  5. Sync & Launch:"
echo "     Projects → '${PROJECT_NAME}' → Sync"
echo "     Inventories → '${INVENTORY_NAME}' → Sources → Sync"
echo "     Templates → '${WORKFLOW_NAME}' → Launch"
echo ""
echo "============================================"
