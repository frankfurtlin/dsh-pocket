#!/usr/bin/env python3
"""host_session_audit: summary and archive (dry-run / apply)."""
import importlib.util
import os
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location('audit', os.path.join(os.path.dirname(HERE), 'host_session_audit.py'))
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)


class AuditTest(unittest.TestCase):
    def test_summary_and_archive(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = os.path.join(tmp, 'sessions')
            for ws, sid, age_days, size in [('w1', 'old', 100, 10), ('w1', 'new', 1, 20)]:
                d = os.path.join(root, ws, sid)
                os.makedirs(d)
                p = os.path.join(d, 'session.v4.jsonl.zstd')
                with open(p, 'wb') as f:
                    f.write(b'x' * size)
                os.utime(p, (time.time() - age_days * 86400,) * 2)
            s = audit.summary(audit.Path(root), top=5, count_lines=0)
            self.assertEqual(s['sessions'], 2)
            self.assertEqual(s['ageBuckets']['>90d'], 1)
            plan = audit.archive_old(audit.Path(root), 90, audit.Path(tmp) / 'bak', apply=False)
            self.assertEqual([r['session'] for r in plan], ['old'])
            self.assertTrue(os.path.isdir(os.path.join(root, 'w1', 'old')))
            moved = audit.archive_old(audit.Path(root), 90, audit.Path(tmp) / 'bak', apply=True)
            self.assertEqual(len(moved), 1)
            self.assertFalse(os.path.isdir(os.path.join(root, 'w1', 'old')))
            self.assertTrue(os.path.isdir(os.path.join(tmp, 'bak', 'w1', 'old')))


if __name__ == '__main__':
    unittest.main()
