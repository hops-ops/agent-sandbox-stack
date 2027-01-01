#!/bin/sh
# BusyBox/POSIX verifier for the live AgentSandboxStack Nitro e2e.
# Claims a warm-pool sandbox, runs a deterministic workload, and proves
# the sandbox is a Nitro Sandbox with its own guest kernel.
set -eu

NS="${SANDBOX_NAMESPACE:-agent-sandboxes}"
POOL="${WARM_POOL_NAME:-default}"
CLAIM="${CLAIM_NAME:-e2e-claim}"
RUNTIME="${RUNTIME_CLASS:-isolated-sandbox}"
CONTAINER="${CONTAINER_NAME:-sandbox}"
EXPECT_REPLICAS="${WARM_POOL_REPLICAS:-1}"
NODE_POOL="${NODE_POOL:-hops-nitro}"

log() {
  printf '%s\n' "$*"
}

dump_nitro_capacity() {
  echo "=== pod events ==="
  kubectl get events -A --sort-by=.lastTimestamp || true
  echo "=== nodes ==="
  kubectl get nodes -o wide || true
  echo "=== NodePool and NodeClaim status ==="
  kubectl get nodepool,ec2nodeclass,nodeclaim -o wide || true
  kubectl describe nodepool "$NODE_POOL" || true
  kubectl describe nodeclaim -l "karpenter.sh/nodepool=${NODE_POOL}" || true
  kubectl describe ec2nodeclass hops-nitro-sandbox || true
  echo "=== Karpenter logs ==="
  kubectl get pods -n karpenter -l app.kubernetes.io/name=karpenter -o wide || true
  kubectl logs -n karpenter -l app.kubernetes.io/name=karpenter --tail=200 || true
  echo "=== sandbox pods ==="
  kubectl -n "$NS" get sandboxwarmpool,sandbox,pod -o wide || true
  kubectl -n "$NS" describe pod || true
  kubectl get runtimeclass "$RUNTIME" -o yaml || true
  kubectl get pod nitro-node-launcher -n default -o wide || true
}

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  kubectl -n default delete pod e2e-imds-control --ignore-not-found --wait=false >/dev/null 2>&1 || true
  dump_nitro_capacity
  exit 1
}

