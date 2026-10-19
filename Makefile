.DEFAULT_GOAL := help

TERRAFORM_DIR := .
TESTS_DIR     := tests
VENV_DIR      := tests/.venv
PYTHON        := $(VENV_DIR)/bin/python
PYTEST        := $(VENV_DIR)/bin/pytest

AWS_REGION        ?= us-east-1
ECS_CLUSTER_NAME  ?= ecs-managed-cluster
ECS_SERVICE_NAME  ?= nginx-app
ECS_LOG_GROUP     ?= /ecs/nginx-app

export AWS_REGION
export ECS_CLUSTER_NAME
export ECS_SERVICE_NAME
export ECS_LOG_GROUP

# ── Terraform ────────────────────────────────────────────────────────────────

.PHONY: init
init: ## terraform init
	terraform -chdir=$(TERRAFORM_DIR) init

.PHONY: upgrade
upgrade: ## terraform init -upgrade (required after provider version bump to ~> 6.15)
	terraform -chdir=$(TERRAFORM_DIR) init -upgrade

.PHONY: plan
plan: ## terraform plan
	terraform -chdir=$(TERRAFORM_DIR) plan

.PHONY: apply
apply: ## terraform apply (auto-approve)
	terraform -chdir=$(TERRAFORM_DIR) apply -auto-approve

.PHONY: destroy
destroy: ## terraform destroy (auto-approve)
	terraform -chdir=$(TERRAFORM_DIR) destroy -auto-approve

.PHONY: validate
validate: ## terraform validate + fmt check
	terraform -chdir=$(TERRAFORM_DIR) validate
	terraform -chdir=$(TERRAFORM_DIR) fmt -check -recursive

.PHONY: fmt
fmt: ## terraform fmt (write)
	terraform -chdir=$(TERRAFORM_DIR) fmt -recursive

.PHONY: output
output: ## show terraform outputs
	terraform -chdir=$(TERRAFORM_DIR) output

# ── Python / Tests ───────────────────────────────────────────────────────────

$(VENV_DIR):
	python3 -m venv $(VENV_DIR)
	$(PYTHON) -m pip install --quiet --upgrade pip
	$(PYTHON) -m pip install --quiet -r $(TESTS_DIR)/requirements.txt

.PHONY: venv
venv: $(VENV_DIR) ## create virtualenv and install deps

.PHONY: test
test: $(VENV_DIR) ## run all ECS tests
	$(PYTEST) $(TESTS_DIR) -v

.PHONY: test-cluster
test-cluster: $(VENV_DIR) ## run cluster tests only
	$(PYTEST) $(TESTS_DIR) -v -k "TestECSCluster"

.PHONY: test-service
test-service: $(VENV_DIR) ## run service tests only
	$(PYTEST) $(TESTS_DIR) -v -k "TestECSService"

.PHONY: test-logs
test-logs: $(VENV_DIR) ## run CloudWatch log tests only
	$(PYTEST) $(TESTS_DIR) -v -k "TestCloudWatchLogs"

.PHONY: test-fast
test-fast: $(VENV_DIR) ## run tests that don't poll (skip wait tests)
	$(PYTEST) $(TESTS_DIR) -v -k "not running_count and not log_streams and not log_events and not nginx_started"

# ── Composite ────────────────────────────────────────────────────────────────

.PHONY: push-nginx
push-nginx: ## push nginx:latest to ECR Private (run after first apply)
	$(eval ECR_URL := $(shell terraform -chdir=$(TERRAFORM_DIR) output -raw ecr_repository_url))
	aws ecr get-login-password --region $(AWS_REGION) | docker login --username AWS --password-stdin $(ECR_URL)
	docker pull nginx:latest
	docker tag nginx:latest $(ECR_URL):latest
	docker push $(ECR_URL):latest

.PHONY: deploy
deploy: init apply ## init + apply

.PHONY: deploy-test
deploy-test: deploy test ## init + apply + run tests

.PHONY: clean
clean: ## remove virtualenv
	rm -rf $(VENV_DIR)

# ── Debug ────────────────────────────────────────────────────────────────────

# Resolved lazily so targets work even before first apply
_VPC_ID      = $(shell aws ec2 describe-vpcs --filters Name=isDefault,Values=true \
                   --query 'Vpcs[0].VpcId' --output text --region $(AWS_REGION) 2>/dev/null)
_INSTANCE_ID = $(shell aws ec2 describe-instances \
                   --filters Name=tag:AmazonECSManaged,Values=true Name=instance-state-name,Values=running \
                   --query 'Reservations[0].Instances[0].InstanceId' --output text --region $(AWS_REGION) 2>/dev/null)
_INSTANCE_ROLE = $(ECS_CLUSTER_NAME)-ec2-instance-role
_1H_AGO      = $(shell date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%SZ 2>/dev/null \
                   || date -u -v-1H +%Y-%m-%dT%H:%M:%SZ)

