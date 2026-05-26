# Debugando ECS Managed Instances — guia passo a passo

Este guia documenta como diagnosticar o problema clássico de serviço ECS preso em
provisionamento infinito em clusters com **ECS Managed Instances** (sem IP público).
É o mesmo caminho de investigação que levou à descoberta dos VPC Endpoints necessários
neste projeto.

---

## O sintoma

O serviço fica assim indefinidamente:

```
desired: 1 | running: 0 | pending: 1
```

Nenhuma tarefa chega ao estado `RUNNING`. Às vezes uma tarefa sobe e cai em loop.

---

## Passo 1 — Ler os eventos do serviço ECS

Primeiro ponto de entrada: os eventos do serviço.

```bash
aws ecs describe-services \
  --cluster ecs-managed-cluster \
  --services nginx-app \
  --query 'services[0].events[:10]' \
  --output json
```

**O que procurar:**

| Mensagem | Diagnóstico |
|---|---|
| `was unable to place a task` | sem instância disponível ou sem recursos |
| `CannotPullContainerError` | instância não consegue baixar a imagem |
| `ResourceInitializationError` | agente não consegue falar com serviços AWS (logs, ECR) |
| `UnauthorizedOperation` | IAM faltando permissão |
| `has stopped N running tasks` | tarefa subiu mas caiu — ver logs da tarefa |

---

## Passo 2 — Inspecionar as tarefas paradas

```bash
# Listar tarefas paradas
aws ecs list-tasks \
  --cluster ecs-managed-cluster \
  --desired-status STOPPED \
  --output json

# Pegar o motivo de parada (substituir a ARN)
aws ecs describe-tasks \
  --cluster ecs-managed-cluster \
  --tasks <task-arn> \
  --query 'tasks[0].{stoppedReason:stoppedReason,containers:containers[*].{name:name,reason:reason,exitCode:exitCode}}' \
  --output json
```

**O que procurar em `stoppedReason`:**

- `CannotPullContainerError: ... not found` → imagem não existe no repositório
- `CannotPullContainerError: ... connection refused` → sem acesso à rede para o registry
- `ResourceInitializationError: failed to validate logger args` → sem acesso ao CloudWatch Logs
- `Essential container exited` → container crashou — ver logs no CloudWatch

---

## Passo 3 — Verificar o container instance

Confirmar se o EC2 está registrado no cluster:

```bash
aws ecs list-container-instances --cluster ecs-managed-cluster

aws ecs describe-container-instances \
  --cluster ecs-managed-cluster \
  --container-instances <arn> \
  --query 'containerInstances[0].{ec2InstanceId:ec2InstanceId,status:status,agentConnected:agentConnected,agentUpdateStatus:agentUpdateStatus}' \
  --output json
```

Se `agentConnected: false` — o agente ECS no EC2 não consegue falar com o plano de controle ECS.
Pular direto para o Passo 5.

---

## Passo 4 — Verificar o EC2 diretamente

```bash
# Anotar o ec2InstanceId do passo anterior
aws ec2 describe-instances \
  --instance-ids <i-xxxxxxx> \
  --query 'Reservations[0].Instances[0].{State:State.Name,PublicIp:PublicIpAddress,SubnetId:SubnetId,IamProfile:IamInstanceProfile.Arn,Tags:Tags}' \
  --output json

# Status checks (passou o health check?)
aws ec2 describe-instance-status \
  --instance-ids <i-xxxxxxx> \
  --output json
```

**Pergunta crítica:** existe `PublicIp` na saída?

- **Sim** → instância tem saída para internet. O problema é IAM ou DNS (Passo 6).
- **Não** → instância está em subnet privada (ou EC2 Fleet ignorou `mapPublicIpOnLaunch`).
  Sem IP público = sem internet = sem acesso a nenhum serviço AWS sem VPC Endpoints.
  Ir para o Passo 5.

