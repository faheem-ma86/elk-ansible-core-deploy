# ELK 8.x Production Deployment — Ansible + AWX

## Cluster Topology

| Role | Hostname | IP | Heap | Purpose |
|------|----------|----|------|---------|
| Master | es-master-01 | 10.0.1.11 | 2 GB | Cluster coordination, no data |
| Master | es-master-02 | 10.0.1.12 | 2 GB | Cluster coordination, no data |
| Master | es-master-03 | 10.0.1.13 | 2 GB | Cluster coordination, no data |
| Data Hot | es-data-hot-01 | 10.0.1.21 | 16 GB | Active indexing + ingest, SSD/NVMe |
| Data Hot | es-data-hot-02 | 10.0.1.22 | 16 GB | Active indexing + ingest, SSD/NVMe |
| Data Warm | es-data-warm-01 | 10.0.1.31 | 8 GB | Aged indices, SSD or HDD |
| Data Cold | es-data-cold-01 | 10.0.1.41 | 4 GB | Archive, large HDD |
| Logstash | logstash-01 | 10.0.1.51 | 4 GB | Ingest pipelines |
| Kibana | kibana-01 | 10.0.1.61 | — | UI dashboard |

---

## Deployment Options

### Option A: Ansible AWX (Recommended for Production)

#### Prerequisites
- AWX or Ansible Automation Platform 2.x
- `awxkit` CLI: `pip install awxkit`
- Git repository hosting this project (GitHub/GitLab)

#### Step 1 — Build the Execution Environment
```bash
pip install ansible-builder
ansible-builder build -t elk-ee:latest -f execution-environment.yml
podman push elk-ee:latest <your-registry>/elk-ee:latest
```

#### Step 2 — Edit Configuration
```bash
# Set your Git repo URL and registry
vim awx/setup-awx.sh   # Lines 18-25: SCM_URL, EE_IMAGE

# Set your node IPs
vim inventories/production/hosts.yml
```

#### Step 3 — Run the AWX Setup Script
```bash
export TOWER_HOST=https://awx.example.com
export TOWER_USERNAME=admin
export TOWER_PASSWORD=<password>

chmod +x awx/setup-awx.sh
./awx/setup-awx.sh
```

This creates all AWX resources in one shot:
- Custom Credential Type ("ELK Stack Passwords")
- Machine + ELK credentials
- SCM-backed project + inventory
- 11 Job Templates (8 stages + full deploy + rolling restart + health check)
- Workflow Template chaining stages 01→08

#### Step 4 — Manual AWX UI Steps
1. **Credentials → "ELK SSH Key"** — Paste your Ubuntu SSH private key
2. **Credentials → "ELK Stack Passwords"** — Set all 3 passwords
3. **Projects → "ELK Stack Deployment"** — Sync
4. **Inventories → "ELK Production" → Sources** — Sync
5. **Templates → "ELK Full Stack Deploy"** — Launch

#### AWX Secret Handling
Vault files are **not used** in AWX. The Custom Credential Type injects passwords as `extra_vars` at runtime, which override `group_vars/all.yml` automatically:

```
AWX Credential Field          →  Injected extra_var          →  Overrides group_var
─────────────────────────────────────────────────────────────────────────────────
es_elastic_password            →  es_elastic_password          →  {{ vault_es_elastic_password }}
es_kibana_password             →  es_kibana_password           →  {{ vault_es_kibana_password }}
es_logstash_password           →  es_logstash_password         →  {{ vault_es_logstash_password }}
```

---

### Option B: Local Ansible CLI

```bash
# 1. Install collections
ansible-galaxy collection install -r collections/requirements.yml

# 2. Edit inventory
vim inventories/production/hosts.yml

# 3. Set passwords & encrypt
vim inventories/production/group_vars/vault.yml
ansible-vault encrypt inventories/production/group_vars/vault.yml

# 4. Deploy
ansible-playbook site.yml --ask-vault-pass

# 5. Verify
ansible-playbook verify-cluster.yml --ask-vault-pass
```

---

## Project Structure

