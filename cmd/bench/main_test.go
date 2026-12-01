package main

import (
	"crypto/ed25519"
	"crypto/rand"
	"crypto/x509"
	"encoding/pem"
	"math/big"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func TestOverallCPUIsNodeWeightedAndRequiresBothBackends(t *testing.T) {
	nodes := map[string]*aggregate{
		"node-1": {CPU: 90, CPUSamples: 2, Requests: 1},
		"node-2": {CPU: 10, CPUSamples: 3, Requests: 999},
	}
	if mean := completeMeanCPU(nodes); mean == nil || *mean != 50 {
		t.Fatal("overall CPU must average nodes, not requests or sample counts")
	}
	nodes["node-1"].CPUSamples = 0
	if completeMeanCPU(nodes) != nil {
		t.Fatal("missing telemetry must not be reported as zero CPU")
	}
	delete(nodes, "node-1")
	if completeMeanCPU(nodes) != nil {
		t.Fatal("an unobserved backend must not disappear from the overall CPU denominator")
	}
}

func TestHarnessAggregationAndSanitization(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer test-only" {
			t.Error("missing auth")
		}
		w.Write([]byte(`{"node":"private-node-name","sku":"test-sku","nodeCpuUtilization":0.25,"metricTimestamp":"2026-01-01T00:00:00Z","orcaEmitted":true}`))
	}))
	defer server.Close()
	output := run(server.URL, "test-only", "synthetic-test", 100*time.Millisecond, 2, server.Client())
	if output.Success == 0 || output.Errors != 0 || len(output.Nodes) != 1 {
		t.Fatal("benchmark did not collect responses")
	}
	if output.P99 < output.P95 || output.P95 < output.P50 || output.P99 <= 0 {
		t.Fatal("successful response latency percentiles must be ordered and populated")
	}
	a := output.Nodes["node-1"]
	if a == nil || a.Share != 100 || a.CPU != 25 || a.CPUSamples != 1 {
		t.Fatal("CPU samples must be deduplicated by timestamp, names anonymized")
	}
	for name := range output.Nodes {
		if strings.Contains(name, "private") {
			t.Fatal("raw node name escaped")
		}
	}
}

func TestHarnessCountsHTTPFailures(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(503) }))
	defer server.Close()
	output := run(server.URL, "test-only", "synthetic-test", 50*time.Millisecond, 1, server.Client())
	if output.Errors == 0 || output.Success != 0 || output.ErrorKinds["http-503"] != output.Errors {
		t.Fatal("HTTP errors must not become successes")
	}
	if output.P50 != 0 || output.P95 != 0 || output.P99 != 0 {
		t.Fatal("failed requests must not populate success latency percentiles")
	}
}

func TestPhaseBoundaryBodyCancellationIsExcluded(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"node":`))
		w.(http.Flusher).Flush()
		<-r.Context().Done()
	}))
	defer server.Close()
	output := run(server.URL, "test-only", "synthetic-test", 50*time.Millisecond, 1, server.Client())
	if output.Errors != 0 || output.Success != 0 {
		t.Fatal("planned deadline cancellation must not become a benchmark error")
	}
}

func TestVerifiedTLSAndRedirectRefusal(t *testing.T) {
	server := httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/redirect" {
			http.Redirect(w, r, "http://example.invalid/work", http.StatusFound)
			return
		}
		w.Write([]byte(`{"node":"hashed-node","sku":"test-sku"}`))
	}))
	defer server.Close()
	cert := pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: server.Certificate().Raw})
	path := filepath.Join(t.TempDir(), "ca.pem")
	if err := os.WriteFile(path, cert, 0600); err != nil {
		t.Fatal(err)
	}
	client, err := benchmarkClient(path, 1)
	if err != nil {
		t.Fatal(err)
	}
	defer client.CloseIdleConnections()
	output := run(server.URL, "test-only", "synthetic-test", 50*time.Millisecond, 1, client)
	if output.Success == 0 || output.Errors != 0 {
		t.Fatal("trusted self-signed HTTPS must work")
	}
	if _, err := client.Get(server.URL + "/redirect"); err == nil {
		t.Fatal("redirects, including HTTPS to HTTP, must fail before forwarding credentials")
	}
	untrusted, err := benchmarkClient("", 1)
	if err != nil {
		t.Fatal(err)
	}
	defer untrusted.CloseIdleConnections()
	if _, err := untrusted.Get(server.URL); err == nil {
		t.Fatal("self-signed certificate must fail without explicit trust")
	}
	public, private, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	template := *server.Certificate()
	template.SerialNumber = big.NewInt(2)
	template.SignatureAlgorithm = x509.PureEd25519
	template.PublicKey = public
	template.PublicKeyAlgorithm = x509.Ed25519
	raw, err := x509.CreateCertificate(rand.Reader, &template, &template, public, private)
	if err != nil {
		t.Fatal(err)
	}
	wrongPath := filepath.Join(t.TempDir(), "wrong.pem")
	if err := os.WriteFile(wrongPath, pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: raw}), 0600); err != nil {
		t.Fatal(err)
	}
	wrong, err := benchmarkClient(wrongPath, 1)
	if err != nil {
		t.Fatal(err)
	}
	defer wrong.CloseIdleConnections()
	if _, err := wrong.Get(server.URL); err == nil {
		t.Fatal("a different certificate must not be trusted")
	}
	if _, err := client.Get(strings.Replace(server.URL, "127.0.0.1", "localhost", 1)); err == nil {
		t.Fatal("trusted certificate must still match hostname")
	}
	if err := validateEndpoint("http://example.invalid/work", false); err == nil {
		t.Fatal("HTTP must require explicit opt-in")
	}
	if err := validateEndpoint("http://example.invalid/work", true); err != nil {
		t.Fatal(err)
	}
	if err := validateEndpoint("https://example.invalid/work", false); err != nil {
		t.Fatal(err)
	}
}

func TestFastErrorsDoNotDistortSuccessfulLatency(t *testing.T) {
	var count atomic.Int64
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if count.Add(1)%10 != 0 {
			w.WriteHeader(503)
			return
		}
		time.Sleep(10 * time.Millisecond)
		w.Write([]byte(`{"node":"hashed-node","sku":"test-sku"}`))
	}))
	defer server.Close()
	output := run(server.URL, "test-only", "synthetic-test", 150*time.Millisecond, 1, server.Client())
	if output.Success == 0 || output.Errors <= output.Success || output.P50 < 9 {
		t.Fatal("success percentiles must exclude fast 503 responses")
	}
}
