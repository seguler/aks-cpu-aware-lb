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
It runs only by manual dispatch on `main`, never on untrusted pull requests.

**First publication:** GitHub container packages start private, independently of
repository visibility. The package owner must set this backend package to
**Public** in GitHub package settings. The workflow's final anonymous pull check
must pass before the image can be advertised as a no-credential default.
Do not supply private registry credentials to customers as a workaround.