> **Armadilha do ECS Managed Instances**: EC2 Fleet **ignora** a configuração
> `mapPublicIpOnLaunch` da subnet. Mesmo que a subnet seja pública, as instâncias
> lançadas via Fleet **não recebem IP público** por padrão — a menos que a launch
> template especifique explicitamente. Esse é o motivo pelo qual o serviço ficava
> em loop neste projeto.

---

## Passo 5 — Descobrir quais endpoints de rede faltam

Sem IP público, toda chamada para serviços AWS precisa de um **VPC Endpoint**.
A forma mais rápida de descobrir quais estão faltando é o CloudTrail.

### 5a — Procurar `RunInstances` no CloudTrail

```bash
aws cloudtrail lookup-events \
  --lookup-attributes AttributeKey=EventName,AttributeValue=RunInstances \
  --start-time $(date -u -d '2 hours ago' +%Y-%m-%dT%H:%M:%SZ) \
  --query 'Events[*].CloudTrailEvent' \
  --output text | python3 -m json.tool | grep -A5 "networkInterfaces"
```

Procurar `"associatePublicIpAddress": false` (ou ausência de IP na resposta).
Isso confirma que a instância subiu sem IP público.

### 5b — Testar conectividade a partir do EC2 (se tiver SSM)

Se o SSM agent estiver rodando na instância:

```bash
# Abrir sessão SSM
aws ssm start-session --target <i-xxxxxxx>

# Dentro da instância, testar os endpoints:
curl -s --max-time 5 https://ecs.us-east-1.amazonaws.com || echo "FAIL: ecs"
curl -s --max-time 5 https://ecr.api.us-east-1.amazonaws.com || echo "FAIL: ecr.api"
curl -s --max-time 5 https://logs.us-east-1.amazonaws.com || echo "FAIL: logs"
```

Qualquer `FAIL` indica endpoint faltando.

### 5c — Ver logs do agente ECS na instância

```bash
# Via SSM session
journalctl -u ecs -n 100 --no-pager
# ou
cat /var/log/ecs/ecs-agent.log | tail -100
```

Mensagens como `request canceled` ou `dial tcp ... i/o timeout` confirmam
falta de conectividade com o endpoint ECS.

---

## Passo 6 — Verificar IAM

Erros do tipo `UnauthorizedOperation` ou `AccessDenied` indicam IAM.

```bash
# Ver a policy inline da role do EC2
aws iam get-role-policy \
  --role-name ecs-managed-cluster-ec2-instance-role \
  --policy-name ecs-managed-cluster-ec2-instance-policy \
  --query 'PolicyDocument' \
  --output json

# Ver policies gerenciadas anexadas
aws iam list-attached-role-policies \
  --role-name ecs-managed-cluster-ec2-instance-role

# Simular uma ação específica (exemplo: ECR pull)
aws iam simulate-principal-policy \
  --policy-source-arn arn:aws:iam::<account-id>:role/ecs-managed-cluster-ec2-instance-role \
  --action-names ecr:GetAuthorizationToken \
  --resource-arns "*" \
  --query 'EvaluationResults[*].{Action:EvalActionName,Decision:EvalDecision}'
```

---

## Passo 7 — Verificar os VPC Endpoints existentes

```bash
# Listar todos os endpoints na VPC
aws ec2 describe-vpc-endpoints \
  --filters Name=vpc-id,Values=<vpc-id> \
  --query 'VpcEndpoints[*].{Service:ServiceName,Type:VpcEndpointType,State:State}' \
  --output table
```

**Endpoints necessários para ECS Managed Instances sem IP público:**

