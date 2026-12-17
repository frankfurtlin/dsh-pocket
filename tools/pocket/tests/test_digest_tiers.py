#!/usr/bin/env python3
"""重要度分层：P0 每批最多一条且非榜单；其余按 rank/score 落 P1–P3。"""
import importlib.util
import os
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('digest_tiers', os.path.join(os.path.dirname(HERE), 'digest.py'))
digest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(digest)


def item(i, score, rank, source='AI HOT', also=False):
    d = {'id': i, 'title': i, 'source': source, 'score': score, 'rank': rank}
    if also:
        d['alsoIn'] = ['x']
    return d


class TierTest(unittest.TestCase):
    def test_one_p0_and_ambient_never_p0(self):
        items = [item('a', 12, 0.9, also=True), item('b', 11, 0.95, also=True),
                 item('gh', 30, 0.99, source='GitHub Trending')]
        digest.assign_tiers(items)
        p0 = [it for it in items if it['tier'] == 'P0']
        self.assertEqual([it['id'] for it in p0], ['a'])
        self.assertEqual(next(it for it in items if it['id'] == 'gh')['tier'], 'P1')

    def test_at_most_two_p1_tags_per_batch(self):
        items = [item(f'i{n}', 8, 0.9 - n * 0.05) for n in range(6)]
        digest.assign_tiers(items)
        tiers = [it['tier'] for it in items]
        self.assertEqual(tiers.count('P1'), 2, tiers)
        self.assertGreaterEqual(tiers.count('P2'), 3, '剩下的默认不标，不能全是重要')

    def test_lower_items_are_p2_p3(self):
        items = [item('a', 4, 0.5), item('b', 2, 0.2), item('c', 7, 0.7)]
        digest.assign_tiers(items)
        tiers = {it['id']: it['tier'] for it in items}
        self.assertEqual(tiers, {'a': 'P2', 'b': 'P3', 'c': 'P1'})


if __name__ == '__main__':
    unittest.main()
