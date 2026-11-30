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
    "group show") echo '{"tags":{"sample":"not-this-sample"}}' ;;
    "account show")
        if [[ "${MOCK_MODE:-}" == wrong-context && "$*" != *"--subscription"* ]]; then
            echo '{"id":"other-subscription","tenantId":"other-tenant","user":{"name":"other-user"}}'
        else
            echo '{"id":"fixture-subscription","tenantId":"fixture-tenant","user":{"name":"fixture-user"}}'
        fi ;;
    "account get-access-token")
        if [[ "${MOCK_MODE:-}" == expired-login ]]; then echo "fixture-auth-expired" >&2; exit 1; fi
        echo fixture-tenant ;;
    "rest --method")
        if [[ "${MOCK_MODE:-}" == deny ]]; then
            echo '{"value":[{"actions":["*"],"notActions":["Microsoft.Authorization/*/Write"]}]}'
        elif [[ "${MOCK_MODE:-}" == paginated || "${MOCK_MODE:-}" == page-failure ]]; then
            if [[ "$*" == *"skiptoken=second"* ]]; then
                if [[ "$MOCK_MODE" == page-failure ]]; then echo "fixture-page-read-failed" >&2; exit 1; fi
                echo '{"value":[{"actions":["MICROSOFT.AUTHORIZATION/*"],"notActions":[]}]}'
            else
                echo '{"value":[{"actions":["*"],"notActions":["Microsoft.Authorization/*/Write"]}],"nextLink":"https://management.azure.com/subscriptions/fixture-subscription/providers/Microsoft.Authorization/permissions?api-version=2022-04-01&skiptoken=second"}'
            fi
        elif [[ "${MOCK_MODE:-}" == malformed-permissions ]]; then
            echo '{"value":[{"actions":"*","notActions":[]}]}'
        else
            echo '{"value":[{"actions":["Microsoft.Authorization/roleAssignments/*"],"notActions":["Microsoft.Authorization/roleDefinitions/write"]}]}'
        fi ;;
    "provider show") echo Registered ;;
    "feature show")
        if [[ "${MOCK_MODE:-}" == missing-preview && "$*" == *ApplicationLoadBalancerPreview* ]]; then
            echo NotRegistered
        else echo Registered; fi ;;
    "group create"|"aks create"|"aks nodepool"|"aks get-credentials"|"role assignment")
        [[ "${MOCK_PROVISION:-}" == true ]] || exit 99 ;;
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
expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'NOT a demonstrated Azure authorization denial' "$temporary/stderr"
: >"$MOCK_CALLS"
BOOTSTRAP_INSTALLER=false bash "$ROOT/scripts/deploy.sh" --preflight-only >"$temporary/stdout"
grep -q 'no caller role assignments are requested' "$temporary/stdout"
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
export MOCK_MODE=paginated
bash "$ROOT/scripts/deploy.sh" --preflight-only >"$temporary/stdout"
grep -q 'No resources created' "$temporary/stdout"
grep -q 'skiptoken=second' "$MOCK_CALLS"
export MOCK_MODE=page-failure
expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'fixture-page-read-failed' "$temporary/stderr"
if grep -q 'Preflight did not establish roleAssignments/write' "$temporary/stderr"; then
    echo "An incomplete permission read was incorrectly treated as negative permission evidence." >&2; exit 1
fi
export MOCK_MODE=malformed-permissions
expect_failure bash "$ROOT/scripts/deploy.sh" --preflight-only
grep -q 'evidence is incomplete' "$temporary/stderr"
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
: >"$MOCK_CALLS"
BOOTSTRAP_INSTALLER=true INSTALLER_OBJECT_ID='' \
    expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q -- "role assignment create --assignee-object-id $fixture_object_id --assignee-principal-type User" "$MOCK_CALLS"
: >"$MOCK_CALLS"
INSTALLER_PRINCIPAL_TYPE=ServicePrincipal \
    expect_failure bash "$ROOT/scripts/deploy.sh" --confirm-costs
grep -q -- "role assignment create --assignee-object-id $fixture_object_id --assignee-principal-type ServicePrincipal" "$MOCK_CALLS"
echo "Bash safety fixtures passed: permission exclusions, read-only preflight, cost/preview guards, authentication failures and scoped cleanup."
