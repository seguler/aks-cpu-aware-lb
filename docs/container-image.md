# Public backend image

The manually dispatched **Publish backend image** workflow builds the actual
ORCA-instrumented backend on `main`, not a generic web server. It publishes
`ghcr.io/seguler/aks-cpu-aware-lb-backend:<full-source-commit>`.
Deployment must use the verified immutable `@sha256:...` reference, not a moving tag.

The build context contains only `Dockerfile`, `go.mod` and
`cmd/backend/main.go`. The digest-pinned Go builder compiles a static executable;
the final scratch image contains only `/backend`, runs as non-root, and has no
Azure configuration, credentials, manifests, benchmark data or runtime tokens.
Build flags omit local source paths and VCS workspace metadata. No secret build
arguments or registry credentials enter the build context.

To reproduce a build from a checked-out source commit:

```bash
docker build --platform linux/amd64 -t cpu-backend:local .
docker save cpu-backend:local -o /tmp/cpu-backend.tar
python3 scripts/check-image.py /tmp/cpu-backend.tar
rm /tmp/cpu-backend.tar
```

The workflow tests the application, scans source locally, inspects exported image
layers, and performs a bounded executable smoke test before pushing. Its
short-lived `GITHUB_TOKEN` has only repository read and package write permissions.
`GH_TOKEN` is exposed only to the publish step, and checkout/setup actions are
pinned to verified commit SHAs.
It runs only by manual dispatch on `main`, never on untrusted pull requests.

**First publication:** package visibility is independent of repository visibility.
If anonymous pulls are denied, the package owner must set this backend package to
**Public** in GitHub package settings. The workflow's final anonymous pull check
must pass before the image can be advertised as a no-credential default.
Do not supply private registry credentials to customers as a workaround.

The sample's verified public reference is in
[`scripts/backend-image.txt`](../scripts/backend-image.txt). Publication from source
`929b51cefdff60cac88688cd336996ab568a6116` passed layer inspection, executable
smoke testing and an anonymous pull in
[this workflow run](https://github.com/seguler/aks-cpu-aware-lb/actions/runs/46535829614).
Only Linux/amd64 is currently built. Set `BACKEND_IMAGE` to another verified public
GHCR digest when rebuilding this same instrumented backend; a generic image cannot
supply the node CPU/RPS ORCA telemetry.