.PHONY: debug-service
debug-service: ## service status + last 10 events
	@echo "=== Service: $(ECS_SERVICE_NAME) ==="
	@aws ecs describe-services \
	  --cluster $(ECS_CLUSTER_NAME) --services $(ECS_SERVICE_NAME) \
	  --query 'services[0].{status:status,running:runningCount,pending:pendingCount,desired:desiredCount,capacityProviders:capacityProviderStrategy[*].capacityProvider,events:events[:10]}' \
	  --output json --region $(AWS_REGION)

.PHONY: debug-tasks
debug-tasks: ## running + stopped tasks with stop reasons
	@echo "=== Running tasks ==="
	@aws ecs list-tasks --cluster $(ECS_CLUSTER_NAME) --desired-status RUNNING \
	  --output json --region $(AWS_REGION)
	@echo "=== Stopped tasks (last 5) ==="
	@ARNS=$$(aws ecs list-tasks --cluster $(ECS_CLUSTER_NAME) --desired-status STOPPED \
	  --query 'taskArns[:5]' --output text --region $(AWS_REGION)); \
	[ -z "$$ARNS" ] && echo "(none)" || \
	aws ecs describe-tasks --cluster $(ECS_CLUSTER_NAME) --tasks $$ARNS \
	  --query 'tasks[*].{id:taskArn,status:lastStatus,reason:stoppedReason,containers:containers[*].{name:name,exit:exitCode,reason:reason}}' \
	  --output json --region $(AWS_REGION)

.PHONY: debug-instances
debug-instances: ## ECS container instances + EC2 IP/state
	@echo "=== Container instances ==="
	@ARNS=$$(aws ecs list-container-instances --cluster $(ECS_CLUSTER_NAME) \
	  --query 'containerInstanceArns' --output text --region $(AWS_REGION)); \
	[ -z "$$ARNS" ] && echo "(none registered)" || \
	aws ecs describe-container-instances --cluster $(ECS_CLUSTER_NAME) \
	  --container-instances $$ARNS \
	  --query 'containerInstances[*].{ec2Id:ec2InstanceId,status:status,agent:agentConnected,provider:capacityProviderName,runningTasks:runningTasksCount}' \
	  --output json --region $(AWS_REGION)
	@echo "=== EC2 instances with AmazonECSManaged tag ==="
	@aws ec2 describe-instances \
	  --filters Name=tag:AmazonECSManaged,Values=true \
	  --query 'Reservations[*].Instances[*].{id:InstanceId,state:State.Name,publicIp:PublicIpAddress,privateIp:PrivateIpAddress,subnet:SubnetId,profile:IamInstanceProfile.Arn}' \
	  --output json --region $(AWS_REGION)

.PHONY: debug-connectivity
debug-connectivity: ## check if EC2 instance has internet (public IP) or needs VPC endpoints
	@echo "=== Managed instance network ==="
	@aws ec2 describe-instances \
	  --filters Name=tag:AmazonECSManaged,Values=true Name=instance-state-name,Values=running \
	  --query 'Reservations[*].Instances[*].{id:InstanceId,publicIp:PublicIpAddress,privateIp:PrivateIpAddress,subnet:SubnetId}' \
	  --output table --region $(AWS_REGION)
	@echo ""
	@echo "=== VPC Endpoints in default VPC ==="
	@aws ec2 describe-vpc-endpoints \
	  --filters Name=vpc-id,Values=$(_VPC_ID) \
	  --query 'VpcEndpoints[*].{Service:ServiceName,Type:VpcEndpointType,State:State}' \
	  --output table --region $(AWS_REGION)
	@echo ""
	@echo ">>> Required endpoints for private instances:"
	@echo "    ecs | ecs-agent | ecs-telemetry | ecr.api | ecr.dkr | logs | ssm | ssmmessages | ec2messages | s3 (gateway)"

.PHONY: debug-iam
debug-iam: ## show instance role policies + simulate key ECS/ECR actions
	@echo "=== Attached managed policies ==="
	@aws iam list-attached-role-policies --role-name $(_INSTANCE_ROLE) --output json
	@echo "=== Inline policy ==="
	@POLICIES=$$(aws iam list-role-policies --role-name $(_INSTANCE_ROLE) --query 'PolicyNames' --output text); \
	for p in $$POLICIES; do \
	  echo "--- $$p ---"; \
	  aws iam get-role-policy --role-name $(_INSTANCE_ROLE) --policy-name $$p \
	    --query 'PolicyDocument' --output json; \
	done
	@echo "=== IAM simulation: key ECS + ECR actions ==="
	@ROLE_ARN=$$(aws iam get-role --role-name $(_INSTANCE_ROLE) --query 'Role.Arn' --output text); \
	aws iam simulate-principal-policy \
	  --policy-source-arn $$ROLE_ARN \
	  --action-names \
	    ecs:RegisterContainerInstance \
	    ecs:Poll \
	    ecs:DiscoverPollEndpoint \
	    ecr:GetAuthorizationToken \
	    ecr:BatchGetImage \
	    logs:CreateLogStream \
	    logs:PutLogEvents \
	  --resource-arns '*' \
	  --query 'EvaluationResults[*].{Action:EvalActionName,Decision:EvalDecision}' \
	  --output table

