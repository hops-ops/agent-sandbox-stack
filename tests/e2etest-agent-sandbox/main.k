import base64
import file
import datetime
import math
import models.ai.com.ops.hops.v1alpha1 as stacksv1alpha1
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# ==============================================================================
# E2E Test for AgentSandboxStack on AWS
#
# Creates an EKS cluster with OSS Karpenter, installs Kata from the released
# hops-ops/kata-stack v0.0.1 package with nested-virtualization nodes, applies
# AgentSandboxStack with a Kata warm pool and NetworkPolicy, then claims a
# sandbox and proves the workload ran in a Kata microVM.
#
# Run: make e2e
# ==============================================================================

_creds = file.read("secrets/aws-creds")
_base64_creds = base64.encode(_creds)
_aws_access_key_id = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_access_key_id")][0]
_aws_secret_access_key = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_secret_access_key")][0]
_aws_session_token = [line.split("=", 1)[1].strip() for line in _creds.split("\n") if line.strip().startswith("aws_session_token")][0]
_region = file.read("env/AWS_REGION").strip()
_account_id = file.read("env/AWS_ACCOUNT_ID").strip()
_admin_role_arn = file.read("env/ADMIN_ROLE_ARN").strip()
_private_subnet_ids = [
    file.read("env/PRIVATE_SUBNET_ID_A").strip()
    file.read("env/PRIVATE_SUBNET_ID_B").strip()
]
_verify_script = file.read("verify.sh")

_now = str(int(math.floor(datetime.ticks())))
_test_name = "e2e-asb-" + _now
_namespace = "default"
_node_role = _test_name + "-node"

# kata-stack v0.0.1 NodePool sets restricted label karpenter.sh/nodepool and
# omits AL2023 kvm userData. Until that repo's PR package is published, the
# e2e installs kata-deploy through KataStack and provisions nested-virt nodes
# with the node setup from hops-ops/kata-stack#3.
_kata_userdata = """MIME-Version: 1.0
Content-Type: multipart/mixed; boundary="HOPSKATA"

--HOPSKATA
Content-Type: text/x-shellscript; charset="us-ascii"

#!/bin/bash
set -euxo pipefail
modprobe kvm || true
modprobe kvm_intel || true
cat >/etc/modules-load.d/kata-kvm.conf <<'EOF'
kvm
kvm_intel
EOF

--HOPSKATA--
"""

