"""Offline arithmetic and split tests. NumPy only, no MLX runtime or model."""
from pathlib import Path
import runpy
import unittest
import numpy as np

bench = runpy.run_path(str(Path(__file__).with_name("benchmark-mlx-intents.py")))


class IntentWeightsTests(unittest.TestCase):
    def test_projection_moves_requested_logits_on_a_copy(self):
        weights = np.zeros((5, 6), dtype=np.float32)
        features = np.eye(6, dtype=np.float32)[:5]
        labels = [4, 3, 2, 1, 0]
        result = bench["edit_projection"](weights, features, labels)
        self.assertTrue((weights == 0).all())
        self.assertFalse(np.shares_memory(result, weights))
        self.assertEqual((features @ result.T).argmax(1).tolist(), labels)
        self.assertTrue((result[:, -1] == 0).all())

    def test_linear_head_matches_nearest_centroid(self):
        x = np.array([[1, 2], [8, 10], [5, 2], [4, 7], [8, 1]], dtype=np.float32)
        w, b = bench["centroid_projection"](x, list(range(5)))
        for query in (np.array([3, 6]), np.array([2, 2]), np.array([7, 1])):
            self.assertEqual((w @ query + b).argmax(), np.linalg.norm(x - query, axis=1).argmin())

    def test_separate_anchors_and_evaluation(self):
        seen = set()
        for dataset, size in [(bench["ANCHORS"], 20), (bench["PROBES"], 24), (bench["development"](), 41)]:
            texts = {t.casefold() for examples in dataset.values() for t in examples}
            self.assertEqual(len(texts), size)
            self.assertTrue(seen.isdisjoint(texts))
            seen |= texts


if __name__ == "__main__":
    unittest.main()
