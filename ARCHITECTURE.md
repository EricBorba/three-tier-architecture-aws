# Architecture Documentation

## Overview

This project implements a classic **3-tier web architecture** on AWS, designed for high availability across two Availability Zones. All components live inside a dedicated VPC (`bootcamp-vpc`) with strict network segmentation ensuring each tier can only communicate with the tier directly adjacent to it.

| Layer | AWS Resource | Subnets | AZs |
|-------|-------------|---------|-----|
| Presentation | Application Load Balancer (`web-alb`) | public-subnet-1a/1b | eu-central-1a, eu-central-1b |
| Application | 6 × EC2 t3.micro (Node.js) | private-subnet-1a/1b | eu-central-1a, eu-central-1b |
| Data | 2 × EC2 (DB simulation) | data-subnet-1a/1b | eu-central-1a, eu-central-1b |

---

## 1. Network Infrastructure

### VPC

| Property | Value |
|----------|-------|
| Name | bootcamp-vpc |
| VPC ID | vpc-0bf2cbef40f848612 |
| CIDR | 10.0.0.0/16 |
| Region | eu-central-1 (Europe — Frankfurt) |
| DNS Resolution | Enabled |
| DNS Hostnames | Enabled |
| Tenancy | Default |

### Subnets

| Name | CIDR | AZ | Type | Tier |
|------|------|----|------|------|
| public-subnet-1a | 10.0.1.0/24 | eu-central-1a | Public | Presentation |
| public-subnet-1b | 10.0.2.0/24 | eu-central-1b | Public | Presentation |
| private-subnet-1a | 10.0.11.0/24 | eu-central-1a | Private | Application |
| private-subnet-1b | 10.0.12.0/24 | eu-central-1b | Private | Application |
| data-subnet-1a | 10.0.21.0/24 | eu-central-1a | Private | Data |
| data-subnet-1b | 10.0.22.0/24 | eu-central-1b | Private | Data |

**CIDR design rationale:**
- `10.0.x.0/24` — /24 blocks give 251 usable IPs per subnet, sufficient for this scale and easy to reason about
- Tier grouping by the second octet (1x = public, 1x = private app, 2x = data) makes routing rules and security group policies immediately readable
- /16 VPC block leaves room for future expansion (more tiers, more AZs, VPC peering)

### Internet Gateway

| Property | Value |
|----------|-------|
| Name | bootcamp-igw |
| ID | igw-00acff96b4769d667 |
| State | Attached to bootcamp-vpc |

Provides bi-directional internet connectivity for resources in the public subnets (ALB).

### NAT Gateways (Multi-AZ)

Two NAT Gateways deployed — one per Availability Zone — providing high-availability outbound internet access for private subnets without single-AZ dependency.

| Name | ID | AZ | Elastic IP | Private IP |
|------|----|----|-----------|-----------|
| bootcamp-nat-gw | nat-0828cfa80718fd264 | eu-central-1a | 52.29.153.36 | 10.0.1.123 |
| bootcamp-nat-gw-02 | nat-0df23395c86d91f74 | eu-central-1b | 3.72.213.90 | 10.0.2.197 |

**Design decision:** Using one NAT Gateway per AZ means that if eu-central-1a loses its NAT Gateway, instances in eu-central-1b continue to have internet egress unaffected. With a single NAT Gateway, an AZ failure would cut off outbound access for all private instances.

### Route Tables

| Name | Subnets | Routes |
|------|---------|--------|
| public-rt | public-subnet-1a, public-subnet-1b | 0.0.0.0/0 → bootcamp-igw |
| private-rt | private-subnet-1a, data-subnet-1a | 0.0.0.0/0 → bootcamp-nat-gw (AZ-a) |
| private-rt-02 | private-subnet-1b, data-subnet-1b | 0.0.0.0/0 → bootcamp-nat-gw-02 (AZ-b) |

