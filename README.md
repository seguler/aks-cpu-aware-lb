# CPU-aware L7 routing in AKS

**Route to pods on different VM SKUs using actual host-node CPU**, rather than
round robin or static SKU weights. This runnable sample uses the **AKS managed
Application Gateway for Containers add-on**, Gateway API, and native **ORCA
load-aware routing**. No custom weight controller or monitoring stack.

**How it works:** AKS metrics-server measures node CPU -> each backend reports
`node CPU / node capacity` and its measured completed requests/second in an ORCA
response header -> the native gateway derives endpoint weights -> traffic can
redistribute across VM SKUs. [Architecture](docs/architecture.md).

One DaemonSet pod per demo node, two differently sized user pools, **one Service**.
L7 routing targets **pod IPs on those VMs**, not VMSS instances. CPU utilization
alone does not encode clock speed: request rate relative to utilization provides
an effective capacity signal. This is adaptive weighted routing, **not an exact
instantaneous least-CPU scheduler**, and no particular traffic split is guaranteed.

**Measured live:** with one D2s_v5 and one D4s_v5 backend, native load-aware routing
sent **76.92%** of requests to the D4s_v5 versus **50.07%** with round robin across
three trials. No request errors; throughput improvement was not consistent.
[Full measurements, CPU samples and limitations](docs/benchmark.md).
The live run used the explicitly authorized test-only local-admin access mode,
not the recommended Entra + Azure RBAC installer path.

## Before you start

- A disposable Azure environment and permission to create AKS and networking.
  The default uses a **public, digest-pinned image of this sample's backend**:
  no ACR, image credentials, image build or caller-created image-pull grants.
  The script creates the cluster, grants your current user **Azure Kubernetes Service
  RBAC Cluster Admin** on that cluster, fetches credentials, then deploys.
  Azure must authorize that specific role assignment; Contributor alone does not
  include role-assignment writes. Provider/preview registration needs subscription
  permissions. Actual Azure/Kubernetes failures are reported, followed by scoped cleanup.
- **Linux + Bash 4+**, current Azure CLI with `aks-preview` and `alb` extensions,
  `jq`, `kubectl` and `kubelogin`; **Go 1.26+** for the benchmark. Docker is
  unnecessary: the verified backend image is prebuilt. Azure Cloud Shell Bash or an authenticated
  Linux/WSL terminal works. Sign in with `az login`; never commit credentials.
  Automatic installer discovery uses **Python 3** (standard library).
- Supported region, available non-burstable Linux VM SKUs, quota for 14 vCPUs
  (allow upgrade headroom). Defaults: **West US 2**, two D4s_v5 system nodes,
  D2s_v5 + D4s_v5 user nodes. Change SKUs to examine the customer's hardware.
- A **currently supported stable AKS version >=1.32** in that region.
  Run `az aks get-versions --location westus2 -o table` and choose the exact patch.
  Do not choose an unsupported version merely because it meets the minimum.
- Managed ALB/Gateway API add-ons are **preview**. Requires **ALB Controller
  >=1.10.21**, the release introducing load-aware routing. Managed versions are
  pinned by AKS version: published mapping is AKS <=1.35 -> 1.10.x;
  >=1.36 -> 1.11.x. Deployment checks the installed CRD for `load-aware` and
  performs strict server-side dry runs.

