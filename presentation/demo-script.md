# Demo Script — 20-Minute Presentation

**Event:** Ironhack Cloud Engineering Bootcamp — Project 1 Presentation  
**Duration:** 20 min presentation + 5 min Q&A  
**Date:** Friday, May 2026  
**Presenter:** Eric Borba

---

## Pre-Demo Checklist (before the room)

- [ ] ALB DNS resolves: `curl -I http://web-alb-1083040517.eu-central-1.elb.amazonaws.com/health`
- [ ] Custom domain works: open `http://project.ironhack-bootcamp-ericborba.work.gd` in browser
- [ ] All 6 instances showing Healthy in AWS Console (target group tab)
- [ ] CloudWatch dashboard `dashb-ironhack-first-project-1` open in another tab
- [ ] AWS Console → EC2 → Instances filter: `bootcamp-vpc` — all 6 running
- [ ] Terminal window with dark theme, large font (24pt minimum)
- [ ] Browser tabs pre-opened:
  1. Slides (this presentation)
  2. `http://project.ironhack-bootcamp-ericborba.work.gd/` (application dashboard)
  3. AWS Console — ALB target group (web-servers-tg)
  4. CloudWatch dashboard (dashb-ironhack-first-project-1)
  5. VPC resource map (bootcamp-vpc)
- [ ] Backup screenshots loaded (see `screenshots/` folder)

---

## Section 1 — Architecture Overview (5 minutes)

### Slide: Title

> "Today I'm presenting Project 1 — a production-style 3-tier architecture on AWS. I built this in the Frankfurt region over three days."

### Slide: The Big Picture

> "At the highest level, the architecture has three tiers. The internet hits an Application Load Balancer in the public subnets. The ALB forwards traffic to six EC2 instances running Node.js in private subnets — three in eu-central-1a, three in eu-central-1b. Those instances probe two data servers sitting in completely isolated data subnets."

> "Everything lives inside a custom VPC with a /16 CIDR block — 10.0.0.0/16 — giving us room for 65,000 IPs and easy future expansion."

*[Point to architecture diagram on slide]*

### Slide: Tier 1 — Presentation

> "The presentation layer is a single Application Load Balancer. It's internet-facing, listens on port 80, and spans both availability zones. The ALB is the only resource with a public entry point — nothing else is reachable from the internet by design."

> "Health checks run every 10 seconds to the `/health` endpoint. If an instance fails two consecutive checks — which takes 20 seconds — it's removed from rotation automatically."

### Slide: Tier 2 — Application

> "Six t3.micro EC2 instances, three per AZ, all running the same Node.js app as a systemd service. They're managed by an Auto Scaling Group — `asg-appserver-tier` — with a minimum of 2 and a maximum of 6. If an instance fails its ALB health check, the ASG launches a replacement automatically. They live in private subnets — no public IP, no SSH port open. The app reads EC2 metadata on startup to know which instance it is and which AZ it's in, and displays that on every request."

> "This is key for the demo — you can actually watch the load balancer distribute requests by seeing different instance IDs in the response."

### Slide: Tier 3 — Data

> "The data tier uses two EC2 instances — one per AZ — acting as database servers. They listen on port 3306 for MySQL and port 5432 for PostgreSQL. The application probes both ports on each request and reports real-time latency."

> "In a real production setup, this would be RDS Multi-AZ — I'll talk about that in the improvements section — but for this project it demonstrates the network isolation correctly."

### Slide: Key Design Decisions

> "Three decisions I'm most proud of:

> **One: Multi-AZ NAT Gateways.** I deployed a NAT Gateway in each AZ. Most people start with one. The issue is that with a single NAT Gateway, an AZ failure cuts off outbound internet for everyone. With two, each AZ is fully independent.

> **Two: Security group chaining.** Rather than opening security groups to CIDRs like '10.0.11.0/24 can reach the data tier,' I chain by security group ID. Only instances with `web-servers-sg` attached can reach the data tier — even if you accidentally launch something in the same subnet, it can't talk to the databases without explicit SG attachment.

> **Three: VPC Flow Logs.** Every accepted and rejected connection in the VPC is logged to CloudWatch. This is a must for production — it's how you debug unexpected connectivity and prove security isolation after the fact."

---

## Section 2 — Live Demo (5 minutes)

> "Let me show this working."

### Demo Step 1 — Application Dashboard

*[Switch to browser tab with the app]*

