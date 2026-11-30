#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
temporary="$(mktemp -d)"
trap 'rm -rf -- "$temporary"' EXIT
mkdir "$temporary/bin"
cat >"$temporary/bin/az" <<'MOCK'
#!/usr/bin/env bash
set -Eeuo pipefail
printf '%s\n' "$*" >>"$MOCK_CALLS"
case "$1 $2" in
    "group exists")
        if [[ "${MOCK_MODE:-}" == expired-login ]]; then echo "fixture-auth-expired" >&2; exit 1; fi
        if [[ "${MOCK_MODE:-}" == orphan && "$*" == *MC_fixture-demo_cpu-demo* ]]; then echo true; exit; fi
        [[ "${MOCK_MODE:-}" == unsafe-tag ]] && echo true || echo false ;;
    "group show")
        if [[ "${MOCK_PROVISION:-}" == true ]]; then
            echo '{"tags":{"sample":"aks-cpu-aware-lb"}}'
        else echo '{"tags":{"sample":"not-this-sample"}}'; fi ;;
    "account show")
        if [[ "${MOCK_MODE:-}" == wrong-context && "$*" != *"--subscription"* ]]; then
            echo '{"id":"other-subscription","tenantId":"other-tenant","user":{"name":"other-user"}}'
        else
            echo '{"id":"fixture-subscription","tenantId":"fixture-tenant","user":{"name":"fixture-user"}}'
        fi ;;
    "account get-access-token")
        if [[ "${MOCK_MODE:-}" == expired-login ]]; then echo "fixture-auth-expired" >&2; exit 1; fi
        echo fixture-tenant ;;
    "provider show")
        if [[ "$*" == *"resourceTypes"* ]]; then echo 2025-03-01; else echo Registered; fi ;;
    "network vnet")
        [[ "${MOCK_MODE:-}" == gateway-timeout ]] || exit 99
        echo '[{"subnets":[{"name":"aks-appgateway","id":"fixture-subnet"}]}]' ;;
    "resource list")
        [[ "${MOCK_MODE:-}" == gateway-timeout ]] || exit 99
        echo /subscriptions/fixture-subscription/resourceGroups/fixture-cluster/providers/Microsoft.ServiceNetworking/trafficControllers/fixture ;;
    "rest --method")
        [[ "${MOCK_MODE:-}" == gateway-timeout ]] || exit 99
        echo fixture-association-status ;;
    "feature show")
        if [[ "${MOCK_MODE:-}" == missing-preview && "$*" == *ApplicationLoadBalancerPreview* ]]; then
            echo NotRegistered
        else echo Registered; fi ;;
    "group create"|"aks create"|"aks nodepool"|"aks get-credentials"|"role assignment"|"group delete")
        if [[ "${MOCK_MODE:-}" == rejected-grant && "$1 $2" == "role assignment" ]]; then
            echo "fixture-AuthorizationFailed: actual role assignment rejected" >&2; exit 1
        fi
        [[ "${MOCK_PROVISION:-}" == true ]] || exit 99 ;;
    "aks list") echo '[]' ;;
    "aks show")
        [[ "${MOCK_PROVISION:-}" == true ]] || exit 99
        echo fixture-cluster ;;
    *) echo "Unexpected Azure operation in read-only test" >&2; exit 99 ;;
esac
MOCK
chmod +x "$temporary/bin/az"
cat >"$temporary/bin/python3" <<'MOCK'
#!/usr/bin/env bash
set -Eeuo pipefail
[[ "$1" == */installer_identity.py && "$2" == fixture-subscription ]] || exit 99
echo identity-discovery >>"$MOCK_CALLS"
if [[ "${MOCK_MODE:-}" == rejected-identity ]]; then
    echo "fixture-ARM-rejected-identity" >&2; exit 1
fi
printf '%s\n' "$FIXTURE_INSTALLER_ID"
MOCK
chmod +x "$temporary/bin/python3"
for tool in kubectl kubelogin; do
    cat >"$temporary/bin/$tool" <<'MOCK'