**Costs:** four VMs + disks, AKS outbound networking and Application
Gateway for Containers (resource, association, frontend and capacity).
No existing clusters are changed. A small two-hour West US demo is estimated at
**$4–6** with build/network allowance, not a guaranteed cap; check current
[pricing](https://learn.microsoft.com/azure/application-gateway/for-containers/understanding-pricing).
Resources bill until deleted. Use a dedicated group, set a timer, and clean up
even when deployment or benchmarking fails.

## Deploy (Bash + Azure CLI)

Clone this repository and enter it. Choose your subscription locally; never commit
its ID/name, generated manifests, tokens or kubeconfig.

```bash
export SUBSCRIPTION='<your authorized subscription>'
export RESOURCE_GROUP="cpu-lb-demo-$(date +%Y%m%d%H%M%S)"
export LOCATION=westus2
export KUBERNETES_VERSION='<exact supported AKS patch from get-versions>'
# Default: automatically grant the current user access on the NEW cluster.
# No object ID or Microsoft Graph lookup is needed.
# Only if already authorized: export BOOTSTRAP_INSTALLER=false
az account set --subscription "$SUBSCRIPTION"
az extension add --name aks-preview --upgrade
az extension add --name alb --upgrade
# Install kubectl/kubelogin if missing; put their install directory on PATH.
# az aks install-cli

# FIRST inspect provider/preview states. Only register after approval for THIS
# subscription: these are shared subscription settings, not disposable resources.
for provider in Microsoft.ContainerService Microsoft.Network Microsoft.NetworkFunction \
  Microsoft.ServiceNetworking Microsoft.Compute; do
  az provider show --subscription "$SUBSCRIPTION" --namespace "$provider" \
    --query registrationState -o tsv
done
for feature in ManagedGatewayAPIPreview ApplicationLoadBalancerPreview; do
  az feature show --subscription "$SUBSCRIPTION" --namespace Microsoft.ContainerService \
    --name "$feature" --query properties.state -o tsv
done
# If approved and missing: az provider register --subscription "$SUBSCRIPTION" --namespace <provider> --wait
# If approved and missing: az feature register --subscription "$SUBSCRIPTION" --namespace Microsoft.ContainerService --name <feature>
# Wait for both previews to be Registered, then re-register ContainerService:
# az provider register --subscription "$SUBSCRIPTION" --namespace Microsoft.ContainerService --wait

bash scripts/deploy.sh --preflight-only
bash scripts/deploy.sh --confirm-costs
```

Allow 20–45 minutes, including initial gateway association provisioning. The
Gateway `Programmed` wait is bounded at 20 minutes; an ALB `Deployment` condition
alone does not mean its association or frontend is ready. The script uses the verified
[digest-pinned public backend](scripts/backend-image.txt), creates a new cluster
with **Azure CNI and AKS-managed VNet**, enables OIDC/workload identity and managed
Gateway API/ALB add-ons, grants your user cluster-admin at the new cluster scope,
runs `az aks get-credentials` and `kubelogin`, waits boundedly for RBAC propagation,
adds two labeled/tainted user pools, and installs the backend + gateway + policy.
It refuses to reuse an existing group.
`--preflight-only` is read-only and checks tools, registered providers/features,
valid Linux authentication and tenant/user context.
It does not call Microsoft Graph or require directory-read access.
When bootstrap is enabled, the script obtains the native CLI ARM token for the selected
subscription, requires ARM to accept that **exact token** in a read-only request,
and verifies the returned subscription/tenant, token validity, delegated User context
and GUID-shaped `oid`. It uses that tenant-local object ID automatically; decoding
unvalidated claims alone is not authentication. Tokens stay in memory, never logs,
environment variables, command arguments or files.
It does **not** prove quota,
SKU availability or policy compliance. Deployment never registers shared settings
automatically. ARM operations explicitly target `SUBSCRIPTION`.
Networking is deliberately simple: no BYO VNet, peering, firewall or overlay.
The add-on creates a delegated `aks-appgateway` subnet and its managed
identity/role assignments in the node resource group. Do not customize that
identity or its `kube-system` namespace.
Override `LOCATION`, `SYSTEM_SKU`, `SMALL_SKU` and `LARGE_SKU` for your regional
availability/quota; use non-burstable SKUs and keep the two backend SKUs different.
The system pool uses two nodes with at least four vCPUs each, per
[AKS system-pool requirements](https://learn.microsoft.com/azure/aks/use-system-pools).
Deployment enables Microsoft Entra authentication/Azure RBAC and disables local
accounts. By default (`BOOTSTRAP_INSTALLER=true`), the script automatically grants
the discovered current user cluster-admin on **only the new cluster**, provided Azure
authorizes the operation. Creating AKS does not itself authorize this separate grant.
For an already authorized installer, `BOOTSTRAP_INSTALLER=false` skips the grant.
Both modes check actual Kubernetes administrator authorization after cluster creation,
before installing sample resources; a preflight cannot prove access to a future cluster.
RBAC propagation can take several minutes. Some subscriptions require Entra by
policy; never bypass policy with exemption tags.

There is **no `--attach-acr`** and no `AcrPull` assignment in this path.
Default bootstrap creates **Azure Kubernetes Service RBAC Cluster Admin** for the
current installing user on the new AKS cluster. AKS itself manages
**Network Contributor**, **AppGw for Containers Configuration Manager**, and
**Reader** for its managed identity in the node resource group. The latter are
created by AKS for the managed add-on, **not by the calling user**. Microsoft's
managed-add-on quickstart does not state that its caller must personally create
these three assignments. The user cluster-admin assignment is this sample's setup
choice to install cluster-scoped Kubernetes RBAC, not an AGC add-on requirement.
An existing appropriately authorized installer would not need that extra grant.
Preflight warns that it cannot prove assignment authorization on a future cluster;
it does not reject deployment based on inferred subscription-parent permissions.
If the actual grant or Kubernetes access fails, the original error is reported
and the script immediately invokes scoped cleanup of this new disposable group.
Keep an independent cleanup timer too, in case the terminal or machine stops.
Gateway-stage failures first print Gateway/HTTPRoute/ALB/policy status, managed
controller logs and Azure AGC association status **before** cleanup. These diagnostics
can contain resource identifiers: keep them private rather than committing raw logs.
For an explicitly chosen different installer, set `INSTALLER_OBJECT_ID` locally and
optionally `INSTALLER_PRINCIPAL_TYPE=User|Group|ServicePrincipal` (default `User`).
Automatic discovery accepts only a delegated User login; a service-principal login
must use the explicit correctly typed override, never a fabricated User identity.
An override is configuration, not proof of identity/access; the actual current
installer must still pass Kubernetes authorization. Supplying an object ID uses the supported
[`--assignee-object-id`/`--assignee-principal-type` arguments](https://learn.microsoft.com/cli/azure/role/assignment#az-role-assignment-create);
it avoids an unnecessary directory lookup, not Azure authorization or Conditional Access.

### Explicit test-only local administrator mode

The recommended customer path above retains Entra + Azure RBAC with local accounts
disabled. For a **new disposable test cluster only**, an operator may explicitly select:

```bash
export AUTH_MODE=local-admin
bash scripts/deploy.sh --preflight-only
bash scripts/deploy.sh --confirm-costs
```

This keeps Entra integration enabled, but enables local accounts, omits Azure RBAC
and its user assignment, and uses `az aks get-credentials --admin`. Azure must
authorize listing cluster administrator credentials and organizational policy must
permit local accounts. The kubeconfig contains an administrative client credential:
protect it and delete it during cleanup. This is **not** an automatic fallback,
not the normal user `get-credentials` flow, and not a way to bypass required policy.
Actual policy/credential failures trigger scoped cleanup. Unset `AUTH_MODE` to return
to the recommended path.

**If adapting this sample to a private registry:** AKS also supports a
[pre-created kubelet identity](https://learn.microsoft.com/azure/aks/pre-created-kubelet-managed-identity).
An administrator can preauthorize it to pull from an existing registry and grant the
control-plane identity Managed Identity Operator on it; the deploying caller needs
permission to assign/use those identities. This can avoid new caller-created grants
only when **all** necessary permissions already exist. Merely omitting `--attach-acr`
does not authorize **private** image pulls. This new-resource quickstart uses an
intentionally public application image, not anonymously enabled ACR. It does not
select or modify existing identities/registries or substitute registry passwords.
Use that documented administrator-prepared private-registry path separately
if required by your environment; it is not an implemented switch in this script.

Prefer no AKS add-on previews? Microsoft's
[Helm-installed ALB Controller](https://learn.microsoft.com/azure/application-gateway/for-containers/quickstart-deploy-application-gateway-for-containers-alb-controller-helm)
supports the same native load-aware ORCA feature without the two preview opt-ins.
It requires manually installing the controller and configuring its identity,
roles and delegated subnet; the Azure resource providers are still required.
This repo's deployment script intentionally uses the simpler managed-add-on path.

Configuration is three small files: [backend](k8s/backend.yaml),
[gateway and route](k8s/gateway.yaml), [native policy](k8s/policy.yaml).
The script substitutes placeholders **in memory**. The actual released CRD requires
`apiVersion` and nested `targetRefs[].targetRef` (some Learn examples incorrectly
show `version` and flattened target references).

## Verify, then benchmark

```bash
export KUBECONFIG="$PWD/out/demo.kubeconfig"
kubectl get nodes -L node.kubernetes.io/instance-type,cpu-aware-demo
kubectl top nodes
kubectl get pods -n cpu-aware -o wide
kubectl get endpointslices -n cpu-aware -l kubernetes.io/service-name=backend
kubectl get gateway,httproute,backendloadbalancingpolicy -n cpu-aware -o yaml
bash scripts/benchmark.sh
```

Require Gateway `Programmed=True`, HTTPRoute `Accepted=True`/`ResolvedRefs=True`,
and policy target `Accepted=True`/`ResolvedRefs=True` at the current generation.
Expect two ready backend endpoints, one per user node. `kubectl top nodes` is a
diagnostic; the backend reads NodeMetrics directly.

Benchmarking switches the **same native policy** between round robin and load-aware,
alternates order across three repetitions, discards 60 seconds warmup per phase,
and measures 90 seconds at 32 concurrent closed-loop clients. It restores
load-aware with an exit trap. JSON reports per-node/SKU shares, distinct **real** node
CPU samples, throughput, p50/p95 latency, errors and ORCA emission. Anonymous
summaries go under ignored `results/`; no gateway addresses, tokens, resource IDs
or raw node names. Defaults run about 15 minutes.
Override `REPETITIONS=3`, `SECONDS_PER_PHASE=90` and `CONCURRENCY=32` as environment
variables; use identical settings for both modes.
For a bounded saturation ramp, use `CONCURRENCY_LEVELS='8 32 64'` (45 minutes at
the other defaults). Each level runs the same alternating trials; files include
the client count so phases do not overwrite each other. Compare successful RPS,
p50/p95/p99 and errors, not traffic share alone. At high concurrency the fixed
32-request per-backend limit can reject excess work; report those errors.

[Benchmark interpretation, controlled CPU perturbation, and validation status](docs/benchmark.md).
Without sustained traffic or a capacity/load difference, near-equal shares are
valid. Claim redistribution only if measurements actually show it.

## Telemetry and safety

GET-only Kubernetes RBAC reads **nodes and NodeMetrics**. No privileged pod, host
mount or container-local `/proc/stat`. Whole-node usage (cores averaged over the
metrics-server interval) is divided by **node CPU capacity**, not allocatable
or pod requests. SKU comes from `node.kubernetes.io/instance-type`.
CPU includes unrelated workloads and system daemons; it is a sampled kubelet/node
signal, not Azure Monitor's VM metric.

Metrics poll every 10 seconds. Completed request/error rates use an actual elapsed
rolling 30-second interval, excluding probes/unauthorized traffic. During warmup,
with zero/out-of-range/missing CPU, failed API reads, or metrics over 90 seconds
old, the backend **omits ORCA** and exposes the reason in JSON/logs.
Timestamp freshness is separate from the CPU averaging window: windows up to two
minutes accommodate normal jitter around AKS's one-minute scrape interval
(live samples included `1m0.084s`). The 90-second timestamp bound leaves 30 seconds
for scrape/polling/delivery jitter beyond a one-minute collection interval; it does
not make samples instantaneous. Older timestamps still fail closed.
The gateway may retain last valid weights until the configured **30-second
expiration**, then uses native equal-weight fallback; recovered metrics need a
**10-second blackout** before reuse. CPU and request-rate windows differ; this
sample does not claim perfect synchronization. The gateway **strips ORCA** from
client responses, so JSON includes timestamp, CPU, rates and `orcaEmitted`.

Only fixed-cost `/work` is routed publicly. It requires a random bearer token
created in a Kubernetes Secret, never printed or passed on the command line.
Concurrency is bounded at 32 per backend; overload returns 503. No public CPU-load
control. **HTTP is demo-only**: bearer authentication is not confidential over
cleartext. Use short disposable tests from a trusted network; add HTTPS, network
restrictions/WAF and proper identity before exposing real workloads.
No backend CPU limit is set to reveal VM capacity; don't copy that setting blindly
into a shared production cluster.

## Troubleshooting and cleanup

`kubectl logs -n cpu-aware -l app=cpu-backend` exposes telemetry failures.
Check ALB controller and metrics-server with `kubectl get pods -n kube-system`.
403 means missing RBAC; stale metrics mean unhealthy metrics-server/node sampling.
Rejected policy/version means use a supported managed add-on, **not** least-request
or static weights. For an unprogrammed gateway inspect conditions, events, subnet
delegation and identity roles. Health probes inherit `/healthz` from pod readiness.

Delete **only your newly created group**; AKS deletes its managed node group too.
Wait and verify both groups are gone. Do not target shared groups.

```bash
# Keep SUBSCRIPTION, RESOURCE_GROUP and LOCATION from deployment; never use shared groups.
bash scripts/cleanup.sh --confirm-delete
unset KUBECONFIG
```

Cleanup checks the sample safety tag, verifies group/managed-group deletion and
removes only the generated kubeconfig. It does **not** unregister providers or
preview features. Set a deployment/benchmark time limit and run cleanup on failure
as well as success; stopping a client process alone does not stop Azure billing.

## Local checks and sources

`go test ./...` and `go vet ./...` cover CPU units/denominator, invalid/stale
telemetry, elapsed rolling rates, errors, auth, token rotation and benchmark
aggregation/anonymization. CI builds the Linux container and runs Gitleaks.
No Azure credentials are needed. [Schema validator](scripts/validate-manifests.cjs)
checks Microsoft released CRDs; cluster dry-run/status checks remain mandatory.
Run `bash scripts/check-manifests.sh` with Node.js/npm and Go installed for the
repeatable local schema check (downloads a digest-verified CRD layer from the
1.10.40 Microsoft installer image and local validators). It checks field names,
required fields and types, but does not evaluate Kubernetes CEL/controller rules.
`shellcheck scripts/*.sh` and `bash scripts/test-shell.sh` cover real Bash
quoting/syntax and non-mutating permission/preview/cost/cleanup failure fixtures.

- [Native load-aware / ORCA](https://learn.microsoft.com/azure/application-gateway/for-containers/load-balancing-strategies)
- [Add-on prerequisites, identity and subnet](https://learn.microsoft.com/azure/application-gateway/for-containers/quickstart-deploy-application-gateway-for-containers-alb-controller-addon)
- [Release support/version mapping](https://learn.microsoft.com/azure/application-gateway/for-containers/alb-controller-release-notes)
- [Supported regions](https://learn.microsoft.com/azure/application-gateway/for-containers/overview#supported-regions)
- [Kubernetes API specification](https://learn.microsoft.com/azure/application-gateway/for-containers/api-specification-kubernetes)
