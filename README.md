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

## OpenShell

`spec.openshell.enabled` defaults to false. Existing claims, templates, and warm pools stay unchanged.

When it is true, this stack creates the OpenShell sandbox namespace, default `openshell`, and labels it `hops.ops.com.ai/openshell=true`. A SandboxTemplate enabled at the same time uses `spec.openshell.runtimeClassName` when that field is set. Claims then land in the namespace OpenShellStack uses for gateway-created sandboxes.

Agent Sandbox claims do not apply Landlock, egress policy, or credential brokering. Those controls come from the OpenShell gateway. Create enforced workloads with `openshell sandbox create`. Install the gateway with [`hops-ops/openshell-stack`](https://github.com/hops-ops/openshell-stack). This stack still owns the Agent Sandbox controller, and OpenShellStack does not install a second copy.

Kata runtime classes and nested-virtualization nodes come from `hops-ops/kata-stack` v0.0.2. Set `spec.sandboxTemplate.nodeSelector` to `kata.hops.ops.com.ai/enabled=true` and tolerate the permanent node taint `kata.hops.ops.com.ai/enabled=true:NoSchedule`. KataStack labels those nodes for the kata-deploy 4.5 RuntimeClass selectors and uses a separate startup taint, `kata.hops.ops.com.ai/enabled-not-ready`, which kata-deploy removes after the runtime is ready.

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

`tests/e2etest-agent-sandbox` creates a real EKS cluster in the hops-test account with `ghcr.io/hops-ops/aws-eks-cluster:v0.10.1` (self-managed OSS Karpenter, not Auto Mode). It then applies `ghcr.io/hops-ops/kata-stack:v0.0.2` with `karpenter.enabled`, so KataStack creates the nested-virt `EC2NodeClass` and NodePool `hops-kata`. Those nodes are amd64 Intel `*7i`/`*8i` instances with `cpuOptions.nestedVirtualization: enabled`, the labels kata-deploy 4.5 RuntimeClasses require, the permanent taint `kata.hops.ops.com.ai/enabled=true:NoSchedule`, and the startup taint `kata.hops.ops.com.ai/enabled-not-ready=true:NoSchedule`. AgentSandboxStack is then applied with a Kata-backed warm pool and NetworkPolicy isolation. The sandbox template selects `kata.hops.ops.com.ai/enabled=true`, tolerates the permanent taint, uses `runtimeClassName: kata-clh`, and runs the multi-arch `python-runtime-sandbox` image. A sandbox is claimed from that pool, and a deterministic Python workload runs in the claimed sandbox.

The live test proves:

- The claimed sandbox was adopted from the warm pool (`agents.x-k8s.io/launch-type=warm` and the sandbox name was in the pool before the claim).
- The workload ran inside a Kata microVM: the pod `runtimeClassName` is `kata-clh`, and the guest kernel release differs from the host node kernel. A runc fallback fails the test.
- NetworkPolicy isolation is enforced. The test requires the VPC CNI container `aws-eks-nodeagent` to be ready with `--enable-network-policy=true`. A Kata control pod on the same node, outside the sandbox namespace, must reach `169.254.169.254`, and the claimed sandbox must be unable to reach it. The test fails if enforcement is off, if the control pod cannot reach IMDS, or if the sandbox can.

CI uses GitHub OIDC against account `034489662075` in `us-east-2`. The `hops-github-actions` role session lasts 2 hours, so the e2e test and ordered cleanup are capped to finish inside that window. The e2e gives provider-helm the same AWS credentials so the Karpenter chart pull from `public.ecr.aws` is authenticated and avoids anonymous 429 limits. Cluster size and warm-pool replicas stay small. While the cluster is still up, a diagnostics job prints pod events, NodePool and NodeClaim status, and Karpenter logs from the `karpenter` namespace. The verifier fails if no `hops-kata` NodeClaim appears within 10 minutes after a warm-pool sandbox is pending. The verify objects and cleanup usages are created in `default`, next to the cluster ProviderConfigs. Warm-pool, sandbox, claim, and template CRDs stay until those objects are deleted, so cleanup can still observe them. Cleanup deletes AgentSandboxStack, then waits for KataStack to uninstall kata-deploy while the cluster nodes are still present, then deletes the EKS cluster. A leftover-cleanup job then re-assumes the role and deletes any remaining `e2e-asb-*` clusters and nodes.
