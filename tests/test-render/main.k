import models.ai.com.ops.hops.v1alpha1 as stacksv1alpha1
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# ==============================================================================
# Unit tests for AgentSandboxStack XRD
#
# Philosophy: test YOUR API, not the provider's.
# ==============================================================================

_items = [
    # ==========================================================================
    # Test 1: default install applies the v1.0.15 controller with extensions.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "default-controller-with-extensions"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec.clusterName = "my-cluster"
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-namespace"
                    spec.forProvider.manifest.metadata.name = "agent-sandbox-system"
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-customresourcedefinition-sandboxes-agents-x-k8s-io"
                    spec.forProvider.manifest.metadata.name = "sandboxes.agents.x-k8s.io"
                    spec.forProvider.manifest.spec.group = "agents.x-k8s.io"
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-customresourcedefinition-sandboxtemplates-extensions-agents-x-k8s-io"
                    spec.forProvider.manifest.metadata.name = "sandboxtemplates.extensions.agents.x-k8s.io"
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-deployment-agent-sandbox-controller"
                    spec.forProvider.manifest.spec = {
                        replicas = 1
                        template.spec.containers = [
                            {
                                # renovate: datasource=github-releases depName=kubernetes-sigs/agent-sandbox
                                image = "registry.k8s.io/agent-sandbox/agent-sandbox-controller:v1.0.15"
                                args = ["--leader-elect=true", "--extensions"]
                            }
                        ]
                    }
                }
            ]
        }
    }

    # ==========================================================================
    # Test 2: Kata warm pool, NetworkPolicy isolation, and automount default.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "kata-warm-pool-with-network-policy"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec = {
                    clusterName = "my-cluster"
                    sandboxTemplate = {
                        enabled = True
                        runtimeClassName = "kata-clh"
                    }
                    warmPool = {
                        enabled = True
                        replicas = 3
                    }
                    networkPolicy.enabled = True
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-namespace"
                    spec.forProvider.manifest.metadata.name = "agent-sandboxes"
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-template"
                    spec.forProvider.manifest = {
                        apiVersion = "extensions.agents.x-k8s.io/v1beta1"
                        kind = "SandboxTemplate"
                        spec.podTemplate.spec = {
                            runtimeClassName = "kata-clh"
                            automountServiceAccountToken = False
                            containers = [
                                {
                                    image = "registry.k8s.io/agent-sandbox/python-runtime-sandbox:v1.0.15"
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-warm-pool"
                    spec.forProvider.manifest = {
                        apiVersion = "extensions.agents.x-k8s.io/v1beta1"
                        kind = "SandboxWarmPool"
                        spec = {
                            replicas = 3
                            sandboxTemplateRef.name = "default"
                        }
                    }
                    spec.readiness = {
                        policy = "DeriveFromCelQuery"
                        celQuery = "has(object.status) && (object.spec.replicas == 0 || (has(object.status.readyReplicas) && object.status.readyReplicas >= object.spec.replicas))"
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-networkpolicy"
                    spec.forProvider.manifest.kind = "NetworkPolicy"
                    spec.forProvider.manifest.spec.egress = [
                        {
                            to = [
                                {
                                    namespaceSelector = {
                                        matchLabels = {"kubernetes.io/metadata.name" = "kube-system"}
                                    }
                                }
                            ]
                            ports = [
                                {protocol = "UDP", port = 53}
                                {protocol = "TCP", port = 53}
                            ]
                        }
                        {
                            to = [
                                {
                                    ipBlock = {
                                        cidr = "0.0.0.0/0"
                                        except = [
                                            "10.0.0.0/8"
                                            "172.16.0.0/12"
                                            "192.168.0.0/16"
                                            "169.254.169.254/32"
                                        ]
                                    }
                                }
                            ]
                        }
                    ]
                }
            ]
        }
    }

    # ==========================================================================
    # Test 3: isolation nitro selects isolated-sandbox and Nitro node defaults.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "nitro-warm-pool-defaults"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec = {
                    clusterName = "my-cluster"
                    isolation = "nitro"
                    warmPool = {
                        enabled = True
                        replicas = 1
                    }
                    networkPolicy.enabled = True
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-template"
                    spec.forProvider.manifest.spec.podTemplate.spec = {
                        runtimeClassName = "isolated-sandbox"
                        automountServiceAccountToken = False
                        nodeSelector = {
                            "nitro.hops.ops.com.ai/enabled" = "true"
                            "eks.amazonaws.com/nitro-sandbox" = "true"
                        }
                        tolerations = [
                            {
                                key = "nitro.hops.ops.com.ai/enabled"
                                operator = "Equal"
                                value = "true"
                                effect = "NoSchedule"
                            }
                        ]
                        containers = [
                            {
                                resources = {
                                    requests = {
                                        cpu = "1"
                                        memory = "512Mi"
                                    }
                                }
                            }
                        ]
                    }
                }
            ]
        }
    }

    # ==========================================================================
    # Test 4: explicit empty Nitro scheduling overrides stay empty.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "nitro-empty-scheduling-overrides"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec = {
                    clusterName = "my-cluster"
                    isolation = "nitro"
                    sandboxTemplate = {
                        enabled = True
                        nodeSelector = {}
                        tolerations = []
                    }
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-template"
                    # Empty overrides are omitted from the rendered PodSpec.
                    # The Nitro node selector and taint must not be filled in.
                    spec.forProvider.manifest.spec.podTemplate.spec.runtimeClassName = "isolated-sandbox"
                }
            ]
        }
    }

    # ==========================================================================
    # Test 5: custom runtimeClassName override for gvisor.
    # ==========================================================================


    metav1alpha1.CompositionTest {
        metadata.name = "custom-runtime-class"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec = {
                    clusterName = "my-cluster"
                    sandboxTemplate = {
                        enabled = True
                        name = "gvisor-agents"
                        runtimeClassName = "gvisor"
                    }
                    warmPool = {
                        enabled = True
                        name = "gvisor-agents"
                        replicas = 1
                    }
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-template"
                    spec.forProvider.manifest.metadata.name = "gvisor-agents"
                    spec.forProvider.manifest.spec.podTemplate.spec.runtimeClassName = "gvisor"
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-warm-pool"
                    spec.forProvider.manifest.metadata.name = "gvisor-agents"
                    spec.forProvider.manifest.spec.sandboxTemplateRef.name = "gvisor-agents"
                }
            ]
        }
    }

    # ==========================================================================
    # Test 4: optional sandbox-router pins the v1.0.15 Go image.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "optional-sandbox-router"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec = {
                    clusterName = "my-cluster"
                    sandboxRouter.enabled = True
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-deployment-sandbox-router"
                    spec.forProvider.manifest.spec = {
                        replicas = 2
                        template.spec.containers = [
                            {
                                image = "registry.k8s.io/agent-sandbox/sandbox-router-go:v1.0.15"
                            }
                        ]
                    }
                }
            ]
        }
    }

    # ==========================================================================
    # Test 5: provider config refs default to clusterName.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "provider-config-refs-default-to-cluster-name"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec.clusterName = "prod-cluster"
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-namespace"
                    spec.providerConfigRef = {
                        name = "prod-cluster"
                        kind = "ProviderConfig"
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-deployment-agent-sandbox-controller"
                    spec.providerConfigRef = {
                        name = "prod-cluster"
                        kind = "ProviderConfig"
                    }
                }
            ]
        }
    }

    # ==========================================================================
    # Test 6: controller namespace, replicas, and resources are configurable.
    # ==========================================================================
    metav1alpha1.CompositionTest {
        metadata.name = "controller-overrides"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec = {
                    clusterName = "my-cluster"
                    namespace = "sandbox-system"
                    replicas = 2
                    resources = {
                        requests = {cpu = "50m", memory = "128Mi"}
                        limits = {cpu = "500m", memory = "256Mi"}
                    }
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-namespace"
                    spec.forProvider.manifest.metadata.name = "sandbox-system"
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-deployment-agent-sandbox-controller"
                    spec.forProvider.manifest.metadata.namespace = "sandbox-system"
                    spec.forProvider.manifest.spec.replicas = 2
                    spec.forProvider.manifest.spec.template.spec.containers = [
                        {
                            resources = {
                                requests = {cpu = "50m", memory = "128Mi"}
                                limits = {cpu = "500m", memory = "256Mi"}
                            }
                        }
                    ]
                }
            ]
        }
    }

    # A zero-sized warm pool is valid. Upstream omits readyReplicas when the
    # count is zero, so readiness must not require that field in this case.
    metav1alpha1.CompositionTest {
        metadata.name = "zero-replica-warm-pool"
        spec = {
            compositionPath = "apis/agentsandboxstacks/composition.yaml"
            xrdPath = "apis/agentsandboxstacks/definition.yaml"
            timeoutSeconds = 60
            validate = False
            xr = stacksv1alpha1.AgentSandboxStack {
                metadata.name = "agent-sandbox"
                spec = {
                    clusterName = "my-cluster"
                    sandboxTemplate.enabled = True
                    warmPool = {
                        enabled = True
                        replicas = 0
                    }
                }
            }
            assertResources = [
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "agent-sandbox-sandbox-warm-pool"
                    spec.forProvider.manifest.spec.replicas = 0
                    spec.readiness = {
                        policy = "DeriveFromCelQuery"
                        celQuery = "has(object.status) && (object.spec.replicas == 0 || (has(object.status.readyReplicas) && object.status.readyReplicas >= object.spec.replicas))"
                    }
                }
            ]
        }
    }
]

items = _items
