#!/usr/bin/env bash
set -Eeuo pipefail
set +x
umask 077

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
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
BOOTSTRAP_INSTALLER="${BOOTSTRAP_INSTALLER:-false}"
INSTALLER_PRINCIPAL_TYPE="${INSTALLER_PRINCIPAL_TYPE:-User}"
BACKEND_IMAGE="${BACKEND_IMAGE:-$(< "$ROOT/scripts/backend-image.txt")}"
[[ "$BACKEND_IMAGE" =~ ^ghcr\.io/[a-z0-9._/-]+@sha256:[a-f0-9]{64}$ ]] || {
    echo "BACKEND_IMAGE must be a verified public GHCR image pinned by SHA256 digest." >&2; exit 2;
}
[[ "$BOOTSTRAP_INSTALLER" == true || "$BOOTSTRAP_INSTALLER" == false ]] || {
    echo "BOOTSTRAP_INSTALLER must be true or false." >&2; exit 2;
}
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
for tool in az jq kubectl kubelogin; do
    command -v "$tool" >/dev/null || { echo "Missing required Linux tool: $tool" >&2; exit 2; }
done
azc() { az "$@" --subscription "$SUBSCRIPTION" --only-show-errors; }
kc() { kubectl --kubeconfig "$KUBECONFIG" "$@"; }
created=false
phase=preflight
on_exit() {
    local status=$?
    unset DEMO_TOKEN
    if (( status != 0 )); then
        echo "Failed during $phase; remaining deployment steps were not run." >&2
        if "$created"; then
            echo "Inspect the NEW demo, then run scripts/cleanup.sh --confirm-delete with the same environment." >&2
        fi
    fi
    exit "$status"
}
trap on_exit EXIT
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
permission_endpoint="https://management.azure.com/subscriptions/$subscription_id/providers/Microsoft.Authorization/permissions"
permission_url="$permission_endpoint?api-version=2022-04-01"
permissions='[]'
seen_urls=()
while [[ -n "$permission_url" ]]; do
    [[ "$permission_url" == "$permission_endpoint?"* ]] || {
        echo "Permission pagination returned an unexpected scope/host; evidence is incomplete." >&2; exit 1;
    }
    for seen in "${seen_urls[@]}"; do
        [[ "$seen" != "$permission_url" ]] || {
            echo "Permission pagination repeated a page; evidence is incomplete." >&2; exit 1;
        }
    done
    seen_urls+=("$permission_url")
    page="$(azc rest --method get --url "$permission_url" -o json)"
    jq -e '(.value | type == "array") and
        all(.value[]; (.actions | type == "array") and (.notActions | type == "array") and
            all(.actions[], .notActions[]; type == "string")) and
        (.nextLink == null or (.nextLink | type == "string"))' <<<"$page" >/dev/null || {
        echo "Unexpected permission response; evidence is incomplete." >&2; exit 1;
    }
    permissions="$(jq -c --argjson previous "$permissions" '$previous + .value' <<<"$page")"
    permission_url="$(jq -r '.nextLink // empty' <<<"$page")"
done
action=microsoft.authorization/roleassignments/write
can_assign=false
while IFS= read -r entry; do
    allowed=false
    excluded=false
    while IFS= read -r pattern; do
        # Unquoted RHS intentionally matches Azure action wildcards.
        # shellcheck disable=SC2053
        if [[ "$action" == ${pattern,,} ]]; then allowed=true; fi
    done < <(jq -r '.actions[]?' <<<"$entry")
    while IFS= read -r pattern; do
        # shellcheck disable=SC2053
        if [[ "$action" == ${pattern,,} ]]; then excluded=true; fi
    done < <(jq -r '.notActions[]?' <<<"$entry")
    if "$allowed" && ! "$excluded"; then can_assign=true; fi
done < <(jq -c '.[]' <<<"$permissions")
if ! "$can_assign"; then
    echo "Preflight did not establish roleAssignments/write for optional installer bootstrap. This subscription-parent read is NOT a demonstrated Azure authorization denial or proof of permissions at every child scope. Verify the active identity, applicable scope/PIM and conditions before retrying. No resources created." >&2
    exit 1
