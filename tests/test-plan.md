# Test Plan

## Overview

This document defines the testing methodology for the 3-tier architecture. Tests are organised by category and cover functional correctness, security isolation, high availability, and observability.

---

## Test Environment

| Property | Value |
|----------|-------|
| Region | eu-central-1 |
| VPC | bootcamp-vpc (10.0.0.0/16) |
| ALB DNS | web-alb-1083040517.eu-central-1.elb.amazonaws.com |
| Custom Domain | project.ironhack-bootcamp-ericborba.work.gd |
| Test Date | 2026-05-08 |
| Tester | Eric Borba |

---

## Category 1 — Functional Tests

### T1.1 — ALB Responds on Port 80

| Field | Detail |
|-------|--------|
| Objective | Confirm the ALB is reachable and returns HTTP 200 |
| Method | `curl -I http://<ALB_DNS>/` |
| Expected | HTTP/1.1 200 OK |
| Pass Criteria | Status code 200 within 5 seconds |

### T1.2 — Health Endpoint Returns Valid JSON

| Field | Detail |
|-------|--------|
| Objective | Verify `/health` returns correct JSON with all required fields |
| Method | `curl -s http://<ALB_DNS>/health` |
| Expected | `{"status":"healthy","instance":"i-xxx","az":"eu-central-1x","timestamp":"..."}` |
| Pass Criteria | JSON parseable; `status == "healthy"`; `instance` starts with `i-`; `az` is `eu-central-1a` or `eu-central-1b` |

### T1.3 — Dashboard Displays Instance Metadata

| Field | Detail |
|-------|--------|
| Objective | Verify the dashboard page shows real EC2 metadata |
| Method | `curl -s http://<ALB_DNS>/` — check HTML for instance ID, AZ, instance type, database ip |
| Expected | HTML contains `i-0` prefix, `eu-central-1`, `t3.micro` |
| Pass Criteria | All four metadata fields present and non-empty |

### T1.4 — Load Balancer Distributes Across AZs

| Field | Detail |
|-------|--------|
| Objective | Verify traffic is distributed across both eu-central-1a and eu-central-1b |
| Method | Make 20 requests to ALB, record the `az` field from `/health` each time |
| Expected | Both `eu-central-1a` and `eu-central-1b` appear in responses |
| Pass Criteria | At least 2 responses from each AZ|

### T1.5 — Database Connectivity Displayed

| Field | Detail |
|-------|--------|
| Objective | Verify the dashboard reports DB connectivity correctly |
| Method | Load the dashboard page; inspect DB status section |
| Expected | `10.0.21.10` MySQL ONLINE, Postgres ONLINE; `10.0.22.10` MySQL ONLINE, Postgres ONLINE |
| Pass Criteria | All 4 DB ports report ONLINE with latency ≤ 10ms |

---

## Category 2 — Security Isolation Tests

### T2.1 — No Direct Access to App Tier

| Field | Detail |
|-------|--------|
| Objective | Confirm application instances are not accessible from the internet |
| Method | Attempt TCP connection to a known app-tier IP from external host |
| Expected | Connection times out (no public IP, no permissive SG) |
| Pass Criteria | `curl --max-time 5 http://10.0.11.x/` times out |
| Note | The private IPs are not internet-routable by definition, so this also validates that no public IP is accidentally assigned |

### T2.2 — No Direct Access to Data Tier

| Field | Detail |
|-------|--------|
| Objective | Confirm data servers are not accessible from the internet |
| Method | Attempt TCP connection to 10.0.21.10:3306 from outside VPC |
| Expected | Connection refused / timeout |
| Pass Criteria | Connection not established within 5 seconds |

### T2.3 — Security Group Chaining Enforcement
| Field | Detail |
|-------|--------|
| Objective | Verify that only app-tier instances (web-servers-sg) can reach data-tier-sg on DB ports |
| Method | SSH into an app server via bastion (`ssh -J ec2-user@<bastion-ip> ec2-user@<app-server-ip>`), then run `nc -zv <db-private-ip> 3306` and `nc -zv <db-private-ip> 5432` from the app server. Repeat the same `nc -zv` commands from the bastion itself to verify direct access is blocked |
| Expected | `nc -zv` from app server returns `Connection to <db-ip> 3306 port [tcp/mysql] succeeded!`; `nc -zv` from bastion returns `Connection refused` or times out |
| Pass Criteria | DB port connectivity succeeds only from app-tier subnet (10.0.11.0/24, 10.0.12.0/24) and fails from bastion (10.0.1.0/24) and any external source |


