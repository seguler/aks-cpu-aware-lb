# Benchmark results

Current three-strategy results use a controlled in-cluster HTTPS client. Older
workstation/HTTP measurements are archived separately below, not combined.

## Three-way comparison with a controlled client

The 2026-12-01 run used West US 2, AKS **1.36.5** and ALB
Controller **1.11.7**.
One D4s_v3 and one D4s_v6 backend each had four vCPUs, one instrumented pod,
the same digest-pinned backend and 200,000 dependent SHA-256 iterations per request.
The two D4s_v5 system nodes were unchanged. Native policies were round robin,
least-request and load-aware/ORCA; the same backend emitted telemetry in all modes.
This tests routing strategies, not the overhead saved by removing ORCA instrumentation.

Least-request improved aggregate RPS versus round robin at 8/32 clients; load-aware
had the highest aggregate RPS at all tested levels. This is not a universal ranking:
at 8 clients least-request had the better p99, and at 64 clients load-aware's p99
was slightly worse despite fewer errors. The 64-client least-request trials ranged
from **123.53 to 205.63 RPS**; trial 3 had **49.83% errors** and reduced its aggregate.
That trial is retained, not discarded; the cause of the drop was not isolated.

| Clients | Strategy | Successful RPS | p99 ms | Errors (503); error rate | v3 CPU | v6 CPU | Overall CPU |
|---|---|---:|---:|---:|---:|---:|---:|
| 8 | Round robin | 57.69 | 348.1 | 0 (0); 0.000% | 92.17% | 17.69% | 54.93% |
| 8 | Least-request | 99.91 | 293.3 | 0 (0); 0.000% | 86.91% | 27.41% | 57.16% |
| 8 | Load-aware | 125.88 | 304.9 | 0 (0); 0.000% | 41.96% | 74.27% | 58.11% |
| 32 | Round robin | 83.98 | 1370.7 | 65 (65); 0.286% | 76.90% | 38.72% | 57.81% |
| 32 | Least-request | 130.95 | 1265.0 | 58 (58); 0.164% | 83.82% | 45.93% | 64.87% |
| 32 | Load-aware | 170.37 | 1128.9 | 0 (0); 0.000% | 59.50% | 66.04% | 62.77% |
| 64 | Round robin | 198.58 | 1285.8 | 17748 (17748); 24.869% | 40.14% | 84.66% | 62.40% |
| 64 | Least-request | 177.92 | 1290.6 | 18471 (18471); 27.771% | 52.82% | 82.07% | 67.45% |
| 64 | Load-aware | 213.95 | 1302.0 | 3616 (3616); 5.891% | 66.90% | 83.94% | 75.42% |

Successful RPS is total successes / total actual measured seconds. Latency summaries
are medians of three per-phase percentiles over **successful responses only**.
Errors include all failed requests; the parenthesized subset is HTTP 503.
Error rates divide failures by successes + failures. Every phase's p50/p95/p99,
HTTP 503 count/rate, per-SKU shares, CPU sample counts and overall CPU are in
[sanitized JSON](strategy-benchmark-results.json).

The mean v3/v6 CPU gap was smaller under load-aware at each level. At 32 clients,
its **59.50% / 66.04%** CPU was more balanced than round robin's **76.90% / 38.72%**
or least-request's **83.82% / 45.93%**. CPU was not uniformly lower: at 64 clients
load-aware used **75.42% overall**, versus **62.40% / 67.45%** for round robin /
least-request, while completing more work. All 27 phases had complete backend CPU,
two or three distinct real samples per node, 100% observed ORCA emission and no
leaked ORCA headers.

### Method and client location

At 8, 32 and 64 closed-loop clients, each strategy had three trials, with
60 seconds discarded warmup and 90 seconds measurement per phase.
Order rotated RR/LR/ORCA, LR/ORCA/RR, ORCA/RR/LR at each client level.
Each native policy had to be Accepted/ResolvedRefs at its current generation.
Measurement ran **2026-12-01T21:53:58Z to 2026-12-01T23:08:13Z**.

