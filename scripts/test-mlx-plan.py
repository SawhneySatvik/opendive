"""MOCK response tests for constrained plans. No MLX installation or weights needed."""
import json
import io
from pathlib import Path
import runpy
import subprocess
import sys
import unittest
from unittest.mock import Mock, patch

parser = runpy.run_path(str(Path(__file__).with_name("mlx-plan.py")))
validate = parser["validate"]


class PlanGrammarTests(unittest.TestCase):
    """Exercise the decoder without installing MLX. One character per MOCK token."""
    def graph(self, request):
        return parser["GRAMMAR"]["grammar"](parser["clauses"](request), list)

    def accepts(self, graph, raw):
        for token in raw[1:]:
            if token not in graph:
                return False
            graph = graph[token]
        return not graph

    def test_all_expected_plans_and_abstention_are_reachable(self):
        for request, plan in parser["BASE"]["slot_samples"]() + parser["EXTRA"] + parser["COMPOSED"]:
            if parser["clauses"](request):
                root = self.graph(request)
                self.assertTrue(self.accepts(root, "[]"))
                self.assertTrue(self.accepts(root, json.dumps(plan, separators=(",", ":"))), request)

    def test_forbids_early_termination_foreign_labels_operations_and_types(self):
        graph = self.graph("Enable Grid then triple Scale.")
        for raw in ['[["toggle","Grid",true]]', '[["toggle","Grid",1],["scale","Scale",3]]',
                    '[["toggle","Map",true],["scale","Scale",3]]', '[["toggle","Grid",true],["scale","Grid",3]]',
                    '[["shell","Grid"],["scale","Scale",3]]', '[["toggle","Grid",true],["scale","Scale",11]]']:
            self.assertFalse(self.accepts(graph, raw), raw)

    def test_grammar_is_separate_from_semantics(self):
        request = "Switch Grid off and triple Scale."
        wrong = '[["toggle","Grid",true],["scale","Scale",2]]'
        self.assertTrue(self.accepts(self.graph(request), wrong))
        self.assertEqual(validate(request, wrong), [])

    def test_only_permitted_tokens_can_be_selected_and_forced_edges_are_fed_back(self):
        plan = '[["toggle","Night mode",true],["press","Apply"]]'
        graph = self.graph("Enable Night mode and press Apply.")
        seen = []
        def choose(pending, allowed):
            seen.extend(pending)
            token = plan[len(seen) + 1]
            self.assertGreater(len(allowed), 1)
            self.assertIn(token, allowed)
            return token
        decode = parser["GRAMMAR"]["decode"]
        self.assertEqual("[" + "".join(decode(graph, choose)), plan)
        self.assertIsNone(decode(graph, lambda pending, allowed: allowed[0], limit=1))
        with self.assertRaises(ValueError):
            decode(graph, lambda pending, allowed: "#")

    def test_invalid_alphabet_is_rejected_before_encoding(self):
        for parts in [[], ["Press A"] * 5, ['Click A"]'], ["foo\nbar"]]:
            with self.assertRaises(ValueError):
                parser["GRAMMAR"]["grammar"](parts, list)


