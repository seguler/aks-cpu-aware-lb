#!/usr/bin/env bash
set -Eeuo pipefail
set +x
umask 077

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# Configuration and read-only safety gates.
OUT="$ROOT/out"
KUBECONFIG="$OUT/demo.kubeconfig"
preflight_only=false
confirm_costs=false
for argument in "$@"; do
    case "$argument" in
        --preflight-only) preflight_only=true ;;
        --confirm-costs) confirm_costs=true ;;
        *) echo "Usage: deploy.sh --preflight-only | --confirm-costs" >&2; exit 2 ;;
    esac
done
if ! "$preflight_only" && ! "$confirm_costs"; then
    echo "Creates NEW billable resources. Review costs and use --confirm-costs, or --preflight-only." >&2
    exit 2
fi
: "${SUBSCRIPTION:?Set SUBSCRIPTION locally; never commit it}"
: "${RESOURCE_GROUP:?Set a NEW dedicated RESOURCE_GROUP}"
: "${KUBERNETES_VERSION:?Set an exact currently supported AKS patch >=1.32}"
LOCATION="${LOCATION:-westus2}"
SMALL_SKU="${SMALL_SKU:-Standard_D2s_v5}"
LARGE_SKU="${LARGE_SKU:-Standard_D4s_v5}"
SYSTEM_SKU="${SYSTEM_SKU:-Standard_D4s_v5}"
AUTH_MODE="${AUTH_MODE:-entra-rbac}"
BENCHMARK_ORIGIN="${BENCHMARK_ORIGIN:-local}"
[[ "$BENCHMARK_ORIGIN" == local || "$BENCHMARK_ORIGIN" == cluster ]] || {
    echo "BENCHMARK_ORIGIN must be local or cluster." >&2; exit 2;
}
BOOTSTRAP_INSTALLER="${BOOTSTRAP_INSTALLER:-true}"
INSTALLER_PRINCIPAL_TYPE="${INSTALLER_PRINCIPAL_TYPE:-User}"
BACKEND_IMAGE="${BACKEND_IMAGE:-$(< "$ROOT/scripts/backend-image.txt")}"
[[ "$BACKEND_IMAGE" =~ ^ghcr\.io/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$ ]] || {
    echo "BACKEND_IMAGE must be a verified public GHCR image pinned by SHA256 digest." >&2; exit 2;
}
[[ "$BOOTSTRAP_INSTALLER" == true || "$BOOTSTRAP_INSTALLER" == false ]] || {
    echo "BOOTSTRAP_INSTALLER must be true or false." >&2; exit 2;
}
case "$AUTH_MODE" in
    entra-rbac) auth_arguments=(--enable-aad --enable-azure-rbac --disable-local-accounts); credential_arguments=() ;;
    local-admin)
        echo "Warning: explicit test-only local-admin mode enables local credentials. Entra remains enabled; organizational policy must allow this mode." >&2
        BOOTSTRAP_INSTALLER=false
        auth_arguments=(--enable-aad)
        credential_arguments=(--admin)
        ;;
    *) echo "AUTH_MODE must be entra-rbac (recommended) or local-admin (test only)." >&2; exit 2 ;;
esac
if "$BOOTSTRAP_INSTALLER"; then
    [[ "$INSTALLER_PRINCIPAL_TYPE" == User || "$INSTALLER_PRINCIPAL_TYPE" == Group || "$INSTALLER_PRINCIPAL_TYPE" == ServicePrincipal ]] || {
        echo "INSTALLER_PRINCIPAL_TYPE must be User, Group or ServicePrincipal." >&2; exit 2;
    }
    if [[ -n "${INSTALLER_OBJECT_ID:-}" ]]; then
        [[ "$INSTALLER_OBJECT_ID" =~ ^[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}$ ]] || {
            echo "Set INSTALLER_OBJECT_ID to a valid tenant-local object ID, or omit it for automatic current-user discovery." >&2; exit 2;
        }
    elif [[ "$INSTALLER_PRINCIPAL_TYPE" != User ]]; then
        echo "Non-User installer bootstrap requires an explicit INSTALLER_OBJECT_ID." >&2; exit 2
    fi
