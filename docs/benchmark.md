# Benchmark results

The published measurements below compare round robin and load-aware. The harness
also supports native least-request, but no live least-request measurements have
been collected for this dataset; CPU additions come from preserved real samples.

## HTTPS smoke validation

The hardened sample passed a separate short live test on November 30, 2026:
verified-CA HTTPS curl and a 10-second benchmark returned **517 successful
requests, zero errors**, two backends, 100% ORCA emission and no leaked headers.
The benchmark used success-only latency output. Certificate validation failed
without the per-deploy CA as expected; the live Gateway had only HTTPS/443 and
plain HTTP returned no response. Responses used hashed node/pod IDs, and neither
auth nor TLS Secret contained a last-applied-configuration annotation.

The source-IP NSG was attached to the association subnet with operator `/32`
HTTPS allow, AzureLoadBalancer health allow, and other-source 80/443 deny rules.
A separate external-source negative probe was **not** performed.
This validates the sample's TLS termination path, not backend-hop encryption
or a new performance A/B comparison. Backend traffic remains HTTP inside the VNet.
The verified public image was built from
`929b51cefdff60cac88688cd336996ab568a6116`.
Smoke checks finished at **23:45:39 UTC November 30** and teardown started immediately.
Native cleanup verified both disposable and managed groups absent at
**00:01:56 UTC December 1**; independent ARM reads confirmed at **00:02:01 UTC**.
The generated kubeconfig/public certificate were removed and both watchdogs exited,
before the fixed 00:55:22 UTC deadline; shared registrations were retained.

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
with `python3 scripts/render-benchmark-chart.py docs/generation-benchmark-results.json docs/generation-throughput.svg`
from the repository root.

**Historical latency caveat:** the published tables/JSON were collected before
the harness was corrected to exclude errors from latency percentiles. Fast 503s
can distort their p50/p95/p99, particularly at 64 clients. Only phase percentiles,
not per-request timings/statuses, were retained, so success-only percentiles cannot
be reconstructed. Values are preserved, not fabricated or retroactively corrected.
New output marks `latencyPopulation: "successful-responses"` and measures only
successful response latency. These historical runs also predate HTTPS/IP filtering.

CPU averages derived from the preserved real per-node measurements:

| Clients | Strategy | v3 CPU | v6 CPU | Overall mean node CPU |
|---|---|---:|---:|---:|
| 8 | Round robin | 86.41% | 19.50% | 52.96% |
| 8 | Load aware | 48.57% | 48.63% | 48.60% |
| 32 | Round robin | 75.46% | 32.86% | 54.16% |
| 32 | Load aware | 52.69% | 46.23% | 49.46% |
| 64 | Round robin | 59.16% | 85.48% | 72.32% |
| 64 | Load aware | 71.65% | 88.41% | 80.03% |

These are averages of per-phase node CPU means, not request-weighted values.
At 64 clients load-aware used **more**, not less, average CPU. Better balance
or higher utilization is not automatically lower CPU cost per request; the
closed-loop strategies also completed different amounts of work.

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

Across those three trials, mean CPU was **91.82% / 45.16%** on D2s_v5 / D4s_v5
for round robin and **66.92% / 67.61%** for load aware. The equal-node overall
means were **68.49% / 67.26%** respectively; these are not capacity-weighted
totals because the two nodes had different core counts. Derived phase/summary
CPU fields are included in the original JSON without changing its measurements.

### Deployment scope

Recorded tests used explicitly authorized disposable local-admin authentication,
not the recommended Entra + Azure RBAC installer path; see
[permissions](permissions.md). The public digest-pinned image was verified through
anonymous pulls and image inspection. All sample and managed groups were deleted.
The current backend accepts metrics averaging windows up to two minutes separately
from its 90-second timestamp bound; telemetry must still be measured and fresh.

Local unit/HTTP-harness tests use synthetic fixtures and are **not evidence of
Azure gateway redistribution**. GitHub CI passed Go race tests, vet, Linux
container build, released-CRD/core manifest validation and a local Gitleaks scan.
The live test-only deployment and A/B run above supplement those synthetic tests;
they do not validate every region, authentication mode or production scenario.
No account/resource identifiers or
raw Azure diagnostic output are published.

## A/B methodology

`scripts/benchmark.sh` now applies `round-robin`, `least-request` and `load-aware`
to the **same Service**.
Do not split traffic between Services or change placement, replicas, request work,
concurrency, CPU limits or VM SKUs between phases. Verify policy acceptance at its
current generation. Keep autoscaling off.

Defaults: three trials with rotating order (RR/LR/LA, LR/LA/RR, LA/RR/LR), 60 seconds warmup then 90 seconds
measurement per mode, 32 concurrent persistent-connection clients. The backend
performs 200,000 dependent SHA-256 iterations per authorized request. Fixed work
exposes CPU throughput differences without a client-supplied CPU knob.

This is a **closed-loop saturation test**, not a fixed-arrival-rate benchmark:
offered RPS follows response times. Compare throughput/latency as well as shares;
higher load-aware throughput can increase absolute CPU even when routing improves.
CPU means deduplicate NodeMetrics by timestamp per endpoint, then average distinct
actual samples in the phase. Nodes receiving no responses cannot contribute CPU
samples; inspect `kubectl top nodes` independently. New runs measure latency only
for successful responses and exclude requests cancelled at the planned phase boundary;
successful RPS uses actual elapsed time. Client/network saturation can mask capacity
differences. Each pod rejects work with 503 once 32 requests are in flight, bounding
queueing/CPU pressure; see [tuning and credential rotation](deployment.md#telemetry-and-safety).

For CPU, first deduplicate NodeMetrics timestamps within each node/phase. Summary
CPU is the unweighted average of three phase means per SKU, then the equal-weight
mean of the two backend nodes for overall CPU; it excludes system-pool nodes.
With equal four-vCPU nodes, this also equals capacity-weighted backend utilization.
Missing node observations are unknown, not idle/zero; overall CPU is null without
both nodes. These are sparse, one-minute averaged samples observed via responses,
not synchronized per-request or continuous VM telemetry.
Compare CPU **alongside successful RPS, latency and errors**: lower utilization
while doing less work is not evidence of better CPU efficiency.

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

Each level runs three rotating-order triples, about 68 minutes total. Compare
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
