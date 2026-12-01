# CPU-aware L7 routing in AKS

Send traffic to pods on different VM SKUs according to **actual host-node CPU and
measured request rate**, not static SKU weights. This runnable sample uses the
**AKS managed Application Gateway for Containers (AGC) add-on**, Gateway API and
native ORCA load-aware routing: no custom weight controller or monitoring stack.
One Service selects one backend pod per demo node; L7 routes to **pod endpoints
on the VMs**, not directly to VMSS instances.

**Prerequisites:** Linux/Bash, `az`, `kubectl`/`kubelogin`, `openssl`, `curl`, `jq`,
Python 3, and Go 1.26+ for benchmarking. Check the
[preview registration checklist](docs/deployment.md#preview-registration-checklist).

```mermaid
flowchart LR
    C[Client] -->|HTTPS| G[Application Gateway for Containers]
    G --> A[Backend pod on SKU A]
    G --> B[Backend pod on SKU B]
    A -. read node CPU .-> M[AKS NodeMetrics]
    B -. read node CPU .-> M
    A -. ORCA response header .-> G
    B -. ORCA response header .-> G
```

## How load-aware routing works

Each backend reads whole-node CPU usage / CPU capacity from NodeMetrics and
measures its completed RPS, then emits:

```http
endpoint-load-metrics: JSON {"cpuUtilization":0.3,"rpsFractional":10.0,"eps":1}
```

**AGC computes endpoint weights from this header** and strips it before returning
the response. Your application must emit valid telemetry through middleware or a
sidecar; enabling the policy alone does not make an arbitrary app CPU-aware.
Without usable headers, cached weights expire and AGC falls back to equal-weight
round robin. CPU alone does not encode clock speed; rate relative to utilization
provides a capacity signal, not instantaneous least-CPU scheduling.
[Telemetry, timing and safety details](docs/deployment.md#telemetry-and-safety).

**Simpler alternative: native `least-request` requires no backend ORCA headers.**
It selects the less-busy of two candidate endpoints using each gateway proxy's
own in-flight requests, not global request counts or node CPU. It can adapt to
different response times without instrumenting your app, but still needs backend
admission limits (this sample rejects work above 32 in flight per pod).
To select it on a deployed sample:

```bash
kubectl patch backendloadbalancingpolicy demo -n cpu-aware --type=merge \
  -p '{"spec":{"loadBalancing":{"strategy":"least-request","loadAware":null}}}'
```

## Measured: three strategies on D4s_v3 / D4s_v6

**Same four vCPUs per backend, same CPU-bound work, three rotating trials per
client level.** Least-request beat round robin at 8/32 clients; load-aware had
the highest aggregate RPS at all three levels. At 64 clients every strategy had
errors, one least-request trial slowed sharply, and load-aware did not improve p99.
The client ran in a nonprivileged Pod on an existing **system node**, over verified
HTTPS. These are within-run comparisons, not like-for-like with older workstation runs.

![Successful RPS for round robin, least-request and load-aware](docs/strategy-throughput.svg)

| Clients | Strategy | Successful RPS | p99 ms | HTTP 503s (error rate) | v3 CPU | v6 CPU | Overall CPU |
|---|---|---:|---:|---:|---:|---:|---:|
| 8 | Round robin | 57.69 | 348.1 | 0 (0.000%) | 92.17% | 17.69% | 54.93% |
| 8 | Least-request | 99.91 | 293.3 | 0 (0.000%) | 86.91% | 27.41% | 57.16% |
| 8 | Load-aware | 125.88 | 304.9 | 0 (0.000%) | 41.96% | 74.27% | 58.11% |
| 32 | Round robin | 83.98 | 1370.7 | 65 (0.286%) | 76.90% | 38.72% | 57.81% |
| 32 | Least-request | 130.95 | 1265.0 | 58 (0.164%) | 83.82% | 45.93% | 64.87% |
| 32 | Load-aware | 170.37 | 1128.9 | 0 (0.000%) | 59.50% | 66.04% | 62.77% |
| 64 | Round robin | 198.58 | 1285.8 | 17748 (24.869%) | 40.14% | 84.66% | 62.40% |
| 64 | Least-request | 177.92 | 1290.6 | 18471 (27.771%) | 52.82% | 82.07% | 67.45% |
| 64 | Load-aware | 213.95 | 1302.0 | 3616 (5.891%) | 66.90% | 83.94% | 75.42% |

RPS aggregates three phases; p99 is the median of three **success-only** phase
percentiles, not a pooled percentile. All request errors were HTTP 503s.
CPU averages give each node/phase equal weight, not each request. Load-aware reduced
the mean v3/v6 CPU gap at each level, but used **more overall CPU at 64 clients**:
better balance/utilization does not mean uniformly lower CPU or guaranteed efficiency.
[All 27 phases, traffic shares, CPU samples and caveats](docs/benchmark.md#three-way-comparison-with-a-controlled-client).
Both disposable and managed resource groups were verified deleted.

Earlier workstation/HTTP results are archived separately in the detailed results.
The D2s_v5/D4s_v5 test shifted the larger node's successful share from **50.07% to
76.92%**, without consistent throughput improvement.

## Quickstart (Linux / Bash)

**Billable disposable resources; managed add-ons are preview.** First check
[tools, supported AKS versions, region/quota and registrations](docs/deployment.md#before-you-start)
and [permissions](docs/permissions.md). The default public backend image is
digest-pinned; no ACR, image credentials or local container build is required.

```bash
export SUBSCRIPTION='<your authorized subscription>'
export RESOURCE_GROUP="cpu-lb-demo-$(date +%Y%m%d%H%M%S)"
export LOCATION=westus2
export KUBERNETES_VERSION='<exact supported stable AKS patch>'
az account set --subscription "$SUBSCRIPTION"
export SMALL_SKU=Standard_D2s_v5 LARGE_SKU=Standard_D4s_v5  # defaults
# Optional equal-core override:
# export SMALL_SKU=Standard_D4s_v3 LARGE_SKU=Standard_D4s_v6
bash scripts/deploy.sh --preflight-only
# Creates cluster -> grants current user -> gets credentials -> deploys.
# Explicit disposable-test alternative only: export AUTH_MODE=local-admin
bash scripts/deploy.sh --confirm-costs
export KUBECONFIG="$PWD/out/demo.kubeconfig"
CONCURRENCY_LEVELS='8 32 64' bash scripts/benchmark.sh  # three strategies, about 68 minutes
bash scripts/cleanup.sh --confirm-delete
unset KUBECONFIG
```

Default authentication is **Entra + Azure RBAC, local accounts disabled**; Azure
must authorize the cluster-scoped user grant. The optional local-admin mode is
test-only and must be permitted by policy. Allow 20-45 minutes for deployment.
Set an independent cleanup timer; resources bill until deleted, including on failure.
The frontend is **HTTPS-only**, restricted by NSG to your public IPv4 address
(`OPERATOR_IPV4`, otherwise discovered at deploy time; explicit `OPERATOR_IPV4S`
supports a known multi-address operator NAT). The benchmark trusts the
per-deploy certificate in `out/gateway-ca.crt`; never use `curl -k`.
Production needs managed certificates and proper identity.

## Repository map

| Path | Purpose |
|---|---|
| [cmd/backend](cmd/backend), [cmd/bench](cmd/bench) | Instrumented CPU-work server and measured load generator |
| [k8s](k8s) | Backend, Gateway/HTTPRoute and native load-balancing policy |
| [scripts](scripts) | Bash deployment, benchmark, scoped cleanup and checks |
| [docs](docs) | [Deployment](docs/deployment.md), [permissions](docs/permissions.md), [results](docs/benchmark.md), [image build](docs/container-image.md) |
