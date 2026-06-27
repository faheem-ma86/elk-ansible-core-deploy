# ELK 8.x Production Deployment - Ansible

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

## Minimum Hardware Recommendations

| Role | vCPU | RAM | Storage |
|------|------|-----|---------|
| Master | 4 | 8 GB | 50 GB SSD |
| Data Hot | 8 | 32 GB | 500 GB+ NVMe/SSD |
| Data Warm | 4 | 16 GB | 1 TB+ SSD/HDD |
| Data Cold | 2 | 8 GB | 2 TB+ HDD |
| Logstash | 4 | 8 GB | 50 GB SSD |
| Kibana | 2 | 4 GB | 50 GB SSD |

## Prerequisites

1. Ubuntu 24.04 LTS on all nodes
2. SSH key-based access from the Ansible controller to all nodes
3. `sudo` privileges on all nodes (passwordless preferred)
4. Network connectivity between all nodes on required ports
5. Ansible 2.15+ with collections:
   ```bash
   ansible-galaxy collection install ansible.posix community.general
   ```

## Quick Start

```bash
# 1. Clone this repo
git clone <repo-url> elk-ansible && cd elk-ansible

# 2. Edit inventory with your IPs
vim inventories/production/hosts.yml

# 3. Set passwords (then encrypt)
vim inventories/production/group_vars/vault.yml
ansible-vault encrypt inventories/production/group_vars/vault.yml

# 4. Test connectivity
ansible -i inventories/production/hosts.yml elk -m ping

# 5. Deploy
ansible-playbook site.yml --ask-vault-pass

# 6. Verify
ansible-playbook verify-cluster.yml --ask-vault-pass
```

## Directory Structure

```
elk-ansible/
├── ansible.cfg
├── site.yml                          # Main playbook
├── verify-cluster.yml                # Post-deploy verification
├── inventories/
│   └── production/
│       ├── hosts.yml                 # Inventory (edit IPs here)
│       └── group_vars/
│           ├── all.yml               # Shared variables
│           ├── elasticsearch.yml     # ES group vars
│           └── vault.yml             # Secrets (encrypt this)
└── roles/
    ├── common/                       # OS baseline, kernel tuning, repo
    │   ├── defaults/main.yml
    │   ├── tasks/main.yml
    │   ├── handlers/main.yml
    │   └── templates/
    │       ├── hosts.j2
    │       └── elasticsearch-limits.conf.j2
    ├── certificates/                 # TLS cert generation + distribution
    │   ├── defaults/main.yml
    │   ├── tasks/main.yml
    │   └── templates/
    │       └── instances.yml.j2
    ├── elasticsearch/                # ES install + per-tier config
    │   ├── defaults/main.yml
    │   ├── vars/main.yml
    │   ├── tasks/main.yml
    │   ├── handlers/main.yml
    │   └── templates/
    │       ├── elasticsearch.yml.j2
    │       └── jvm.options.j2
    ├── logstash/                     # Logstash + pipelines
    │   ├── defaults/main.yml
    │   ├── tasks/main.yml
    │   ├── handlers/main.yml
    │   └── templates/
    │       ├── logstash.yml.j2
    │       ├── jvm.options.j2
    │       ├── pipelines.yml.j2
    │       ├── main-pipeline.conf.j2
    │       └── syslog-pipeline.conf.j2
    └── kibana/                       # Kibana + TLS
        ├── defaults/main.yml
        ├── tasks/main.yml
        ├── handlers/main.yml
        └── templates/
            └── kibana.yml.j2
```

## ILM Data Lifecycle

```
HOT (0-7 days)  →  WARM (7-30 days)  →  COLD (30-90 days)  →  DELETE
  NVMe/SSD            SSD/HDD               HDD                 Purge
  2 shards            Shrink to 1           Frozen read-only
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

## Post-Deployment

### Access Kibana
```
https://<kibana-ip>:5601
Username: elastic
Password: <vault_es_elastic_password>
```

### Test Elasticsearch API
```bash
curl -k -u elastic:<password> https://<master-ip>:9200/_cluster/health?pretty
curl -k -u elastic:<password> https://<master-ip>:9200/_cat/nodes?v
curl -k -u elastic:<password> https://<master-ip>:9200/_cat/nodeattrs?v&h=node,attr,value
```

### Configure Filebeat Agents
```yaml
# /etc/filebeat/filebeat.yml on log sources
output.logstash:
  hosts: ["10.0.1.51:5044"]
  ssl.certificate_authorities: ["/etc/filebeat/ca.crt"]
```

## Scaling

- **Add more hot nodes**: Add hosts under `es_data_hot` in inventory, re-run playbook
- **Add more warm/cold nodes**: Same pattern under respective groups
- **Horizontal Logstash**: Add hosts under `logstash`, put a load balancer in front

## Maintenance Playbooks (TODO)

- `rolling-restart.yml` — Zero-downtime ES restart
- `upgrade-elk.yml` — Version upgrade with rolling strategy
- `backup-snapshot.yml` — Register snapshot repository and schedule