Each AZ's private and data subnets share a route table that points to that AZ's local NAT Gateway, ensuring traffic stays within the same AZ for egress (lower latency, lower cross-AZ data transfer cost).

---

## 2. Tier 1 — Presentation Layer (Application Load Balancer)

### Load Balancer

| Property | Value |
|----------|-------|
| Name | web-alb |
| ARN | arn:aws:elasticloadbalancing:eu-central-1:871939031886:loadbalancer/app/web-alb/2720dcda6d5afa9d |
| Type | Application Load Balancer |
| Scheme | internet-facing |
| DNS | web-alb-1083040517.eu-central-1.elb.amazonaws.com |
| IP Address Type | IPv4 |
| State | Active |
| Security Group | alb-sg (sg-096196bf5b5532a62) |
| Subnets | public-subnet-1a (eu-central-1a), public-subnet-1b (eu-central-1b) |

### Listener

| Property | Value |
|----------|-------|
| Protocol | HTTP |
| Port | 80 |
| Default Action | Forward → web-servers-tg |

### Target Group

| Property | Value |
|----------|-------|
| Name | web-servers-tg |
| ARN | arn:aws:elasticloadbalancing:eu-central-1:871939031886:targetgroup/web-servers-tg/7f070e6f5c387b4b |
| Protocol | HTTP |
| Port | 80 |
| Target Type | Instance |
| Health Check Path | /health |
| Health Check Protocol | HTTP |
| Health Check Interval | 10 seconds |
| Health Check Timeout | 5 seconds |
| Healthy Threshold | 2 consecutive checks |
| Unhealthy Threshold | 2 consecutive checks |
| Expected HTTP Code | 200 |

All 6 registered targets are currently **Healthy**.

**Design decision:** A 10-second health check interval with a 2/2 threshold means a failed instance is removed from rotation within ~20 seconds, minimising the blast radius of an instance failure while keeping the check sensitive enough to catch real outages quickly.

---

## 3. Tier 2 — Application Layer (EC2 Instances + Auto Scaling Group)

### Auto Scaling Group

| Property | Value |
|----------|-------|
| Name | asg-appserver-tier |
| Launch Template | ami-appserver (Version Default) |
| Min size | 2 |
| Desired capacity | 6 |
| Max size | 6 |
| Health check type | ELB (ALB health checks gate scaling events) |
| Subnets | private-subnet-1a (eu-central-1a), private-subnet-1b (eu-central-1b) |
| Current status | 6/6 Healthy, At desired capacity |

The ASG is the mechanism that maintains the 6-instance fleet. If an instance is terminated or fails its ALB health check, the ASG automatically launches a replacement from the `ami-appserver` launch template, bootstrapped with the same configuration.

### Instances

All 6 instances are managed by `asg-appserver-tier`. Instance IDs change when the ASG replaces an unhealthy member.

| Instance ID | AZ | Subnet | Health |
|------------|-----|--------|--------|
| i-0b3266258c1b520f6 | eu-central-1a | private-subnet-1a | Healthy |
| i-0fc60601b4e250e8 | eu-central-1a | private-subnet-1a | Healthy |
| i-0c1afb0b626206306 | eu-central-1a | private-subnet-1a | Healthy |
| i-01846c7e7315bce0d | eu-central-1b | private-subnet-1b | Healthy |
| i-0ed658f0df3dece63 | eu-central-1b | private-subnet-1b | Healthy |
| i-03646a08c50d0d156e | eu-central-1b | private-subnet-1b | Healthy |

**Instance configuration:**
- **Instance Type:** t3.micro (2 vCPU, 1 GB RAM)
- **Launch Template:** ami-appserver (baked AMI with Node.js app pre-installed)
- **No public IP** — instances are only accessible via the ALB
- **IMDSv2 enforced** (HttpTokens: required)

### Application

The application is a **Node.js HTTP server** running as a `systemd` service on port 80. It:

