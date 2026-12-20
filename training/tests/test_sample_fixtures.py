import json
import tempfile
import unittest
from pathlib import Path

from training.prepare_dataset import load_jsonl, trace_to_chatml


class SampleFixturesTests(unittest.TestCase):
    def test_fixture_traces_parse(self):
        path = Path(__file__).resolve().parents[1] / "fixtures" / "sample_traces.jsonl"
        rows = load_jsonl(path)
        self.assertGreaterEqual(len(rows), 3)
        for row in rows:
            chat = trace_to_chatml(row)
            self.assertIsNotNone(chat)
            self.assertIn("messages", chat)

    def test_no_raw_secrets_in_fixture(self):
        path = Path(__file__).resolve().parents[1] / "fixtures" / "sample_traces.jsonl"
        text = path.read_text()
        self.assertNotIn("sk-", text)
        self.assertNotIn("@", text)  # no emails in samples


if __name__ == "__main__":
    unittest.main()