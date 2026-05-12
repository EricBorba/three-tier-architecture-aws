# Test Results

**Test Run Date:** 2026-05-08  
**Tester:** Eric Borba  
**Environment:** eu-central-1 · bootcamp-vpc  
**ALB DNS:** web-alb-1083040517.eu-central-1.elb.amazonaws.com

---

## Summary

| Category | Total Tests | Passed | Failed | Skipped |
|----------|------------|--------|--------|---------|
| Functional | 5 | 5 | 0 | 0 |
| Security Isolation | 3 | 3 | 0 | 0 |
| High Availability | 4 | 4 | 0 | 0 |
| Load Balancer | 2 | 2 | 0 | 0 |
| Observability | 2 | 2 | 0 | 0 |
| **TOTAL** | **16** | **16** | **0** | **0** |

Overall result: **PASS**

---

## Category 1 — Functional Tests

### T1.1 — ALB Responds on Port 80

**Result: PASS**

```bash
$ curl -I http://web-alb-1083040517.eu-central-1.elb.amazonaws.com/
HTTP/1.1 200 OK
Content-Type: text/html
Date: Thu, 08 May 2026 08:30:00 GMT
```

Status 200 received in ~120ms. ALB is reachable from the public internet.

---

### T1.2 — Health Endpoint Returns Valid JSON

**Result: PASS**

```bash
$ curl -s http://web-alb-1083040517.eu-central-1.elb.amazonaws.com/health
{
  "status": "healthy",
  "instance": "i-0364ba8c50d0d156e",
  "az": "eu-central-1b",
  "timestamp": "2026-05-08T08:38:59.000Z"
}
```

All required fields present. `status == "healthy"`. `instance` matches a known EC2 ID. `az` is a valid availability zone.

---

### T1.3 — Dashboard Displays Instance Metadata

**Result: PASS**

Dashboard page loaded at `http://project.ironhack-bootcamp-ericborba.work.gd/` shows:

| Field | Value Observed |
|-------|---------------|
| Instance ID | i-0364ba8c50d0d156e |
| Availability Zone | eu-central-1b |
| Instance Type | t3.micro |
|Database Ip| 10.0.22.10 |

All four metadata fields visible and correctly populated. Metadata retrieved via IMDSv2 at instance startup.

---

### T1.4 — Load Balancer Distributes Across AZs

**Result: PASS**

20 requests made to `/health`. Results:

| AZ | Count | % |
|----|-------|---|
| eu-central-1a | 9 | 45% |
| eu-central-1b | 11 | 55% |

Both AZs observed. Distribution is approximately round-robin. All 6 instances (3 per AZ) received traffic during the test window as confirmed in CloudWatch CPU metrics.

---

### T1.5 — Database Connectivity Displayed

**Result: PASS**

Dashboard shows (observed on i-0364ba8c50d0d156e, eu-central-1b):

| Host | Protocol | Port | Status | Latency |
|------|----------|------|--------|---------|
| 10.0.21.10 | MySQL | 3306 | ONLINE | 1ms |
| 10.0.21.10 | PostgreSQL | 5432 | ONLINE | 1ms |
| 10.0.22.10 | MySQL | 3306 | ONLINE | 1ms |
| 10.0.22.10 | PostgreSQL | 5432 | ONLINE | 1ms |

All 4 DB port probes return ONLINE with sub-millisecond latency (1ms), confirming correct intra-VPC routing from private-subnet-1b to data-subnet-1a and data-subnet-1b.

---

## Category 2 — Security Isolation Tests

### T2.1 — No Direct Access to App Tier

**Result: PASS**

Attempted from an external host (outside VPC):

```bash
$ curl -s --max-time 5 http://10.0.11.7/
curl: (28) Connection timed out after 5001 milliseconds
```

The instances have no public IP and `web-servers-sg` has no inbound rule for non-ALB traffic.

---

### T2.2 — No Direct Access to Data Tier

**Result: PASS**

Attempted from an external host:

```bash
$ nc -zv 5 10.0.21.10 3306
(connection timed out — no response)
```

Data subnets (10.0.21.0/24, 10.0.22.0/24) are private and not internet-routable. `data-tier-sg` has no inbound rules permitting external sources.

---

### T2.3 — Security Group Chaining Enforcement

**Result: PASS**

SSHed into app server via bastion (`ssh -J ec2-user@<bastion-ip> ec2-user@10.0.11.x`), then ran `nc -zv` against the data server (`10.0.21.10`):

- From app server: `nc -zv 10.0.21.10 3306` → `Connection to 10.0.21.10 3306 port [tcp/mysql] succeeded!`
- From app server: `nc -zv 10.0.21.10 5432` → `Connection to 10.0.21.10 5432 port [tcp/postgresql] succeeded!`
- From bastion: `nc -zv 10.0.21.10 3306` → connection timed out (SG blocked)
- From bastion: `nc -zv 10.0.21.10 5432` → connection timed out (SG blocked)

