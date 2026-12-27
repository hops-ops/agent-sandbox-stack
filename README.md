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

Kata runtime classes and nested-virtualization nodes come from `hops-ops/kata-stack`. Override `spec.sandboxTemplate.nodeSelector` and `tolerations` to match that stack.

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
      katacontainers.io/kata-runtime: "true"
    tolerations:
    - key: katacontainers.io/kata-runtime
      operator: Exists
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
