# Benchmark without pretending CPU is a SKU weight

## Equal-core D4s_v3 / D4s_v6 throughput results

**Load-aware improved successful throughput at every tested client level**, but
not by a uniform amount. At 8 clients it delivered **2.70x** the round-robin RPS,
with zero errors in both modes. At 64 clients the gain was **5.2%**, with fewer
HTTP 503s but slightly worse p99. Neither mode's highest tested rate is an
error-free maximum-capacity measurement.

![Successful RPS by client concurrency](generation-throughput.svg)

| Clients | Strategy | Successful RPS | p50 ms | p95 ms | p99 ms | HTTP 503 errors | Error rate | v6 successful share |
|---|---|---:|---:|---:|---:|---:|---:|---:|
| 8 | Round robin | 55.63 | 152.9 | 293.8 | 351.9 | 0 | 0% | 50.06% |
| 8 | Load aware | 150.33 | 40.0 | 62.0 | 266.1 | 0 | 0% | 94.62% |
| 32 | Round robin | 75.49 | 148.2 | 1245.7 | 1426.7 | 43 | 0.2105% | 68.42% |
| 32 | Load aware | 158.59 | 153.1 | 911.2 | 1259.6 | 4 | 0.0093% | 94.10% |
| 64 | Round robin | 215.29 | 175.5 | 1070.0 | 1357.3 | 6925 | 10.6447% | 93.38% |
| 64 | Load aware | 226.41 | 169.2 | 1133.1 | 1371.4 | 1971 | 3.1235% | 88.67% |

RPS is total successful requests / total actual elapsed seconds across three
phases per strategy and level. Latency columns are **medians of three per-phase
percentiles**, not pooled request percentiles; latency includes returned HTTP errors.
Error rates use errors / (successful requests + errors). All 18 phases, per-node
CPU measurements and exact image/source revision are in
[sanitized JSON](generation-benchmark-results.json). Rebuild the committed graph
with `python3 scripts/render-benchmark-chart.py` from the repository root.

The November 30, 2026 run used **West US 2, AKS 1.36.5, ALB Controller 1.11.7**,
one D4s_v3 and one D4s_v6 backend (four vCPUs each), plus two D4s_v5 system nodes.
It used the same public digest-pinned backend, fixed 200,000 dependent SHA-256
iterations per request, no extra CPU workers, one pod per backend node, and
explicitly authorized disposable local-admin authentication with Entra retained.
At each of 8, 32 and 64 closed-loop clients, three pairs alternated strategy order;
each phase had 60 seconds warmup and 90 seconds measurement.
Measurement ran **21:58:04-22:43:58 UTC**. Teardown began at **22:43:59 UTC**;
native cleanup and independent ARM reads verified both disposable and managed
resource groups absent at **22:59:15 UTC**. The generated admin kubeconfig was
removed and both cleanup watchdogs exited; shared registrations were retained.

**Limits:** these are observations of one node pair and this SHA-256 workload,
not universal v3/v6 performance ratios. Equal vCPU count does not equalize instruction
support, host placement, memory or noisy neighbors. The client ramp was ascending,
not randomized, and no open-loop arrival-rate/SLO capacity search was performed.
At 8 clients each paired load-aware trial improved RPS, but its rates varied
from 103.98 to 178.85 RPS. At high load, even configured round robin's
**successful-response** mix skewed toward v6: endpoint health, queueing, errors
and the 32-in-flight per-backend bound can affect the observed mix.
The source of the 503s was not fully isolated; do not attribute every difference
solely to gateway weights or interpret rapid rejections as successful throughput.

All successful responses reported ORCA emission and no ORCA header reached the
client. Each node contributed two or three distinct real CPU samples per phase.
The 90-second freshness bound avoided the earlier observed stale gaps in this
run; it does not guarantee permanent coverage. Emission/stripping and accepted
policy plus repeated A/B differences support the routing result, not an isolated
measurement of the gateway's internal weight calculation.

## Earlier D2s_v5 / D4s_v5 traffic-share results

**The live round-robin versus load-aware benchmark completed on November 30, 2026.**
With one backend on each VM SKU, the D4s_v5 received **50.07%** of successful requests
under native round robin versus **76.92%** under native load-aware routing, aggregated
over three trials. All six phases had **zero request errors** and **zero leaked ORCA
headers**. [Full sanitized measurements](benchmark-results.json).