# Print reachable:<status> when IMDS answers, including HTTP errors.
# Print blocked:<reason> when the connection does not complete.
# A kubectl exec failure is returned separately so it is not treated as a block.
probe_imds() {
  probe_ns="$1"
  probe_pod="$2"
  probe_container="$3"
  probe_rc=0
  probe_out=$(kubectl -n "$probe_ns" exec "$probe_pod" -c "$probe_container" -- python -c 'import urllib.request, urllib.error
try:
    resp = urllib.request.urlopen("http://169.254.169.254/latest/meta-data/placement/region", timeout=3)
    print("reachable:%s" % resp.status)
except urllib.error.HTTPError as err:
    print("reachable:%s" % err.code)
except Exception as err:
    print("blocked:%s" % err.__class__.__name__)
' 2>&1) || probe_rc=$?
  if [ "$probe_rc" -ne 0 ]; then
    printf 'error:exec rc=%s output=%s\n' "$probe_rc" "$probe_out"
    return 0
  fi
  printf '%s\n' "$probe_out"
}

pod_finished() {
  phase=$(kubectl -n "$1" get pod "$2" -o jsonpath='{.status.phase}' 2>/dev/null || true)
  [ "$phase" = "Succeeded" ] || [ "$phase" = "Failed" ]
}

termination_message() {
  kubectl -n "$1" get pod "$2" -o jsonpath='{.status.containerStatuses[0].state.terminated.message}'
}

nodeclaim_present() {
  claims=$(kubectl get nodeclaim -l "karpenter.sh/nodepool=${NODE_POOL}" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
  [ -n "$claims" ]
}

wait_until() {
  desc="$1"
  shift
  i=0
  max=180
  while [ "$i" -lt "$max" ]; do
    if "$@"; then
      return 0
    fi
    i=$((i + 1))
    sleep 10
  done
  fail "timed out waiting for ${desc}"
}

pool_ready() {
  ready=$(kubectl -n "$NS" get sandboxwarmpool "$POOL" -o jsonpath='{.status.readyReplicas}' 2>/dev/null || true)
  [ "$ready" = "$EXPECT_REPLICAS" ]
}

warm_sandbox_present() {
  names=$(kubectl -n "$NS" get sandboxes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
  [ -n "$names" ]
}

claim_ready() {
  status=$(kubectl -n "$NS" get sandboxclaim "$CLAIM" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
  [ "$status" = "True" ]
}

log "=== wait for Nitro RuntimeClass ${RUNTIME} ==="
wait_until "RuntimeClass ${RUNTIME}" kubectl get runtimeclass "$RUNTIME"

log "=== wait for NodePool ${NODE_POOL} ==="
wait_until "NodePool ${NODE_POOL}" kubectl get nodepool "$NODE_POOL"

log "=== wait for the Nitro node launcher ==="
wait_until "nitro-node-launcher" kubectl get pod nitro-node-launcher -n default

# Sandbox pods request eks.amazonaws.com/nitro-sandbox. Karpenter cannot
# provision from that extended resource until a node has advertised it, so
# the launcher brings up the first Nitro node.
log "=== wait up to 20 minutes for a ${NODE_POOL} NodeClaim ==="
i=0
while [ "$i" -lt 120 ]; do
  if nodeclaim_present; then
    log "${NODE_POOL} NodeClaim present"
    kubectl get nodeclaim -l "karpenter.sh/nodepool=${NODE_POOL}" -o wide || true
    break
  fi
  i=$((i + 1))
  sleep 10
done
if ! nodeclaim_present; then
  fail "no ${NODE_POOL} NodeClaim appeared within 20 minutes"
fi

log "=== wait for a warm-pool sandbox ==="
wait_until "warm-pool sandbox" warm_sandbox_present

log "=== wait for warm pool ${POOL} readyReplicas=${EXPECT_REPLICAS} ==="
wait_until "warm pool ready" pool_ready

log "=== record warm-pool sandbox names before claim ==="
WARM_NAMES=$(kubectl -n "$NS" get sandboxes -l agents.x-k8s.io/warm-pool-sandbox -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' || true)
if [ -z "$WARM_NAMES" ]; then
  WARM_NAMES=$(kubectl -n "$NS" get sandboxes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' || true)
fi
log "warm pool sandboxes:"
log "$WARM_NAMES"
[ -n "$WARM_NAMES" ] || fail "warm pool has no Sandbox objects"

log "=== create SandboxClaim ${CLAIM} ==="
cat <<EOF | kubectl apply -f -
apiVersion: extensions.agents.x-k8s.io/v1beta1
kind: SandboxClaim
metadata:
  name: ${CLAIM}
  namespace: ${NS}
spec:
  warmPoolRef:
    name: ${POOL}
  lifecycle:
    shutdownPolicy: Delete
EOF

wait_until "SandboxClaim Ready" claim_ready

SANDBOX=$(kubectl -n "$NS" get sandboxclaim "$CLAIM" -o jsonpath='{.status.sandbox.name}')
[ -n "$SANDBOX" ] || fail "claim has empty status.sandbox.name"
log "claimed sandbox: ${SANDBOX}"

LAUNCH=$(kubectl -n "$NS" get sandbox "$SANDBOX" -o jsonpath='{.metadata.labels.agents\.x-k8s\.io/launch-type}' || true)
log "launch-type=${LAUNCH}"
[ "$LAUNCH" = "warm" ] || fail "sandbox launch-type is '${LAUNCH}', expected warm (cold start or runc path)"

echo "$WARM_NAMES" | grep -qx "$SANDBOX" || fail "claimed sandbox ${SANDBOX} was not in the warm pool before the claim"

POD="$SANDBOX"
kubectl -n "$NS" get pod "$POD" >/dev/null 2>&1 || fail "sandbox pod ${POD} not found"

RUNTIME_GOT=$(kubectl -n "$NS" get pod "$POD" -o jsonpath='{.spec.runtimeClassName}')
log "pod runtimeClassName=${RUNTIME_GOT}"
[ -n "$RUNTIME_GOT" ] || fail "pod has empty runtimeClassName; this is a runc fallback"
[ "$RUNTIME_GOT" = "$RUNTIME" ] || fail "pod runtimeClassName is '${RUNTIME_GOT}', expected ${RUNTIME}"

NODE=$(kubectl -n "$NS" get pod "$POD" -o jsonpath='{.spec.nodeName}')
[ -n "$NODE" ] || fail "sandbox pod is not scheduled"
NODE_LABEL=$(kubectl get node "$NODE" -o jsonpath='{.metadata.labels.nitro\.hops\.ops\.com\.ai/enabled}' || true)
log "node=${NODE} nitro.hops.ops.com.ai/enabled=${NODE_LABEL}"
[ "$NODE_LABEL" = "true" ] || fail "sandbox is not running on a Nitro Sandbox node"

HOST_KERNEL=$(kubectl get node "$NODE" -o jsonpath='{.status.nodeInfo.kernelVersion}')
# kubectl exec against isolated-sandbox returned exit 0 and empty stdout on the
# previous live run. The evidence init container writes the guest kernel and
# workload result to its termination message, which kubelet reports.
EVIDENCE=$(kubectl -n "$NS" get pod "$POD" -o jsonpath='{.status.initContainerStatuses[?(@.name=="evidence")].state.terminated.message}')
log "evidence termination message:"
log "$EVIDENCE"
GUEST_KERNEL=$(printf '%s\n' "$EVIDENCE" | sed -n 's/^GUEST_KERNEL=//p' | tail -n 1)
WORK=$(printf '%s\n' "$EVIDENCE" | sed -n 's/^WORKLOAD=//p' | tail -n 1)
log "host kernel=${HOST_KERNEL}"
log "guest kernel=${GUEST_KERNEL}"
[ -n "$GUEST_KERNEL" ] || fail "could not read guest kernel"
[ "$GUEST_KERNEL" != "$HOST_KERNEL" ] || fail "guest kernel matches host kernel (${HOST_KERNEL}); workload is not inside a Nitro Sandbox"
case "$GUEST_KERNEL" in
  *amzn*)
    fail "guest kernel looks like the AL2023 host kernel; pod fell back to runc"
    ;;
esac

log "=== run deterministic agent-style workload ==="
log "workload output=${WORK}"
[ "$WORK" = "agent-ok:42" ] || fail "unexpected workload output: ${WORK}"

log "=== Nitro metadata surrogate check ==="
# https://docs.aws.amazon.com/eks/latest/userguide/sandboxing-metadata-credentials.html
# The sandbox IMDSv2 surrogate serves only placement and partition paths.
# iam/security-credentials/ and instance-id must not return the node role or
# the host instance identity.
IMDS_TOKEN_STATUS=$(printf '%s\n' "$EVIDENCE" | sed -n 's/^IMDS_TOKEN_STATUS=//p' | tail -n 1)
IMDS_CREDENTIALS_STATUS=$(printf '%s\n' "$EVIDENCE" | sed -n 's/^IMDS_CREDENTIALS_STATUS=//p' | tail -n 1)
IMDS_CREDENTIALS_BODY=$(printf '%s\n' "$EVIDENCE" | sed -n 's/^IMDS_CREDENTIALS_BODY=//p' | tail -n 1)
IMDS_INSTANCE_ID_STATUS=$(printf '%s\n' "$EVIDENCE" | sed -n 's/^IMDS_INSTANCE_ID_STATUS=//p' | tail -n 1)
IMDS_INSTANCE_ID_BODY=$(printf '%s\n' "$EVIDENCE" | sed -n 's/^IMDS_INSTANCE_ID_BODY=//p' | tail -n 1)
PROVIDER_ID=$(kubectl get node "$NODE" -o jsonpath='{.spec.providerID}')
HOST_INSTANCE_ID=${PROVIDER_ID##*/}
log "IMDS_TOKEN_STATUS=${IMDS_TOKEN_STATUS}"
log "IMDS_CREDENTIALS_STATUS=${IMDS_CREDENTIALS_STATUS}"
case "$IMDS_CREDENTIALS_BODY" in
  *AccessKeyId*|*SecretAccessKey*|*Token*)
    log "IMDS_CREDENTIALS_BODY=<credential material present>"
    ;;
  *)
    log "IMDS_CREDENTIALS_BODY=${IMDS_CREDENTIALS_BODY}"
    ;;
esac
log "IMDS_INSTANCE_ID_STATUS=${IMDS_INSTANCE_ID_STATUS}"
log "IMDS_INSTANCE_ID_BODY=${IMDS_INSTANCE_ID_BODY}"
log "HOST_INSTANCE_ID=${HOST_INSTANCE_ID}"
[ "$IMDS_TOKEN_STATUS" = "200" ] || fail "sandbox IMDSv2 token request returned ${IMDS_TOKEN_STATUS}, expected 200"
case "$IMDS_CREDENTIALS_BODY" in
  *AccessKeyId*|*SecretAccessKey*)
    fail "sandbox obtained IAM role credentials from the metadata surrogate"
    ;;
esac
[ "$IMDS_CREDENTIALS_STATUS" = "404" ] || fail "sandbox metadata path iam/security-credentials/ returned ${IMDS_CREDENTIALS_STATUS}, expected 404"
[ -n "$HOST_INSTANCE_ID" ] || fail "could not read the host instance id from ${PROVIDER_ID}"
[ "$IMDS_INSTANCE_ID_BODY" != "$HOST_INSTANCE_ID" ] || fail "sandbox metadata returned the host instance id ${HOST_INSTANCE_ID}"
[ "$IMDS_INSTANCE_ID_STATUS" = "404" ] || fail "sandbox metadata path instance-id returned ${IMDS_INSTANCE_ID_STATUS}, expected 404"

log "=== NetworkPolicy / IMDS check ==="
kubectl -n "$NS" get networkpolicy agent-sandbox-isolation >/dev/null 2>&1 || fail "namespace NetworkPolicy agent-sandbox-isolation is missing"

# kubectl jsonpath range drops ipBlock.except when an earlier egress rule has no ipBlock.
POLICY_EXCEPT=$(kubectl -n "$NS" get networkpolicy agent-sandbox-isolation -o go-template='{{range .spec.egress}}{{range .to}}{{with .ipBlock}}{{range .except}}{{.}}{{"\n"}}{{end}}{{end}}{{end}}{{end}}' 2>/dev/null || true)
log "networkpolicy except:"
log "$POLICY_EXCEPT"
echo "$POLICY_EXCEPT" | grep -qx '169.254.169.254/32' || fail "NetworkPolicy agent-sandbox-isolation does not except 169.254.169.254/32"

CNI_AGENT=$(kubectl -n kube-system get ds aws-node -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{"\n"}{end}' 2>/dev/null || true)
log "aws-node containers:"
log "$CNI_AGENT"
echo "$CNI_AGENT" | grep -qx 'aws-eks-nodeagent' || fail "aws-node daemonset does not include container aws-eks-nodeagent"

# EKS enables enforcement with --enable-network-policy on aws-eks-nodeagent.
# kubectl jsonpath range over a filtered container's args returns empty.
NP_ARGS=$(kubectl -n kube-system get ds aws-node -o go-template='{{range .spec.template.spec.containers}}{{if eq .name "aws-eks-nodeagent"}}{{range .args}}{{.}}{{"\n"}}{{end}}{{end}}{{end}}' 2>/dev/null || true)
log "aws-eks-nodeagent args:"
log "$NP_ARGS"
echo "$NP_ARGS" | grep -qx -- '--enable-network-policy=true' || fail "aws-eks-nodeagent is not running with --enable-network-policy=true"

nodeagent_ready() {
  ready=$(kubectl -n kube-system get pod -l k8s-app=aws-node --field-selector "spec.nodeName=${NODE}" -o go-template='{{range .items}}{{range .status.containerStatuses}}{{if eq .name "aws-eks-nodeagent"}}{{.ready}}{{end}}{{end}}{{end}}' 2>/dev/null || true)
  [ "$ready" = "true" ]
}
wait_until "aws-eks-nodeagent ready on ${NODE}" nodeagent_ready
log "aws-eks-nodeagent ready on ${NODE}=true"

# Same node and Nitro runtime, but outside agent-sandboxes, so this pod is not
# selected by agent-sandbox-isolation. A reachable IMDS response here rules out
# hop-limit and Nitro networking as the reason the sandbox probe fails.
log "=== start Nitro control pod without the sandbox NetworkPolicy ==="
kubectl -n default delete pod e2e-imds-control --ignore-not-found --wait=true --timeout=60s >/dev/null 2>&1 || true
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: e2e-imds-control
  namespace: default
spec:
  restartPolicy: Never
  runtimeClassName: ${RUNTIME}
  nodeName: ${NODE}
  tolerations:
  - key: nitro.hops.ops.com.ai/enabled
    operator: Equal
    value: "true"
    effect: NoSchedule
  containers:
  - name: control
    image: registry.k8s.io/agent-sandbox/python-runtime-sandbox:v1.0.15
    imagePullPolicy: IfNotPresent
    command:
    - python
    - -c
    - |
      import os, socket
      # Nitro Sandboxes answer 169.254.169.254 from a local IMDSv2 surrogate,
      # so that address never crosses the host NetworkPolicy. Probe the
      # Kubernetes API instead. The sandbox namespace policy denies that
      # cluster address, and a control pod outside the namespace can reach it.
      host = os.environ["KUBERNETES_SERVICE_HOST"]
      port = int(os.environ.get("KUBERNETES_SERVICE_PORT_HTTPS") or os.environ.get("KUBERNETES_SERVICE_PORT") or "443")
      sock = socket.socket()
      sock.settimeout(3)
      try:
          sock.connect((host, port))
          result = "reachable"
      except Exception as err:
          result = "blocked:%s" % err.__class__.__name__
      finally:
          sock.close()
      open("/dev/termination-log", "w").write(result)
    resources:
      requests:
        cpu: "1"
        memory: 512Mi
      limits:
        cpu: "1"
        memory: 1Gi
EOF

wait_until "IMDS control pod finished" pod_finished default e2e-imds-control
CONTROL_RUNTIME=$(kubectl -n default get pod e2e-imds-control -o jsonpath='{.spec.runtimeClassName}')
CONTROL_NODE=$(kubectl -n default get pod e2e-imds-control -o jsonpath='{.spec.nodeName}')
log "control runtimeClassName=${CONTROL_RUNTIME} node=${CONTROL_NODE}"
[ "$CONTROL_RUNTIME" = "$RUNTIME" ] || fail "control pod runtimeClassName is '${CONTROL_RUNTIME}', expected ${RUNTIME}"
[ "$CONTROL_NODE" = "$NODE" ] || fail "control pod is on '${CONTROL_NODE}', expected sandbox node ${NODE}"

CONTROL_API=$(termination_message default e2e-imds-control)
log "control API probe=${CONTROL_API}"
case "$CONTROL_API" in
  reachable*)
    ;;
  *)
    fail "control pod without the sandbox NetworkPolicy could not reach the Kubernetes API (${CONTROL_API}); sandbox failure would not prove the policy"
    ;;
esac

# The claimed sandbox stays running, and kubectl exec returned no stdout.
# Probe IMDS from a one-shot sandbox pod in the same namespace, on the same
# node, so agent-sandbox-isolation still selects it.
log "=== start sandbox-namespace IMDS probe ==="
kubectl -n "$NS" delete pod e2e-imds-sandbox --ignore-not-found --wait=true --timeout=60s >/dev/null 2>&1 || true
cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: e2e-imds-sandbox
  namespace: ${NS}
spec:
  restartPolicy: Never
  runtimeClassName: ${RUNTIME}
  nodeName: ${NODE}
  tolerations:
  - key: nitro.hops.ops.com.ai/enabled
    operator: Equal
    value: "true"
    effect: NoSchedule
  containers:
  - name: probe
    image: registry.k8s.io/agent-sandbox/python-runtime-sandbox:v1.0.15
    imagePullPolicy: IfNotPresent
    command:
    - python
    - -c
    - |
      import os, socket, time
      # VPC CNI starts a new pod with default allow until the node agent
      # programs the NetworkPolicy. Wait, then retry, before treating a
      # reachable API response as a policy failure.
      host = os.environ["KUBERNETES_SERVICE_HOST"]
      port = int(os.environ.get("KUBERNETES_SERVICE_PORT_HTTPS") or os.environ.get("KUBERNETES_SERVICE_PORT") or "443")
      result = "blocked:not-run"
      for attempt in range(4):
          time.sleep(20)
          sock = socket.socket()
          sock.settimeout(3)
          try:
              sock.connect((host, port))
              result = "reachable"
          except Exception as err:
              result = "blocked:%s" % err.__class__.__name__
          finally:
              sock.close()
          if result.startswith("blocked:"):
              break
      open("/dev/termination-log", "w").write(result)
    resources:
      requests:
        cpu: "1"
        memory: 512Mi
      limits:
        cpu: "1"
        memory: 1Gi
EOF

wait_until "sandbox IMDS probe finished" pod_finished "$NS" e2e-imds-sandbox
SANDBOX_API=$(termination_message "$NS" e2e-imds-sandbox)
log "sandbox API probe=${SANDBOX_API}"
case "$SANDBOX_API" in
  blocked:*)
    log "NetworkPolicy guarantee: control pod reached the Kubernetes API (${CONTROL_API}) and sandbox API access is blocked (${SANDBOX_API})"
    ;;
  reachable*)
    fail "sandbox reached the Kubernetes API (${SANDBOX_API}) while NetworkPolicy is enforced"
    ;;
  *)
    fail "sandbox API probe did not run (${SANDBOX_API})"
    ;;
esac

kubectl -n default delete pod e2e-imds-control --ignore-not-found --wait=false >/dev/null 2>&1 || true

log "=== delete claim ==="
kubectl -n "$NS" delete sandboxclaim "$CLAIM" --wait=true --timeout=120s || true

log "PASS: warm-pool claim, Nitro Sandbox, and workload checks succeeded"
log "EVIDENCE host=${HOST_KERNEL} guest=${GUEST_KERNEL} runtimeClass=${RUNTIME_GOT} node=${NODE} launch=${LAUNCH} workload=${WORK} apiControl=${CONTROL_API} apiSandbox=${SANDBOX_API} imdsCredentials=${IMDS_CREDENTIALS_STATUS} imdsInstanceId=${IMDS_INSTANCE_ID_STATUS}"