- Queries the EC2 Instance Metadata Service (IMDSv2) at startup to cache the instance ID, Availability Zone, and instance type
- On each request, performs TCP port probes to the data-tier hosts to report database reachability
- Serves a dark-themed HTML dashboard at `/` and a JSON health endpoint at `/health`

**Systemd service** (`/etc/systemd/system/app.service`):

```ini
[Unit]
Description=Node App
After=network.target

[Service]
Type=simple
ExecStart=/usr/bin/node /home/ec2-user/app/server.js
WorkingDirectory=/home/ec2-user/app
Restart=always
RestartSec=5
User=ec2-user

Environment=NODE_ENV=production
Environment=DB_HOST_1=10.0.21.10
Environment=DB_HOST_2=10.0.22.10

[Install]
WantedBy=multi-user.target
```

**Health endpoint response:**
```json
{
  "status": "healthy",
  "instance": "i-0364ba8c50d0d156e",
  "az": "eu-central-1b",
  "timestamp": "2026-05-08T08:38:59.000Z"
}
```

---

## 4. Tier 3 — Data Layer

### Data Servers

| Name | Private IP | AZ | Subnet | Ports |
|------|-----------|-----|--------|-------|
| data-server-1a | 10.0.21.10 | eu-central-1a | data-subnet-1a | 3306 (MySQL), 5432 (Postgres) |
| data-server-1b | 10.0.22.10 | eu-central-1b | data-subnet-1b | 3306 (MySQL), 5432 (Postgres) |

EC2 instances running in isolated private subnets, configured to listen on both MySQL (3306) and PostgreSQL (5432) ports. The application tier probes these ports on each page request and reports real-time latency.

Both data servers return sub-millisecond latency (typically 1ms) from within the VPC, confirming correct intra-VPC routing.

**Why EC2 instead of RDS:** The project used EC2-based database simulation to stay within budget and to demonstrate understanding of network security isolation. A production-grade deployment would use RDS (see [IMPROVEMENTS.md](IMPROVEMENTS.md)).

---

## 5. Observability

### VPC Flow Logs

| Property | Value |
|----------|-------|
| Flow Log ID | fl-0a2409ac85cedf3c5 |
| Name | vpc-flow-log |
| State | Active |
| Destination | CloudWatch Logs — `/ec2/apache/logs` |
| Traffic Type | All |
| IAM Role | arn:aws:iam::871939031886:role/service-role/VPCFlowLogs-Cloudwatch-1778160430450 |

All accepted and rejected traffic across the VPC is captured for audit and troubleshooting purposes.

### CloudWatch Dashboard

**Dashboard name:** `dashb-ironhack-first-project-1`

Widgets configured:

| Widget | Metric | Dimensions |
|--------|--------|-----------|
| CPU per AZ-a instances | CPUUtilization | Per instance (3 lines) |
| CPU per AZ-b instances | CPUUtilization | Per instance (3 lines) |
| Unhealthy hosts AZ-a | UnhealthyHostCount | ALB + TG, filtered to AZ-a |
| Unhealthy hosts AZ-b | UnhealthyHostCount | ALB + TG, filtered to AZ-b |
| All instances CPU | CPUUtilization | Aggregated |
| NAT-a bytes out | BytesOutToDestination | bootcamp-nat-gw |
| NAT-b bytes out | BytesOutToDestination | bootcamp-nat-gw-02 |

### CloudWatch Alarms

Five alarms are active and monitoring the stack. All are currently in **OK** state.

| Alarm Name | Metric | Condition | Purpose |
|-----------|--------|-----------|---------|
| alarm-autoscaling-cpu-70 | CPUUtilization | > 70% for 1 datapoint in 5 min | Triggers ASG scale-out |
| alarm-UnHealthyHostCount-AZ-A | UnHealthyHostCount | > 2 for 1 datapoint in 1 min | Alerts if AZ-a has multiple unhealthy targets |
| alarm-UnHealthyHostCount-AZ-B | UnHealthyHostCount | > 2 for 1 datapoint in 1 min | Alerts if AZ-b has multiple unhealthy targets |
| alarm-BytesOutToDestination-5GB-AZ-A | BytesOutToDestination | > 5 GB (5,368,709,120 bytes) in 1 day | NAT Gateway egress budget guard for AZ-a |
| alarm-BytesOutToDestination-5GB-AZ-B | BytesOutToDestination | > 5 GB in 1 day | NAT Gateway egress budget guard for AZ-b |