_items = [
    metav1alpha1.E2ETest {
        metadata.name = "agent-sandbox-e2e"
        spec = {
            crossplane = {
                autoUpgrade.channel = "Rapid"
            }
            defaultConditions = ["Ready"]
            timeoutSeconds = 4200
            cleanupTimeoutSeconds = 1500
            setupTimeoutSeconds = 900
            skipDelete = False

            initResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {
                        name = "provider-helm-aws"
                        namespace = "crossplane-system"
                    }
                    data = {
                        AWS_ACCESS_KEY_ID = base64.encode(_aws_access_key_id)
                        AWS_SECRET_ACCESS_KEY = base64.encode(_aws_secret_access_key)
                        AWS_SESSION_TOKEN = base64.encode(_aws_session_token)
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "provider-helm-public-ecr"
                    spec.deploymentTemplate.spec = {
                        selector.matchLabels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.metadata.labels = {
                            "pkg.crossplane.io/provider" = "provider-helm-public-ecr"
                        }
                        template.spec.containers = [
                        {
                            name = "package-runtime"
                            env = [
                                {
                                    name = "AWS_ACCESS_KEY_ID"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_ACCESS_KEY_ID"}
                                }
                                {
                                    name = "AWS_SECRET_ACCESS_KEY"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SECRET_ACCESS_KEY"}
                                }
                                {
                                    name = "AWS_SESSION_TOKEN"
                                    valueFrom.secretKeyRef = {name = "provider-helm-aws", key = "AWS_SESSION_TOKEN"}
                                }
                                {name = "AWS_REGION", value = "us-east-1"}
                                {name = "AWS_DEFAULT_REGION", value = "us-east-1"}
                                {name = "AWS_EC2_METADATA_DISABLED", value = "true"}
                            ]
                        }
                        ]
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "aws-eks-cluster"
                    # renovate: datasource=github-releases depName=hops-ops/aws-eks-cluster
                    spec.package = "ghcr.io/hops-ops/aws-eks-cluster:v0.10.1"
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Configuration"
                    metadata.name = "hops-ops-kata-stack"
                    # renovate: datasource=github-releases depName=hops-ops/kata-stack
                    spec.package = "ghcr.io/hops-ops/kata-stack:v0.0.1"
                }
            ]

            extraResources = [
                {
                    apiVersion = "v1"
                    kind = "Secret"
                    metadata = {
                        name = "aws-creds"
                        namespace = _namespace
                    }
                    data = {
                        creds = _base64_creds
                    }
                }
                {
                    apiVersion = "aws.m.upbound.io/v1beta1"
                    kind = "ProviderConfig"
                    metadata = {
                        name = "default"
                        namespace = _namespace
                    }
                    spec = {
                        credentials = {
                            source = "Secret"
                            secretRef = {
                                namespace = _namespace
                                name = "aws-creds"
                                key = "creds"
                            }
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "ProviderConfig"
                    metadata = {
                        name = "default"
                        namespace = "default"
                    }
                    spec = {
                        credentials = {
                            source = "InjectedIdentity"
                        }
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1beta1"
                    kind = "DeploymentRuntimeConfig"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec.serviceAccountTemplate.metadata.name = "crossplane-contrib-provider-kubernetes"
                }
                {
                    apiVersion = "v1"
                    kind = "ServiceAccount"
                    metadata = {
                        name = "crossplane-contrib-provider-kubernetes"
                        namespace = "crossplane-system"
                    }
                }
                {
                    apiVersion = "rbac.authorization.k8s.io/v1"
                    kind = "ClusterRoleBinding"
                    metadata.name = "crossplane-contrib-provider-kubernetes-admin"
                    roleRef = {
                        apiGroup = "rbac.authorization.k8s.io"
                        kind = "ClusterRole"
                        name = "cluster-admin"
                    }
                    subjects = [
                        {
                            kind = "ServiceAccount"
                            name = "crossplane-contrib-provider-kubernetes"
                            namespace = "crossplane-system"
                        }
                    ]
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-kubernetes"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-kubernetes:v1.2.0"
                        runtimeConfigRef.name = "crossplane-contrib-provider-kubernetes"
                    }
                }
                {
                    apiVersion = "pkg.crossplane.io/v1"
                    kind = "Provider"
                    metadata.name = "crossplane-contrib-provider-helm"
                    spec = {
                        package = "xpkg.crossplane.io/crossplane-contrib/provider-helm:v1.6.0"
                        runtimeConfigRef.name = "provider-helm-public-ecr"
                    }
                }
                {
                    apiVersion = "aws.hops.ops.com.ai/v1alpha1"
                    kind = "EKSCluster"
                    metadata = {
                        name = _test_name
                        namespace = _namespace
                    }
                    spec = {
                        adminRoleArn = _admin_role_arn
                        clusterName = _test_name
                        region = _region
                        accountId = _account_id
                        version = "1.35"
                        subnetIds = _private_subnet_ids
                        providerConfigRef = {
                            name = "default"
                            kind = "ProviderConfig"
                        }
                        kubernetesProviderConfigRef = {
                            name = "default"
                            kind = "ProviderConfig"
                        }
                        tags = {
                            e2etest = "true"
                            "test-run" = _now
                            repo = "https://github.com/hops-ops/agent-sandbox-stack"
                        }
                        publicAccess = True
                        oidc.enabled = True
                        fargate = {
                            enabled = True
                            profileName = "a-bootstrap"
                            subnetIds = [_private_subnet_ids[0]]
                        }
                        addons.vpcCni.configurationValues = "{\"enableNetworkPolicy\":\"true\"}"
                        karpenter = {
                            enabled = True
                            nodePools.default.limits = {
                                cpu = "8"
                                memory = "32Gi"
                            }
                            nodePools.default.requirements = [
                                {
                                    key = "karpenter.sh/capacity-type"
                                    operator = "In"
                                    values = ["on-demand"]
                                }
                                {
                                    key = "karpenter.k8s.aws/instance-category"
                                    operator = "In"
                                    values = ["c", "m", "r"]
                                }
                                {
                                    key = "karpenter.k8s.aws/instance-generation"
                                    operator = "Gte"
                                    values = ["6"]
                                }
                                {
                                    key = "kubernetes.io/os"
                                    operator = "In"
                                    values = ["linux"]
                                }
                                {
                                    key = "kubernetes.io/arch"
                                    operator = "In"
                                    values = ["amd64"]
                                }
                            ]
                        }
                    }
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "KataStack"
                    metadata = {
                        name = "kata"
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        labels = {
                            "hops.ops.com.ai/e2etest" = "true"
                            "hops.ops.com.ai/test-run" = _now
                        }
                        deploymentMode = "daemonset"
                        nodeSelector = {
                            "kata.hops.ops.com.ai/enabled" = "true"
                        }
                        tolerations = [
                            {
                                key = "kata.hops.ops.com.ai/enabled"
                                operator = "Equal"
                                value = "true"
                                effect = "NoSchedule"
                            }
                        ]
                        # kata-stack v0.0.1 only defaults startup taints when its
                        # own Karpenter pool is enabled. The e2e pool uses the
                        # same taint, so kata-deploy must clear it after install.
                        startupTaints = ["kata.hops.ops.com.ai/enabled:NoSchedule"]
                        karpenter.enabled = False
                    }
                }
            ]

            manifests = [
                # Applied first so reverse-order cleanup deletes these usages last.
                # They keep the cluster ProviderConfigs until Kata and sandbox
                # objects are gone, even if the cluster XR deletion starts early.
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata.name = "e2e-katadeploy-uses-helm-pc"
                    spec = {
                        replayDeletion = True
                        of = {
                            apiVersion = "helm.m.crossplane.io/v1beta1"
                            kind = "ProviderConfig"
                            resourceRef.name = _test_name
                        }
                        by = {
                            apiVersion = "helm.m.crossplane.io/v1beta1"
                            kind = "Release"
                            resourceRef.name = "kata-deploy"
                        }
                    }
                }
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata.name = "e2e-warmpool-uses-k8s-pc"
                    spec = {
                        replayDeletion = True
                        of = {
                            apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                            kind = "ProviderConfig"
                            resourceRef.name = _test_name
                        }
                        by = {
                            apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                            kind = "Object"
                            resourceRef.name = _test_name + "-sandbox-warm-pool"
                        }
                    }
                }
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata.name = "e2e-katanodepool-uses-k8s-pc"
                    spec = {
                        replayDeletion = True
                        of = {
                            apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                            kind = "ProviderConfig"
                            resourceRef.name = _test_name
                        }
                        by = {
                            apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                            kind = "Object"
                            resourceRef.name = "e2e-kata-nodepool"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "e2e-kata-ec2nodeclass"
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "karpenter.k8s.aws/v1"
                            kind = "EC2NodeClass"
                            metadata.name = "hops-kata-nested-virt"
                            spec = {
                                role = _node_role
                                amiFamily = "AL2023"
                                amiSelectorTerms = [
                                    {alias = "al2023@latest"}
                                ]
                                subnetSelectorTerms = [
                                    {id = _private_subnet_ids[0]}
                                    {id = _private_subnet_ids[1]}
                                ]
                                securityGroupSelectorTerms = [
                                    {
                                        tags = {
                                            "aws:eks:cluster-name" = _test_name
                                        }
                                    }
                                ]
                                cpuOptions.nestedVirtualization = "enabled"
                                userData = _kata_userdata
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        readiness = {
                            policy = "DeriveFromCelQuery"
                            celQuery = "has(object.status.conditions) && object.status.conditions.exists(c, c.type == 'Ready' && c.status == 'True')"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "e2e-kata-nodepool"
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "karpenter.sh/v1"
                            kind = "NodePool"
                            metadata.name = "hops-kata"
                            spec = {
                                limits = {
                                    cpu = "8"
                                    memory = "32Gi"
                                }
                                template = {
                                    metadata.labels = {
                                        "kata.hops.ops.com.ai/enabled" = "true"
                                        "katacontainers.io/kata-runtime" = "true"
                                        # kata-deploy 4.5 RuntimeClasses also require this
                                        # install marker. Karpenter will not launch a node
                                        # unless the NodePool template already has it.
                                        "kata-deploy.katacontainers.io/default" = "true"
                                    }
                                    spec = {
                                        nodeClassRef = {
                                            group = "karpenter.k8s.aws"
                                            kind = "EC2NodeClass"
                                            name = "hops-kata-nested-virt"
                                        }
                                        taints = [
                                            {
                                                key = "kata.hops.ops.com.ai/enabled"
                                                value = "true"
                                                effect = "NoSchedule"
                                            }
                                        ]
                                        startupTaints = [
                                            {
                                                key = "kata.hops.ops.com.ai/enabled"
                                                value = "true"
                                                effect = "NoSchedule"
                                            }
                                        ]
                                        requirements = [
                                            {
                                                key = "kubernetes.io/arch"
                                                operator = "In"
                                                values = ["amd64"]
                                            }
                                            {
                                                key = "kubernetes.io/os"
                                                operator = "In"
                                                values = ["linux"]
                                            }
                                            {
                                                key = "karpenter.sh/capacity-type"
                                                operator = "In"
                                                values = ["on-demand"]
                                            }
                                            {
                                                key = "karpenter.k8s.aws/instance-family"
                                                operator = "In"
                                                values = ["c8i", "m8i", "r8i", "c7i", "m7i", "r7i"]
                                            }
                                            {
                                                key = "karpenter.k8s.aws/instance-cpu"
                                                operator = "Gte"
                                                values = ["2"]
                                            }
                                            {
                                                key = "karpenter.k8s.aws/instance-size"
                                                operator = "NotIn"
                                                values = ["metal", "metal-24xl", "metal-48xl"]
                                            }
                                        ]
                                    }
                                }
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        readiness = {
                            policy = "DeriveFromCelQuery"
                            celQuery = "has(object.status.conditions) && object.status.conditions.exists(c, c.type == 'Ready' && c.status == 'True')"
                        }
                    }
                }
                stacksv1alpha1.AgentSandboxStack {
                    metadata = {
                        name = _test_name
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        labels = {
                            "hops.ops.com.ai/e2etest" = "true"
                            "hops.ops.com.ai/test-run" = _now
                        }
                        sandboxRouter.enabled = False
                        sandboxTemplate = {
                            runtimeClassName = "kata-clh"
                            nodeSelector = {
                                "kata.hops.ops.com.ai/enabled" = "true"
                            }
                            tolerations = [
                                {
                                    key = "kata.hops.ops.com.ai/enabled"
                                    operator = "Equal"
                                    value = "true"
                                    effect = "NoSchedule"
                                }
                            ]
                        }
                        warmPool = {
                            enabled = True
                            replicas = 1
                        }
                        networkPolicy.enabled = True
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "e2e-verify-sa"
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ServiceAccount"
                            metadata = {
                                name = "e2e-sandbox-verify"
                                namespace = "default"
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "e2e-verify-role"
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRole"
                            metadata.name = "e2e-sandbox-verify"
                            rules = [
                                {
                                    apiGroups = [""]
                                    resources = ["pods", "pods/exec", "pods/log", "services", "nodes", "namespaces"]
                                    verbs = ["get", "list", "watch", "create"]
                                }
                                {
                                    apiGroups = ["apps"]
                                    resources = ["daemonsets"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["node.k8s.io"]
                                    resources = ["runtimeclasses"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["networking.k8s.io"]
                                    resources = ["networkpolicies"]
                                    verbs = ["get", "list"]
                                }
                                {
                                    apiGroups = ["agents.x-k8s.io"]
                                    resources = ["sandboxes"]
                                    verbs = ["get", "list", "watch"]
                                }
                                {
                                    apiGroups = ["extensions.agents.x-k8s.io"]
                                    resources = ["sandboxclaims", "sandboxwarmpools", "sandboxtemplates"]
                                    verbs = ["get", "list", "watch", "create", "delete", "patch", "update"]
                                }
                            ]
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "e2e-verify-binding"
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRoleBinding"
                            metadata.name = "e2e-sandbox-verify"
                            roleRef = {
                                apiGroup = "rbac.authorization.k8s.io"
                                kind = "ClusterRole"
                                name = "e2e-sandbox-verify"
                            }
                            subjects = [
                                {
                                    kind = "ServiceAccount"
                                    name = "e2e-sandbox-verify"
                                    namespace = "default"
                                }
                            ]
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "e2e-verify-script"
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "ConfigMap"
                            metadata = {
                                name = "e2e-sandbox-verify"
                                namespace = "default"
                            }
                            data = {
                                "verify.sh" = _verify_script
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                    }
                }
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata.name = "e2e-verify-job"
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "batch/v1"
                            kind = "Job"
                            metadata = {
                                name = "e2e-sandbox-verify"
                                namespace = "default"
                            }
                            spec = {
                                backoffLimit = 0
                                activeDeadlineSeconds = 2400
                                template.spec = {
                                    restartPolicy = "Never"
                                    serviceAccountName = "e2e-sandbox-verify"
                                    containers = [
                                        {
                                            name = "verify"
                                            image = "docker.io/alpine/k8s:1.33.4"
                                            command = ["/bin/sh", "/scripts/verify.sh"]
                                            volumeMounts = [
                                                {
                                                    name = "scripts"
                                                    mountPath = "/scripts"
                                                }
                                            ]
                                        }
                                    ]
                                    volumes = [
                                        {
                                            name = "scripts"
                                            configMap = {
                                                name = "e2e-sandbox-verify"
                                                defaultMode = 493
                                            }
                                        }
                                    ]
                                }
                            }
                        }
                        providerConfigRef = {
                            name = _test_name
                            kind = "ProviderConfig"
                        }
                        readiness = {
                            policy = "DeriveFromCelQuery"
                            celQuery = "has(object.status.succeeded) && object.status.succeeded > 0"
                        }
                    }
                }
            ]
        }
    }
]

items = _items
