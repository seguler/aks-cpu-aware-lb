package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"flag"
	"fmt"
	"math"
	"net/http"
	"os"
	"sort"
	"sync"
	"time"
)

type response struct {
	Node      string    `json:"node"`
	SKU       string    `json:"sku"`
	CPU       *float64  `json:"nodeCpuUtilization"`
	Timestamp time.Time `json:"metricTimestamp"`
	ORCA      bool      `json:"orcaEmitted"`
}

type aggregate struct {
	SKU          string  `json:"sku"`
	Requests     int     `json:"requests"`
	Share        float64 `json:"sharePercent"`
	CPU          float64 `json:"meanNodeCpuPercent"`
	CPUSamples   int     `json:"distinctCpuSamples"`
	ORCARequests int     `json:"orcaEmittedRequests"`
	samples      map[time.Time]float64
}

type result struct {
	Mode              string                `json:"mode"`
	Concurrency       int                   `json:"concurrency"`
	Seconds           float64               `json:"elapsedSeconds"`
	Success           int                   `json:"successfulRequests"`
	Errors            int                   `json:"errors"`
	ErrorKinds        map[string]int        `json:"errorKinds"`
	RPS               float64               `json:"successfulRps"`
	P50               float64               `json:"p50Milliseconds"`
	P95               float64               `json:"p95Milliseconds"`
	P99               float64               `json:"p99Milliseconds"`
	Nodes             map[string]*aggregate `json:"nodes"`
	GatewayHeaders    int                   `json:"unexpectedOrcaHeaders"`
	LatencyPopulation string                `json:"latencyPopulation"`
	OverallCPU        *float64              `json:"overallMeanNodeCpuPercent"`
}

func completeMeanCPU(nodes map[string]*aggregate) *float64 {
	// This sample has two backends. Missing telemetry is unknown, never zero CPU.
	if len(nodes) != 2 {
		return nil
	}
	total := 0.0
	for _, node := range nodes {
		if node.CPUSamples == 0 {
			return nil
		}
		total += node.CPU
	}
	mean := total / 2
	return &mean
}

func validateEndpoint(endpoint string, insecureDemo bool) error {
	req, err := http.NewRequest("GET", endpoint, nil)
	if err != nil || req.URL.Host == "" || req.URL.User != nil ||
		(req.URL.Scheme != "https" && !(insecureDemo && req.URL.Scheme == "http")) {
		return fmt.Errorf("HTTPS URL required (HTTP only with explicit -insecure-demo)")
	}
	return nil
}

func benchmarkClient(caFile string, concurrency int) (*http.Client, error) {
	config := &tls.Config{MinVersion: tls.VersionTLS12}
	if caFile != "" {
		pem, err := os.ReadFile(caFile)
		if err != nil {
			return nil, fmt.Errorf("cannot read CA certificate: %w", err)
		}
		config.RootCAs = x509.NewCertPool()
		if !config.RootCAs.AppendCertsFromPEM(pem) {
			return nil, fmt.Errorf("CA file contains no valid certificates")
		}
	}
	return &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{
		MaxIdleConns: concurrency, MaxIdleConnsPerHost: concurrency, TLSClientConfig: config},
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return fmt.Errorf("benchmark redirects are not allowed")
		}}, nil
}

func percentile(values []float64, p float64) float64 {
	if len(values) == 0 {
		return 0
	}
	return values[int(math.Ceil(p*float64(len(values))))-1]
}