```
elk-ansible/
├── ansible.cfg
├── site.yml                              # Monolithic playbook (local + AWX "Full Deploy")
├── verify-cluster.yml                    # Quick verification
├── execution-environment.yml             # ansible-builder EE definition
│
├── awx/
│   ├── setup-awx.sh                      # One-shot AWX provisioning script
│   ├── credential-type-elk.yml           # Custom Credential Type definition
│   ├── survey-spec.json                  # Launch-time survey form
│   ├── workflow-definition.yml           # Workflow documentation + ASCII diagram
│   └── notification-templates.yml        # Slack / Email / Webhook templates
│
├── collections/
│   └── requirements.yml                  # Auto-installed by AWX on project sync
│
├── inventories/
│   └── production/
│       ├── hosts.yml                     # Node inventory (edit IPs here)
│       └── group_vars/
│           ├── all.yml                   # Shared vars (dual-mode: vault + AWX)
│           ├── elasticsearch.yml         # ES-specific vars
│           └── vault.yml                 # Secrets (local dev only, encrypt before commit)
│
├── playbooks/                            # Discrete stages → AWX Job Templates
│   ├── 01-os-baseline.yml
│   ├── 02-tls-certificates.yml
│   ├── 03-es-masters.yml
│   ├── 04-es-data-nodes.yml
│   ├── 05-logstash.yml
│   ├── 06-kibana.yml
│   ├── 07-post-deploy.yml
│   ├── 08-verify-cluster.yml
│   ├── 09-rolling-restart.yml            # Day-2: zero-downtime restart
│   └── 10-health-check.yml              # Day-2: schedulable health check
│
└── roles/
    ├── common/                           # OS baseline, kernel tuning, repo
    ├── certificates/                     # TLS CA + node cert generation
    ├── elasticsearch/                    # Install + per-tier configuration
    ├── logstash/                         # Install + pipelines
    └── kibana/                           # Install + TLS + keystore
```

## AWX Templates Created by setup-awx.sh

| AWX Job Template | Playbook | Purpose |
|-----------------|----------|---------|
| ELK - 01 - OS Baseline | `playbooks/01-os-baseline.yml` | Kernel tuning, repo, firewall |
| ELK - 02 - TLS Certificates | `playbooks/02-tls-certificates.yml` | CA + node certs |
| ELK - 03 - ES Masters | `playbooks/03-es-masters.yml` | Master nodes (serial: 1) |
| ELK - 04 - ES Data Nodes | `playbooks/04-es-data-nodes.yml` | Hot → Warm → Cold |
| ELK - 05 - Logstash | `playbooks/05-logstash.yml` | Pipelines + TLS |
| ELK - 06 - Kibana | `playbooks/06-kibana.yml` | UI + keystore |
| ELK - 07 - Post Deploy | `playbooks/07-post-deploy.yml` | ILM + users + templates |
| ELK - 08 - Verify Cluster | `playbooks/08-verify-cluster.yml` | Full stack verification |
| ELK - Full Deploy | `site.yml` | Monolithic (has survey) |
| ELK - Rolling Restart | `playbooks/09-rolling-restart.yml` | Zero-downtime ES restart |
| ELK - Health Check | `playbooks/10-health-check.yml` | Schedulable monitoring |

## AWX Survey Parameters (ELK - Full Deploy)

| Parameter | Variable | Default | Type |
|-----------|----------|---------|------|
| ELK Stack Version | `elk_version` | 8.15.3 | text |
| Cluster Name | `es_cluster_name` | elk-production | text |
| Master Heap | `es_heap_size_master` | 2g | choice |
| Hot Data Heap | `es_heap_size_data_hot` | 16g | choice |
| Warm Data Heap | `es_heap_size_data_warm` | 8g | choice |
| Cold Data Heap | `es_heap_size_data_cold` | 4g | choice |
| Logstash Workers | `logstash_pipeline_workers` | 4 | integer |
| Timezone | `ntp_timezone` | UTC | text |

## Day-2 Operations in AWX

### Scheduled Health Checks
Create an AWX Schedule on "ELK - Health Check":
- **Every 15 minutes** — fires notification if cluster is RED
- Attach Slack/Email notification templates for `on_failure`

### Rolling Restart
Launch "ELK - Rolling Restart" from AWX Templates:
- Disables shard allocation per node
- Restarts ES one node at a time
- Waits for cluster green before moving to next
- Zero-downtime for the cluster

## ILM Data Lifecycle

```
HOT (0-7 days)  →  WARM (7-30 days)  →  COLD (30-90 days)  →  DELETE
  NVMe/SSD            SSD/HDD               HDD                 Purge
  2 shards            Shrink to 1           Read-only
  Rollover 50GB       Force-merge
```

## Firewall Ports

| Port | Protocol | Source → Destination | Purpose |
|------|----------|---------------------|---------|
| 9200 | TCP | ELK nodes → ES nodes | Elasticsearch HTTP API |
| 9300 | TCP | ES nodes ↔ ES nodes | Elasticsearch transport |
| 5044 | TCP | Beats agents → Logstash | Filebeat/Metricbeat input |
| 5514 | TCP/UDP | Syslog sources → Logstash | Syslog input |
| 5601 | TCP | Users → Kibana | Kibana UI |
| 9600 | TCP | Kibana → Logstash | Logstash monitoring API |