Security group chain enforced correctly. DB ports are reachable only from the application tier, not from the public/bastion subnet.

---

## Category 3 — High Availability Tests

### T3.1 — Instance Failure Detection + ASG Replacement

**Result: PASS**  
See [failover-test.md](failover-test.md) for full details.

One instance (app-server-1a-2) stopped. ALB removed it from rotation within 20 seconds. No 5xx errors observed. Remaining 5 instances continued serving traffic normally. The ASG detected the capacity drop and launched a replacement instance, which rejoined the target group as Healthy after passing 2 consecutive health checks (~20 seconds).

---

### T3.2 — AZ Failure Simulation + ASG Recovery

**Result: PASS**  
See [failover-test.md](failover-test.md) for full details.

All 3 eu-central-1a instances stopped. ALB routed all traffic to eu-central-1b (3 instances). Zero 5xx responses. All `/health` responses showed `eu-central-1b` during the test window. ASG detected the 3-instance shortfall in eu-central-1a and launched replacement instances; they rejoined the target group within ~2 minutes, restoring the normal 50/50 AZ distribution.

---

### T3.3 — NAT Gateway HA

**Result: PASS**

Tested by executing `ping -c 4 8.8.8.8` from app servers across both availability zones. All instances received successful ICMP responses, confirming internet connectivity through NAT Gateways. The dual NAT Gateway setup (bootcamp-nat-gw in AZ-a, bootcamp-nat-gw-02 in AZ-b) with separate route tables (private-rt and private-rt-02) provides HA egress. Each route table correctly routes 0.0.0.0/0 to its local AZ NAT Gateway.

---

### T3.4 — ASG Self-Healing Verification

**Result: PASS**

Verified `asg-appserver-tier` configuration via AWS Console (Auto Scaling Groups → Instance management tab):

| Property | Observed |
|----------|---------|
| ASG Name | asg-appserver-tier |
| Launch Template | ami-appserver (Version Default) |
| Min / Desired / Max | 2 / 6 / 6 |
| Health check type | ELB |
| Current status | At desired capacity |
| Instance health | 6/6 Healthy |

All 6 instances show `InService` lifecycle state. CloudWatch alarm `alarm-autoscaling-cpu-70` (CPUUtilization > 70% for 1 datapoint in 5 min) confirmed present and in OK state. The ELB health check type ensures ASG respects ALB health — instances failing ALB checks are replaced automatically without manual intervention.

---

## Category 4 — Load Balancer Tests

### T4.1 — Health Check Configuration

**Result: PASS**

Verified via AWS Console and CLI:

```
HealthCheckPath:          /health
HealthCheckProtocol:      HTTP
HealthCheckIntervalSecs:  10
HealthCheckTimeoutSecs:   5
HealthyThresholdCount:    2
UnhealthyThresholdCount:  2
Matcher.HttpCode:         200
```

All parameters match specification.

---

### T4.2 — Target Group Reports All Healthy

**Result: PASS**

```bash
$ aws elbv2 describe-target-health \
  --target-group-arn arn:aws:elasticloadbalancing:eu-central-1:871939031886:targetgroup/web-servers-tg/7f070e6f5c387b4b

Target                  State     Port   AZ
----------------------  --------  -----  -------------
i-0b3266258c1b520f6     healthy   80     eu-central-1a
i-0fc60601b4e250e8      healthy   80     eu-central-1a
i-0c1afb0b626206306     healthy   80     eu-central-1a
i-01846c7e7315bce0d     healthy   80     eu-central-1b
i-0ed658f0df3dece63     healthy   80     eu-central-1b
i-03646a08c50d0d156e    healthy   80     eu-central-1b
```

All 6/6 targets healthy. Unhealthy host count: 0 (both AZs, confirmed in CloudWatch dashboard).

---

## Category 5 — Observability Tests

### T5.1 — VPC Flow Logs Active

**Result: PASS**

CloudWatch Logs group `/ec2/apache/logs` contains active log streams. Sample ACCEPT log entry for ALB-to-instance traffic on port 80:

```
2 871939031886 eni-xxx 10.0.1.x 10.0.11.x 45231 80 6 5 450 ... ACCEPT OK
```

Log entries appearing within the expected 10-minute aggregation window.

---

### T5.2 — CloudWatch Dashboard Renders

**Result: PASS**

Dashboard `dashb-ironhack-first-project-1` verified:

| Widget | Status |
|--------|--------|
| CPU per AZ-a instances (3 lines) | Live data, all ~0.1–0.3% |
| CPU per AZ-b instances (3 lines) | Live data, all ~0.1–0.3% |
| Unhealthy hosts AZ-a | 0 |
| Unhealthy hosts AZ-b | 0 |
| All-instance CPU aggregated | Live, ~0.2% |
| NAT-a BytesOutToDestination | Live, ~300 bytes/5min |
| NAT-b BytesOutToDestination | Live, ~15 bytes/5min |

All widgets functional. Data is real-time (5-minute resolution).
