#!/bin/sh
# BusyBox/POSIX verifier for the live AgentSandboxStack e2e.
# Claims a warm-pool sandbox, runs a deterministic workload, and proves
# the sandbox is a Kata microVM. Fails if the runtime falls back to runc.
set -eu

NS="${SANDBOX_NAMESPACE:-agent-sandboxes}"
POOL="${WARM_POOL_NAME:-default}"
CLAIM="${CLAIM_NAME:-e2e-claim}"
RUNTIME="${RUNTIME_CLASS:-kata-clh}"
CONTAINER="${CONTAINER_NAME:-sandbox}"
EXPECT_REPLICAS="${WARM_POOL_REPLICAS:-1}"

log() {
  printf '%s\n' "$*"
}

dump_kata_capacity() {
  echo "=== pod events ==="
  kubectl get events -A --sort-by=.lastTimestamp || true
  echo "=== nodes ==="
  kubectl get nodes -o wide || true
  echo "=== NodePool and NodeClaim status ==="
  kubectl get nodepool,ec2nodeclass,nodeclaim -o wide || true
  kubectl describe nodepool hops-kata || true
  kubectl describe nodeclaim -l karpenter.sh/nodepool=hops-kata || true
  kubectl describe ec2nodeclass hops-kata-nested-virt || true
  echo "=== Karpenter logs ==="
  # aws-eks-cluster installs Karpenter in a namespace named after the cluster.
  kubectl get pods -A -l app.kubernetes.io/name=karpenter -o wide || true
  kubectl logs -A -l app.kubernetes.io/name=karpenter --tail=200 || true
  echo "=== sandbox pods ==="
  kubectl -n "$NS" get sandboxwarmpool,sandbox,pod -o wide || true
  kubectl -n "$NS" describe pod || true
  kubectl get runtimeclass "$RUNTIME" -o yaml || true
  kubectl -n kata-system get pods -o wide || true
}

fail() {
  printf 'FAIL: %s\n' "$*" >&2
  dump_kata_capacity
  exit 1
}

nodeclaim_present() {
  claims=$(kubectl get nodeclaim -l karpenter.sh/nodepool=hops-kata -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}' 2>/dev/null || true)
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

log "=== wait for Kata RuntimeClass ${RUNTIME} ==="
wait_until "RuntimeClass ${RUNTIME}" kubectl get runtimeclass "$RUNTIME"

log "=== wait for NodePool hops-kata ==="
wait_until "NodePool hops-kata" kubectl get nodepool hops-kata

# Karpenter provisions a hops-kata node only after a pending sandbox asks for one.
log "=== wait for a warm-pool sandbox to request Kata capacity ==="
wait_until "warm-pool sandbox" warm_sandbox_present

log "=== wait up to 10 minutes for a hops-kata NodeClaim ==="
i=0
while [ "$i" -lt 60 ]; do
  if nodeclaim_present; then
    log "hops-kata NodeClaim present"
    kubectl get nodeclaim -l karpenter.sh/nodepool=hops-kata -o wide || true
    break
  fi
  i=$((i + 1))
  sleep 10
done
if ! nodeclaim_present; then
  fail "no hops-kata NodeClaim appeared within 10 minutes"
fi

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
NODE_LABEL=$(kubectl get node "$NODE" -o jsonpath='{.metadata.labels.kata\.hops\.ops\.com\.ai/enabled}' || true)
log "node=${NODE} kata.hops.ops.com.ai/enabled=${NODE_LABEL}"
[ "$NODE_LABEL" = "true" ] || fail "sandbox is not running on a Kata nested-virtualization node"

HOST_KERNEL=$(kubectl get node "$NODE" -o jsonpath='{.status.nodeInfo.kernelVersion}')
GUEST_KERNEL=$(kubectl -n "$NS" exec "$POD" -c "$CONTAINER" -- python -c 'import os; print(os.uname().release)')
log "host kernel=${HOST_KERNEL}"
log "guest kernel=${GUEST_KERNEL}"
[ -n "$GUEST_KERNEL" ] || fail "could not read guest kernel"
[ "$GUEST_KERNEL" != "$HOST_KERNEL" ] || fail "guest kernel matches host kernel (${HOST_KERNEL}); workload is not inside a Kata microVM"
case "$GUEST_KERNEL" in
  *amzn*)
    fail "guest kernel looks like the AL2023 host kernel; pod fell back to runc"
    ;;
esac

log "=== run deterministic agent-style workload ==="
WORK=$(kubectl -n "$NS" exec "$POD" -c "$CONTAINER" -- python -c 'print("agent-ok:%d" % (6 * 7))')
log "workload output=${WORK}"
[ "$WORK" = "agent-ok:42" ] || fail "unexpected workload output: ${WORK}"

log "=== NetworkPolicy / IMDS check ==="
kubectl -n "$NS" get networkpolicy agent-sandbox-isolation >/dev/null 2>&1 || fail "namespace NetworkPolicy agent-sandbox-isolation is missing"

CNI_AGENT=$(kubectl -n kube-system get ds aws-node -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{"\n"}{end}' 2>/dev/null || true)
log "aws-node containers:"
log "$CNI_AGENT"
ENFORCING=0
echo "$CNI_AGENT" | grep -q 'aws-network-policy-agent' && ENFORCING=1

IMDS_OUT=""
IMDS_RC=0
IMDS_OUT=$(kubectl -n "$NS" exec "$POD" -c "$CONTAINER" -- python -c 'import urllib.request; print(urllib.request.urlopen("http://169.254.169.254/latest/meta-data/", timeout=3).status)' 2>&1) || IMDS_RC=$?
log "IMDS probe rc=${IMDS_RC} output=${IMDS_OUT}"

if [ "$ENFORCING" -eq 1 ]; then
  if [ "$IMDS_RC" -eq 0 ]; then
    fail "VPC CNI network policy agent is present but sandbox reached 169.254.169.254"
  fi
  log "NetworkPolicy guarantee: IMDS 169.254.169.254 is blocked"
else
  log "CAVEAT: cluster CNI is not enforcing NetworkPolicy (aws-network-policy-agent not running). IMDS probe rc=${IMDS_RC}."
fi

log "=== delete claim ==="
kubectl -n "$NS" delete sandboxclaim "$CLAIM" --wait=true --timeout=120s || true

log "PASS: warm-pool claim, Kata microVM, and workload checks succeeded"
