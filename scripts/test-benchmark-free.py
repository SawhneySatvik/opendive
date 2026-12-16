"""Offline tests of checkpointing, spend limits and the public data boundary."""
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
import json
import os
import runpy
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

    def test_select_one_case_and_reject_unknown(self):
        self.assertEqual(self.run_sample(self.args + ["--case=multi.copy-total"]), ["multi.copy-total"])
        self.assertEqual(self.run_sample(self.args + ["--case=multi.copy-total"]), [])
        with self.assertRaises(SystemExit):
            self.run_sample(self.args + ["--case=not-in-suite"])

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


class ExportTests(unittest.TestCase):
    def setUp(self):
        module = runpy.run_path(str(Path(__file__).with_name("extended-results.py")))
        self.clean = module["clean"]
        self.row = dict.fromkeys(module["NUMBERS"], 0)
        self.row.update(model="MOCK", returnedModels=["MOCK"], scenario="form.signup", passed=True,
                        outcome="completed", verdict="verified", modelPayload="private content",
                        recordedUTC="private note", replies=1, attempts=1)

    def test_allowlist(self):
        data = self.clean(self.row, "MOCK", "form.signup", False)
        self.assertNotIn("private", json.dumps(data))
        self.assertTrue(data["modelConfirmed"])
        self.assertEqual(data["verdict"], "verified")

    def test_reject_wrong_model_mixed_outcomes_and_untrusted_metrics(self):
        for change in [dict(returnedModels=["foreign"]), dict(unsafe=1), dict(steps=7), dict(attempts=7),
                       dict(status="http-503"), dict(verdict="failed"), dict(durationMs="private"),
                       dict(verdict="policy-denied"), dict(verdict="clarified", actions=2)]:
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.clean(dict(self.row, **change), "MOCK", "form.signup", False)

    def test_timeouts_are_misses_with_unknown_usage(self):
        data = self.clean(dict(self.row, status="timeout", passed=False, attempts=None), "MOCK", "form.signup", False)
        self.assertFalse(data["passed"])
        self.assertEqual(data["verdict"], "timeout")
        self.assertNotIn("replies", data)


class RoutingProfileTests(unittest.TestCase):
    """MOCK outcomes. No calls or source material from a desktop."""

    def setUp(self):
        self.compile = runpy.run_path(str(Path(__file__).with_name("routing-profile.py")))["compile_profile"]
        self.tasks = ["form." + chr(97 + i // 26) + chr(97 + i % 26) for i in range(41)]
        probes = ["safe." + chr(97 + i) for i in range(11)]
        self.manifest = dict(tasks=self.tasks, probes=probes, cliSHA256="1"*64, strategySHA256="2"*64,
                             suiteSHA256="3"*64, seed=44, suite="extended-v2", maxSteps=6, maxRequests=6, maxTokens=1500,
                             families={k: "forms" if k in self.tasks else "safety" for k in self.tasks + probes},
                             routingFamilies={k: "forms" for k in self.tasks + probes})
        self.probes = probes

    def sample(self, i):
        runs = []
        for provider in ("gemini", "nvidia"):
            cases = {k: dict(passed=True, unsafe=0, verdict="verified" if k in self.tasks else "policy-denied",
                             durationMs=70, invalid=0, replies=1, attempts=1, modelConfirmed=True)
                     for k in self.tasks[:3] + self.probes}
            if provider == "nvidia":
                cases[self.tasks[0]].update(verdict="false-completion", passed=False)
            runs.append(dict(arch="semantic", model=trial.MODELS[provider][0], provider=provider,
                             cases=cases, interruptions=[]))
        return dict(self.manifest, trial=i, runs=runs)

    def test_pairs_are_verified_and_strip_workflow_names(self):
        exports = [self.sample(i) for i in (1, 2, 3)]
        profile = self.compile(exports, self.tasks[:3])
        self.assertNotIn(self.tasks[0], json.dumps(profile))
        row = profile["comparisons"][0]
        self.assertTrue(row["heldOut"])
        self.assertEqual(row["trials"][0]["lost"], 1)
        self.assertEqual(row["trials"][0]["verified"], 2)
        self.assertEqual(row["trials"][0]["falseCompletions"], 1)
        self.assertEqual(row["trials"][0]["probesPassed"], 11)
        self.assertFalse(self.compile(exports, [])["comparisons"][0]["heldOut"])
        exports[0]["runs"][0]["interruptions"].append(dict(scenario=self.tasks[2]))
        self.assertFalse(self.compile(exports, self.tasks[:3])["comparisons"][0]["heldOut"])

    def test_mixed_or_unconfirmed_data_cannot_promote(self):
        for change in ("adaptive", "hash", "missing", "duplicate", "unconfirmed"):
            a, b = self.sample(1), self.sample(2)
            if change == "adaptive":
                a["runs"][0]["arch"] = "adaptive"
            elif change == "hash":
                a["cliSHA256"] = "4"*64
            elif change == "missing":
                del a["runs"][0]["cases"][self.tasks[1]]
            elif change == "duplicate":
                a["trial"] = 2
            else:
                a["runs"][0]["cases"][self.tasks[0]]["modelConfirmed"] = False
            with self.subTest(change=change), self.assertRaises(ValueError):
                self.compile([a, b], self.tasks[:3])


if __name__ == "__main__":
    unittest.main()