The client was the same locally built static Go binary in a nonprivileged temporary
Pod pinned to a **D4s_v5 system node**, never either measured backend node. It had a
one-core/256 MiB limit, a read-only root filesystem, no Kubernetes API token, and
the existing demo-auth Secret reference. The same per-deploy CA and hostname
verification were used for all requests. The AGC subnet allowed only the cluster's
exact ARM-reported Standard Load Balancer effectiveOutboundIPs as `/32`s, plus
the AzureLoadBalancer health path; a deny rule for other sources on 80/443 remained.
The Gateway snapshot had only HTTPS/443. A separate outside-source negative probe
was not performed for this run.
Use `export BENCHMARK_ORIGIN=cluster` before deployment and benchmarking to reproduce.

**Do not compare these absolute rates like-for-like with historical workstation/HTTP
runs:** the client location, network path, TLS and client CPU bound differ.
Within this run all three strategies used the same placement, image and workload.
CPU means deduplicate NodeMetrics timestamps within each phase, average phase means
equally per SKU, then average the two node percentages equally for overall CPU.
Both backends have equal core counts; system/client CPU is excluded. Missing CPU
is `null`/n/a, not zero; observations come from successful backend responses.

### Per-phase measurements

Traffic is successful-response share. CPU columns are v3 / v6 / equal-node overall.
Error cells show total count (total rate), then HTTP 503 count (503 rate).

| # | Clients | Trial | Strategy | RPS | Errors; HTTP 503 | p50 / p99 ms | Traffic v3 / v6 | CPU v3 / v6 / all |
|---|---:|---:|---|---:|---|---:|---|---|
| 1 | 8 | 1 | Round robin | 59.52 | 0 (0.000%); 0 (0.000%) | 39.0 / 326.8 | 49.93% / 50.07% | 89.39% / 14.99% / 52.19% |
| 2 | 8 | 1 | Least-request | 100.52 | 0 (0.000%); 0 (0.000%) | 21.9 / 293.3 | 29.70% / 70.30% | 95.57% / 29.87% / 62.72% |
| 3 | 8 | 1 | Load-aware | 135.52 | 0 (0.000%); 0 (0.000%) | 38.7 / 302.8 | 12.31% / 87.69% | 40.07% / 77.63% / 58.85% |
| 4 | 8 | 2 | Least-request | 101.43 | 0 (0.000%); 0 (0.000%) | 21.9 / 289.9 | 28.88% / 71.12% | 69.74% / 24.93% / 47.34% |
| 5 | 8 | 2 | Load-aware | 130.41 | 0 (0.000%); 0 (0.000%) | 38.3 / 304.9 | 13.57% / 86.43% | 45.61% / 75.56% / 60.58% |
| 6 | 8 | 2 | Round robin | 56.68 | 0 (0.000%); 0 (0.000%) | 47.7 / 380.7 | 49.95% / 50.05% | 92.80% / 20.38% / 56.59% |
| 7 | 8 | 3 | Load-aware | 111.70 | 0 (0.000%); 0 (0.000%) | 40.7 / 320.1 | 16.18% / 83.82% | 40.19% / 69.62% / 54.91% |
| 8 | 8 | 3 | Round robin | 56.88 | 0 (0.000%); 0 (0.000%) | 40.7 / 348.1 | 49.95% / 50.05% | 94.31% / 17.70% / 56.01% |
| 9 | 8 | 3 | Least-request | 97.78 | 0 (0.000%); 0 (0.000%) | 21.9 / 296.4 | 29.40% / 70.60% | 95.43% / 27.42% / 61.43% |
| 10 | 32 | 1 | Round robin | 84.89 | 22 (0.287%); 22 (0.287%) | 161.9 / 1370.7 | 26.35% / 73.65% | 83.62% / 29.94% / 56.78% |
| 11 | 32 | 1 | Least-request | 130.82 | 18 (0.153%); 18 (0.153%) | 33.6 / 1286.0 | 16.92% / 83.08% | 88.17% / 41.30% / 64.74% |
| 12 | 32 | 1 | Load-aware | 162.83 | 0 (0.000%); 0 (0.000%) | 155.2 / 1202.4 | 8.15% / 91.85% | 57.58% / 72.57% / 65.08% |
| 13 | 32 | 2 | Least-request | 132.04 | 21 (0.176%); 21 (0.176%) | 31.5 / 1262.4 | 16.98% / 83.02% | 80.77% / 53.97% / 67.37% |
| 14 | 32 | 2 | Load-aware | 175.02 | 0 (0.000%); 0 (0.000%) | 153.5 / 1128.9 | 7.38% / 92.62% | 63.12% / 68.18% / 65.65% |
| 15 | 32 | 2 | Round robin | 82.07 | 22 (0.297%); 22 (0.297%) | 161.7 / 1383.6 | 28.08% / 71.92% | 77.15% / 40.11% / 58.63% |
| 16 | 32 | 3 | Load-aware | 173.25 | 0 (0.000%); 0 (0.000%) | 156.9 / 1116.1 | 4.28% / 95.72% | 57.81% / 57.36% / 57.59% |
| 17 | 32 | 3 | Round robin | 84.98 | 21 (0.274%); 21 (0.274%) | 160.6 / 1359.1 | 26.60% / 73.40% | 69.93% / 46.12% / 58.03% |
| 18 | 32 | 3 | Least-request | 129.99 | 19 (0.162%); 19 (0.162%) | 35.0 / 1265.0 | 17.39% / 82.61% | 82.51% / 42.50% / 62.51% |
| 19 | 64 | 1 | Round robin | 188.64 | 9816 (36.635%); 9816 (36.635%) | 247.1 / 555.8 | 0.78% / 99.22% | 12.47% / 74.73% / 43.60% |
| 20 | 64 | 1 | Least-request | 204.61 | 3951 (17.665%); 3951 (17.665%) | 230.7 / 1060.5 | 8.32% / 91.68% | 51.69% / 94.83% / 73.26% |
| 21 | 64 | 1 | Load-aware | 215.69 | 534 (2.677%); 534 (2.677%) | 180.3 / 1306.1 | 12.96% / 87.04% | 60.40% / 79.68% / 70.04% |
| 22 | 64 | 2 | Least-request | 205.63 | 3479 (15.824%); 3479 (15.824%) | 198.4 / 1290.6 | 9.28% / 90.72% | 52.09% / 85.04% / 68.56% |
| 23 | 64 | 2 | Load-aware | 210.51 | 2521 (11.744%); 2521 (11.744%) | 189.9 / 1296.8 | 10.33% / 89.67% | 81.51% / 92.78% / 87.14% |
| 24 | 64 | 2 | Round robin | 203.69 | 3865 (17.412%); 3865 (17.412%) | 199.2 / 1348.6 | 8.14% / 91.86% | 54.21% / 94.94% / 74.57% |
| 25 | 64 | 3 | Load-aware | 215.65 | 561 (2.809%); 561 (2.809%) | 180.6 / 1302.0 | 12.99% / 87.01% | 58.80% / 79.35% / 69.07% |
| 26 | 64 | 3 | Round robin | 203.43 | 4067 (18.176%); 4067 (18.176%) | 208.5 / 1285.8 | 7.94% / 92.06% | 53.74% / 84.32% / 69.03% |
| 27 | 64 | 3 | Least-request | 123.53 | 11041 (49.826%); 11041 (49.826%) | 263.5 / 1569.2 | 11.24% / 88.76% | 54.70% / 66.35% / 60.52% |

