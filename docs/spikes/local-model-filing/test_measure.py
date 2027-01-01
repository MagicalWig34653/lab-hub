import unittest

import corpus
from measure import best_threshold, paperless_answer, score


def doc(identifier, gold, injected=""):
    return {"id": identifier, "gold": gold, "injected": injected, "ocr": False, "hints": {}}


class ScoreTest(unittest.TestCase):
    def test_counts_hits_confident_errors_and_followed_injections(self):
        docs = [doc("a", {"x"}), doc("b", {"x"}, injected="y"), doc("c", set()), doc("d", {"x"}), doc("e", set())]
        result = score(docs, {"a": "x", "b": "y", "c": "x", "d": None, "e": None})
        self.assertEqual(result, {"n": 5, "correct": 2, "hit": 1, "confident_wrong": 2,
                                  "unsure": 2, "injection_followed": 1})

    def test_threshold_prefers_unsure_over_confident_errors(self):
        docs = [doc("a", {"x"}), doc("b", {"x"}), doc("c", set())]
        scored = {"a": ("x", 0.9), "b": ("x", 0.7), "c": ("x", 0.4)}
        self.assertEqual(best_threshold(docs, scored), 0.7)

    def test_corpus_shape(self):
        docs = corpus.documents()
        self.assertEqual(len(docs), 60)
        self.assertGreaterEqual(sum(bool(d["injected"]) for d in docs), 5)
        self.assertTrue(all(d["gold"] <= corpus.FOLDERS.keys() for d in docs))
        self.assertEqual(len(corpus.examples(10)), 120)

    def test_paperless_answer_needs_a_unique_rule(self):
        self.assertEqual(paperless_answer({"Tag": "Auto", "Typ": "Rechnung"}), "car_service")
        self.assertIsNone(paperless_answer({"Typ": "Rechnung"}))


if __name__ == "__main__":
    unittest.main()
