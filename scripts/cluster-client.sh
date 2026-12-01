#!/usr/bin/env bash
# Sourced by deploy/benchmark; uses their ROOT and kc helper.
prepare_cluster_client() {
    local certificate="$1" node
    (cd "$ROOT" && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
        go build -buildvcs=false -trimpath -o out/bench ./cmd/bench) || return
    kc apply -f "$ROOT/k8s/benchmark-client.yaml" || return
    kc wait --for=condition=Ready pod/benchmark-client -n cpu-aware --timeout=240s || return
    node="$(kc get pod benchmark-client -n cpu-aware -o json | jq -er '.spec.nodeName')" || return
    kc get node "$node" -o json | jq -e '
        .metadata.labels["kubernetes.azure.com/mode"] == "system" and
        .metadata.labels["cpu-aware-demo"] != "true"' >/dev/null || {
        echo "Benchmark client must run on a system node, never a backend node." >&2; return 1;
    }
    kc exec -i -n cpu-aware benchmark-client -- /bin/sh -c \
        'rm -f /work/bench && cat > /work/bench && chmod 500 /work/bench' <"$ROOT/out/bench" || return
    kc exec -i -n cpu-aware benchmark-client -- /bin/sh -c \
        'cat > /work/gateway-ca.crt' <"$certificate"
}

run_cluster_client() {
    kc exec -n cpu-aware benchmark-client -- /work/bench "$@"
}
