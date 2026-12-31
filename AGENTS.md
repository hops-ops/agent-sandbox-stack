# AGENTS

- Avoid Upbound-hosted configuration packages (paid-account restrictions). Favor crossplane-contrib packages.
- Target Crossplane 2+: do not set deletionPolicy on managed resources; use managementPolicies and defaults.
- Install kubernetes-sigs/agent-sandbox from the upstream release manifests. The Helm chart is not published to a registry.
- Default sandbox RuntimeClass is kata-clh. Keep NetworkPolicy isolation and the sandbox-router opt-in.
- `spec.isolation: gvisor` switches the default template to the gvisor RuntimeClass and gvisor-stack node placement. Explicit sandboxTemplate runtime fields still override those defaults.
