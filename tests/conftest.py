import os
import boto3
import pytest

AWS_REGION = os.environ.get("AWS_REGION", "us-east-1")
CLUSTER_NAME = os.environ.get("ECS_CLUSTER_NAME", "ecs-managed-cluster")
SERVICE_NAME = os.environ.get("ECS_SERVICE_NAME", "nginx-app")
LOG_GROUP_NAME = os.environ.get("ECS_LOG_GROUP", "/ecs/nginx-app")


@pytest.fixture(scope="session")
def aws_region():
    return AWS_REGION


@pytest.fixture(scope="session")
def cluster_name():
    return CLUSTER_NAME


@pytest.fixture(scope="session")
def service_name():
    return SERVICE_NAME


@pytest.fixture(scope="session")
def log_group_name():
    return LOG_GROUP_NAME


@pytest.fixture(scope="session")
def ecs_client():
    return boto3.client("ecs", region_name=AWS_REGION)


@pytest.fixture(scope="session")
def logs_client():
    return boto3.client("logs", region_name=AWS_REGION)



@pytest.fixture(scope="session")
def ecs_service(ecs_client, cluster_name, service_name):
    response = ecs_client.describe_services(
        cluster=cluster_name,
        services=[service_name],
    )
    failures = response.get("failures", [])
    assert not failures, f"ECS describe_services failure: {failures}"
    services = response["services"]
    assert services, f"Service '{service_name}' not found in cluster '{cluster_name}'"
    return services[0]