fi
echo "Role-assignment permission is advertised; this does NOT prove conditional/deny/policy or future assignment success."
else
    echo "Public image / preauthorized installer: no caller role assignments are requested. Existing Kubernetes administrator access is still required."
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
azc group create --name "$RESOURCE_GROUP" --location "$LOCATION" --tags sample=aks-cpu-aware-lb -o none
created=true
phase="AKS creation"
azc aks create --resource-group "$RESOURCE_GROUP" --name cpu-demo --location "$LOCATION" \
    --kubernetes-version "$KUBERNETES_VERSION" --tier free --nodepool-name system \
    --node-count 2 --node-vm-size "$SYSTEM_SKU" --node-osdisk-size 64 \
    --network-plugin azure --enable-oidc-issuer --enable-workload-identity \
    --enable-gateway-api --enable-application-load-balancer \
    --enable-aad --enable-azure-rbac --disable-local-accounts --generate-ssh-keys -o none
if "$BOOTSTRAP_INSTALLER"; then
    cluster_id="$(azc aks show -g "$RESOURCE_GROUP" -n cpu-demo --query id -o tsv)"
    phase="new cluster administrator role assignment"
    azc role assignment create --assignee-object-id "$INSTALLER_OBJECT_ID" --assignee-principal-type "$INSTALLER_PRINCIPAL_TYPE" \
        --role "Azure Kubernetes Service RBAC Cluster Admin" --scope "$cluster_id" -o none
fi
azc aks get-credentials -g "$RESOURCE_GROUP" -n cpu-demo --file "$KUBECONFIG" -o none
kubelogin convert-kubeconfig --login azurecli --kubeconfig "$KUBECONFIG"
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
for pool in small large; do
    sku="$SMALL_SKU"
    [[ "$pool" == large ]] && sku="$LARGE_SKU"
    azc aks nodepool add -g "$RESOURCE_GROUP" --cluster-name cpu-demo --name "$pool" \
        --node-vm-size "$sku" --node-count 1 --node-osdisk-size 64 --mode User \
        --labels cpu-aware-demo=true --node-taints cpu-aware-demo=true:NoSchedule -o none
done
phase="managed controller and Kubernetes resources"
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
    type:"Opaque",stringData:{token:env.DEMO_TOKEN}}' | kc apply -f -
unset DEMO_TOKEN
backend="$(< "$ROOT/k8s/backend.yaml")"
backend="${backend/SAMPLE_IMAGE/$BACKEND_IMAGE}"
printf '%s\n' "$backend" | kc apply --dry-run=server --validate=strict -f -
printf '%s\n' "$backend" | kc apply -f -
kc rollout status daemonset/backend -n cpu-aware --timeout=300s
mc="$(azc aks show -g "$RESOURCE_GROUP" -n cpu-demo --query nodeResourceGroup -o tsv)"
subnet="$(azc network vnet list -g "$mc" -o json |
    jq -er '[.[].subnets[] | select(.name == "aks-appgateway")] |
        if length == 1 then .[0].id else error("Expected one managed aks-appgateway subnet") end')"
gateway="$(< "$ROOT/k8s/gateway.yaml")"
gateway="${gateway/ALB_SUBNET_ID/$subnet}"
printf '%s\n' "$gateway" | kc apply --dry-run=server --validate=strict -f -
printf '%s\n' "$gateway" | kc apply -f -
kc apply --dry-run=server --validate=strict -f "$ROOT/k8s/policy.yaml"
kc apply -f "$ROOT/k8s/policy.yaml"
kc wait --for=condition=Deployment applicationloadbalancer/demo -n cpu-aware --timeout=600s
kc wait --for=condition=Programmed gateway/demo -n cpu-aware --timeout=300s
kc get gateway,httproute,backendloadbalancingpolicy -n cpu-aware
echo "Deployment ready. Verify current-generation route/policy conditions before benchmarking."
