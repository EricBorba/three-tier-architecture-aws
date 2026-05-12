# Security Documentation

## Security Philosophy

This architecture applies the **principle of least privilege** at every layer. No tier is reachable from the internet directly; the only public entry point is the Application Load Balancer on port 80. Each tier can only receive traffic from the tier immediately above it in the stack, enforced by security group chaining rather than CIDR-based rules (which would break on IP reassignment).

---

## Security Groups

All security groups below belong to **bootcamp-vpc** (vpc-0bf2cbef40f848612).

### 1. ALB Security Group — `alb-sg`

**ID:** sg-096196bf5b5532a62  
**Purpose:** Controls inbound internet traffic to the Application Load Balancer.

| Direction | Protocol | Port(s) | Source | Description |
|-----------|---------|---------|--------|-------------|
| Inbound | TCP | 80 | 0.0.0.0/0 | Public HTTP access |
| Inbound | TCP | 443 | 0.0.0.0/0 | Public HTTPS access (port reserved) |
| Outbound | All | All | 0.0.0.0/0 | Allow ALB to forward to targets |

**Design notes:**
- Port 443 is opened to be forward-compatible with HTTPS/TLS when an ACM certificate is added (see IMPROVEMENTS.md)
- The ALB itself does not hold any application data, so broad inbound access is acceptable here
- All traffic through the ALB is logged by the target group health checks and VPC Flow Logs

---

### 2. Web Servers Security Group — `web-servers-sg`

**ID:** sg-0723cd21f990c0c13  
**Purpose:** Controls access to the application-tier EC2 instances.

| Direction | Protocol | Port | Source | Description |
|-----------|---------|------|--------|-------------|
| Inbound | TCP | 80 | alb-sg (sg-096196bf5b5532a62) | HTTP from ALB only |
| Inbound | TCP | 22 | bastion-sg | SSH from bastion only |
| Outbound | TCP | 80 | 0.0.0.0/0 | Allow outbound HTTP (package downloads via NAT) |
| Outbound | TCP | 443 | 0.0.0.0/0 | Allow outbound HTTPS (npm, AWS APIs) |
| Outbound | TCP | 3306 | data-tier-sg | MySQL to data tier |
| Outbound | TCP | 5432 | data-tier-sg | PostgreSQL to data tier |

**Design notes:**
- Inbound HTTP rule references the ALB security group ID, not a CIDR block. This means only the ALB can reach the instances, regardless of what IP address the ALB uses — this is more robust than allowing a CIDR that might include unintended hosts
- SSH inbound is restricted to the bastion security group — instances are not directly reachable from the internet
- Instances have no public IP; access is only possible via the bastion host using SSH jump (`ssh -J`)

---

### 3. Data Tier Security Group — `data-tier-sg`

**ID:** sg-035a61db6c3c2bc69  
**Purpose:** Controls access to the EC2-based data servers.

| Direction | Protocol | Port | Source | Description |
|-----------|---------|------|--------|-------------|
| Inbound | TCP | 3306 | web-servers-sg (sg-0723cd21f990c0c13) | MySQL from app tier only |
| Inbound | TCP | 5432 | web-servers-sg (sg-0723cd21f990c0c13) | PostgreSQL from app tier only |
| Outbound | — | — | — | No outbound rules (deny all) |

**Design notes:**
- The data tier has **no outbound internet access** — it does not need to reach the internet and restricting egress prevents data exfiltration
- Access is locked to the specific security group attached to the application instances, not a subnet CIDR. If an unrelated EC2 instance were accidentally launched in the same subnet, it would not be able to reach the data tier without explicit SG attachment
- Port 22 is never open on data tier instances

---

### 4. Private Test Security Group — `private-test-sg`

**ID:** sg-0a6aab40034368760  
**Purpose:** Used during initial setup to test connectivity between tiers. Not referenced by any load balancer or production traffic path.

---

## Network Isolation Strategy

### Tier Isolation

