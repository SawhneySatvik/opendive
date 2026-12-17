"""MOCK response tests for review-only plans. No MLX installation or weights needed."""
import json
from pathlib import Path
import runpy
import unittest
from unittest.mock import Mock

parser = runpy.run_path(str(Path(__file__).with_name("mlx-plan.py")))
validate = parser["validate"]


class PlanTests(unittest.TestCase):
    def test_all_reference_plans_fit_the_validator(self):
        for request, plan in parser["BASE"]["slot_samples"]() + parser["EXTRA"]:
            if plan:
                self.assertEqual(validate(request, json.dumps(plan)), plan, request)

    def test_unsupported_requests_never_invoke_inference(self):
        local = object.__new__(parser["LocalParser"])
        local.propose = Mock(side_effect=AssertionError("unexpected inference"))
        for request in ["Do not press Save.", "Move it to Maps.", "Click A then stop.", "Copy the password.",
                        "Enable Quiet unless busy.", "Disable A or enable B.", "Click A\npress B.", "a" * 321]:
            self.assertEqual(local.review(request), [])
        local.propose.assert_not_called()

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