.PHONY: debug-cloudtrail
debug-cloudtrail: ## recent RunInstances + CreateFleet events (last 1h)
	@echo "=== RunInstances (last 1h) — look for publicIp: NONE ==="
	@aws cloudtrail lookup-events \
	  --lookup-attributes AttributeKey=EventName,AttributeValue=RunInstances \
	  --start-time $(_1H_AGO) \
	  --query 'Events[*].{time:EventTime,id:EventId,event:CloudTrailEvent}' \
	  --output json --region $(AWS_REGION) \
	  | python3 scripts/parse_cloudtrail.py
	@echo "=== CreateFleet (last 1h) ==="
	@aws cloudtrail lookup-events \
	  --lookup-attributes AttributeKey=EventName,AttributeValue=CreateFleet \
	  --start-time $(_1H_AGO) \
	  --query 'Events[*].{time:EventTime,fleet:EventId}' \
	  --output json --region $(AWS_REGION)

.PHONY: debug-logs
debug-logs: ## last 50 log events from most recent CloudWatch stream
	@echo "=== Log group: $(ECS_LOG_GROUP) ==="
	@STREAM=$$(aws logs describe-log-streams \
	  --log-group-name $(ECS_LOG_GROUP) \
	  --order-by LastEventTime --descending --limit 1 \
	  --query 'logStreams[0].logStreamName' --output text --region $(AWS_REGION) 2>/dev/null); \
	[ "$$STREAM" = "None" ] || [ -z "$$STREAM" ] && echo "(no log streams yet)" || { \
	  echo "Stream: $$STREAM"; \
	  aws logs get-log-events \
	    --log-group-name $(ECS_LOG_GROUP) \
	    --log-stream-name "$$STREAM" \
	    --limit 50 \
	    --query 'events[*].message' \
	    --output text --region $(AWS_REGION); \
	}

.PHONY: debug-sg
debug-sg: ## security groups for managed instances + VPC endpoints
	@echo "=== SG: managed instances ==="
	@SG=$$(aws ec2 describe-security-groups \
	  --filters Name=group-name,Values=$(ECS_CLUSTER_NAME)-managed-instances-sg \
	  --query 'SecurityGroups[0].GroupId' --output text --region $(AWS_REGION) 2>/dev/null); \
	[ -z "$$SG" ] || [ "$$SG" = "None" ] && echo "(not found)" || \
	aws ec2 describe-security-groups --group-ids $$SG \
	  --query 'SecurityGroups[0].{id:GroupId,inbound:IpPermissions,outbound:IpPermissionsEgress}' \
	  --output json --region $(AWS_REGION)
	@echo "=== SG: VPC endpoints ==="
	@SG=$$(aws ec2 describe-security-groups \
	  --filters Name=group-name,Values=$(ECS_CLUSTER_NAME)-vpc-endpoints-sg \
	  --query 'SecurityGroups[0].GroupId' --output text --region $(AWS_REGION) 2>/dev/null); \
	[ -z "$$SG" ] || [ "$$SG" = "None" ] && echo "(not found)" || \
	aws ec2 describe-security-groups --group-ids $$SG \
	  --query 'SecurityGroups[0].{id:GroupId,inbound:IpPermissions,outbound:IpPermissionsEgress}' \
	  --output json --region $(AWS_REGION)

.PHONY: debug-all
debug-all: debug-service debug-instances debug-connectivity debug-iam debug-logs ## run all debug targets

# ── MCP / Claude ─────────────────────────────────────────────────────────────

GRAFANA_URL              ?= https://grafana.arcamh.com
GRAFANA_TOKEN            ?=
GRAFANA_CF_CLIENT_ID     ?=
GRAFANA_CF_CLIENT_SECRET ?=
CLAUDE_JSON              := $(HOME)/.claude.json

.PHONY: mcp-grafana
mcp-grafana: ## configure grafana MCP server in ~/.claude.json
	@test -n "$(GRAFANA_TOKEN)" || { echo "Error: GRAFANA_TOKEN is required"; exit 1; }
	@jq --arg url    "$(GRAFANA_URL)" \
	    --arg token  "$(GRAFANA_TOKEN)" \
	    --arg cf_id  "$(GRAFANA_CF_CLIENT_ID)" \
	    --arg cf_sec "$(GRAFANA_CF_CLIENT_SECRET)" \
	    '.mcpServers.grafana = {
	      "command": "mcp-grafana",
	      "env": {
	        "GRAFANA_URL": $$url,
	        "GRAFANA_SERVICE_ACCOUNT_TOKEN": $$token,
	        "GRAFANA_EXTRA_HEADERS": ("{\"CF-Access-Client-Id\": \"" + $$cf_id + "\", \"CF-Access-Client-Secret\": \"" + $$cf_sec + "\"}")
	      }
	    }' $(CLAUDE_JSON) > /tmp/.claude.tmp && mv /tmp/.claude.tmp $(CLAUDE_JSON)
	@echo "Grafana MCP configured in $(CLAUDE_JSON)"

# ── Help ─────────────────────────────────────────────────────────────────────

.PHONY: help
help:
	@grep -E '^[a-zA-Z_-]+:.*##' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*##"}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'
