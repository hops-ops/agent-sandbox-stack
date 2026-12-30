# AGENTS

- Avoid Upbound-hosted configuration packages (paid-account restrictions). Favor crossplane-contrib packages.
- Target Crossplane 2+: do not set deletionPolicy on managed resources; use managementPolicies and defaults.
- Install kubernetes-sigs/agent-sandbox from the upstream release manifests. The Helm chart is not published to a registry.
- Default sandbox RuntimeClass is kata-clh. Keep NetworkPolicy isolation and the sandbox-router opt-in.
- `spec.openshell.enabled` defaults to false. Do not install the OpenShell gateway from this stack.