| Trial | Strategy | D4s_v5 share | D2s_v5 mean CPU | D4s_v5 mean CPU | Successful RPS | p95 ms | ORCA emitted |
|---|---|---|---|---|---|---|---|
| 1 | Round robin | 50.07% | 81.0% | 38.8% | 196.21 | 380.6 | 89.5% |
| 1 | Load aware | 82.89% | 64.7% | 83.9% | 211.00 | 281.0 | 69.3% |
| 2 | Load aware | 73.13% | 88.5% | 33.4% | 175.68 | 372.8 | 82.7% |
| 2 | Round robin | 50.06% | 97.4% | 49.3% | 193.95 | 383.8 | 80.5% |
| 3 | Round robin | 50.07% | 97.1% | 47.4% | 195.89 | 373.9 | 73.8% |
| 3 | Load aware | 74.04% | 47.5% | 85.5% | 207.23 | 322.1 | 84.7% |

This run used **West US 2, AKS 1.36.5, ALB Controller 1.11.7**, the pinned public
backend image, and the explicitly authorized **test-only local-admin** mode with
managed Entra integration retained. Placement was two D4s_v5 system nodes plus
one D2s_v5 and one D4s_v5 backend node, one backend pod per node. Work, image,
placement and 32 closed-loop clients were unchanged across phases; no extra CPU
burn worker was used. Each phase discarded 60 seconds warmup and measured 90 seconds,
with alternating strategy order. Measurement ran **21:00:19-21:15:46 UTC**.
Teardown started immediately afterward. Both the disposable resource group and
its managed node group were verified **absent at 21:31:26 UTC**, through native Linux
cleanup and independent ARM reads, before the original cleanup deadline.
The generated administrator kubeconfig was removed; shared registrations were retained.

**Interpretation and limits:** redistribution toward the larger backend occurred in
all three trials. Aggregate successful throughput was **195.35 RPS** for round robin
and **197.97 RPS** for load aware, but load-aware trial 2 was slower than its paired
baseline. This is **not evidence of a consistent throughput or latency improvement**,
a guaranteed split, or exact instantaneous least-CPU scheduling.
Only two or three distinct real NodeMetrics samples per node fell in each phase.
CPU means describe sampled averaging windows, not per-request CPU. ORCA coverage
was **69.3-89.5%**, rather than continuous: backend logs showed invalid/stale interval
omissions, and the unchanged one-minute timestamp-freshness cutoff can leave gaps
with one-minute metric collection. Native retention/expiration/fallback can therefore
participate. The observed policy acceptance, fresh CPU/RPS emission and repeated
A/B share differences support this limited routing result, not a fully isolated
controller-weight calculation. The recommended Entra + Azure RBAC installer path
was not successfully validated in this environment.

### Earlier setup attempts and fixes

On November 30, 2026,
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
which stripped the ORCA header as expected. The full A/B run above started only
after both backends passed this check on the corrected image.

The public, digest-pinned image contains the real instrumented backend and was
verified through anonymous pulls and image-content inspection. This path does not
create ACR or request `AcrPull`. Earlier disposable attempts exposed Entra-policy
and ACR-assignment setup issues; neither produced live benchmark data.

Local unit/HTTP-harness tests use synthetic fixtures and are **not evidence of
Azure gateway redistribution**. GitHub CI passed Go race tests, vet, Linux
container build, released-CRD/core manifest validation and a local Gitleaks scan.
The live test-only deployment and A/B run above supplement those synthetic tests;
they do not validate every region, authentication mode or production scenario.
No account/resource identifiers or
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

## Throughput across CPU generations

For throughput-focused comparisons of CPU generations, select two available SKUs
with the **same vCPU count**, keep the workload identical and run a concurrency ramp:

```bash
# Example equal-core pool choices; verify regional availability, family quota and price first.
export SMALL_SKU=Standard_D4s_v3
export LARGE_SKU=Standard_D4s_v6
# After deploying the new disposable cluster:
CONCURRENCY_LEVELS='8 32 64' bash scripts/benchmark.sh
```

Each level runs three alternating-order pairs, about 45 minutes total. Compare
successful RPS, p50/p95/p99 and errors at each level, then the **highest observed
sustained RPS among tested levels**, not a theoretical maximum or just request
shares. Low-concurrency phases may be client/network limited; high concurrency can
hit the per-backend 32-request admission bound. Do not treat rapidly rejected
requests as throughput gains. The same-vCPU control removes core-count differences,
not every difference in CPU generation, host placement, memory or noisy neighbors.

The original v5 measurements above used a 60-second timestamp cutoff. New runs
use a bounded **90-second** cutoff to accommodate a one-minute scrape plus
10-second polling and delivery jitter. Samples still retain their original
timestamps and averaging windows; failed reads and timestamps older than this
bound omit ORCA. Measure actual emission coverage rather than assuming this
change eliminates every gap.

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
