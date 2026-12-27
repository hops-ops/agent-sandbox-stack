#!/usr/bin/env python3
"""Generate provider-kubernetes Object templates from vendored upstream manifests."""

from __future__ import annotations

import pathlib
import textwrap

import yaml

ROOT = pathlib.Path(__file__).resolve().parents[1]
MANIFESTS = ROOT / "manifests" / "v1.0.15"
RENDER = ROOT / "functions" / "render"

OBJECT_HEADER = """# code: language=yaml
#
# {comment}
#

"""

WRAP = """---
apiVersion: kubernetes.m.crossplane.io/v1alpha1
kind: Object
metadata:
  name: {{{{ $state.name }}}}-{resource}
  annotations:
    {{{{ setResourceNameAnnotation "{resource}" }}}}
  labels: {{{{ $state.labels | toJson }}}}
spec:
  managementPolicies: {{{{ $state.managementPolicies | toJson }}}}
  forProvider:
    manifest:
{manifest}
  providerConfigRef:
    name: {{{{ $state.kubernetesProviderConfigRef.name }}}}
    kind: {{{{ $state.kubernetesProviderConfigRef.kind }}}}
"""


def indent_manifest(text: str, spaces: int = 6) -> str:
    pad = " " * spaces
    lines = []
    for line in text.splitlines():
        lines.append(pad + line if line else "")
    return "\n".join(lines)


def dump_doc(doc: dict) -> str:
    return yaml.safe_dump(doc, sort_keys=False, default_flow_style=False).rstrip() + "\n"


def rewrite_namespace(text: str) -> str:
    return text.replace("agent-sandbox-system", "{{ $state.namespace }}")


def resource_id(kind: str, name: str) -> str:
    slug = (
        name.replace(".", "-")
        .replace("_", "-")
        .replace("/", "-")
        .lower()
    )
    return f"{kind.lower()}-{slug}"


def wrap(resource: str, manifest: str) -> str:
    return WRAP.format(resource=resource, manifest=indent_manifest(manifest))


def load_docs(path: pathlib.Path) -> list[dict]:
    docs = []
    for doc in yaml.safe_load_all(path.read_text()):
        if doc:
            docs.append(doc)
    return docs


def generate_controller() -> None:
    docs = load_docs(MANIFESTS / "sandbox-with-extensions.yaml")
    crd_parts = [OBJECT_HEADER.format(comment="Agent Sandbox CRDs from the v1.0.15 sandbox-with-extensions release manifest.")]
    controller_parts = [OBJECT_HEADER.format(comment="Agent Sandbox controller, RBAC, and Service from the v1.0.15 release manifest.")]

    extension_kinds = {
        "sandboxclaims.extensions.agents.x-k8s.io",
        "sandboxtemplates.extensions.agents.x-k8s.io",
        "sandboxwarmpools.extensions.agents.x-k8s.io",
        "agent-sandbox-controller-extensions",
    }

    for doc in docs:
        kind = doc["kind"]
        name = doc["metadata"]["name"]
        rid = resource_id(kind, name)

        if kind == "Namespace":
            # Namespace is composed separately so the XR can rename it.
            continue

        if kind == "Deployment":
            continue

        manifest = rewrite_namespace(dump_doc(doc))
        wrapped = wrap(rid, manifest)
        is_extension = name in extension_kinds
        target = crd_parts if kind == "CustomResourceDefinition" else controller_parts
        if is_extension:
            target.append("{{- if $state.extensions.enabled }}\n")
            target.append(wrapped)
            target.append("{{- end }}\n")
        else:
            target.append(wrapped)

    (RENDER / "200-crds.yaml.gotmpl").write_text("".join(crd_parts))
    (RENDER / "210-controller.yaml.gotmpl").write_text("".join(controller_parts))


def generate_router() -> None:
    parts = [
        OBJECT_HEADER.format(
            comment="Optional sandbox-router from kubernetes-sigs/agent-sandbox v1.0.15 deploy manifests."
        ),
        "{{- if $state.sandboxRouter.enabled }}\n",
    ]

    files = [
        ("sandbox-router-serviceaccount.yaml", False),
        ("sandbox-router-rbac.yaml", True),
        ("sandbox-router-service.yaml", False),
        ("sandbox-router-pdb.yaml", False),
        ("sandbox-router-networkpolicy.yaml", False),
    ]

    for filename, multi in files:
        path = MANIFESTS / filename
        docs = load_docs(path)
        for doc in docs:
            kind = doc["kind"]
            name = doc["metadata"]["name"]
            rid = resource_id(kind, name)
            manifest = rewrite_namespace(dump_doc(doc))
            parts.append(wrap(rid, manifest))

    parts.append("{{- end }}\n")
    (RENDER / "300-sandbox-router.yaml.gotmpl").write_text("".join(parts))


def main() -> None:
    RENDER.mkdir(parents=True, exist_ok=True)
    generate_controller()
    generate_router()
    print("wrote controller and router templates")


if __name__ == "__main__":
    main()
