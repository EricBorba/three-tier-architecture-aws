# Improvements & Next Steps

## Current Architecture Limitations

| Limitation | Impact | Priority |
|-----------|--------|---------|
| No HTTPS / TLS termination | Data in transit is unencrypted | High |
| EC2-based DB simulation (no RDS) | No managed backups, replication, or failover | High |
| No session persistence / ElastiCache | Stateless sessions only; no shared cache layer | Medium |
| No WAF | ALB is exposed without application-layer filtering | Medium |
| No centralized secrets management | Future DB credentials would need careful handling | Medium |

---

## Short-Term Improvements (0–3 Months)

### 1. HTTPS with ACM Certificate

**Why:** All traffic currently flows over HTTP. Any sensitive data (future auth tokens, user information) would be transmitted in plain text.

**Implementation:**
```bash
# Request a public certificate in ACM
aws acm request-certificate \
  --domain-name project.ironhack-bootcamp-ericborba.work.gd \
  --validation-method DNS \
  --region eu-central-1

# Add HTTPS listener to ALB
aws elbv2 create-listener \
  --load-balancer-arn <ALB_ARN> \
  --protocol HTTPS --port 443 \
  --certificates CertificateArn=<CERT_ARN> \
  --default-actions Type=forward,TargetGroupArn=<TG_ARN>

# Redirect HTTP → HTTPS
aws elbv2 modify-listener \
  --listener-arn <HTTP_LISTENER_ARN> \
  --default-actions \
    Type=redirect,RedirectConfig='{Protocol=HTTPS,Port=443,StatusCode=HTTP_301}'
```

**Cost impact:** ACM certificates are free for use with ALB.  
**Effort:** ~2 hours including DNS validation propagation.

---

### 2. Replace EC2 DB Simulation with RDS

**Why:** The current data tier uses EC2 instances acting as database servers. This approach requires manual patching, has no automated backups, and provides no managed failover.

**Implementation plan:**

```bash
# Create DB subnet group across both data subnets
aws rds create-db-subnet-group \
  --db-subnet-group-name bootcamp-db-subnet-group \
  --db-subnet-group-description "DB subnet group for bootcamp-vpc" \
  --subnet-ids subnet-023f07fc8b49a41da subnet-0dcb53e5d595b7758

# Create RDS MySQL instance (single-AZ for cost control)
aws rds create-db-instance \
  --db-instance-identifier bootcamp-db \
  --db-instance-class db.t3.micro \
  --engine mysql \
  --master-username admin \
  --master-user-password <STORED_IN_SECRETS_MANAGER> \
  --db-subnet-group-name bootcamp-db-subnet-group \
  --vpc-security-group-ids <DATA_TIER_SG_ID> \
  --no-publicly-accessible \
  --backup-retention-period 7 \
  --multi-az  # add for production
```

**Benefits over current EC2 DB:**
- Automated daily snapshots (7-day retention)
- One-click point-in-time recovery
- Multi-AZ standby with automatic failover (6th generation instances achieve ~60s failover)
- Minor version auto-upgrades
- Enhanced monitoring built-in

**Estimated additional cost:** ~$25/month (db.t3.micro, single-AZ, 20 GB storage)

---

### 3. Auto Scaling Group for Application Tier ✅ Implemented

**Status:** `asg-appserver-tier` is deployed and active (min=2, desired=6, max=6, 6/6 Healthy). The ASG uses the `ami-appserver` launch template and spans both private subnets.

**Current scaling behaviour:**
- `alarm-autoscaling-cpu-70` fires when CPUUtilization > 70% for 5 minutes, triggering scale-out
- Min=2 ensures a floor of 2 instances even during scale-in
- ELB health check type means the ASG respects ALB health — an instance that fails ALB health checks is replaced automatically

**Next step:** Add a target tracking policy to scale continuously (not just alarm-based):

```bash
aws autoscaling put-scaling-policy \
  --auto-scaling-group-name asg-appserver-tier \
  --policy-name cpu-tracking \
  --policy-type TargetTrackingScaling \
  --target-tracking-configuration \
    'PredefinedMetricSpecification={PredefinedMetricType=ASGAverageCPUUtilization},TargetValue=60.0'
```

This would allow the ASG to scale smoothly between 2 and 6 (or higher, by raising Max) rather than relying on a single threshold alarm.

---

### 4. AWS WAF on the ALB

**Why:** The ALB is exposed to the internet. While the Node.js app is simple, adding a WAF provides protection against OWASP Top 10 attacks (SQL injection, XSS, rate limiting) with minimal configuration.

```bash
aws wafv2 create-web-acl \
  --name bootcamp-waf \
  --scope REGIONAL \
  --default-action Allow={} \
  --rules '[
    {"Name":"AWSManagedRulesCommonRuleSet","Priority":1,...},
    {"Name":"AWSManagedRulesAmazonIpReputationList","Priority":2,...}
  ]' \
  --visibility-config \
    SampledRequestsEnabled=true,CloudWatchMetricsEnabled=true,MetricName=bootcamp-waf

aws wafv2 associate-web-acl \
  --web-acl-arn <WAF_ARN> \
  --resource-arn <ALB_ARN>
```

**Cost:** ~$5/month for WAF ACL + $0.60/million requests.

---

### 5. AWS Secrets Manager for Database Credentials

**Why:** When connecting to a real RDS instance, database credentials must be stored securely — not as environment variables in the systemd unit file.

