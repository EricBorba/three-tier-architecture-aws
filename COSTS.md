# Cost Analysis

> All prices are based on **eu-central-1 (Frankfurt)** on-demand rates as of May 2026.  
> Data transfer costs assume low-to-moderate traffic (~10 GB/month egress).  
> This is a development/bootcamp deployment — see scaling projections for production sizing.

---

## Monthly Cost Breakdown

### Compute — EC2 (Application Tier)

| Resource | Count | Spec | Unit Price | Monthly Cost |
|----------|-------|------|-----------|-------------|
| app-server-1a-1/2/3 | 3 | t3.micro (eu-central-1a) | $0.0114/hr | ~$24.97 |
| app-server-1b-1/2/3 | 3 | t3.micro (eu-central-1b) | $0.0114/hr | ~$24.97 |
| **App tier subtotal** | **6** | | | **~$49.94** |

### Compute — EC2 (Data Tier)

| Resource | Count | Spec | Unit Price | Monthly Cost |
|----------|-------|------|-----------|-------------|
| data-server-1a | 1 | t3.micro (eu-central-1a) | $0.0114/hr | ~$8.32 |
| data-server-1b | 1 | t3.micro (eu-central-1b) | $0.0114/hr | ~$8.32 |
| **Data tier subtotal** | **2** | | | **~$16.64** |

### Networking — NAT Gateways

| Resource | Count | Unit Price | Monthly Cost |
|----------|-------|-----------|-------------|
| NAT Gateway hours | 2 | $0.048/hr each | ~$70.08 |
| NAT Gateway data processed | ~10 GB | $0.048/GB | ~$0.48 |
| **NAT Gateway subtotal** | | | **~$70.56** |

> NAT Gateways are the single largest cost driver in this architecture.

### Networking — Application Load Balancer

| Resource | Unit Price | Monthly Cost |
|----------|-----------|-------------|
| ALB-hours (1 ALB) | $0.0252/hr | ~$18.39 |
| LCU (Load Balancer Capacity Units) | ~$0.008/LCU-hr (estimated 1 LCU) | ~$5.76 |
| **ALB subtotal** | | **~$24.15** |

### Elastic IP Addresses

| Resource | Count | Unit Price | Monthly Cost |
|----------|-------|-----------|-------------|
| EIPs in use (attached to NAT GWs) | 2 | $0.00/hr (free while attached) | $0.00 |
| Additional unattached EIPs | 2 | $0.005/hr | ~$7.30 |
| **EIP subtotal** | | | **~$7.30** |

> Unattached EIPs incur charges. These should be released when not in use.

### Storage — EBS

| Resource | Count | Spec | Unit Price | Monthly Cost |
|----------|-------|------|-----------|-------------|
| Root volumes (gp3, ~8 GB each) | 8 | 8 GB gp3 | $0.0952/GB | ~$6.09 |
| **EBS subtotal** | | | **~$6.09** |

### Observability — CloudWatch

| Resource | Usage | Unit Price | Monthly Cost |
|----------|-------|-----------|-------------|
| Custom metrics (dashboard widgets) | ~10 metrics | $0.30/metric/month | ~$3.00 |
| Log ingestion (VPC Flow Logs) | ~5 GB/month | $0.57/GB | ~$2.85 |
| Log storage | ~5 GB stored | $0.03/GB | ~$0.15 |
| Dashboard | 1 | $3.00/month | $3.00 |
| **CloudWatch subtotal** | | | **~$9.00** |

### Data Transfer

| Resource | Usage | Unit Price | Monthly Cost |
|----------|-------|-----------|-------------|
| Data out to internet | ~10 GB | $0.09/GB | ~$0.90 |
| Intra-AZ (ALB to instances) | Free | — | $0.00 |
| Cross-AZ (minimal) | ~1 GB | $0.01/GB | ~$0.01 |
| **Data transfer subtotal** | | | **~$0.91** |

---

## Total Monthly Estimate

| Category | Monthly Cost |
|----------|-------------|
| EC2 — Application Tier (6 × t3.micro) | ~$49.94 |
| EC2 — Data Tier (2 × t3.micro) | ~$16.64 |
| NAT Gateways (2) | ~$70.56 |
| Application Load Balancer | ~$24.15 |
| Elastic IPs (unattached) | ~$7.30 |
| EBS Storage | ~$6.09 |
| CloudWatch | ~$9.00 |
| Data Transfer | ~$0.91 |
| **TOTAL** | **~$184.59/month** |