| Serviço | Tipo | Para quê |
|---|---|---|
| `com.amazonaws.<region>.ecs` | Interface | Plano de controle ECS |
| `com.amazonaws.<region>.ecs-agent` | Interface | Agente ECS |
| `com.amazonaws.<region>.ecs-telemetry` | Interface | Métricas ECS |
| `com.amazonaws.<region>.ecr.api` | Interface | API do ECR |
| `com.amazonaws.<region>.ecr.dkr` | Interface | Pull de imagens ECR |
| `com.amazonaws.<region>.logs` | Interface | CloudWatch Logs |
| `com.amazonaws.<region>.ssm` | Interface | SSM (ECS Exec) |
| `com.amazonaws.<region>.ssmmessages` | Interface | SSM Session Manager |
| `com.amazonaws.<region>.ec2messages` | Interface | SSM mensagens EC2 |
| `com.amazonaws.<region>.s3` | Gateway | Layers ECR ficam no S3 |

> **Por que S3 Gateway?** As camadas (layers) das imagens Docker armazenadas no ECR
> ficam no S3. Sem o S3 Gateway, o `docker pull` falha mesmo com o endpoint `ecr.dkr`
> presente, porque o download das camadas vai para o S3.

---

## Passo 8 — Verificar Security Groups dos endpoints

VPC Interface Endpoints precisam de um Security Group que permita HTTPS (443) a partir
das instâncias que vão usá-los.

```bash
aws ec2 describe-security-groups \
  --group-ids <sg-id-dos-endpoints> \
  --query 'SecurityGroups[0].IpPermissions'
```

A regra mínima necessária:

```
Inbound: TCP 443 from VPC CIDR (ex: 10.0.0.0/16)
```

Instâncias que não estão no range do CIDR ou cujo SG não tem saída para 443
não conseguem usar os endpoints mesmo que existam.

---

## Árvore de decisão rápida

```
Serviço stuck em provisionamento?
│
├─ events: "CannotPullContainerError"
│   ├─ instância tem IP público? → problema de IAM (ECR) ou imagem não existe
│   └─ sem IP público? → faltam VPC Endpoints (ecr.api, ecr.dkr, s3)
│
├─ events: "ResourceInitializationError"
│   └─ falta VPC Endpoint para "logs" (CloudWatch)
│
├─ events: "UnauthorizedOperation" ou "AccessDenied"
│   └─ IAM role sem permissão → aws iam simulate-principal-policy
│
├─ events: nenhuma tarefa tentada, pending=0
│   └─ sem container instance → EC2 não subiu ou não registrou no ECS
│       └─ sem IP público + sem endpoints → agente ECS não consegue registrar
│
└─ tarefa sobe e cai (stopped)
    └─ ver stoppedReason na tarefa
        ├─ exit code 1+ → bug na aplicação → ver CloudWatch Logs
        └─ Essential container in STOPPED state → OOM ou crash
```

---

## Comandos de diagnóstico — referência rápida

```bash
# Estado geral do serviço
aws ecs describe-services --cluster <cluster> --services <service> \
  --query 'services[0].{running:runningCount,pending:pendingCount,desired:desiredCount,events:events[:5]}'

# Tarefas paradas com motivo
aws ecs list-tasks --cluster <cluster> --desired-status STOPPED | \
  xargs -I{} aws ecs describe-tasks --cluster <cluster> --tasks {} \
  --query 'tasks[*].{id:taskArn,reason:stoppedReason}'

# Container instances
aws ecs list-container-instances --cluster <cluster>

# EC2 sem IP público na VPC
aws ec2 describe-instances \
  --filters Name=tag:AmazonECSManaged,Values=true \
  --query 'Reservations[*].Instances[*].{Id:InstanceId,PublicIp:PublicIpAddress,State:State.Name}'

# Endpoints na VPC
aws ec2 describe-vpc-endpoints \
  --filters Name=vpc-id,Values=<vpc-id> \
  --query 'VpcEndpoints[*].{Service:ServiceName,State:State}'

# CloudTrail — últimas falhas de API
aws cloudtrail lookup-events \
  --lookup-attributes AttributeKey=EventName,AttributeValue=RunInstances \
  --start-time $(date -u -d '1 hour ago' +%Y-%m-%dT%H:%M:%SZ) \
  --output json | jq '.Events[].CloudTrailEvent | fromjson | .responseElements'
```
