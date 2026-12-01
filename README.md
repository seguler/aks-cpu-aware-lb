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

## Measured: D4s_v3 vs D4s_v6

**Same four vCPUs per backend, same CPU-bound work, three alternating trials per
client level.** At 8 clients, load-aware delivered **150.33 vs 55.63 successful
RPS (2.70x)** with no errors in either mode. This historical dataset does not
include least-request.

![Successful requests per second by client concurrency, round robin versus load-aware](docs/generation-throughput.svg)

| Clients | p99 ms, RR / load-aware | HTTP 503 errors, RR / load-aware |
|---|---:|---:|
| 8 | 351.9 / 266.1 | 0 / 0 |
| 32 | 1426.7 / 1259.6 | 43 (0.21%) / 4 (0.009%) |
| 64 | 1357.3 / 1371.4 | 6925 (10.64%) / 1971 (3.12%) |

| Clients | Strategy | Average v3 CPU | Average v6 CPU | Overall mean node CPU |
|---|---|---:|---:|---:|
| 8 | Round robin | 86.41% | 19.50% | 52.96% |
| 8 | Load-aware | 48.57% | 48.63% | 48.60% |
| 32 | Round robin | 75.46% | 32.86% | 54.16% |
| 32 | Load-aware | 52.69% | 46.23% | 49.46% |
| 64 | Round robin | 59.16% | 85.48% | 72.32% |
| 64 | Load-aware | 71.65% | 88.41% | 80.03% |

CPU averages use each node's per-phase mean equally, not request counts.
Load-aware balanced CPU at low load but used **more overall CPU at 64 clients**;
lower CPU alone is not efficiency when completed throughput differs.

RPS aggregates three phases; historical p99 includes failed requests and is the
median of per-phase percentiles (new runs measure success latency only). At the highest
tested load the gain was **5.2%**, both modes had errors, and p99 did not improve:
this is not an error-free maximum-capacity claim. [All 18 phases and caveats](docs/benchmark.md).
An earlier D2s_v5/D4s_v5 test shifted the larger node's share from **50.07% to
76.92%**, without consistent throughput improvement. Both test clusters were deleted.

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
