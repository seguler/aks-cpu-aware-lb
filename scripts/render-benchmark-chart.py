#!/usr/bin/env python3
"""Render the published generation benchmark without third-party dependencies."""

import json
from pathlib import Path


def main():
    root = Path(__file__).resolve().parents[1]
    data = json.loads((root / "docs/generation-benchmark-results.json").read_text())
    levels = data["concurrencyLevels"]
    summaries = {(s["concurrency"], s["mode"]): s for s in data["summaries"]}
    modes = [("round-robin", "#57606a"), ("load-aware", "#0969da")]
    svg = [
        '<svg xmlns="http://www.w3.org/2000/svg" width="840" height="450" '
        'viewBox="0 0 840 450" role="img" aria-labelledby="title description">',
        "<title id=\"title\">D4s_v3 and D4s_v6: successful throughput</title>",
        '<desc id="description">Three alternating trials per client level. '
        "Load-aware increases successful RPS at every tested level. "
        "At 64 clients both modes return errors; see the benchmark results.</desc>",
        '<rect width="840" height="450" fill="white"/>',
        '<g font-family="system-ui, sans-serif" fill="#1f2328">',
        '<text x="80" y="30" font-size="20" font-weight="600">'
        "Successful requests per second</text>",
        '<text x="80" y="52" font-size="13">'
        "One 4-vCPU D4s_v3 + one 4-vCPU D4s_v6; identical CPU work</text>",
    ]
    for tick in range(0, 251, 50):
        y = 350 - tick * 1.12
        svg.extend([
            f'<path d="M80 {y:g}H805" stroke="#d1d9e0"/>',
            f'<text x="68" y="{y + 5:g}" text-anchor="end" font-size="13">{tick}</text>',
        ])
    for index, level in enumerate(levels):
        center = 220 + index * 230
        for offset, (mode, color) in enumerate(modes):
            rps = summaries[(level, mode)]["successfulRps"]
            if not 0 <= rps <= 250:
                raise ValueError("Measured RPS exceeds this chart's fixed axis")
            height = rps * 1.12
            x, y = center - 70 + offset * 76, 350 - height
            svg.extend([
                f'<rect x="{x}" y="{y:.3f}" width="64" height="{height:.3f}" '
                f'fill="{color}" data-clients="{level}" data-mode="{mode}" '
                f'data-rps="{rps}"><title>{level} clients, {mode}: '
                f'{rps:.2f} successful RPS</title></rect>',
                f'<text x="{x + 32}" y="{y - 9:.3f}" text-anchor="middle" '
                f'font-size="14" font-weight="600">{rps:.1f}</text>',
            ])
        svg.append(f'<text x="{center}" y="376" text-anchor="middle" '
                   f'font-size="14">{level} clients</text>')
    for index, (mode, color) in enumerate(modes):
        x = 225 + index * 200
        label = "Round robin" if mode == "round-robin" else "Load-aware"
        svg.extend([
            f'<rect x="{x}" y="396" width="16" height="16" fill="{color}"/>',
            f'<text x="{x + 24}" y="409" font-size="14">{label}</text>',
        ])
    svg.extend([
        '<text x="420" y="438" text-anchor="middle" font-size="12">'
        "Successful RPS excludes errors. Both modes have errors at 32 and 64 clients.</text>",
        "</g></svg>",
    ])
    (root / "docs/generation-throughput.svg").write_text("\n".join(svg) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
