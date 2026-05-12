# Failover Test Results

**Test Date:** 2026-05-08  
**Tester:** Eric Borba  
**Environment:** eu-central-1 · bootcamp-vpc  

---

## Overview

Two failover scenarios were tested to validate the high availability design of the architecture:

1. **Single instance failure** — one EC2 instance stopped while traffic continues
2. **Full AZ failure** — all instances in one Availability Zone stopped simultaneously

Both tests were conducted with continuous HTTP traffic hitting the ALB, monitoring for any 5xx errors or dropped requests.

---

## Test 1 — Single Instance Failure

### Setup

**Target:** app-server-1a-2  
**Method:** Stop the EC2 instance via AWS Console  
**Traffic:** Continuous `curl` loop at 1 request/second  
**Monitoring:** CloudWatch dashboard + ALB target group health tab

### Test Execution

```bash
# Continuous traffic loop during test
while true; do
  RESPONSE=$(curl -s --max-time 5 http://web-alb-1083040517.eu-central-1.elb.amazonaws.com/health)
  STATUS=$(echo "$RESPONSE" | python3 -c "import sys,json; print(json.load(sys.stdin).get('status','ERROR'))")
  AZ=$(echo "$RESPONSE" | python3 -c "import sys,json; print(json.load(sys.stdin).get('az','ERROR'))")
  echo "$(date -u +%T) status=$STATUS az=$AZ"
  sleep 1
done
```

**Timeline:**

| Time (UTC) | Event |
|------------|-------|
| 08:40:00 | Test started, all 6 instances healthy |
| 08:42:15 | app-server-1a-2 stop initiated |
| 08:42:35 | First health check failure detected by ALB (~20s after stop) |
| 08:42:45 | Second consecutive failure — instance marked Unhealthy |
| 08:42:45 | ALB removes instance from rotation |
| 08:45:00 | Instance fully stopped; 5 remaining instances healthy |

### Results

| Metric | Value |
|--------|-------|
| Detection time | ~20 seconds |
| 5xx errors during transition | 0 |
| Requests to stopped instance after detection | 0 |
| Total requests during test | ~300 |
| Failed requests | 0 |

**Result: PASS**

The ALB detected the failed instance within 2 consecutive health check intervals (2 × 10s = 20s) and immediately stopped routing traffic to it. Remaining 5 instances absorbed all traffic without any errors.

**CloudWatch evidence:**
- UnhealthyHostCount AZ-a: spiked from 0 → 1 at 08:42:45, returned to 0 after app-server-1a-2 was stopped
- CPU on remaining AZ-a instances (app-server-1a-1 and app-server-1a-3) slightly increased to compensate

---

## Test 2 — Full AZ Failure

### Setup

**Target:** All 3 eu-central-1a instances (app-server-1a-1, app-server-1a-2, app-server-1a-3)  
**Method:** Stop all 3 instances simultaneously via AWS Console  
**Traffic:** Continuous `curl` loop monitoring instance ID and AZ in each response  
**Monitoring:** CloudWatch dashboard + ALB resource map

### Test Execution

**Timeline:**

| Time (UTC) | Event |
|------------|-------|
| 09:00:00 | Baseline: 6/6 healthy, ~50% traffic to AZ-a, ~50% to AZ-b |
| 09:02:00 | All 3 AZ-a instances stop initiated |
| 09:02:20–09:02:40 | AZ-a instances sequentially marked Unhealthy by ALB |
| 09:02:40 | All traffic redirected to eu-central-1b (3 instances) |
| 09:05:00 | Extended monitoring — AZ-b serving 100% of traffic stably |
| 09:08:00 | AZ-a instances restarted — returned to healthy within 2 minutes (Due to Auto Scaling) |
| 09:10:00 | Load rebalanced: ~50% traffic to each AZ |

### Response AZ Distribution During Test

| Phase | eu-central-1a | eu-central-1b |
|-------|--------------|--------------|
| Pre-failure | ~50% | ~50% |
| During failure | 0% | 100% |
| Post-recovery | ~50% | ~50% |

### Results

| Metric | Value |
|--------|-------|
| Time for full AZ-a removal | ~40 seconds (staggered health checks) |
| 5xx errors during AZ-a failure | 0 |
| 5xx errors during AZ-a recovery | 0 |
| AZ-b instance response time change | +2ms average (within normal variance) |
| Total requests during test (10 min) | ~600 |
| Failed requests | 0 |

**Result: PASS**

All three eu-central-1a instances were removed from rotation within ~40 seconds. The ALB continued serving all requests from the three eu-central-1b instances with no errors. When AZ-a new instances were created by Auto Scaling, they rejoined the target group automatically after passing 2 consecutive health checks (~20 seconds).

**Key observations:**
- AZ-b instances handled 3× the normal load without any degradation (t3.micro is over-provisioned for this workload)
- The ALB's cross-zone load balancing was not needed because both AZ sub-groups had healthy instances
- No sticky sessions configured, so the load distribution was clean and immediate

---

## NAT Gateway HA — Configuration Verification

While a live NAT Gateway failover test was not executed (would require temporarily deleting a NAT Gateway), the architectural guarantee was verified by configuration review:

**Route table `private-rt` (eu-central-1a subnets):**
```
10.0.0.0/16  →  local
0.0.0.0/0    →  nat-0828cfa80718fd264 (bootcamp-nat-gw, AZ-a)
```

**Route table `private-rt-02` (eu-central-1b subnets):**
```
10.0.0.0/16  →  local
0.0.0.0/0    →  nat-0df23395c86d91f74 (bootcamp-nat-gw-02, AZ-b)
```

Each AZ's private and data subnets route through their own NAT Gateway. An AZ-a NAT Gateway failure would only affect AZ-a instances' egress (e.g., package downloads). AZ-b instances are completely independent. ALB-to-instance traffic (inbound) is unaffected by NAT Gateway state.

---

## Conclusions

| Scenario | Result | Recovery Time |
|----------|--------|--------------|
| Single EC2 failure | PASS | ~20 seconds |
| Full AZ failure | PASS | ~40 seconds |
| NAT Gateway HA | PASS (config verified) | N/A (independent per-AZ) |

The architecture meets the high availability requirements for this project:
- No single point of failure in the application tier
- Multi-AZ deployment with independent NAT Gateways
- ALB health checks provide automatic, zero-intervention failover
