import json
import tempfile
import unittest
from pathlib import Path

from generate_hanzi_components import build, load_source_bytes


class GenerateHanziComponentsTest(unittest.TestCase):
    def test_build_overrides_known_hint_errors_and_normalizes_whitespace(self):
        rows = [
            {"character": "鸟", "radical": "鸟", "decomposition": "？", "etymology": {"hint": "wrong", "type": "pictographic"}},
            {"character": "麦", "radical": "麦", "decomposition": "⿱龶夂", "etymology": {"hint": "wrong", "type": "ideographic"}},
            {"character": "好", "radical": "女", "decomposition": "⿰女子", "etymology": {"hint": "A woman\u00a0女\nwith a son 子", "type": "ideographic"}},
        ]
        data = ("\n".join(json.dumps(row) for row in rows) + "\n").encode("utf-8")

        components = build(data)

        self.assertIn("鳥", components["鸟"]["h"])
        self.assertNotIn("烏", components["鸟"]["h"])
        self.assertIn("麥", components["麦"]["h"])
        self.assertEqual(components["好"]["h"], "A woman 女 with a son 子")
        self.assertNotIn("d", components["鸟"])

    def test_load_source_rejects_checksum_mismatch(self):
        with tempfile.NamedTemporaryFile(delete=False) as handle:
            handle.write(b"not the pinned snapshot")
            path = Path(handle.name)

        try:
            with self.assertRaises(SystemExit):
                load_source_bytes(str(path))
        finally:
            path.unlink()


if __name__ == "__main__":
    unittest.main()