```bash
aws secretsmanager create-secret \
  --name bootcamp/db/credentials \
  --secret-string '{"username":"app_user","password":"<STRONG_PASSWORD>","host":"<RDS_ENDPOINT>","port":3306,"dbname":"bootcamp"}'
```

Update the Node.js app to call `SecretsManager.getSecretValue()` at startup, with the EC2 instance profile granting `secretsmanager:GetSecretValue` on this specific secret ARN.

**Cost:** $0.40/secret/month.

---

## Long-Term Improvements (3–12 Months)

### 6. Infrastructure as Code (Terraform)

The current infrastructure was built manually through the AWS Console and CLI. This creates a risk of configuration drift and makes replication (to another region, another account) time-consuming.

**Target state:** A Terraform module that provisions the entire stack from scratch with a single `terraform apply`.

```
terraform/
├── main.tf          # Provider, backend config
├── vpc.tf           # VPC, subnets, IGW, NAT GWs, route tables
├── security.tf      # Security groups
├── alb.tf           # ALB, target group, listener
├── ec2.tf           # Launch Template, ASG, instance profile
├── rds.tf           # RDS subnet group, parameter group, instance
├── monitoring.tf    # CloudWatch dashboard, alarms, flow logs
└── variables.tf     # Region, CIDR blocks, instance types
```

**Benefits:**
- Infrastructure becomes version-controlled and code-reviewed
- Reproducible across environments (dev, staging, production)
- Enables blue/green deployments at the infrastructure level
- Drift detection via `terraform plan`

---

### 7. Multi-Region Disaster Recovery

**Current RTO (Recovery Time Objective) /RPO (Recovery Point Objective):** Unknown (no DR plan exists). A regional failure would take the application fully offline.

**Proposed DR strategy (Pilot Light):**

| Component | Primary (eu-central-1) | DR (eu-west-1) |
|-----------|----------------------|----------------|
| VPC | Active | Standby (pre-deployed) |
| ALB | Active | Pre-deployed, no traffic |
| EC2 / ASG | Active (6 instances) | Pilot light (0 running, ready to launch) |
| RDS | Primary | Read Replica → promote on failover |
| DNS | Route 53 health check → eu-central-1 | Fails over to eu-west-1 within ~60s |

**RTO target:** < 15 minutes  
**RPO target:** < 5 minutes (limited by RDS replication lag)

**RTO** = time to recover the service
**RPO** = time window of data that could be lost
---

### 8. CI/CD Pipeline

**Proposed stack:** GitHub Actions → ECR (or S3) → CodeDeploy → EC2 (via ASG rolling update)

```
Developer pushes to main
        │
        ▼
GitHub Actions:
  1. Run unit tests
  2. Build + package app
  3. Upload artifact to S3
        │
        ▼
AWS CodeDeploy:
  1. Pull artifact from S3
  2. Rolling deploy across ASG instances
  3. ALB health check validates each instance before continuing
  4. Rollback on health check failure
```

**Benefits:**
- Zero-downtime deployments
- Automated rollback on failure
- Full audit trail of every deployment

---

### 9. ElastiCache for Session Storage

If the application evolves to handle user sessions or shared state, a Redis cluster on ElastiCache would provide a high-performance, shared session store accessible to all application-tier instances.

```bash
aws elasticache create-replication-group \
  --replication-group-id bootcamp-cache \
  --replication-group-description "Session cache for app tier" \
  --cache-node-type cache.t3.micro \
  --engine redis \
  --num-cache-clusters 2 \  # one per AZ
  --cache-subnet-group-name <CACHE_SUBNET_GROUP> \
  --security-group-ids <CACHE_SG_ID>
```

**Cost:** ~$24/month (2 × cache.t3.micro)

---

## Production-Readiness Checklist

### Security
- [ ] HTTPS/TLS on ALB with ACM certificate
- [ ] AWS WAF with OWASP Core Rule Set
- [ ] Secrets Manager for all credentials
- [ ] GuardDuty enabled for threat detection
- [ ] Config rules for compliance monitoring

### Reliability
- [ ] RDS Multi-AZ replacing EC2 DB simulation
- [x] Auto Scaling Group with health-check-based replacement
- [x] Multi NAT Gateway
- [ ] Multi-region DR strategy (pilot light minimum)
- [ ] RDS automated backups with tested restore procedure
- [x] Runbook for common failure scenarios

### Performance
- [x] CloudWatch alarms with SNS notifications (CPU > 80%, unhealthy hosts > 0)
- [x] ALB access logs enabled
- [x] AutoScaling
- [ ] ElastiCache for session data if needed
- [ ] Consider CDN (CloudFront) in front of ALB for static assets

### Operations
- [ ] Infrastructure as Code (Terraform) for all resources
- [ ] CI/CD pipeline for zero-downtime deployments
- [x] Tagging strategy enforced (Environment, Project, Owner, CostCenter)
- [x] Cost budget alerts in AWS Budgets
- [x] CloudWatch Dashboard
- [ ] Monthly cost review cadence

### Compliance
- [x] VPC Flow Logs retained ≥ 90 days
- [ ] CloudTrail enabled and centralized
- [ ] Config conformance packs for CIS benchmarks

---
### Immediate Mitigations Available

1. **EC2 snapshots:** Create weekly EBS snapshots of data tier instances. This gives a crude recovery point.
2. **AMI baking:** Create a golden AMI from a configured app-tier instance. This allows the ASG to launch pre-configured instances in minutes rather than running the full bootstrap script.
3. **Configuration backup:** Store all security group rules, route tables, and VPC config in version control (this repository's `config/` directory is a start).