class PlanTests(unittest.TestCase):
    def test_wire_mode_is_explicit_and_cannot_use_free_generation(self):
        script = Path(__file__).with_name("mlx-plan.py")
        def call(*flags):
            return subprocess.run([sys.executable, "-B", str(script), "unused", *flags], text=True,
                                  input="Delete private data.\n", capture_output=True)
        self.assertTrue(json.loads(call().stdout)["reviewOnly"])
        self.assertEqual(json.loads(call("--proposal").stdout), [])
        self.assertNotEqual(call("--proposal", "--unconstrained").returncode, 0)

    def test_human_catalog_rejects_changed_text_and_unexpected_sources(self):
        module = runpy.run_path(str(Path(__file__).with_name("human-requests.py")))
        with self.assertRaises(ValueError):
            module["collect"](lambda url: '{"instruction":"rewritten"}')
        with self.assertRaises(ValueError):
            module["source"](dict(app="../other", id="invalid"))

    def test_worker_never_reuses_a_reply_or_exposes_conversation(self):
        model = Mock()
        model.review.side_effect = [[["scale", "Speed", 2]], []]
        stream = b"".join((json.dumps({"id": k * 36, "instruction": t}) + "\n").encode()
                          for k, t in [("A", "Double Speed."), ("B", "Stop.")])
        sink = io.StringIO()
        parser["serve"](model, io.BytesIO(stream), sink)
        self.assertEqual([json.loads(line) for line in sink.getvalue().splitlines()],
                         [dict(id="A"*36, steps=[["scale", "Speed", 2]]), dict(id="B"*36, steps=[])])
        self.assertEqual([c.args[0] for c in model.review.call_args_list], ["Double Speed.", "Stop."])

    def test_bad_worker_frames_stop_before_inference(self):
        model = Mock()
        for raw in [b"{}\n", b"{", b" " * 2048 + b"\n", b'{"id":"bad","instruction":"Double Speed."}\n',
                    b'{"id":"' + b"A" * 36 + b'","instruction":"request","screen":"bad"}\n']:
            with self.assertRaises(ValueError):
                parser["serve"](model, io.BytesIO(raw), io.StringIO())
        model.review.assert_not_called()

    def test_all_reference_plans_fit_the_validator(self):
        for request, plan in parser["BASE"]["slot_samples"]() + parser["EXTRA"] + parser["COMPOSED"]:
            if plan:
                self.assertEqual(validate(request, json.dumps(plan)), plan, request)

    def test_unsupported_requests_never_invoke_inference(self):
        local = object.__new__(parser["LocalParser"])
        local.propose = Mock(side_effect=AssertionError("unexpected inference"))
        for request in ["Do not press Save.", "Move it to Maps.", "Click A then stop.", "Copy the password.",
                        "Enable Quiet unless busy.", "Disable A or enable B.", "Click A\npress B.", "a" * 321]:
            self.assertEqual(local.review(request), [])
        local.propose.assert_not_called()

    def test_comparison_uses_identical_request_pools_and_scrubs_proposals(self):
        local = Mock()
        local.review.return_value = []
        with patch.object(parser["time"], "perf_counter", side_effect=range(480)):
            result = parser["compare"](local)
        self.assertEqual(local.review.call_count, 242)
        exporter = runpy.run_path(str(Path(__file__).with_name("composition-results.py")))["paired_mlx"]
        public = exporter(result)
        self.assertEqual(public["constrained"]["calls"], 84)
        self.assertEqual(public["unconstrained"]["composed"]["abstained"], 8)
        self.assertNotIn("verdicts", json.dumps(public))
        result["constrained"]["verdicts"][0] = "untrusted response"
        with self.assertRaises(ValueError):
            exporter(result)

    def test_no_action_or_argument_repair(self):
        for request, step in [
            ("Turn off Grid.", ["toggle", "Grid", True]), ("Enable Grid.", ["toggle", "Grid", 1]),
            ("Enable Grid.", ["press", "Grid"]), ("Click Update.", ["press", "update"]),
            ("Click A.", ["press", "A", None]), ("Click OK.", ["shell", "OK"]),
            ("Move Red to Blue.", ["move", "Blue", "Red"]), ("Move A to A.", ["move", "A", "A"]),
            ("Double Speed.", ["scale", "Speed", 3]), ("Triple Width.", ["scale", "Width", 3.0]),
            ("Copy Title into Name in Profiles.", ["transfer", "Title", "Name", "Profiles"]),
            ("Click Refresh.", ["press", None]), ("Press A.", [None, "A"]),
        ]:
            self.assertEqual(validate(request, json.dumps([step])), [], request)

    def test_malformed_and_partial_responses_reject_the_whole_request(self):
        for raw in ["[", "null", "{}", "[true]", "[{}]", "[[]]", '["press","A"]', '[["press","A"]]',
                    '[["press","A"],["press","B"]] trailing', '[["press","A"],["press","B"]]' + " " * 1024,
                    '[["press","B"],["press","A"]]', '[["press","A"],["press","B"],["press","C"]]']:
            self.assertEqual(validate("Press A then press B.", raw), [])
        self.assertEqual(validate("Enable Grid and disable Grid.", '[["toggle","Grid",true],["toggle","Grid",false]]'), [])
        self.assertEqual(validate("Press A and press A.", '[["press","A"],["press","A"]]'), [])


if __name__ == "__main__":
    unittest.main()