fi
[[ "$RESOURCE_GROUP" =~ ^[a-zA-Z0-9-]+$ ]] || {
    echo "Invalid resource-group name." >&2; exit 2;
}
[[ "$SMALL_SKU" != "$LARGE_SKU" ]] || { echo "Choose different backend VM SKUs." >&2; exit 2; }
if ! [[ "$KUBERNETES_VERSION" =~ ^1\.([0-9]{1,3})\.[0-9]+$ ]]; then
    echo "Use a supported AKS patch >=1.32." >&2; exit 2
fi
if (( 10#${BASH_REMATCH[1]} < 32 )); then
    echo "Use a supported AKS patch >=1.32." >&2; exit 2
fi
tools=(az jq kubectl openssl curl python3)
if [[ "$BENCHMARK_ORIGIN" == cluster ]]; then tools+=(go); fi
if [[ "$AUTH_MODE" == entra-rbac ]]; then tools+=(kubelogin); fi
for tool in "${tools[@]}"; do
    command -v "$tool" >/dev/null || { echo "Missing required Linux tool: $tool" >&2; exit 2; }
done
set_operator_prefixes() {
    local addresses="$1" address octet
    local -a operator_addresses octets
    [[ "$addresses" != *$'\n'* && "$addresses" != *$'\r'* ]] || {
        echo "Use a space-separated OPERATOR_IPV4S list of operator IPv4 addresses." >&2; exit 2;
    }
    read -r -a operator_addresses <<<"$addresses"
    (( ${#operator_addresses[@]} > 0 )) || {
        echo "Set OPERATOR_IPV4 or OPERATOR_IPV4S to the operator's public IPv4 addresses." >&2; exit 2;
    }
    operator_prefixes=()
    for address in "${operator_addresses[@]}"; do
        [[ "$address" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] || {
            echo "Invalid operator IPv4 address; CIDR ranges and wildcards are not accepted." >&2; exit 2;
        }
        IFS=. read -r -a octets <<<"$address"
        for octet in "${octets[@]}"; do
            (( 10#$octet <= 255 )) || { echo "Invalid operator IPv4 address." >&2; exit 2; }
        done
        operator_prefixes+=("$address/32")
    done
}
operator_prefixes=()
if [[ "$BENCHMARK_ORIGIN" == local ]]; then
    set_operator_prefixes "${OPERATOR_IPV4S:-${OPERATOR_IPV4:-$(curl -4 --fail --silent --show-error --max-time 10 https://api.ipify.org)}}"
fi
azc() { az "$@" --subscription "$SUBSCRIPTION" --only-show-errors; }
kc() { kubectl --kubeconfig "$KUBECONFIG" "$@"; }
created=false
tls_directory=
phase=preflight
diagnose_gateway() {
    local managed api_version alb_ids alb_id
    kc get gateway,httproute,applicationloadbalancer,backendloadbalancingpolicy -n cpu-aware -o yaml ||
        echo "Could not read all Kubernetes routing diagnostics." >&2
    kc logs -n kube-system deployment/alb-controller --all-pods=true --all-containers=true --tail=100 ||
        echo "Could not read all managed ALB controller logs." >&2
    managed="$(azc aks show -g "$RESOURCE_GROUP" -n cpu-demo --query nodeResourceGroup -o tsv)" || return
    api_version="$(azc provider show --namespace Microsoft.ServiceNetworking \
        --query "resourceTypes[?resourceType=='trafficControllers'].apiVersions[] | [? !contains(@, 'preview')] | [0]" -o tsv)" || return
    [[ "$api_version" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || {
        echo "Could not resolve a stable AGC diagnostics API version." >&2; return 1;
    }
    alb_ids="$(azc resource list -g "$managed" --resource-type Microsoft.ServiceNetworking/trafficControllers \
        --query '[].id' -o tsv)" || return
    [[ -n "$alb_ids" ]] || { echo "No AGC resource is available for association diagnostics." >&2; return 1; }
    while IFS= read -r alb_id; do
        azc rest --method get --url "https://management.azure.com$alb_id/associations?api-version=$api_version" -o json || return
    done <<<"$alb_ids"
}
on_exit() {
    local status=$?
    unset DEMO_TOKEN
    if [[ -n "$tls_directory" ]]; then rm -rf -- "$tls_directory"; fi
    if (( status != 0 )); then
        echo "Failed during $phase; remaining deployment steps were not run." >&2
        if "$created"; then
            if [[ "$phase" == "managed controller and Kubernetes resources" ]]; then
                echo "Capturing routing/controller/association status BEFORE teardown. Keep these diagnostics private." >&2
                if ! diagnose_gateway; then echo "Some gateway diagnostics could not be collected." >&2; fi
            fi
            echo "Removing this attempt's NEW disposable resources." >&2
            if ! SUBSCRIPTION="$SUBSCRIPTION" RESOURCE_GROUP="$RESOURCE_GROUP" LOCATION="$LOCATION" \
                bash "$ROOT/scripts/cleanup.sh" --confirm-delete; then
                echo "Automatic cleanup failed; run scripts/cleanup.sh --confirm-delete with the same environment immediately." >&2
            fi
        fi
    fi
    exit "$status"
}
trap on_exit EXIT
# Validate the selected native CLI identity, registrations and installer.
context="$(azc account show -o json)"
subscription_id="$(jq -er '.id' <<<"$context")"
tenant="$(jq -er '.tenantId' <<<"$context")"
user="$(jq -er '.user.name' <<<"$context")"
# Query only tenant metadata: never capture or print the access token.
token_tenant="$(azc account get-access-token --resource https://management.azure.com/ --query tenant -o tsv)"
[[ "$token_tenant" == "$tenant" ]] || { echo "Authenticated tenant does not match the selected subscription." >&2; exit 1; }
active_context="$(az account show -o json --only-show-errors)"
jq -e --arg tenant "$tenant" --arg user "$user" \
    '.tenantId == $tenant and .user.name == $user' <<<"$active_context" >/dev/null || {
    echo "Select the chosen subscription with az account set in THIS Linux terminal before continuing." >&2; exit 1;
}
group_exists="$(azc group exists --name "$RESOURCE_GROUP" -o tsv)"
[[ "$group_exists" == false ]] || {
    echo "Refusing to reuse an existing resource group." >&2; exit 1;
}
if "$BOOTSTRAP_INSTALLER"; then
if [[ -z "${INSTALLER_OBJECT_ID:-}" ]]; then
    command -v python3 >/dev/null || { echo "Automatic installer discovery requires Python 3." >&2; exit 2; }
    INSTALLER_OBJECT_ID="$(python3 "$ROOT/scripts/installer_identity.py" "$subscription_id")"
fi
echo "Warning: read-only preflight cannot prove assignment authorization on a future cluster. Deployment will attempt the new cluster-only installer grant and report Azure's actual error if rejected." >&2
else
    echo "No caller role assignments are requested. Actual Kubernetes administrator access is still checked after fetching credentials."
fi
for provider in Microsoft.ContainerService Microsoft.Network Microsoft.NetworkFunction \
    Microsoft.ServiceNetworking Microsoft.Compute; do
    state="$(azc provider show --namespace "$provider" --query registrationState -o tsv)"
    [[ "$state" == Registered ]] || {
        echo "Required provider not Registered: $provider. Obtain scoped approval before registering it." >&2; exit 1;
    }
done
for feature in ManagedGatewayAPIPreview ApplicationLoadBalancerPreview; do
    state="$(azc feature show --namespace Microsoft.ContainerService --name "$feature" --query properties.state -o tsv)"
    [[ "$state" == Registered ]] || {
        echo "Required managed-add-on preview not Registered: $feature. Obtain scoped approval first." >&2; exit 1;
    }
done
if "$preflight_only"; then
    echo "Read-only prerequisites passed. No resources created; quota/SKU availability and Azure policy still need verification."
    echo "Installer Kubernetes access can only be checked after the NEW cluster exists; no Microsoft Graph lookup is required."
    exit 0
fi

mkdir -p "$OUT"
phase="resource group creation"
# Recheck immediately, then require ARM's new-create status, not update success.
[[ "$(azc group exists --name "$RESOURCE_GROUP" -o tsv)" == false ]] || {
    echo "Resource group appeared during preflight; refusing adoption." >&2; exit 1;
}
python3 "$ROOT/scripts/create_group.py" "$subscription_id" "$RESOURCE_GROUP" "$LOCATION"
created=true
# Create the isolated cluster, then authorize the installer and fetch credentials.
phase="AKS creation"
azc aks create --resource-group "$RESOURCE_GROUP" --name cpu-demo --location "$LOCATION" \
    --kubernetes-version "$KUBERNETES_VERSION" --tier free --nodepool-name system \
    --node-count 2 --node-vm-size "$SYSTEM_SKU" --node-osdisk-size 64 \
    --network-plugin azure --enable-oidc-issuer --enable-workload-identity \
    --outbound-type loadBalancer \
    --enable-gateway-api --enable-application-load-balancer \
    "${auth_arguments[@]}" --generate-ssh-keys -o none
if "$BOOTSTRAP_INSTALLER"; then
    cluster_id="$(azc aks show -g "$RESOURCE_GROUP" -n cpu-demo --query id -o tsv)"
    phase="new cluster administrator role assignment"
    azc role assignment create --assignee-object-id "$INSTALLER_OBJECT_ID" --assignee-principal-type "$INSTALLER_PRINCIPAL_TYPE" \
        --role "Azure Kubernetes Service RBAC Cluster Admin" --scope "$cluster_id" -o none
fi
phase="cluster credentials"
azc aks get-credentials -g "$RESOURCE_GROUP" -n cpu-demo --file "$KUBECONFIG" "${credential_arguments[@]}" -o none
if [[ "$AUTH_MODE" == entra-rbac ]]; then
    kubelogin convert-kubeconfig --login azurecli --kubeconfig "$KUBECONFIG"
fi
wait_resource() {
    local resource="$1"
    for ((i=0; i<100; i++)); do
        if kc get "$resource" -o name >/dev/null 2>&1; then return; fi
        sleep 3
    done
    echo "Managed add-on/RBAC never made $resource accessible; inspect kube-system and events." >&2
    return 1
}
phase="installer Kubernetes authorization"
installer_ready=false
for ((attempt=0; attempt<60; attempt++)); do
    if kc auth can-i '*' '*' --all-namespaces --quiet; then installer_ready=true; break; fi
    sleep 5
done
if ! "$installer_ready"; then
    echo "Installer does not have cluster-administrator access after the propagation wait. No sample Kubernetes resources installed; use an authorized installer and clean up the NEW Azure resources." >&2
    exit 1
fi
phase="heterogeneous user pools"
# One tainted user node per SKU; no sample workload on system nodes.
for pool in small large; do
    sku="$SMALL_SKU"
    [[ "$pool" == large ]] && sku="$LARGE_SKU"
    azc aks nodepool add -g "$RESOURCE_GROUP" --cluster-name cpu-demo --name "$pool" \
        --node-vm-size "$sku" --node-count 1 --node-osdisk-size 64 --mode User \
        --labels cpu-aware-demo=true --node-taints cpu-aware-demo=true:NoSchedule -o none
done
phase="managed controller and Kubernetes resources"
# Verify native load-aware support before installing application resources.
wait_resource crd/backendloadbalancingpolicy.alb.networking.azure.io
kc wait --for=condition=Established crd/backendloadbalancingpolicy.alb.networking.azure.io --timeout=180s
crd="$(kc get crd backendloadbalancingpolicy.alb.networking.azure.io -o json)"
jq -e '[.spec.versions[] | select(.name == "v1") |
        .schema.openAPIV3Schema.properties.spec.properties.loadBalancing.properties.strategy.enum[]] |
        index("load-aware") != null' <<<"$crd" >/dev/null || {
        echo "Installed ALB CRD lacks load-aware; controller >=1.10.21 required." >&2; exit 1;
    }
wait_resource gatewayclass/azure-alb-external
kc wait --for=condition=Accepted gatewayclass/azure-alb-external --timeout=180s
kc create namespace cpu-aware
DEMO_TOKEN="$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')"
export DEMO_TOKEN
jq -n '{apiVersion:"v1",kind:"Secret",metadata:{name:"demo-auth",namespace:"cpu-aware"},
    type:"Opaque",stringData:{token:env.DEMO_TOKEN}}' | kc create -f -
unset DEMO_TOKEN
# Bootstrap TLS before Gateway creation; replace with its actual hostname below.
tls_directory="$(mktemp -d)"
install_certificate() {
    local host="$1"
    [[ "$host" =~ ^[a-zA-Z0-9.-]+$ ]] || { echo "Invalid Gateway DNS hostname." >&2; return 1; }
    if ! openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 2 \
        -subj "/CN=$host" -addext "subjectAltName=DNS:$host" \
        -keyout "$tls_directory/key.pem" -out "$tls_directory/cert.pem" \
        > /dev/null 2>"$tls_directory/openssl.log"; then
        cat "$tls_directory/openssl.log" >&2; return 1
    fi
    kc create secret tls gateway-tls -n cpu-aware --cert="$tls_directory/cert.pem" \
        --key="$tls_directory/key.pem" --dry-run=client -o json |
        kc apply --server-side --field-manager=cpu-aware-tls -f -
}
install_certificate cpu-demo.invalid
backend="$(< "$ROOT/k8s/backend.yaml")"
backend="${backend/SAMPLE_IMAGE/$BACKEND_IMAGE}"
printf '%s\n' "$backend" | kc apply --dry-run=server --validate=strict -f -
printf '%s\n' "$backend" | kc apply -f -
kc rollout status daemonset/backend -n cpu-aware --timeout=300s
mc="$(azc aks show -g "$RESOURCE_GROUP" -n cpu-demo --query nodeResourceGroup -o tsv)"
if [[ "$BENCHMARK_ORIGIN" == cluster ]]; then
    # Only the new cluster's ARM-authoritative outbound addresses may reach AGC.
    network="$(azc aks show -g "$RESOURCE_GROUP" -n cpu-demo --query networkProfile -o json)"
    jq -e '.outboundType == "loadBalancer"' <<<"$network" >/dev/null || {
        echo "In-cluster benchmarking requires Standard Load Balancer egress." >&2; exit 1;
    }
    outbound_ids="$(jq -er '.loadBalancerProfile.effectiveOutboundIPs |
        if length > 0 then .[].id else error("Missing effective outbound IPs") end' <<<"$network")"
    outbound_addresses=
    while IFS= read -r outbound_id; do
        address="$(azc network public-ip show --ids "$outbound_id" --query ipAddress -o tsv)"
        outbound_addresses+="$address "
    done <<<"$outbound_ids"
    set_operator_prefixes "$outbound_addresses"
fi
subnet="$(azc network vnet list -g "$mc" -o json |
    jq -er '[.[].subnets[] | select(.name == "aks-appgateway")] |
        if length == 1 then .[0].id else error("Expected one managed aks-appgateway subnet") end')"
# New AGC associations support NSG ingress filtering; preserve health/control paths.
existing_nsg="$(azc network vnet subnet show --ids "$subnet" --query networkSecurityGroup.id -o tsv)"
[[ -z "$existing_nsg" ]] || { echo "Unexpected association subnet NSG; refusing to replace it." >&2; exit 1; }
nsg="$(azc network nsg create -g "$RESOURCE_GROUP" -n cpu-demo-ingress --location "$LOCATION" --query NewNSG.id -o tsv)"
azc network nsg rule create -g "$RESOURCE_GROUP" --nsg-name cpu-demo-ingress -n OperatorHTTPS \
    --priority 100 --access Allow --direction Inbound --protocol Tcp \
    --source-address-prefixes "${operator_prefixes[@]}" --destination-port-ranges 443 -o none
azc network nsg rule create -g "$RESOURCE_GROUP" --nsg-name cpu-demo-ingress -n AzureHealth \
    --priority 110 --access Allow --direction Inbound --protocol '*' \
    --source-address-prefixes AzureLoadBalancer --destination-port-ranges '*' -o none
azc network nsg rule create -g "$RESOURCE_GROUP" --nsg-name cpu-demo-ingress -n DenyOtherWeb \
    --priority 200 --access Deny --direction Inbound --protocol Tcp \
    --source-address-prefixes '*' --destination-port-ranges 80 443 -o none
azc network vnet subnet update --ids "$subnet" --network-security-group "$nsg" -o none
gateway="$(< "$ROOT/k8s/gateway.yaml")"
gateway="${gateway/ALB_SUBNET_ID/$subnet}"
printf '%s\n' "$gateway" | kc apply --dry-run=server --validate=strict -f -
printf '%s\n' "$gateway" | kc apply -f -
kc apply --dry-run=server --validate=strict -f "$ROOT/k8s/policy.yaml"
kc apply -f "$ROOT/k8s/policy.yaml"
kc wait --for=condition=Deployment applicationloadbalancer/demo -n cpu-aware --timeout=600s
kc wait --for=condition=Programmed gateway/demo -n cpu-aware --timeout=1200s
host="$(kc get gateway demo -n cpu-aware -o json | jq -er '.status.addresses[0].value')"
install_certificate "$host"
cp "$tls_directory/cert.pem" "$OUT/gateway-ca.crt"
# Require verified TLS with the final hostname, not merely Gateway Programmed.
tls_ready=false
if [[ "$BENCHMARK_ORIGIN" == cluster ]]; then
    # shellcheck source=scripts/cluster-client.sh
    source "$ROOT/scripts/cluster-client.sh"
    prepare_cluster_client "$OUT/gateway-ca.crt"
    for ((attempt=0; attempt<5; attempt++)); do
        if run_cluster_client -url "https://$host/work" -ca-file /work/gateway-ca.crt \
            -duration 10s -warmup 30s -concurrency 1 >"$OUT/client-probe.json" &&
            jq -e '.successfulRequests > 0 and .errors == 0 and .unexpectedOrcaHeaders == 0' "$OUT/client-probe.json" >/dev/null; then
            tls_ready=true; break
        fi
        sleep 5
    done
else
for ((attempt=0; attempt<60; attempt++)); do
    if status="$(curl --silent --show-error --max-time 10 --cacert "$OUT/gateway-ca.crt" \
        --output /dev/null --write-out '%{http_code}' "https://$host/work")" && [[ "$status" == 401 ]]; then
        tls_ready=true; break
    fi
    sleep 5
done
fi
"$tls_ready" || {
    echo "Verified Gateway TLS did not converge. Confirm the operator /32 allowlist matches AGC-bound NAT egress; Gateway Programmed alone does not establish client connectivity." >&2
    exit 1
}
kc get gateway,httproute,backendloadbalancingpolicy -n cpu-aware
echo "Deployment ready. Verify current-generation route/policy conditions before benchmarking."
