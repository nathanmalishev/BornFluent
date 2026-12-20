import unittest

from generate_tone_pools import expert_pair, syllable_forms, tones


class GenerateTonePoolsTest(unittest.TestCase):
    def test_tones_lowercases_accented_characters(self):
        self.assertEqual(tones("Éyǔ"), (2, 3))

    def test_expert_pair_rejects_different_syllable_structures(self):
        self.assertNotEqual(syllable_forms("yú'é"), syllable_forms("yuē"))
        self.assertFalse(expert_pair({"pinyin": "yú'é"}, {"pinyin": "yuē"}, {}))
        self.assertFalse(expert_pair({"pinyin": "jù'é"}, {"pinyin": "juè"}, {}))

    def test_expert_pair_preserves_valid_neutral_and_tone_pairs(self):
        self.assertTrue(expert_pair({"pinyin": "ma"}, {"pinyin": "mā"}, {}))
        self.assertTrue(expert_pair({"pinyin": "nǐ hǎo"}, {"pinyin": "nǐ hào"}, {}))


if __name__ == "__main__":
    unittest.main()