#!/usr/bin/env bash
printf '%s %s\n' "${0##*/}" "$*" >>"$MOCK_CALLS"
if [[ "${MOCK_MODE:-}" == benchmark && "${0##*/}" == kubectl ]]; then
    case "$*" in
        *"get gateway "*) echo '{"status":{"addresses":[{"value":"fixture.invalid"}]}}' ;;
        *"get secret "*) printf '{"data":{"token":"%s"}}\n' "$(printf %s fixture-test-token | base64)" ;;
        *"get backendloadbalancingpolicy "*)
            echo '{"metadata":{"generation":1},"status":{"targets":[{"conditions":[{"type":"Accepted","status":"True","observedGeneration":1},{"type":"ResolvedRefs","status":"True","observedGeneration":1}]}]}}' ;;
        *"-f -") cat >/dev/null ;;
    esac
    exit 0
fi
if [[ "${MOCK_MODE:-}" == gateway-timeout && "${0##*/}" == kubectl ]]; then
    case "$*" in
        *"get crd backendloadbalancingpolicy.alb.networking.azure.io -o json")
            echo '{"spec":{"versions":[{"name":"v1","schema":{"openAPIV3Schema":{"properties":{"spec":{"properties":{"loadBalancing":{"properties":{"strategy":{"enum":["load-aware"]}}}}}}}}}]}}' ;;
        *"wait --for=condition=Programmed"*)
            echo fixture-gateway-timeout >&2; exit 1 ;;
        *"-f -") cat >/dev/null ;;
    esac
    exit 0
fi
[[ "${MOCK_PROVISION:-}" == true && "${0##*/}" == kubelogin ]] && exit 0
exit 99
MOCK
    chmod +x "$temporary/bin/$tool"
done
export PATH="$temporary/bin:$PATH" MOCK_CALLS="$temporary/calls"
export SUBSCRIPTION=fixture-subscription RESOURCE_GROUP=fixture-demo REGISTRY=fixtureregistry KUBERNETES_VERSION=1.36.5
export BOOTSTRAP_INSTALLER=true
fixture_object_id="$(printf '%08d-%04d-%04d-%04d-%012d' 0 0 0 0 0)"
export INSTALLER_OBJECT_ID="$fixture_object_id"
export FIXTURE_INSTALLER_ID="$fixture_object_id"
expect_failure() {
    if "$@" >"$temporary/stdout" 2>"$temporary/stderr"; then
        echo "Expected failure did not occur." >&2; exit 1
    fi
}
export MOCK_MODE=deny
bash "$ROOT/scripts/deploy.sh" --preflight-only >"$temporary/stdout" 2>"$temporary/stderr"
grep -q 'Warning: read-only preflight cannot prove assignment authorization' "$temporary/stderr"
: >"$MOCK_CALLS"
BOOTSTRAP_INSTALLER=false bash "$ROOT/scripts/deploy.sh" --preflight-only >"$temporary/stdout"
grep -q 'No caller role assignments are requested' "$temporary/stdout"
if grep -q '/permissions?' "$MOCK_CALLS"; then
    echo "Public image / preauthorized installer unexpectedly required assignment-write evidence." >&2; exit 1
fi
BACKEND_IMAGE=ghcr.io/fixture/backend:latest expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'pinned by SHA256 digest' "$temporary/stderr"
export MOCK_MODE=allow
bash "$ROOT/scripts/deploy.sh" --preflight-only >"$temporary/stdout"
grep -q 'No resources created' "$temporary/stdout"
INSTALLER_OBJECT_ID='' bash "$ROOT/scripts/deploy.sh" --preflight-only >"$temporary/stdout"
grep -q 'identity-discovery' "$MOCK_CALLS"
INSTALLER_OBJECT_ID='' INSTALLER_PRINCIPAL_TYPE=ServicePrincipal \
    expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'Non-User installer bootstrap requires an explicit' "$temporary/stderr"
export MOCK_MODE=rejected-identity
INSTALLER_OBJECT_ID='' expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'fixture-ARM-rejected-identity' "$temporary/stderr"
export MOCK_MODE=allow
BOOTSTRAP_INSTALLER=true INSTALLER_OBJECT_ID=invalid \
    expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'Set INSTALLER_OBJECT_ID' "$temporary/stderr"
BOOTSTRAP_INSTALLER=true INSTALLER_OBJECT_ID="$fixture_object_id" \
    bash "$ROOT/scripts/deploy.sh" --preflight-only >"$temporary/stdout"
