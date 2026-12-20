import json
import tempfile
import unittest
from pathlib import Path

from training.prepare_dataset import seed_examples, trace_to_chatml, write_jsonl


class PrepareDatasetTests(unittest.TestCase):
    def test_trace_to_chatml(self):
        row = {
            "spokenCommand": "scroll down",
            "frontmostApp": "Safari",
            "compactAXElements": "{}",
            "actionJSON": json.dumps({"kind": "scrollDown", "parameters": {}}),
        }
        chat = trace_to_chatml(row)
        assert chat is not None
        self.assertEqual(chat["messages"][0]["role"], "system")
        self.assertIn("scrollDown", chat["messages"][-1]["content"])

    def test_seed_count(self):
        self.assertGreaterEqual(len(seed_examples()), 5)

    def test_write_jsonl(self):
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "train.jsonl"
            write_jsonl(p, seed_examples()[:1])
            lines = p.read_text().strip().splitlines()
            self.assertEqual(len(lines), 1)


if __name__ == "__main__":
    unittest.main()