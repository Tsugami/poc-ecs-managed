"""
ECS service smoke tests.

Prerequisites:
  - AWS credentials configured (env vars, ~/.aws/credentials, or instance role)
  - Terraform already applied

Environment variables (override defaults):
  AWS_REGION         default: us-east-1
  ECS_CLUSTER_NAME   default: ecs-managed-cluster
  ECS_SERVICE_NAME   default: nginx-app
  ECS_LOG_GROUP      default: /ecs/nginx-app

Note: ECS Managed Instances use a specialized AMI that does NOT register with
SSM Fleet Manager. SSM messaging (ssmmessages/ec2messages) is used internally
by ECS Exec, not for SSM agent registration.
"""

import time
import pytest

MAX_WAIT_SECONDS = 120
POLL_INTERVAL = 5

ERROR_KEYWORDS = ("failed", "error", "unauthorized", "resourceinitializationerror", "exception")


def _poll(fn, timeout=MAX_WAIT_SECONDS, interval=POLL_INTERVAL):
    """Poll fn() until it returns truthy or timeout. Returns last result."""
    deadline = time.time() + timeout
    result = fn()
    while not result and time.time() < deadline:
        time.sleep(interval)
        result = fn()
    return result


# ---------------------------------------------------------------------------
# Session fixtures: wait once, reused by all tests
# ---------------------------------------------------------------------------

@pytest.fixture(scope="session")
def container_instance(ecs_client, cluster_name):
    """Wait for an ACTIVE container instance; return its description dict."""
    def _check():
        arns = ecs_client.list_container_instances(cluster=cluster_name).get("containerInstanceArns", [])
        if not arns:
            return None
        instances = ecs_client.describe_container_instances(
            cluster=cluster_name, containerInstances=arns[:1]
        )["containerInstances"]
        return instances[0] if instances and instances[0]["status"] == "ACTIVE" else None

    instance = _poll(_check)
    assert instance, f"No ACTIVE container instance in '{cluster_name}' after {MAX_WAIT_SECONDS}s"
    return instance


@pytest.fixture(scope="session")
def running_task(ecs_client, cluster_name, service_name):
    """Wait for runningCount >= 1; return the task description dict."""
    def _check():
        svc = ecs_client.describe_services(cluster=cluster_name, services=[service_name])["services"]
        if not svc or svc[0]["runningCount"] < 1:
            return None
        arns = ecs_client.list_tasks(cluster=cluster_name, desiredStatus="RUNNING").get("taskArns", [])
        if not arns:
            return None
        tasks = ecs_client.describe_tasks(cluster=cluster_name, tasks=arns[:1])["tasks"]
        return tasks[0] if tasks and tasks[0]["lastStatus"] == "RUNNING" else None

    task = _poll(_check)
    assert task, f"No RUNNING task in '{cluster_name}' after {MAX_WAIT_SECONDS}s"
    return task


@pytest.fixture(scope="session")
def log_stream(logs_client, log_group_name):
    """Wait for a log stream with events; return (stream_name, events)."""
    def _check():
        streams = logs_client.describe_log_streams(
            logGroupName=log_group_name,
            orderBy="LastEventTime",
            descending=True,
            limit=5,
        ).get("logStreams", [])
        if not streams:
            return None
        for s in streams:
            events = logs_client.get_log_events(
                logGroupName=log_group_name,
                logStreamName=s["logStreamName"],
                limit=50,
            ).get("events", [])
            if events:
                return s["logStreamName"], events
        return None

    result = _poll(_check)
    assert result, f"No log events in '{log_group_name}' after {MAX_WAIT_SECONDS}s"
    return result


# ---------------------------------------------------------------------------
# Cluster
# ---------------------------------------------------------------------------

class TestECSCluster:
    def test_cluster_exists(self, ecs_client, cluster_name):
        clusters = ecs_client.describe_clusters(clusters=[cluster_name])["clusters"]
        active = [c for c in clusters if c["status"] != "INACTIVE"]
        assert active, f"Cluster '{cluster_name}' not found or inactive"

    def test_cluster_active(self, ecs_client, cluster_name):
        clusters = ecs_client.describe_clusters(clusters=[cluster_name])["clusters"]
        assert clusters and clusters[0]["status"] == "ACTIVE", (
            f"Cluster status: '{clusters[0]['status'] if clusters else 'missing'}'"
        )

    def test_container_instance_registered(self, container_instance):
        assert container_instance is not None

    def test_container_instance_active(self, container_instance):
        assert container_instance["status"] == "ACTIVE", (
            f"Container instance status='{container_instance['status']}'"
        )

    def test_container_instance_agent_connected(self, container_instance):
        assert container_instance["agentConnected"], (
            f"ECS agent not connected on instance '{container_instance.get('ec2InstanceId')}'"
        )

    def test_container_instance_uses_managed_instances_ami(self, container_instance):
        provider = container_instance.get("capacityProviderName", "")
        assert provider.startswith("mi-cp"), (
            f"Expected mi-cp capacity provider, got '{provider}'"
        )


# ---------------------------------------------------------------------------
# Service
# ---------------------------------------------------------------------------

class TestECSService:
    def test_service_exists(self, ecs_service):
        assert ecs_service is not None

    def test_service_active(self, ecs_service):
        assert ecs_service["status"] == "ACTIVE", (
            f"Service status='{ecs_service['status']}'"
        )

    def test_service_uses_managed_instances_capacity_provider(self, ecs_service):
        strategies = ecs_service.get("capacityProviderStrategy", [])
        providers = [s["capacityProvider"] for s in strategies]
        assert any("mi-cp" in p for p in providers), (
            f"Expected managed instances capacity provider. Got: {providers}"
        )

    def test_service_desired_count(self, ecs_service):
        assert ecs_service["desiredCount"] >= 1, "desiredCount must be >= 1"

    def test_service_no_error_events(self, ecs_service):
        events = ecs_service.get("events", [])
        steady = next(
            (e for e in events if "steady state" in e.get("message", "").lower()), None
        )
        recent = [e for e in events if not steady or e["createdAt"] >= steady["createdAt"]]
        errors = [
            e for e in recent
            if any(kw in e.get("message", "").lower() for kw in ERROR_KEYWORDS)
        ]
        assert not errors, f"Error events after last steady state: {[e['message'] for e in errors]}"

    def test_service_running_count(self, running_task):
        assert running_task is not None

    def test_task_last_status_running(self, running_task):
        assert running_task["lastStatus"] == "RUNNING", (
            f"Task lastStatus='{running_task['lastStatus']}'"
        )


# ---------------------------------------------------------------------------
# CloudWatch Logs
# ---------------------------------------------------------------------------

class TestCloudWatchLogs:
    def test_log_group_exists(self, logs_client, log_group_name):
        names = [
            lg["logGroupName"]
            for lg in logs_client.describe_log_groups(
                logGroupNamePrefix=log_group_name
            )["logGroups"]
        ]
        assert log_group_name in names, (
            f"Log group '{log_group_name}' not found. Found: {names}"
        )

    def test_log_streams_exist(self, log_stream):
        stream_name, _ = log_stream
        assert stream_name

    def test_log_events_present(self, log_stream):
        _, events = log_stream
        assert events, "No log events found"

    def test_nginx_started_in_logs(self, log_stream):
        _, events = log_stream
        messages = [e["message"] for e in events]
        nginx_started = any(
            "nginx" in msg.lower() or "start" in msg.lower()
            for msg in messages
        )
        assert nginx_started, (
            "No nginx startup message in logs. Last messages:\n" + "\n".join(messages[-5:])
        )