func run(endpoint, token, mode string, duration time.Duration, concurrency int, client *http.Client) result {
	ctx, cancel := context.WithTimeout(context.Background(), duration)
	defer cancel()
	output := result{Mode: mode, Concurrency: concurrency, Nodes: map[string]*aggregate{}, ErrorKinds: map[string]int{},
		LatencyPopulation: "successful-responses"}
	var mu sync.Mutex
	var wg sync.WaitGroup
	var latencies []float64
	start := time.Now()
	for i := 0; i < concurrency; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for ctx.Err() == nil {
				req, err := http.NewRequestWithContext(ctx, "GET", endpoint, nil)
				if err != nil {
					panic(err) // URL validated before run.
				}
				req.Header.Set("Authorization", "Bearer "+token)
				before := time.Now()
				resp, err := client.Do(req)
				var body response
				kind := ""
				hasHeader := false
				if err != nil {
					if ctx.Err() != nil {
						break
					}
					kind = "transport"
				} else {
					hasHeader = resp.Header.Get("endpoint-load-metrics") != ""
					if resp.StatusCode != 200 {
						kind = fmt.Sprintf("http-%d", resp.StatusCode)
					} else if err := json.NewDecoder(resp.Body).Decode(&body); err != nil || body.Node == "" || body.SKU == "" {
						kind = "invalid-response"
					}
					resp.Body.Close()
					if kind != "" && ctx.Err() != nil {
						break
					}
				}
				mu.Lock()
				if kind != "" {
					output.Errors++
					output.ErrorKinds[kind]++
				} else {
					latencies = append(latencies, float64(time.Since(before).Microseconds())/1000)
					output.Success++
					a := output.Nodes[body.Node]
					if a == nil {
						a = &aggregate{SKU: body.SKU, samples: map[time.Time]float64{}}
						output.Nodes[body.Node] = a
					}
					a.Requests++
					if body.ORCA {
						a.ORCARequests++
					}
					if body.CPU != nil && !body.Timestamp.IsZero() {
						a.samples[body.Timestamp] = *body.CPU
					}
				}
				if hasHeader {
					output.GatewayHeaders++
				}
				mu.Unlock()
			}
		}()
	}
	wg.Wait()
	output.Seconds = time.Since(start).Seconds()
	output.RPS = float64(output.Success) / output.Seconds
	sort.Float64s(latencies)
	output.P50, output.P95 = percentile(latencies, 0.5), percentile(latencies, 0.95)
	output.P99 = percentile(latencies, 0.99)
	names := make([]string, 0, len(output.Nodes))
	for name := range output.Nodes {
		names = append(names, name)
	}
	sort.Strings(names)
	sanitized := map[string]*aggregate{}
	for i, name := range names {
		a := output.Nodes[name]
		a.Share = 100 * float64(a.Requests) / float64(output.Success)
		a.CPUSamples = len(a.samples)
		for _, cpu := range a.samples {
			a.CPU += 100 * cpu / float64(a.CPUSamples)
		}
		sanitized[fmt.Sprintf("node-%d", i+1)] = a
	}
	output.Nodes = sanitized
	output.OverallCPU = completeMeanCPU(sanitized)
	return output
}

func main() {
	endpoint := flag.String("url", "", "gateway URL ending in /work")
	mode := flag.String("mode", "load-aware", "label for current gateway strategy")
	duration := flag.Duration("duration", 90*time.Second, "measurement time (10s..10m)")
	warmup := flag.Duration("warmup", 60*time.Second, "discarded warmup (30s..5m)")
	concurrency := flag.Int("concurrency", 32, "closed-loop clients (1..128)")
	caFile := flag.String("ca-file", "", "PEM CA/certificate to trust (default: system roots)")
	insecureDemo := flag.Bool("insecure-demo", false, "explicitly permit cleartext HTTP for isolated local tests; never disables TLS verification")
	flag.Parse()
	token := os.Getenv("DEMO_TOKEN")
	if err := validateEndpoint(*endpoint, *insecureDemo); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	if len(token) < 32 || *duration < 10*time.Second || *duration > 10*time.Minute ||
		*warmup < 30*time.Second || *warmup > 5*time.Minute || *concurrency < 1 || *concurrency > 128 {
		fmt.Fprintln(os.Stderr, "valid URL, DEMO_TOKEN and bounded duration/warmup/concurrency required")
		os.Exit(1)
	}
	client, err := benchmarkClient(*caFile, *concurrency)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	defer client.CloseIdleConnections()
	pre := run(*endpoint, token, "warmup", *warmup, *concurrency, client)
	if pre.Success == 0 {
		fmt.Fprintln(os.Stderr, "warmup produced no valid responses; check auth, gateway and telemetry")
		os.Exit(1)
	}
	output := run(*endpoint, token, *mode, *duration, *concurrency, client)
	encoder := json.NewEncoder(os.Stdout)
	encoder.SetIndent("", "  ")
	if err := encoder.Encode(output); err != nil {
		fmt.Fprintln(os.Stderr, "cannot write benchmark result")
		os.Exit(1)
	}
	if output.Success == 0 {
		os.Exit(1)
	}
}