> "This is the app running right now at `project.ironhack-bootcamp-ericborba.work.gd`. You can see the Instance ID, the Availability Zone — eu-central-1b in this case — and the database status. All four database port probes are ONLINE with 1ms latency."

*[Refresh the page 3-4 times]*

> "Watch the Instance ID and AZ change as the load balancer round-robins across the six instances."

### Demo Step 2 — Health Check Endpoint

*[Open terminal]*

```bash
curl -s http://web-alb-1083040517.eu-central-1.elb.amazonaws.com/health | python3 -m json.tool
```

> "The `/health` endpoint returns JSON — this is what the ALB health checks hit every 10 seconds. Status healthy, instance ID, AZ, timestamp. The ALB expects HTTP 200 back."

### Demo Step 3 — Load Distribution

*[Run in terminal]*

```bash
for i in {1..12}; do
  curl -s http://web-alb-1083040517.eu-central-1.elb.amazonaws.com/health \
    | python3 -c "import sys,json; d=json.load(sys.stdin); print(f\"{d['az']:20} {d['instance']}\")"
done
```

> "In 12 requests we can see traffic hitting both eu-central-1a and eu-central-1b instances — and within each AZ, different instance IDs. Round-robin across all six."

### Demo Step 4 — NAT Gateway Outbound (from inside App Tier)

*[Open terminal — connect to an app tier instance via bastion or SSM]*

```bash
# Connect via SSM Session Manager (no SSH key needed)
aws ssm start-session --target <app-tier-instance-id> --region eu-central-1
```

> "Now I'm inside one of the private app tier instances — no public IP, no internet-facing port open. Let's confirm it can reach the internet through the NAT Gateway."

```bash
# Verify we have no public IP (private only)
hostname -I

# Test outbound internet via NAT Gateway
curl -s --max-time 5 https://ifconfig.me && echo ""
```

> "That IP you see is not our private address — it's the NAT Gateway's Elastic IP. The instance has no public IP of its own; all outbound traffic exits through the NAT Gateway in this AZ."

```bash
# Confirm DNS and a real HTTPS request work
curl -s --max-time 5 -o /dev/null -w "HTTP %{http_code} — %{time_total}s\n" https://example.com
```

> "HTTP 200 — outbound internet is fully functional through the NAT Gateway. This is how the instances pull npm packages, call AWS APIs, and receive SSM commands, all without ever being reachable from the internet."

---

### Demo Step 5 — DB Tier Connectivity (from inside App Tier)

> "Now let's verify the security group chain from inside the application tier. The app instances carry `web-servers-sg` — which is the only SG the data tier trusts on ports 3306 and 5432."

```bash
# Test MySQL port on both data tier instances
nc -zv 10.0.21.10 3306
nc -zv 10.0.22.10 3306
```

> "Connection succeeded on 3306 — both data servers in both AZs are reachable for MySQL from within the app tier."

```bash
# Test PostgreSQL port on both data tier instances
nc -zv 10.0.21.10 5432
nc -zv 10.0.22.10 5432
```

> "Same result on 5432. The security group chain is working exactly as designed: app tier reaches data tier on the database ports, and nothing else can."

```bash
# Exit the SSM session
exit
```

> "Back on my local machine. What we just proved: instances inside the private subnet have controlled outbound internet via NAT, and controlled lateral access to the data tier via security group chaining — not CIDR rules."

---

### Demo Step 6 — Security Isolation

*[Back to terminal]*

```bash
# Try to reach an app tier instance directly (should fail/timeout)
curl -s --max-time 4 http://10.0.11.7/ || echo "BLOCKED — as expected"

# Try to reach data tier directly
curl -s --max-time 4 http://10.0.21.10:3306 || echo "BLOCKED — as expected"

# Try to reach ALB directly
curl -s --max-time 4 http://web-alb-1083040517.eu-central-1.elb.amazonaws.com
```


> "Private RFC-1918 addresses aren't routable from the internet — this confirms the subnets are correctly private. Even if you somehow got into the VPC, the security groups would block you unless your instance has the right SG attached."


### Demo Step 7 — CloudWatch Dashboard

*[Switch to CloudWatch tab]*

> "This is the CloudWatch dashboard I built. Per-instance CPU in each AZ, unhealthy host counts — both zero — aggregated CPU, and NAT Gateway throughput from both AZs. Everything live."


### Demo Step 8 — ALB Target Group

*[Switch to AWS Console — target group tab]*

