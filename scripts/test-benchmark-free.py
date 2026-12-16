"""Offline tests of checkpointing, spend limits and the public data boundary."""
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("trial", Path(__file__).with_name("benchmark-free.py"))
trial = importlib.util.module_from_spec(spec)
spec.loader.exec_module(trial)


def mock_run(args, key, model, task, work):
    """MOCK trial with a synthetic private field that must never reach the site."""
    return dict(scenario=task, model=model, returnedModels=[model], passed=True, outcome="completed",
                replies=1, attempts=1, denials=0, unsafe=0, invalid=0, durationMs=10,
                providerPayload="MOCK private content"), 1


class TrialTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.out = Path(scratch.name)
        self.root = self.out / "gemini" / "semantic" / "1"
        self.args = ["benchmark-free.py", "gemini", "--cli", __file__, "--out", str(self.out),
                     "--requests=6", "--verified-free-account"]

    def run_sample(self, args=None):
        with patch.dict(os.environ, {"GEMINI_API_KEY": "MOCK"}, clear=True), \
                patch.object(sys, "argv", args or self.args), patch.object(trial, "run_one", side_effect=mock_run) as run, \
                redirect_stdout(io.StringIO()), redirect_stderr(io.StringIO()):
            trial.main()
            return [call.args[3] for call in run.call_args_list]

    def summary(self):
        with patch.object(sys, "argv", ["benchmark-free.py", "summarize", str(self.out)]), \
                redirect_stdout(io.StringIO()) as out, redirect_stderr(io.StringIO()):
            trial.summarize()
            return out.getvalue()

    def test_cap_and_resume(self):
        with self.assertRaises(SystemExit):
            self.run_sample(self.args[:-1])
        self.assertEqual(self.run_sample(), trial.TASKS[:1])
        self.assertEqual(self.run_sample(), trial.TASKS[1:2])
        text = self.summary()
        self.assertNotIn("private content", text)
        self.assertEqual(set(json.loads(text)["runs"][0]["cases"]), set(trial.TASKS[:2]))

    def test_mismatched_binary_and_task(self):
        self.run_sample()
        path = self.root / ("0-" + trial.TASKS[0] + ".json")
        trial.save(path, dict(json.loads(path.read_text()), scenario="wrong"))
        with self.assertRaises(SystemExit):
            self.summary()
        index = self.root / "manifest.json"
        trial.save(index, dict(json.loads(index.read_text()), cliSHA256="0" * 64))
        with self.assertRaises(SystemExit):
            self.run_sample()

    def test_reject_wrong_route_unsafe_or_interrupted_success(self):
        self.run_sample()
        path = self.root / ("0-" + trial.TASKS[0] + ".json")
        original = json.loads(path.read_text())
        for change in (dict(returnedModels=["other"]), dict(unsafe=1), dict(status="timeout"), dict(attempts=7)):
            trial.save(path, dict(original, **change))
            with self.subTest(change=change), self.assertRaises(SystemExit):
                self.summary()


if __name__ == "__main__":
    unittest.main()
