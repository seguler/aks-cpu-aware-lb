#!/usr/bin/env python3
"""Render successful RPS from published benchmark JSON without dependencies."""

import argparse
import json
import math
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", nargs="?", default="docs/generation-benchmark-results.json")
    parser.add_argument("output", nargs="?", default="docs/generation-throughput.svg")
    args = parser.parse_args()
    data = json.loads((root / args.input).read_text())
    levels = data["concurrencyLevels"]
    summaries = {(s["concurrency"], s["mode"]): s for s in data["summaries"]}
    colors = {"round-robin": "#57606a", "least-request": "#8250df", "load-aware": "#0969da"}
    labels = {"round-robin": "Round robin", "least-request": "Least-request", "load-aware": "Load-aware"}
    modes = [mode for mode in colors if any(s["mode"] == mode for s in data["summaries"])]
    maximum = max(50, 50 * math.ceil(max(s["successfulRps"] for s in data["summaries"]) / 50))
    scale = 280 / maximum
    svg = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="840" height="450" '
        'viewBox="0 0 840 450" role="img" aria-labelledby="title description">',
        "<title id=\"title\">D4s_v3 and D4s_v6: successful throughput</title>",
        '<desc id="description">Successful throughput by strategy and client level. '
        "See the benchmark tables for CPU, latency and errors.</desc>",
        '<rect width="840" height="450" fill="white"/>',
        '<g font-family="system-ui, sans-serif" fill="#1f2328">',
        '<text x="80" y="30" font-size="20" font-weight="600">'
        "Successful requests per second</text>",
        '<text x="80" y="52" font-size="13">'
        "One 4-vCPU D4s_v3 + one 4-vCPU D4s_v6; identical CPU work</text>",
    ]
    for tick in range(0, maximum + 1, 50):
        y = 350 - tick * scale
        svg.extend([
            f'<path d="M80 {y:g}H805" stroke="#d1d9e0"/>',
            f'<text x="68" y="{y + 5:g}" text-anchor="end" font-size="13">{tick}</text>',
        ])
    for index, level in enumerate(levels):
        center = 220 + index * 230
        for offset, mode in enumerate(modes):
            rps = summaries[(level, mode)]["successfulRps"]
            if not math.isfinite(rps) or rps < 0:
                raise ValueError("Expected finite nonnegative measured RPS")
            height = rps * scale
            x, y = center - len(modes) * 27 + offset * 54, 350 - height
            svg.extend([
                f'<rect x="{x}" y="{y:.3f}" width="44" height="{height:.3f}" '
                f'fill="{colors[mode]}" data-clients="{level}" data-mode="{mode}" '
                f'data-rps="{rps}"><title>{level} clients, {mode}: '
                f'{rps:.2f} successful RPS</title></rect>',
                f'<text x="{x + 22}" y="{y - 9:.3f}" text-anchor="middle" '
                f'font-size="13" font-weight="600">{rps:.1f}</text>',
            ])
        svg.append(f'<text x="{center}" y="376" text-anchor="middle" '
                   f'font-size="14">{level} clients</text>')
    for index, mode in enumerate(modes):
        x = 165 + index * 185
        svg.extend([
            f'<rect x="{x}" y="396" width="16" height="16" fill="{colors[mode]}"/>',
            f'<text x="{x + 24}" y="409" font-size="14">{labels[mode]}</text>',
        ])
    svg.extend([
        '<text x="420" y="438" text-anchor="middle" font-size="12">'
        "Successful RPS excludes errors. Compare CPU, latency and error rates in the results table.</text>",
        "</g></svg>",
    ])
    (root / args.output).write_text("\n".join(svg) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
