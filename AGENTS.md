# AGENTS

- Avoid Upbound-hosted configuration packages (paid-account restrictions). Favor crossplane-contrib packages.
- Target Crossplane 2+: do not set deletionPolicy on managed resources; use managementPolicies and defaults.
- Install kubernetes-sigs/agent-sandbox from the upstream release manifests. The Helm chart is not published to a registry.
- Default sandbox isolation is kata, with RuntimeClass kata-clh. isolation: nitro selects isolated-sandbox from hops-ops/nitro-sandbox-stack. Keep NetworkPolicy isolation and the sandbox-router opt-in.
