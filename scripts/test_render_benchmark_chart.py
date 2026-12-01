import importlib.util
import json
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from unittest.mock import patch


class BenchmarkChartTests(unittest.TestCase):
    def test_three_strategies_use_measured_values_and_dynamic_axis(self):
        source = Path(__file__).with_name("render-benchmark-chart.py")
        spec = importlib.util.spec_from_file_location("benchmark_chart", source)
        chart = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(chart)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "docs").mkdir()
            rows = [
                {"concurrency": level, "mode": mode, "successfulRps": rps}
                for level in (8, 64)
                for mode, rps in (("round-robin", 50.25), ("least-request", 301.5), ("load-aware", 270))
            ]
            (root / "docs/strategy-benchmark-results.json").write_text(json.dumps({
                "concurrencyLevels": [8, 64], "summaries": rows,
            }))
            with patch.object(chart, "__file__", str(root / "scripts/render.py")), \
                    patch.object(sys, "argv", ["render", "docs/strategy-benchmark-results.json",
                                             "docs/strategy-throughput.svg"]):
                chart.main()
            svg = ET.parse(root / "docs/strategy-throughput.svg")
            bars = [element for element in svg.iter() if "data-rps" in element.attrib]
            self.assertEqual(len(bars), 6)
            for bar, row in zip(bars, rows):
                self.assertEqual(float(bar.attrib["data-rps"]), row["successfulRps"])
                self.assertEqual(bar.attrib["data-mode"], row["mode"])
                self.assertGreaterEqual(float(bar.attrib["y"]), 70)
                self.assertLessEqual(float(bar.attrib["height"]), 280)


if __name__ == "__main__":
    unittest.main()
