# Permissions and authentication

The recommended flow is **create cluster -> grant current user -> get credentials
-> deploy**. Creating AKS and downloading a kubeconfig are not equivalent to
Kubernetes authorization when Azure RBAC is enabled.

## Recommended: Entra + Azure RBAC

`AUTH_MODE=entra-rbac` is the default. It enables managed Entra authentication
and Azure RBAC and disables local accounts. With `BOOTSTRAP_INSTALLER=true`
(default), the script automatically creates **Azure Kubernetes Service RBAC
Cluster Admin** for the current user at **only the new cluster's scope**.
It then runs `az aks get-credentials`, converts authentication with kubelogin's
Azure CLI mode, and waits up to five minutes for actual Kubernetes administrator
authorization before creating the backend pools and installing resources.

The caller needs permission to create AKS/networking and to make that role
assignment. **Contributor alone does not include
`Microsoft.Authorization/roleAssignments/write`.** An appropriately scoped
Owner or Role Based Access Control Administrator assignment is one possible
administrator-approved path, subject to conditions and organizational policy.
The script does not grant Azure permissions to its caller.

Automatic identity discovery requires no Microsoft Graph lookup or manual object
ID: the exact native Linux CLI ARM token must be accepted by ARM for the selected
subscription; tenant/subscription, validity, delegated User context and GUID-shaped
`oid` are checked before using the tenant-local user ID. Decoding unvalidated claims
is not authentication. Tokens remain in memory, never logs, files, environment
variables or command arguments.

For an already authorized installer, set `BOOTSTRAP_INSTALLER=false` to omit the
convenience grant, not the Kubernetes access check. For an explicitly chosen
principal, use `INSTALLER_OBJECT_ID` and
`INSTALLER_PRINCIPAL_TYPE=User|Group|ServicePrincipal` locally. Automatic discovery
accepts only delegated Users; service-principal logins need a correctly typed
explicit override. An override is configuration, not proof the current installer
can access Kubernetes.

Preflight is read-only. It warns that it cannot prove assignment authorization on
a future cluster; it does not infer a denial from subscription-parent permission
listings. Real Azure/Kubernetes failures retain the original error and trigger
scoped deletion. In the recorded environment the real user grant returned
`AuthorizationFailed` for `Microsoft.Authorization/roleAssignments/write`;
the recommended installer path was therefore **not** validated by the live benchmarks.

## Explicit disposable-test alternative

Only when deliberately selected and allowed by organizational policy:

```bash
export AUTH_MODE=local-admin
bash scripts/deploy.sh --preflight-only
bash scripts/deploy.sh --confirm-costs
```

This retains managed Entra integration but enables local accounts, omits Azure
RBAC and the user role assignment, and uses `az aks get-credentials --admin`.
Azure must authorize `Microsoft.ContainerService/managedClusters/listClusterAdminCredential/action`.
The generated kubeconfig contains an administrative client credential: protect it;
scoped cleanup removes it. This is **not an automatic fallback**, ordinary user
credentials, or permission to bypass policy. Unset `AUTH_MODE` to restore defaults.

## Add-on, image and workload permissions

AKS manages its add-on identity and its Network Contributor, AppGw for Containers
Configuration Manager and Reader assignments in the node resource group.
Do not confuse those AKS-managed assignments with this sample's caller-created
user grant. Shared provider/preview registrations require separate subscription
authorization and are never changed automatically or unregistered during cleanup.

The default public digest-pinned backend needs no ACR, `--attach-acr` or `AcrPull`
grant. A private registry requires an explicitly administrator-prepared identity
and pull authorization; merely removing `--attach-acr` cannot authorize a pull.
The [deployment guide](deployment.md) covers that separate supported option.
Backend Kubernetes RBAC is GET-only on nodes and NodeMetrics; deployment needs
administrator access to install that cluster-scoped RBAC.

[Azure role assignment arguments](https://learn.microsoft.com/cli/azure/role/assignment#az-role-assignment-create)
avoid unnecessary directory lookups, not Azure authorization or Conditional Access.
