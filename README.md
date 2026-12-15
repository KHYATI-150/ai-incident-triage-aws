# Resilient order platform with AI incident triage (AWS)

[![CI](https://github.com/KHYATI-150/ai-incident-triage-aws/actions/workflows/ci.yml/badge.svg)](https://github.com/KHYATI-150/ai-incident-triage-aws/actions/workflows/ci.yml)

An order-processing service on AWS that stays up under load, shows you when something is wrong, and **emails the on-call engineer an AI-written diagnosis with a suggested first step** when an alarm fires. Everything is Terraform, containers are scanned, and a CI/CD pipeline deploys with no stored AWS keys.

![Architecture](docs/architecture.png)

## The problem
Production systems fail under load, and on-call engineers lose time reading logs to find the cause. This project builds the full path: take orders reliably, survive spikes and failures, detect problems, and shorten the time to a first diagnosis.

## How it works
1. **Order flow.** A client calls an API running as two containers on **ECS Fargate** behind an **Application Load Balancer**. The API validates the order, gives it an ID and puts it on an **SQS** queue. A worker service reads the queue and saves each order to **DynamoDB**.
2. **Reliability.** The queue absorbs traffic spikes. The worker deletes a message only after the order is saved, and saves are idempotent (a conditional write), so retries never create duplicates. An order that fails 3 times moves to a **dead-letter queue**.
3. **Observability.** Services write structured JSON logs. CloudWatch turns them into metrics, six alarms watch queue depth, order age, dead-letter queue, worker failures, API errors and unhealthy containers, and a dashboard shows all of it.
4. **AI triage.** An alarm triggers **EventBridge**, which runs a **Lambda**. It gathers queue depth, a 15-minute metric timeline, ECS service state and matching error logs into one report, sends it with a short runbook to **Amazon Bedrock** (Claude Haiku 4.5), and emails the diagnosis through **SNS**. If the AI call fails, the alert still goes out with the evidence.
5. **CI/CD.** GitHub Actions runs tests, Terraform format and validation, a Checkov scan, and builds and scans both images. On `main`, a second workflow pushes the images to ECR using **GitHub OIDC** (short-lived credentials, no stored keys).

## Results
All load tests ran against the deployed stack (ECS Fargate behind an ALB in `ap-southeast-2`), using [`hey`](https://github.com/rakyll/hey) from Dublin. Latency therefore includes about 0.3 s of round trip to Sydney. Raw output is in [`results/`](results/).

| Test | Load | Requests accepted | Errors | Latency p50 / p95 / p99 |
|---|---|---|---|---|
| Baseline | ~10 req/s for 30 s | 300 of 300 | 0 | 0.38 / 0.45 / 0.88 s |
| 10x spike | 98.6 req/s for 60 s | 5,967 of 5,967 | 0 | 0.42 / 0.58 / 0.68 s |
| Sustained traffic | 29.8 req/s for 60 s | 1,800 of 1,800 | 0 | 0.37 / 0.44 / 0.57 s |

- **Zero orders lost.** After the baseline and spike runs, DynamoDB held 6,267 orders: exactly 300 + 5,967. The queue and the dead-letter queue were both empty afterwards.
- **The queue absorbed the spike.** Queue depth peaked at about 1,170 waiting orders and drained as the worker caught up. Container CPU peaked at about 29%, so there was spare capacity.
- **Worker outage.** With the worker switched off, 15 orders were accepted and waited in the queue; after the worker came back all 15 were saved. Alarms fired during the outage and cleared on recovery.
- **Bad data is isolated.** A malformed message was retried 3 times and moved to the dead-letter queue without blocking good orders.

![Dashboard during the spike](docs/dashboard-spike.png)

### AI triage example
During a staged incident (worker scaled to zero, 15 orders waiting), the alarm fired and this arrived by email:

```
Alarm: orders-oldest-message-age
Reason: Threshold Crossed: 1 datapoint [123.0] was greater than the threshold (120.0).

SUMMARY: Orders are accumulating in the queue because the worker service has zero running tasks.
LIKELY CAUSE: The orders-worker service has desired count 0 and 0 running tasks, so no messages
are being processed. The evidence shows "running": 0 and "desired": 0, while 15 orders wait in
the queue with the oldest at 123 seconds.
NEXT STEP: Scale the worker back to 1 task using: aws ecs update-service --cluster orders-cluster
--service orders-worker --desired-count 1
CONFIDENCE: high, because the runbook directly addresses this scenario and the metrics confirm
zero worker capacity with pending orders.
```

![AI triage email](docs/ai-triage-email.png)

Timing: The email arrived about two minutes after the metric datapoint that tripped the alarm (23:56 to 23:58 on 11 December). Most of that is CloudWatch's own evaluation and email delivery. I did not time a manual diagnosis, so I make no speed comparison. This was a single run on an incident I staged myself, so I already knew the cause; treat it as indicative, not a benchmark.

**Design choices.** The model is told to use only the evidence, say so when the cause isn't visible, and keep to a fixed format. Log text is treated as untrusted input (wrapped in tags, with an instruction to ignore any instructions inside it) because logs can contain user-supplied data. The Lambda can call exactly one model through one inference profile and publish to one topic.

## Security and supply-chain decisions
- **Least privilege.** Separate IAM roles for pulling images, for the API (send to one queue), for the worker (read one queue, write one table), for the incident Lambda (read-only evidence), and for GitHub Actions (push to two repositories only).
- **No stored cloud keys in CI.** GitHub OIDC role, trusted only for this repository's `main` branch (GitHub's immutable repository identity). 
- **Network.** The load balancer accepts traffic only from my own IP; containers accept traffic only from the load balancer; the worker accepts no inbound traffic at all.
- **Pinned third-party actions.** Every third-party action is pinned to a full commit ID, with Dependabot proposing updates. I originally pinned a tag that its maintainers later removed while responding to a supply-chain attack, which is why.
- **Image scanning.** Trivy runs in CI and fails the build on a fixable CRITICAL vulnerability; ECR also scans on push. Before patching the operating system layer in the Dockerfiles, the API image had 13 high, 7 medium and 1 low finding. After (ECR scan of the rebuilt API image): 5 high, 2 medium, 0 low. Remaining findings: Trivy reports no HIGH or CRITICAL issues that have a published fix, so what remains is waiting on upstream patches and will be picked up by the next base-image rebuild..
- **Checkov** reports on the Terraform in CI (report mode). Known gaps I accepted for a short-lived demo environment, and what production would add: HTTPS with a certificate on the load balancer, KMS keys with rotation for queues, tables and logs, DynamoDB point-in-time recovery, longer log retention, access logs and deletion protection on the load balancer, a private network with VPC endpoints instead of public IPs, remote Terraform state with locking, and a code-signing and dead-letter configuration for the Lambda.

## Cost and operations
The stack is created for a test session and destroyed afterwards (`terraform destroy`), so nothing runs between sessions. Only the container registries and the GitHub OIDC role persist. The account is on the AWS Free plan (credits).

## Deploy it
Requires Terraform, the AWS CLI, Docker and an AWS account. All commands run from the repository root.

```bash
# 1. Registries and the GitHub OIDC role (persistent)
cd infra/ecr
terraform init
terraform apply -var "github_owner_id=<id>" -var "github_repo_id=<id>"

# 2. Push images (CI does this on every merge to main), or build and push by hand.

# 3. The platform (temporary)
cd ../
export TF_VAR_alert_email="you@example.com"
terraform init
terraform apply -var "allowed_cidr=$(curl -s https://checkip.amazonaws.com)/32"
# confirm the SNS subscription email, then:
curl -X POST "http://$(terraform output -raw alb_dns_name)/orders" \
  -H 'Content-Type: application/json' -d '{"items":["book"]}'

# 4. Tear it down
terraform destroy -var "allowed_cidr=$(curl -s https://checkip.amazonaws.com)/32"
```

The Bedrock model needs the one-time Anthropic use-case form in the AWS console before the triage step can call it.

## Repository layout
```
api/                 Order API (Flask on gunicorn) and tests
worker/              Queue worker and tests
incident-collector/  Lambda that gathers evidence and calls Bedrock
infra/               Terraform: queues, table, ECS, load balancer, alarms, dashboard, Lambda
infra/ecr/           Terraform: registries and GitHub OIDC role (persistent)
.github/workflows/   CI and image-push workflows
results/             Load test output and a sample incident report
docs/                Diagram and screenshots
```

## Limitations and next steps
- One region and one environment; Terraform state is local, so a team would need remote state.
- HTTP only, restricted to a single IP, to keep the demo simple.
- The AI-versus-manual timing is one staged incident, not a study.
- Next: HTTPS, auto scaling the worker on queue depth, and replaying past incidents to evaluate the triage prompt.
