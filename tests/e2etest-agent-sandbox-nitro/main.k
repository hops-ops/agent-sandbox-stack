import base64
import file
import datetime
import math
import models.ai.com.ops.hops.v1alpha1 as stacksv1alpha1
import models.io.upbound.dev.meta.v1alpha1 as metav1alpha1

# ==============================================================================
# E2E Test for AgentSandboxStack isolation: nitro on AWS
#
# Creates a Kubernetes 1.36 EKS cluster with OSS Karpenter, installs
# NitroSandboxStack, applies AgentSandboxStack with isolation nitro and a
# warm pool, then claims a sandbox and proves the workload ran in its own
# guest kernel.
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
_node_pool = "hops-nitro"
# Published by hops-ops/nitro-sandbox-stack PR 1 at commit 6292aaf.
_nitro_package = "ghcr.io/hops-ops/nitro-sandbox-stack:pr-1-4bee213b14897b9314f6422e95b7b6faf50222c2"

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
                    metadata.name = "hops-ops-nitro-sandbox-stack"
                    spec.package = _nitro_package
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
                        version = "1.36"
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
            ]

            manifests = [
                # Chainsaw deletes these manifests in apply order. AgentSandboxStack
                # goes first so the warm pool is gone before NitroSandboxStack
                # removes the RuntimeClass and NodePool.
                stacksv1alpha1.AgentSandboxStack {
                    metadata = {
                        name = _test_name
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        isolation = "nitro"
                        labels = {
                            "hops.ops.com.ai/e2etest" = "true"
                            "hops.ops.com.ai/test-run" = _now
                        }
                        sandboxRouter.enabled = False
                        # isolated-sandbox accepted kubectl exec and returned
                        # no stdout. The init container records the guest
                        # kernel, workload result, and IMDS probe in its
                        # termination message, which kubelet reports.
                        sandboxTemplate.initContainers = [
                            {
                                name = "evidence"
                                image = "registry.k8s.io/agent-sandbox/python-runtime-sandbox:v1.0.15"
                                command = [
                                    "python"
                                    "-c"
                                    "import os, urllib.request, urllib.error\n\ndef imds(method, path, headers=None):\n    req = urllib.request.Request('http://169.254.169.254' + path, method=method, headers=headers or {})\n    try:\n        resp = urllib.request.urlopen(req, timeout=3)\n        return resp.status, resp.read().decode('utf-8', 'replace')\n    except urllib.error.HTTPError as err:\n        return err.code, err.read().decode('utf-8', 'replace')\n    except Exception as err:\n        return 0, err.__class__.__name__\n\ndef flat(value):\n    return value.replace('\\n', ' ').replace('\\r', ' ')\n\nkernel = os.uname().release\nwork = 'agent-ok:%d' % (6 * 7)\ntoken_status, token = imds('PUT', '/latest/api/token', {'X-aws-ec2-metadata-token-ttl-seconds': '60'})\nheaders = {'X-aws-ec2-metadata-token': token} if token_status == 200 else {}\ncred_status, cred_body = imds('GET', '/latest/meta-data/iam/security-credentials/', headers)\nid_status, id_body = imds('GET', '/latest/meta-data/instance-id', headers)\nopen('/dev/termination-log', 'w').write('GUEST_KERNEL=%s\\nWORKLOAD=%s\\nIMDS_TOKEN_STATUS=%s\\nIMDS_CREDENTIALS_STATUS=%s\\nIMDS_CREDENTIALS_BODY=%s\\nIMDS_INSTANCE_ID_STATUS=%s\\nIMDS_INSTANCE_ID_BODY=%s\\n' % (kernel, work, token_status, cred_status, flat(cred_body), id_status, flat(id_body)))\n"
                                ]
                                resources = {
                                    requests = {
                                        cpu = "1"
                                        memory = "512Mi"
                                    }
                                    limits = {
                                        cpu = "1"
                                        memory = "1Gi"
                                    }
                                }
                            }
                        ]
                        warmPool = {
                            enabled = True
                            replicas = 1
                        }
                        networkPolicy.enabled = True
                    }
                }
                {
                    apiVersion = "hops.ops.com.ai/v1alpha1"
                    kind = "NitroSandboxStack"
                    metadata = {
                        name = "nitro"
                        namespace = _namespace
                    }
                    spec = {
                        clusterName = _test_name
                        kubernetesVersion = "1.36"
                        labels = {
                            "hops.ops.com.ai/e2etest" = "true"
                            "hops.ops.com.ai/test-run" = _now
                        }
                        karpenter = {
                            role = _node_role
                            clusterName = _test_name
                            nodePoolName = _node_pool
                            architecture = "arm64"
                            instanceFamilies = ["c7g", "m7g", "r7g", "c8g", "m8g"]
                            includeMetal = False
                            capacityTypes = ["on-demand"]
                            minCPU = 4
                            limits = {
                                cpu = "8"
                                memory = "32Gi"
                            }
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
                        }
                    }
                }
                # Karpenter cannot scale Nitro nodes from a sandbox pod alone.
                # The RuntimeClass adds eks.amazonaws.com/nitro-sandbox, and
                # instance types do not advertise that resource until a node
                # has booted. This launcher does not request the extended
                # resource, so it brings up the first Nitro node.
                {
                    apiVersion = "kubernetes.m.crossplane.io/v1alpha1"
                    kind = "Object"
                    metadata = {
                        name = "e2e-nitro-launcher"
                        namespace = _namespace
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "v1"
                            kind = "Pod"
                            metadata = {
                                name = "nitro-node-launcher"
                                namespace = "default"
                            }
                            spec = {
                                restartPolicy = "Always"
                                nodeSelector = {
                                    "nitro.hops.ops.com.ai/enabled" = "true"
                                }
                                tolerations = [
                                    {
                                        key = "nitro.hops.ops.com.ai/enabled"
                                        operator = "Equal"
                                        value = "true"
                                        effect = "NoSchedule"
                                    }
                                    {
                                        key = "nitro.hops.ops.com.ai/enabled-not-ready"
                                        operator = "Equal"
                                        value = "true"
                                        effect = "NoSchedule"
                                    }
                                ]
                                containers = [
                                    {
                                        name = "pause"
                                        image = "public.ecr.aws/amazonlinux/amazonlinux:2023"
                                        command = ["sleep", "3600"]
                                        resources = {
                                            requests = {
                                                cpu = "10m"
                                                memory = "32Mi"
                                            }
                                        }
                                    }
                                ]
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
                    metadata = {
                        name = "e2e-verify-sa"
                        namespace = _namespace
                    }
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
                    metadata = {
                        name = "e2e-verify-role"
                        namespace = _namespace
                    }
                    spec = {
                        managementPolicies = ["*"]
                        forProvider.manifest = {
                            apiVersion = "rbac.authorization.k8s.io/v1"
                            kind = "ClusterRole"
                            metadata.name = "e2e-sandbox-verify"
                            rules = [
                                {
                                    apiGroups = [""]
                                    resources = ["pods", "pods/exec", "pods/log", "services", "nodes", "namespaces", "events"]
                                    verbs = ["get", "list", "watch", "create", "delete"]
                                }
                                {
                                    apiGroups = [""]
                                    resources = ["configmaps"]
                                    verbs = ["get", "create", "update", "patch"]
                                }
                                {
                                    apiGroups = ["karpenter.sh"]
                                    resources = ["nodepools", "nodeclaims"]
                                    verbs = ["get", "list", "watch"]
                                }
                                {
                                    apiGroups = ["karpenter.k8s.aws"]
                                    resources = ["ec2nodeclasses"]
                                    verbs = ["get", "list", "watch"]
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
                    metadata = {
                        name = "e2e-verify-binding"
                        namespace = _namespace
                    }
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
                    metadata = {
                        name = "e2e-verify-script"
                        namespace = _namespace
                    }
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
                    metadata = {
                        name = "e2e-verify-job"
                        namespace = _namespace
                    }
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
                                activeDeadlineSeconds = 3600
                                template.spec = {
                                    restartPolicy = "Never"
                                    serviceAccountName = "e2e-sandbox-verify"
                                    containers = [
                                        {
                                            name = "verify"
                                            image = "docker.io/alpine/k8s:1.33.4"
                                            # Chainsaw deletes the Job as soon as it succeeds, so persist
                                            # the verifier log in a ConfigMap that is not a test manifest.
                                            command = ["/bin/sh", "-c", "/bin/sh /scripts/verify.sh > /tmp/verify.log 2>&1; rc=$?; cat /tmp/verify.log; kubectl -n default create configmap e2e-verify-result --from-file=verify.log=/tmp/verify.log --dry-run=client -o yaml | kubectl apply -f - || true; exit $rc"]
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
                # Applied last so apply-order cleanup deletes these usages last.
                # They keep the cluster ProviderConfigs until Nitro and sandbox
                # objects are gone.
                {
                    apiVersion = "protection.crossplane.io/v1beta1"
                    kind = "Usage"
                    metadata = {
                        name = "e2e-warmpool-uses-k8s-pc"
                        namespace = _namespace
                    }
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
                    metadata = {
                        name = "e2e-nitronodepool-uses-k8s-pc"
                        namespace = _namespace
                    }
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
                            resourceRef.name = "nitro-nodepool"
                        }
                    }
                }
            ]
        }
    }
]

items = _items
