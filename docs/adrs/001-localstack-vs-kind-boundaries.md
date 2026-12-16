# ADR-001: Cloud Control-Plane Validation via LocalStack vs. Runtime Execution via kind

- **Status:** Accepted
- **Date:** 2026-12-17

## Context
The platform requires production-parity AWS networking, IAM, and secrets infrastructure defined in Terraform alongside a multi-node Kubernetes runtime capable of enforcing admission policies, network segmentation, and stateful failovers. Running managed Amazon EKS, multi-AZ NAT Gateways, and Interface VPC Endpoints in a live AWS account incurs roughly $150–$200/month in idle baseline charges.

## Decision
1. **AWS Control Plane (`LocalStack`):** Provision and validate all AWS resources (multi-AZ VPCs, route tables, Security Groups, NACLs, VPC Endpoints, S3/DynamoDB remote state, and Secrets Manager) via Terraform targeting LocalStack Community Edition.
2. **Kubernetes Runtime (`kind`):** Run a 3-node local Kubernetes cluster (`1 control-plane` + `2 workers`) via `kind` to execute real container workloads, Kyverno admission webhooks, Kubernetes `NetworkPolicies`, Argo Rollouts, and stateful operators (CloudNativePG and Strimzi).

## Parity Boundaries & Mitigations

| Layer | Real AWS EKS | LocalStack + `kind` Boundary | Mitigation in This Platform |
| :--- | :--- | :--- | :--- |
| **VPC, Subnets & Routing** | Enforced by AWS Nitro hypervisor | API state tracked by LocalStack; no real packet routing | Terraform modules kept 100% EKS-compatible (subnet tags, VPC endpoints) for direct AWS portability |
| **Security Groups & NACLs** | Stateful/stateless packet filtering at ENI/subnet level | Configuration validated via AWS EC2 APIs; packets not dropped | Enforce real L3/L4 packet filtering inside `kind` using default-deny Kubernetes `NetworkPolicies` |
| **Managed Control Plane** | AWS-managed EKS API server & IRSA | EKS is excluded from LocalStack free tier | 3-node `kind` cluster provides real multi-node scheduling, pod anti-affinity, and failover drills |
| **Secrets Management** | AWS Secrets Manager + EKS Pod Identity | LocalStack Secrets Manager stores live secret values | External Secrets Operator (ESO) polls LocalStack API directly to inject Kubernetes `Secrets` |

## Consequences
- **Positive:** Zero cloud spend while maintaining reproducible Terraform modules and real runtime security/chaos enforcement.
- **Tradeoff:** Switching to real AWS EKS requires replacing `kind` bootstrap with an `aws_eks_cluster` module and removing custom LocalStack endpoint overrides in `provider.tf`.