```
Internet → [ALB — public subnets 10.0.1.0/24, 10.0.2.0/24]
                      │  (alb-sg allows 80/443 from internet)
                      ▼
           [App EC2 — private subnets 10.0.11.0/24, 10.0.12.0/24]
                      │  (web-servers-sg allows 80 from alb-sg only)
                      ▼
           [Data EC2 — data subnets 10.0.21.0/24, 10.0.22.0/24]
                         (data-tier-sg allows 3306/5432 from web-servers-sg only)
```

**What cannot happen by design:**
- No direct internet → app tier connection (no public IP, no permissive SG)
- No direct internet → data tier connection (no public IP, no permissive SG)
- No app tier → data tier unless the EC2 has `web-servers-sg` attached
- No intra-tier lateral movement restricted at subnet level

### No Public IP on Private Instances

All application-tier and data-tier EC2 instances are launched **without a public IPv4 address**. Outbound traffic from these instances routes through the NAT Gateway in the same AZ. This ensures:

1. The instances cannot be accessed directly from the internet
2. Outbound traffic appears to come from the NAT Gateway's Elastic IP, making egress traffic auditable and filterable

### VPC Flow Logs

All traffic in the VPC (accepted and rejected) is logged to CloudWatch Logs under `/ec2/apache/logs`. This enables:
- Post-incident forensic analysis
- Detection of unexpected connection attempts to restricted ports
- Audit trail for compliance purposes

---

## IAM Roles and Policies

### EC2 Instance Profile

Application-tier EC2 instances are associated with an IAM instance profile that grants:

| Permission | Purpose |
|-----------|---------|
| `ec2:DescribeInstances` | Read instance metadata via AWS API if needed |
| `cloudwatch:PutMetricData` | Publish custom metrics to CloudWatch |
| `logs:CreateLogGroup`, `logs:PutLogEvents` | Send application logs to CloudWatch Logs |

### VPC Flow Logs IAM Role

| Property | Value |
|----------|-------|
| Role ARN | arn:aws:iam::871939031886:role/service-role/VPCFlowLogs-Cloudwatch-1778160430450 |
| Permissions | `logs:CreateLogGroup`, `logs:CreateLogStream`, `logs:PutLogEvents`, `logs:DescribeLogGroups`, `logs:DescribeLogStreams` |
| Trust policy | vpc-flow-logs.amazonaws.com |

---

## IMDSv2 Enforcement

All EC2 instances are configured with **IMDSv2 (Instance Metadata Service v2)** enforced:

```
HttpTokens: required
HttpPutResponseHopLimit: 2
```

This prevents SSRF attacks from being able to steal instance credentials by requiring a session-oriented token for metadata requests, which cannot be obtained through a simple HTTP redirect chain.

---

## Security Best Practices Applied

| Practice | Implementation |
|----------|---------------|
| Least privilege network access | Security group chaining (SG references, not CIDRs) |
| No direct internet exposure | No public IPs on app/data tier, no permissive SGs |
| Defense in depth | Security groups + private subnets + no public IP (three layers) |
| Audit logging | VPC Flow Logs → CloudWatch (all traffic) |
| Credential-free access | IMDSv2 for metadata |
| Egress control | Data tier has no outbound rules |
| SSH access restricted | Port 22 open only from bastion security group; no direct internet SSH |

---

## Potential Vulnerabilities and Mitigations

| Vulnerability | Current Mitigation | Future Improvement |
|--------------|-------------------|-------------------|
| HTTP traffic (no TLS) | Only internal data, no sensitive credentials in transit | Add ACM certificate + HTTPS listener (see IMPROVEMENTS.md) |
| No WAF | Small attack surface (ALB is entry point, no user input processed) | Add AWS WAF to ALB for SQL injection, XSS protection |
| No DDoS protection beyond basic | AWS Shield Standard included by default | Upgrade to Shield Advanced for large-scale protection |
| Shared EC2 tenancy | Not a concern for this workload classification | Move to Dedicated Instances if handling PCI/HIPAA data |
| No secrets management | No application secrets in use currently | Integrate AWS Secrets Manager before connecting real DB credentials |
| EC2 key pair exists | Key pair `my-third-key` used for SSH access via bastion | Rotate key pair periodically; consider per-user keys for auditability |