grep -q 'no Microsoft Graph lookup is required' "$temporary/stdout"
if grep -q '/permissions?' "$MOCK_CALLS"; then
    echo "Read-only preflight unexpectedly tried to infer a future cluster's assignment permissions." >&2; exit 1
fi
export MOCK_MODE=wrong-context
expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'THIS Linux terminal' "$temporary/stderr"
expect_failure bash "$ROOT/scripts/deploy.sh"
export MOCK_MODE=missing-preview
expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'ApplicationLoadBalancerPreview' "$temporary/stderr"
export MOCK_MODE=unsafe-tag
expect_failure bash "$ROOT/scripts/cleanup.sh" --confirm-delete
grep -q 'Safety tag mismatch' "$temporary/stderr"
export MOCK_MODE=expired-login
expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'fixture-auth-expired' "$temporary/stderr"
if grep -q 'Refusing to reuse' "$temporary/stderr"; then
    echo "Azure authentication failure was incorrectly treated as group existence." >&2; exit 1
fi
expect_failure bash "$ROOT/scripts/cleanup.sh" --confirm-delete
grep -q 'fixture-auth-expired' "$temporary/stderr"
export MOCK_MODE=orphan
expect_failure bash "$ROOT/scripts/cleanup.sh" --confirm-delete
grep -q 'managed group remains' "$temporary/stderr"
if grep -Eq '(^| )(create|delete|register)( |$)' "$MOCK_CALLS"; then
    echo "A mutating Azure operation was attempted in a read-only/safety fixture." >&2; exit 1
fi
if grep -q 'ad signed-in-user' "$MOCK_CALLS"; then
    echo "Installer setup unexpectedly queried Microsoft Graph." >&2; exit 1
fi
printf '#!/usr/bin/env bash\nexit 0\n' >"$temporary/bin/sleep"
chmod +x "$temporary/bin/sleep"
cat >"$temporary/bin/bash" <<'MOCK'
#!/bin/bash
if [[ "$1" == */cleanup.sh ]]; then
    echo scoped-cleanup >>"$MOCK_CALLS"
    [[ "${MOCK_MODE:-}" != cleanup-failure ]]
else exec /bin/bash "$@"; fi
MOCK
chmod +x "$temporary/bin/bash"
export MOCK_MODE=allow MOCK_PROVISION=true
: >"$MOCK_CALLS"
BOOTSTRAP_INSTALLER=false expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q 'Installer does not have cluster-administrator access' "$temporary/stderr"
if grep -Eq '(^acr |--attach-acr)' "$MOCK_CALLS"; then
    echo "Public image deployment unexpectedly requested ACR setup." >&2; exit 1
fi
if grep -q 'role assignment create' "$MOCK_CALLS"; then
    echo "Preauthorized installer mode unexpectedly created an installer role assignment." >&2; exit 1
fi
: >"$MOCK_CALLS"
BOOTSTRAP_INSTALLER=true INSTALLER_OBJECT_ID="$fixture_object_id" \
    expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q -- "role assignment create --assignee-object-id $fixture_object_id --assignee-principal-type User" "$MOCK_CALLS"
grep -q 'Installer does not have cluster-administrator access' "$temporary/stderr"
grep -q -- 'aks create .*--enable-aad --enable-azure-rbac --disable-local-accounts' "$MOCK_CALLS"
if grep -q -- 'aks get-credentials .*--admin' "$MOCK_CALLS"; then
    echo "Recommended Entra-RBAC mode unexpectedly requested local-admin credentials." >&2; exit 1
fi
: >"$MOCK_CALLS"
BOOTSTRAP_INSTALLER=true INSTALLER_OBJECT_ID='' \
    expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q -- "role assignment create --assignee-object-id $fixture_object_id --assignee-principal-type User" "$MOCK_CALLS"
: >"$MOCK_CALLS"
INSTALLER_PRINCIPAL_TYPE=ServicePrincipal \
    expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q -- "role assignment create --assignee-object-id $fixture_object_id --assignee-principal-type ServicePrincipal" "$MOCK_CALLS"
