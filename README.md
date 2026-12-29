# agent-sandbox-stack

A single Crossplane resource that installs [Agent Sandbox](https://github.com/kubernetes-sigs/agent-sandbox) on a hops-ops cluster and optionally declares Kata-backed warm pools for isolated AI agents.

## Why AgentSandboxStack?

Agent Sandbox is the SIG Apps controller for isolated, stateful, singleton workloads. A raw `kubectl apply` of the release manifest leaves runtime class, warm-pool sizing, token automount, and network isolation to each cluster.

AgentSandboxStack installs the upstream controller and CRDs, then applies hops-ops defaults:

- Controller and CRDs from the recommended release manifest `sandbox-with-extensions.yaml`
- `Sandbox`, `SandboxTemplate`, `SandboxClaim`, and `SandboxWarmPool` at `v1beta1`
- Optional Go `sandbox-router` for SDK traffic when direct pod port-forwarding is unavailable
- Opt-in `SandboxTemplate` and `SandboxWarmPool` with `runtimeClassName: kata-clh`
- Opt-in sandbox namespace NetworkPolicy that denies RFC1918 and IMDS egress
- `automountServiceAccountToken: false` on the default template

Kata runtime classes and nested-virtualization nodes come from `hops-ops/kata-stack`. Set `spec.sandboxTemplate.nodeSelector` and `tolerations` to the KataStack node label and taint (`kata.hops.ops.com.ai/enabled`).

## What Gets Deployed

| Resource | Purpose |
|----------|---------|
| Namespace | Controller namespace, default `agent-sandbox-system` |
| CRDs | `sandboxes.agents.x-k8s.io`, `sandboxtemplates.extensions.agents.x-k8s.io`, `sandboxclaims.extensions.agents.x-k8s.io`, `sandboxwarmpools.extensions.agents.x-k8s.io` |
| Controller | `agent-sandbox-controller` Deployment, Service, ServiceAccount, and RBAC from the v1.0.15 release |
| sandbox-router | Optional Go router from `sandbox-router/deploy` at the same tag |
| Sandbox namespace | Created when a template, warm pool, or NetworkPolicy is enabled. Default `agent-sandboxes` |
| SandboxTemplate / SandboxWarmPool | Opt-in pre-warmed agent pool |
| NetworkPolicy | Opt-in isolation for the sandbox namespace |

Upstream install method, verified against [v1.0.15](https://github.com/kubernetes-sigs/agent-sandbox/releases/tag/v1.0.15):

```bash
kubectl apply -f https://github.com/kubernetes-sigs/agent-sandbox/releases/download/v1.0.15/sandbox-with-extensions.yaml
```

The Helm chart in `helm/` is not published to a Helm repository or OCI registry, so this stack applies the release manifests with `provider-kubernetes`.

Verified images and APIs:

| Item | Value |
|------|-------|
| Release | `v1.0.15` |
| Controller image | `registry.k8s.io/agent-sandbox/agent-sandbox-controller:v1.0.15` |
| Router image | `registry.k8s.io/agent-sandbox/sandbox-router-go:v1.0.15` |
| Default sandbox image | `registry.k8s.io/agent-sandbox/python-runtime-sandbox:v1.0.15` |
| Core API | `agents.x-k8s.io/v1beta1` |
| Extensions API | `extensions.agents.x-k8s.io/v1beta1` |

`spec.version` selects the controller and router image tags. CRDs and RBAC are vendored from the v1.0.15 manifests under `manifests/v1.0.15/`. Extension CRDs stay installed if `spec.extensions.enabled` is later set to false, so existing claims, templates, and warm pools are not cascade-deleted.

## Getting Started

```yaml
apiVersion: hops.ops.com.ai/v1alpha1
kind: AgentSandboxStack
metadata:
  name: agent-sandbox
  namespace: default
spec:
  clusterName: my-cluster
```

This installs the controller with extensions enabled, matching the upstream recommended manifest. Warm pools, the router, and NetworkPolicy isolation stay off until requested.

## Kata warm pool

```yaml
apiVersion: hops.ops.com.ai/v1alpha1
kind: AgentSandboxStack
metadata:
  name: agent-sandbox
  namespace: default
spec:
  clusterName: production-cluster
  sandboxRouter:
    enabled: true
  sandboxTemplate:
    runtimeClassName: kata-clh
    nodeSelector:
      kata.hops.ops.com.ai/enabled: "true"
    tolerations:
    - key: kata.hops.ops.com.ai/enabled
      operator: Equal
      value: "true"
      effect: NoSchedule
  warmPool:
    enabled: true
    replicas: 3
  networkPolicy:
    enabled: true
```

`warmPool.enabled: true` also creates the default `SandboxTemplate`. Set `runtimeClassName` to `kata-qemu` or `gvisor` when those RuntimeClasses are installed.

## Network isolation

When `spec.networkPolicy.enabled` is true, the stack creates a namespace NetworkPolicy and sets matching `SandboxTemplate.spec.networkPolicy` rules:

- Ingress from the controller namespace
- DNS egress on TCP/UDP 53 to the `kube-system` namespace
- Public internet egress excluding `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, and `169.254.169.254/32`
- Any extra CIDRs in `spec.networkPolicy.egressCIDRs`

## Development

```bash
make render
make validate
make test
make e2e
```

## End-to-end test

`tests/e2etest-agent-sandbox` creates a real EKS cluster in the hops-test account with `ghcr.io/hops-ops/aws-eks-cluster:v0.10.1` (self-managed OSS Karpenter, not Auto Mode). It then installs Kata from the released package `ghcr.io/hops-ops/kata-stack:v0.0.1`. That release cannot create nested-virt Karpenter nodes: its NodePool sets the restricted label `karpenter.sh/nodepool`, and it does not load `kvm` on AL2023. Until the kata-stack PR package that fixes those bugs is published, the e2e provisions nested-virt nodes with the node setup from hops-ops/kata-stack#3 and still installs kata-deploy through KataStack. Those nodes carry `kata-deploy.katacontainers.io/default=true`, which kata-deploy 4.5 RuntimeClasses require before Karpenter will launch a matching node. AgentSandboxStack is then applied with a Kata-backed warm pool and NetworkPolicy isolation, a sandbox is claimed from that pool, and a deterministic Python workload runs in the claimed sandbox.

The live test proves:

- The claimed sandbox was adopted from the warm pool (`agents.x-k8s.io/launch-type=warm` and the sandbox name was in the pool before the claim).
- The workload ran inside a Kata microVM: the pod `runtimeClassName` is `kata-clh`, and the guest kernel release differs from the host node kernel. A runc fallback fails the test.
- NetworkPolicy isolation is applied. The test enables VPC CNI network policy enforcement and checks that the sandbox cannot reach `169.254.169.254`. If the CNI is not enforcing policy, the test records that plainly.

CI uses GitHub OIDC against account `034489662075` in `us-east-2`. The `hops-github-actions` role session lasts 2 hours, so the e2e test and ordered cleanup are capped to finish inside that window. The e2e gives provider-helm the same AWS credentials so the Karpenter chart pull from `public.ecr.aws` is authenticated and avoids anonymous 429 limits. Cluster size and warm-pool replicas stay small. Nested-virt nodes start with the Kata taint, and kata-deploy removes that startup taint after the runtime is installed. Cleanup deletes AgentSandboxStack, then KataStack, then the EKS cluster. A leftover-cleanup job then re-assumes the role, records node and warm-pool state for any remaining `e2e-asb-*` cluster, and deletes those clusters and nodes.