The UnHealthyHostCount threshold of >2 (rather than >0) is intentional — it alerts only when multiple targets are failing simultaneously, which indicates a systemic problem rather than a single transient instance issue.

### AWS Budgets

A monthly cost budget ("my first project") is configured to protect against unexpected spend:

| Budget Amount | Period | Alerts |
|--------------|--------|--------|
| $150.00/month | Monthly (starts 2026-05-01) | Actual cost > 50% ($75), > 80% ($120), > 100% ($150) |

> Note: The forecasted spend for May 2026 is ~$172 (114% of budget), driven by NAT Gateway costs. This is expected for a full-month deployment with two NAT Gateways running continuously.

---

## 6. High Availability Design

```
                        ┌─────────────────────────┐
                        │   Application Load       │
                        │   Balancer (web-alb)     │
                        │   Spans both AZs         │
                        └────────┬────────┬────────┘
                                 │        │
                   ┌─────────────┘        └──────────────┐
                   │                                      │
          eu-central-1a                         eu-central-1b
          ┌────────────────┐               ┌────────────────┐
          │ public-subnet  │               │ public-subnet  │
          │ 10.0.1.0/24    │               │ 10.0.2.0/24    │
          │ NAT-GW (AZ-a)  │               │ NAT-GW (AZ-b)  │
          └───────┬────────┘               └───────┬────────┘
                  │                                │
          ┌───────▼────────┐               ┌───────▼────────┐
          │ private-subnet │               │ private-subnet │
          │ 10.0.11.0/24   │               │ 10.0.12.0/24   │
          │ 3 × EC2 nodes  │               │ 3 × EC2 nodes  │
          └───────┬────────┘               └───────┬────────┘
                  │                                │
          ┌───────▼────────┐               ┌───────▼────────┐
          │  data-subnet   │               │  data-subnet   │
          │ 10.0.21.0/24   │               │ 10.0.22.0/24   │
          │ DB: 10.0.21.10 │               │ DB: 10.0.22.10 │
          └────────────────┘               └────────────────┘
```

### Resource Tagging

All resources in the project are tagged consistently using two active cost allocation tag keys:

| Tag Key | Example Values | Status |
|---------|---------------|--------|
| `Name` | `public-subnet-1a`, `web-alb`, `bootcamp-nat-gw` | Active (cost allocation) |
| `Tier` | `presentation`, `app`, `data` | Active (cost allocation) |

Tier tags are applied to subnets so costs can be broken down by architectural layer in AWS Cost Explorer:

| Subnet | Tier Tag |
|--------|----------|
| public-subnet-1a, public-subnet-1b | presentation |
| private-subnet-1a, private-subnet-1b | app |
| data-subnet-1a, data-subnet-1b | data |

**Failure scenarios handled:**

| Failure | Impact | Recovery |
|---------|--------|----------|
| Single EC2 instance fails | ALB health check detects within ~20s, routes around it; ASG launches replacement | Automatic (ASG restores desired count) |
| Full AZ-a failure | ALB stops routing to AZ-a, all traffic goes to AZ-b; ASG launches replacements in AZ-b | Automatic |
| NAT GW AZ-a fails | AZ-b private instances unaffected (own NAT GW); AZ-a instances lose egress only | Automatic |
| AZ-b failure | Symmetric to AZ-a failure | Automatic |
| CPU > 70% sustained | alarm-autoscaling-cpu-70 fires; ASG scale-out policy adds instances (in progress) | Automatic (CloudWatch alarm) |
