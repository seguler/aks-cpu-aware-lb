# Benchmark without pretending CPU is a SKU weight

## Validation status

**Live AKS routing/benchmark validation is not complete.** On November 30, 2026,
the native Bash deployment created an AKS 1.36.5 cluster in West US 2 with
Microsoft Entra authentication, Azure RBAC and local accounts disabled.
Automatic discovery of the installing user succeeded without Microsoft Graph.
The next operation attempted the real **Azure Kubernetes Service RBAC Cluster Admin**
assignment for that user at the new cluster scope. Azure returned **`AuthorizationFailed`**
for **`Microsoft.Authorization/roleAssignments/write`**.
This is an observed rejection of that specific operation, not an inference from
subscription-parent permission listings or a conclusion about every possible scope.
Credentials, workload deployment and measurements were not reached.

The script immediately invoked scoped cleanup; both the disposable group and its
managed node group were subsequently verified absent. The default flow is now
**create cluster -> grant current user -> get credentials -> deploy**.
Preflight does not block based on speculative assignment-permission evidence;
actual Azure errors remain visible. A preauthorized installer can skip the grant
with `BOOTSTRAP_INSTALLER=false`, but must still pass actual Kubernetes access checks.
Do not disable authentication or organizational policy to work around a rejected grant.

An explicitly authorized **test-only local-admin** retry retained managed Entra
integration, enabled local accounts and omitted Azure RBAC. Actual administrator
credentials worked; both heterogeneous user pools and two backend pods became
ready. The installed ALB Controller was **1.11.7**, and the native load-aware policy
was `Accepted=True`/`ResolvedRefs=True` at its current generation.
However, the original five-minute Gateway `Programmed` wait timed out before
measurement. Scoped ARM activity showed the gateway resource creation succeeded,
then its association write was accepted and remained in progress at the cutoff;
there was no observed provider authorization failure in that evidence.
Cleanup removed the new disposable and managed groups, including the AGC resource.
The Gateway wait is now bounded at **20 minutes**, rather than prematurely stopping
at five. A subsequent authorized run reached Gateway and HTTPRoute `Programmed=True`
at the current generation. Live probing then exposed ordinary NodeMetrics windows
slightly over one minute being wrongly rejected by the backend's one-minute
timestamp-freshness limit. The corrected image separates those checks, allowing up
to two minutes of averaging while keeping timestamps at most one minute old.
Both SKUs then returned fresh real CPU/RPS with `orcaEmitted=true` through the gateway,
which stripped the ORCA header as expected. This verifies emission and routing,
**not** weight consumption or redistribution; A/B measurement is still pending.

The public, digest-pinned image contains the real instrumented backend and was
verified through anonymous pulls and image-content inspection. This path does not
create ACR or request `AcrPull`. Earlier disposable attempts exposed Entra-policy
and ACR-assignment setup issues; neither produced live benchmark data.

Local unit/HTTP-harness tests use synthetic fixtures and are **not evidence of
Azure gateway redistribution**. GitHub CI passed Go race tests, vet, Linux
container build, released-CRD/core manifest validation and a local Gitleaks scan.
Do not call this sample end-to-end proven until live routing and the A/B run
complete with the documented permissions. No account/resource identifiers or
raw Azure diagnostic output are published.

## A/B methodology

`scripts/benchmark.sh` applies `round-robin` and `load-aware` to the **same Service**.
Do not split traffic between Services or change placement, replicas, request work,
concurrency, CPU limits or VM SKUs between phases. Verify policy acceptance at its
current generation. Keep autoscaling off.

Defaults: three trials with alternating order, 60 seconds warmup then 90 seconds
measurement per mode, 32 concurrent persistent-connection clients. The backend
performs 200,000 dependent SHA-256 iterations per authorized request. Fixed work
exposes CPU throughput differences without a client-supplied CPU knob.

This is a **closed-loop saturation test**, not a fixed-arrival-rate benchmark:
offered RPS follows response times. Compare throughput/latency as well as shares;
higher load-aware throughput can increase absolute CPU even when routing improves.
CPU means deduplicate NodeMetrics by timestamp per endpoint, then average distinct
actual samples in the phase. Nodes receiving no responses cannot contribute CPU
samples; inspect `kubectl top nodes` independently. Latency includes returned HTTP
errors but excludes requests cancelled at the planned phase boundary; successful
RPS uses actual elapsed time. Client/network saturation can mask capacity differences.

## Optional real CPU perturbation (operator-only)

Start one bounded CPU worker on the smaller node **before the full A/B run**, and
keep it through both modes and all trials. Use a second terminal:

```bash
export KUBECONFIG="$PWD/out/demo.kubeconfig"
node="$(kubectl get nodes -l agentpool=small -o jsonpath='{.items[0].metadata.name}')"
pod="$(kubectl get pods -n cpu-aware --field-selector "spec.nodeName=$node" -l app=cpu-backend -o jsonpath='{.items[0].metadata.name}')"
# 1 real CPU worker, hard-stops after 20 minutes; never a public HTTP control.
kubectl exec -n cpu-aware "$pod" -- /backend -burn 1200 -workers 1
```

Run `bash scripts/benchmark.sh` in the first terminal (defaults ~15 minutes).
This is **actual computation on the node**, not synthetic telemetry. It competes
with the backend and demonstrates the unrelated-workload caveat. Record worker
count alongside results. Do not compare phases after the worker expires.
Use only disposable nodes: CPU can reach 100%. Burn mode allows at most 1,800
seconds/eight workers and requires Kubernetes `pods/exec`, not the public token.

## What counts as evidence

Require two endpoints, multiple fresh CPU samples on each, `orcaEmittedRequests`
near the successful count after warmup, and zero `unexpectedOrcaHeaders` through
the gateway. That confirms emission/stripping, **not** weight consumption; policy
status plus measured A/B differences support a routing claim. Group request counts
by `sku` with more nodes. Compare all trials, not a cherry-picked phase.

Report shares, CPU means/sample counts, throughput, p50/p95, errors, VM SKUs,
placement, worker count, concurrency, intervals, region and controller/AKS version.
Review sanitized JSON summaries before committing; keep raw diagnostics,
kubeconfigs, addresses and identifiers out of Git. If shares stay equal or CPU
is stale, publish that honestly. Don't invent metrics, use concurrency as RPS or
claim exact percentages. Clock speed, SMT, noisy neighbors, throttling and unrelated
workloads all affect this sampled capacity signal.