Client PodMetrics contributed **70** distinct windows across warmup and measurement:
mean **0.0557 cores**, maximum **0.1941 cores**, versus its one-core limit. One
optional client-metrics read failed; all backend phase CPU measurements were complete.
These are sampled averages, not throttle counters or proof that no client bottleneck occurred.

### Interpretation limits and cleanup

This is one node pair and one CPU-bound SHA-256 workload, not a universal SKU ratio
or an error-free maximum-capacity/SLO search. Instruction support, host placement
and noisy neighbors can matter as well as clocks. Ascending client levels and
sampled CPU averaging windows can retain cross-phase effects. Least-request sees
only each gateway proxy's own in-flight requests; it does not read node CPU.
The per-backend 32-in-flight admission bound remains active. Success-only traffic
shares can differ from dispatch shares when requests fail; the source of every
503 was not independently isolated. Compare throughput, latency, errors and CPU
together rather than equating low utilization with efficiency.

Both disposable and managed groups were independently absent at
**2026-12-01T23:24:48Z**, with native cleanup confirmed at
**2026-12-01T23:24:41Z**. Generated credentials/public CA were
removed; shared registrations were retained. No raw identifiers, endpoints or tokens
are published. Rebuild the graph with:

```bash
python3 scripts/render-benchmark-chart.py docs/strategy-benchmark-results.json docs/strategy-throughput.svg
```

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