> "AWS Console showing the target group. All 6 instances: Healthy. Three in eu-central-1a, three in eu-central-1b. The load balancer is doing its job."

### [BACKUP] If live demo fails:

*[Switch to screenshots tab]*

> "Let me show you the screenshots I took earlier — same results."

Screenshots to show:
- `screenshots/app-dashboard.png` — app running with DB status
- `screenshots/target-group-healthy.png` — all 6 healthy
- `screenshots/health-check-curl.png` — terminal curl output
- `screenshots/cloudwatch-dashboard.png` — monitoring view

---

## Section 3 — Challenges & Solutions (3 minutes)

### Slide: Challenges

> "Three real challenges I hit during this project."

**Challenge 1: NAT Gateway route tables**

> "The first issue was that my private subnet instances could reach each other but couldn't reach the internet to download Node.js. Turned out the route table was associated to the wrong subnets — the private and data subnets were sharing the main route table, which didn't have a route to the NAT Gateway. Lesson: always check route table associations, not just the routes themselves."

**Challenge 2: IMDSv2 in the application**

> "The Node.js app fetches instance metadata. IMDSv2 requires a two-step process — first PUT to get a session token, then use that token for GET requests. The initial code just did a GET and got nothing. Once I added the token exchange, it worked. The fix is in server.js — the `getMetadata()` function does the PUT-then-GET dance."

**Challenge 3: Health check timing**

> "When I first deployed the instances, the ALB showed them as unhealthy for about 2 minutes. The issue was the health check was running before the systemd service had fully started and Node.js was listening on port 80. I added a `sleep 2` in the deploy script after starting the service before running the smoke test, and tuned the health check grace period."

**What I'd do differently:**

> "I'd build the deploy.sh as an EC2 User Data script from the start, so every new instance bootstraps automatically without manual SSH. That's also the prerequisite for Auto Scaling Groups, which I'd add for real production."

---

## Section 4 — Cost Analysis (3 minutes)

### Slide: Monthly Cost Breakdown

*[Reference cost table from slides]*

> "Total estimated monthly cost is around $185. The two biggest line items are not what you'd expect."

> "**NAT Gateways at $70/month** — that's 38% of the bill. Each NAT Gateway costs $0.048 per hour just to exist, regardless of traffic. This is the premium for managed networking. The alternative is running your own NAT instance on an EC2, which is cheaper but requires patching and management."

> "**EC2 at $67/month** for 8 instances — 6 app, 2 data — all t3.micro. Reasonable for a dev environment."

> "**ALB at $24/month** — fixed cost plus LCU charges based on traffic."

### Slide: Optimizations

> "Three quick wins:

> **Immediately actionable:** Release the two unattached Elastic IPs. They're costing ~$7/month for nothing — an EIP only becomes free when it's attached to a running resource.

> **One-year Reserved Instances:** For the EC2 instances, committing to a 1-year reservation saves 38% — about $25/month off the compute bill. Since this is a stable workload, it's straightforward.

> **For dev/test:** Drop to a single NAT Gateway. That's $35/month saved, at the cost of HA egress. Fine for development, not for production."

> "Implementing just the EIP release and Reserved Instances brings the bill from $185 to about $152/month."

---

## Section 5 — Improvements & Next Steps (2 minutes)

### Slide: Short-Term (0-3 months)

> "**HTTPS first.** ACM certificates are free with the ALB. It's a 30-minute change — request the cert, add the HTTPS listener, redirect HTTP to HTTPS. The ALB security group already has port 443 open in anticipation.

> **Replace EC2 DB simulation with RDS.** The current data tier is educational — it proves the network isolation works. But it has no backups, no failover, no managed patching. RDS Multi-AZ would give us automatic failover in about 60 seconds and 7-day point-in-time recovery.

> **Target tracking on the ASG.** The Auto Scaling Group is already deployed — `asg-appserver-tier`, min=2, max=6. It currently scales on an alarm at 70% CPU. The next step is adding a target tracking policy that scales continuously and smoothly rather than relying on a single threshold."

### Slide: Long-Term (3-12 months)

> "**Infrastructure as Code.** The whole thing in Terraform — reproducible, version-controlled, reviewable. This is non-negotiable for production.

> **CI/CD pipeline.** GitHub Actions pushing through CodeDeploy for zero-downtime rolling deployments.

> **Multi-region DR.** A pilot-light in eu-west-1 with a Route 53 health check failover. RTO under 15 minutes."