---

## Category 3 — High Availability Tests

### T3.1 — Instance Failure Detection + ASG Replacement

| Field | Detail |
|-------|--------|
| Objective | Verify ALB removes a failed instance from rotation and ASG launches a replacement |
| Method | Stop one EC2 instance; observe ALB target group health; wait for ASG replacement |
| Expected | Stopped instance marked Unhealthy within 20 seconds; removed from rotation; ASG launches a new instance that joins the target group |
| Pass Criteria | No 5xx errors during transition; new instance appears in target group as Healthy; desired capacity restored to 6 |

### T3.2 — AZ Failure Simulation + ASG Recovery

| Field | Detail |
|-------|--------|
| Objective | Verify the application continues serving when all instances in one AZ are stopped, and ASG recovers |
| Method | Stop all 3 instances in eu-central-1a; continue sending requests to ALB; observe ASG behaviour |
| Expected | ALB routes all traffic to eu-central-1b; all requests return 200; ASG launches 3 replacement instances |
| Pass Criteria | Zero 5xx errors; all responses show `eu-central-1b` during failure; ASG restores desired capacity and re-balances across AZs after recovery |

### T3.3 — NAT Gateway HA

| Field | Detail |
|-------|--------|
| Objective | Verify private-subnet-1b can still reach the internet if bootcamp-nat-gw (AZ-a) fails |
| Method | Simulate: detach or delete bootcamp-nat-gw temporarily; test outbound from AZ-b instance |
| Expected | AZ-b instances use bootcamp-nat-gw-02 independently; AZ-a loses egress but AZ-b unaffected |
| Pass Criteria | `curl http://checkip.amazonaws.com` from AZ-b instance succeeds |

### T3.4 — ASG Self-Healing Verification

| Field | Detail |
|-------|--------|
| Objective | Verify `asg-appserver-tier` maintains desired capacity and replaces unhealthy instances automatically |
| Method | Confirm ASG config via console: min=2, desired=6, max=6, health check type=ELB. Observe instance management tab showing 6/6 Healthy and "At desired capacity" status |
| Expected | ASG reports 6/6 Healthy; ELB health check type active; `alarm-autoscaling-cpu-70` CloudWatch alarm present and in OK state |
| Pass Criteria | ASG status = "At desired capacity"; all 6 instances show InService lifecycle state; CloudWatch alarm configured |

---

## Category 4 — Load Balancer Specific Tests

### T4.1 — Health Check Configuration

| Field | Detail |
|-------|--------|
| Objective | Verify health check parameters match specification |
| Method | Review target group configuration in AWS Console |
| Expected | Path: `/health`, Interval: 10s, Timeout: 5s, Threshold: 2/2, Code: 200 |
| Pass Criteria | All parameters match |

### T4.2 — Target Group Reports All Healthy

| Field | Detail |
|-------|--------|
| Objective | Confirm all 6 registered targets are healthy |
| Method | `aws elbv2 describe-target-health --target-group-arn <TG_ARN>` |
| Expected | 6 targets in state `healthy`, 0 in `unhealthy` or `draining` |
| Pass Criteria | All targets healthy |

---

## Category 5 — Observability Tests

### T5.1 — VPC Flow Logs Active

| Field | Detail |
|-------|--------|
| Objective | Verify flow logs are capturing traffic |
| Method | Generate test traffic; check CloudWatch Logs group `/ec2/apache/logs` |
| Expected | Log streams contain ACCEPT entries for port 80 traffic through ALB |
| Pass Criteria | Log entries appear within 15 minutes of traffic |

### T5.2 — CloudWatch Dashboard Renders

| Field | Detail |
|-------|--------|
| Objective | Verify the monitoring dashboard shows live data |
| Method | Open `dashb-ironhack-first-project-1` in CloudWatch |
| Expected | CPU utilization graphs for all 6 instances; Unhealthy host count = 0; NAT bytes metrics present |
| Pass Criteria | All widgets show data within the last 5 minutes |

---

## Test Execution Order

1. T1.2, T1.1 — basic connectivity (blocking; must pass before others)
2. T1.3, T1.4, T1.5 — functional (parallel)
3. T2.1, T2.2, T2.3 — security (parallel, non-destructive)
4. T4.1, T4.2, T5.1, T5.2 — verification (parallel)
5. T3.4 — ASG self-healing (non-destructive; read-only config check)
6. T3.1 — instance failure (restore after; ASG will auto-replace)
7. T3.2 — AZ failure (restore after; most disruptive)
8. T3.3 — NAT HA (optional; restore after)