: >"$MOCK_CALLS"
export MOCK_MODE=rejected-grant
unset BOOTSTRAP_INSTALLER
expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q 'fixture-AuthorizationFailed: actual role assignment rejected' "$temporary/stderr"
grep -q scoped-cleanup "$MOCK_CALLS"
if grep -Eq 'aks get-credentials|aks nodepool' "$MOCK_CALLS"; then
    echo "Deployment continued after the actual role assignment failed." >&2; exit 1
fi
export MOCK_MODE=cleanup-failure
expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q 'Automatic cleanup failed' "$temporary/stderr"
: >"$MOCK_CALLS"
export MOCK_MODE=allow
AUTH_MODE=local-admin INSTALLER_OBJECT_ID='' expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q -- 'aks get-credentials .*--admin' "$MOCK_CALLS"
grep -q -- 'aks create .*--enable-aad' "$MOCK_CALLS"
grep -q 'Installer does not have cluster-administrator access' "$temporary/stderr"
if grep -Eq 'role assignment create|identity-discovery|--enable-azure-rbac|--disable-local-accounts|kubelogin convert' "$MOCK_CALLS"; then
    echo "Explicit local-admin fixture used the Entra-RBAC bootstrap path." >&2; exit 1
fi
AUTH_MODE=invalid expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'AUTH_MODE must be' "$temporary/stderr"
: >"$MOCK_CALLS"
export MOCK_MODE=gateway-timeout
AUTH_MODE=local-admin expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q fixture-gateway-timeout "$temporary/stderr"
grep -q fixture-association-status "$temporary/stdout"
grep -q 'get gateway,httproute,applicationloadbalancer,backendloadbalancingpolicy' "$MOCK_CALLS"
grep -q 'logs -n kube-system deployment/alb-controller --all-pods=true' "$MOCK_CALLS"
diagnostic_line="$(grep -n '/associations?' "$MOCK_CALLS" | cut -d: -f1)"
cleanup_line="$(grep -n scoped-cleanup "$MOCK_CALLS" | cut -d: -f1)"
(( diagnostic_line < cleanup_line ))
mkdir -p "$temporary/sample/scripts" "$temporary/sample/k8s"
cp "$ROOT/scripts/benchmark.sh" "$temporary/sample/scripts/"
cp "$ROOT/k8s/policy.yaml" "$temporary/sample/k8s/"
cat >"$temporary/bin/go" <<'MOCK'
#!/bin/bash
[[ "$1 $2" == "build -o" ]] || exit 99
cat >"$3" <<'BENCH'
#!/bin/bash
mode= concurrency=
while (( $# )); do
    case "$1" in
        -mode) mode="$2" ;;
        -concurrency) concurrency="$2" ;;
    esac
    shift 2
done
echo "phase $mode $concurrency" >>"$MOCK_CALLS"
printf '{"errors":0,"mode":"%s","concurrency":%s}\n' "$mode" "$concurrency"
BENCH
chmod +x "$3"
MOCK
chmod +x "$temporary/bin/go"
export MOCK_MODE=benchmark
for levels in '32 8' '0' '129' '1 2 3 4 5'; do
    CONCURRENCY_LEVELS="$levels" expect_failure bash "$temporary/sample/scripts/benchmark.sh"
    grep -q 'increasing CONCURRENCY_LEVELS' "$temporary/stderr"
done
: >"$MOCK_CALLS"
CONCURRENCY_LEVELS='8 32' REPETITIONS=2 SECONDS_PER_PHASE=10 \
    bash "$temporary/sample/scripts/benchmark.sh" >"$temporary/stdout"
[[ "$(find "$temporary/sample/results" -name '*.json' | wc -l)" == 8 ]]
printf 'phase round-robin 8\nphase load-aware 8\nphase load-aware 8\nphase round-robin 8\nphase round-robin 32\nphase load-aware 32\nphase load-aware 32\nphase round-robin 32\n' >"$temporary/expected-phases"
grep '^phase ' "$MOCK_CALLS" >"$temporary/actual-phases"
diff "$temporary/expected-phases" "$temporary/actual-phases"
echo "Bash safety fixtures passed: advisory preflight, automatic grant, actual rejection cleanup, cost/preview guards and authentication failures."