---

## Budget Alerts

An AWS Budget named **"bg first project"** is configured to monitor monthly spend and send alerts at three thresholds:

| Alert | Condition | Threshold |
|-------|-----------|-----------|
| Early warning | Actual cost > 50% | $75.00 |
| Approaching limit | Actual cost > 80% | $120.00 |
| Over budget | Actual cost > 100% | $150.00 |

**Budget details:**
- Budget amount: $150.00/month (slightly below expected spend — set as an early warning)
- Period: Monthly, starting 2026-05-01
- May 2026 forecasted: ~$172 (114% of budget — expected, driven by continuous NAT Gateway costs)
- All three alert thresholds currently: **Not exceeded**

---

## Cost Allocation Tags

Two tag keys are activated for cost allocation in AWS Cost Explorer:

| Tag Key | Status | Applied To |
|---------|--------|-----------|
| `Name` | Active | All named resources |
| `Tier` | Active | Subnets, EC2 instances (presentation / app / data) |

With `Tier` as a cost allocation tag, AWS Cost Explorer can show spend broken down by architectural layer — allowing you to see what percentage of the bill belongs to the application tier vs. networking vs. data tier without manually mapping resource IDs.

---

## Cost Optimization Strategies

### 1. Release Unattached Elastic IPs  ✅ Low effort, immediate savings

Unattached EIPs cost ~$3.65/month each. Two unattached EIPs cost ~$7.30/month. Release them immediately.

**Savings: ~$7.30/month**

### 2. Use Reserved Instances (1-year commitment)

For a stable workload, converting the 8 t3.micro On-Demand instances to 1-year Reserved Instances (no upfront) saves ~38%.

| On-Demand | Reserved 1yr | Savings |
|-----------|-------------|---------|
| ~$66.58 | ~$41.28 | ~$25.30/month |

**Savings: ~$25/month**

### 3. Single NAT Gateway (dev/test environments)

Using a single NAT Gateway instead of two reduces the NAT cost from ~$70 to ~$35, at the cost of HA. Acceptable for non-production environments.

**Savings: ~$35/month** (dev/test only — not recommended for production)

### 4. Consolidate Data Tier Instances

If the data tier EC2 instances are only acting as database placeholders during development, stopping them outside working hours (e.g., 16 hours/day stopped) reduces costs significantly.

**Savings: ~$11/month** (data tier only, with scheduled stop/start)

### 5. Reduce CloudWatch Log Retention

Default log retention can be expensive at scale. Setting the VPC Flow Log group to a 7-day retention policy is sufficient for most operational needs.

**Savings: ~$1–2/month** (minor, but good hygiene)

---

## ROI Analysis for Optimizations

| Optimization | Monthly Savings | Effort | Production Safe? |
|-------------|----------------|--------|-----------------|
| Release unused EIPs | $7.30 | 5 min | Yes |
| Reserved Instances (1yr) | $25.30 | 30 min | Yes |
| Single NAT GW | $35.00 | 30 min | No (dev only) |
| Stop data tier when idle | $11.00 | 1 hr (automation) | Dev only |

**Optimized monthly cost (production):** ~$184.59 − $7.30 − $25.30 = **~$152/month**

---

## Scaling Cost Projections

| Scale | EC2 Instances | NAT GWs | ALB | Estimated Monthly |
|-------|-------------|---------|-----|------------------|
| Current (dev) | 6 app + 2 data | 2 | 1 | ~$185 |
| Small production | 6 app + RDS t3.medium Multi-AZ | 2 | 1 | ~$280 |
| Medium production (ASG) | 6–20 app + RDS r6g.large Multi-AZ | 2 | 1 | ~$600–1,200 |
| Large production | 20+ app + RDS r6g.xlarge + ElastiCache | 2 | 2 | ~$2,000+ |

The biggest cost jumps at scale come from:
1. **RDS Multi-AZ** — doubles the instance cost of the DB layer
2. **ElastiCache** — ~$15–70/month depending on node size
3. **Data transfer** — grows linearly with traffic
