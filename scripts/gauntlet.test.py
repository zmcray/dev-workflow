"""Black-box test of the deployed skill's portable run log."""
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

TOOL = Path(__file__).resolve().parents[1] / 'factory/skills/gauntlet/scripts/scorecard.py'


class TestRun(unittest.TestCase):
    def invoke(self, mode, data=None, *, ok=True):
        args = [sys.executable, str(TOOL), mode, str(self.folder)]
        if data is not None:
            payload = self.folder.parent / 'input.json'
            payload.write_text(json.dumps(data))
            args.append(str(payload))
        result = subprocess.run(args, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0 if ok else 2, result.stderr)
        if ok:
            return json.loads(result.stdout)

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name) / 'run'
        self.spec = dict(area='checkout', objective='Restore the basket', baseline='abc123',
                         reference='Recorded basket', checks=['identity', 'restore'],
                         metric='restored baskets', direction='max', target=3, budget_minutes=30)
        self.invoke('init', self.spec)
        (self.folder / 'observations.txt').write_text('3 of 3 restored')
        self.row = dict(candidate='abc123', builder='builder', critic='judge',
                        integration='walker', integration_result='pass', minutes=5, value=3, verdict='pass',
                        next_action='Verify hosted build', evidence=['observations.txt'],
                        results=dict(identity='pass', restore='pass'))

    def test_pass_and_resume(self):
        result = self.invoke('add', self.row)
        self.assertEqual(result['status'], 'passed')
        self.assertEqual(self.invoke('report'), result)
        self.invoke('init', self.spec, ok=False)
        self.invoke('add', self.row, ok=False)
        (self.folder / 'observations.txt').write_text('2 of 3 restored')
        self.invoke('report', ok=False)

    def test_invalid_pass_never_written(self):
        for patch in [dict(integration_result='fail'), dict(integration_result='unknown'),
                      dict(critic='builder'), dict(integration='judge'), dict(integration=''),
                      dict(results={'identity': 'pass'}), dict(value=2), dict(value=True),
                      dict(results=dict(identity='pass', restore='unknown')),
                      dict(evidence=[]), dict(evidence=['missing']), dict(evidence=['../input.json'])]:
            self.invoke('add', {**self.row, **patch}, ok=False)
        self.assertEqual(self.invoke('report')['rounds'], 0)

    def test_retry_requires_new_critic_and_candidate(self):
        self.row.update(value=1, verdict='revise', integration=None, integration_result='unknown')
        self.invoke('add', self.row)
        self.invoke('add', dict(self.row, critic='fresh'), ok=False)
        self.invoke('add', dict(self.row, candidate='other'), ok=False)
        for i in range(2):
            result = self.invoke('add', dict(self.row, candidate=str(i), critic='critic'+str(i),
                                              evidence=self.new_evidence(str(i))))
        self.assertEqual(result['status'], 'plateau')
        self.assertEqual(result['remaining_minutes'], 15)

    def test_timeout_is_preserved(self):
        self.row.update(value=1, verdict='revise', minutes=31)
        self.assertEqual(self.invoke('add', self.row)['status'], 'budget-stop')
        self.assertEqual(self.invoke('report')['remaining_minutes'], 0)
        self.invoke('add', dict(self.row, candidate='after'), ok=False)

    def test_resume_after_block_with_lower_target(self):
        self.folder = self.folder.parent / 'second'
        self.invoke('init', dict(self.spec, direction='min', metric='retries', target=1))
        (self.folder / 'observations.txt').write_text('retry counts')
        blocked = dict(self.row, value=None, evidence=self.new_evidence('blocked'), integration=None, integration_result='unknown', critic=None,
                       verdict='blocked', results=dict(identity='unknown', restore='unknown'))
        self.assertEqual(self.invoke('add', blocked)['status'], 'blocked')
        self.invoke('add', self.row, ok=False)
        result = self.invoke('add', dict(self.row, value=1))
        self.assertEqual((result['status'], result['remaining_minutes']), ('passed', 20))

    def test_nonfinite_or_malformed_input(self):
        self.invoke('add', dict(self.row, value=1e999), ok=False)
        self.invoke('add', dict(self.row, results=['pass']), ok=False)
        self.invoke('add', dict(self.row, candidate=' '), ok=False)
        self.invoke('add', dict(self.row, minutes=-1), ok=False)

    def test_hard_stop(self):
        result = self.invoke('add', dict(self.row, verdict='hard-stop', minutes=45))
        self.assertEqual(result['status'], 'hard-stop')
        self.invoke('add', self.row, ok=False)

    def test_baseline_cannot_be_skipped(self):
        self.invoke('add', dict(self.row, candidate='candidate-first'), ok=False)
        self.assertEqual(self.invoke('report')['rounds'], 0)

    def test_late_result_and_blocked_measurement(self):
        self.invoke('add', dict(self.row, verdict='blocked', integration=None, integration_result='unknown',
                                evidence=self.new_evidence('partial')))
        report = self.invoke('report')
        self.assertEqual(report['last_observed'], 3)
        self.assertIsNone(report['best_value'])
        result = self.invoke('add', dict(self.row, minutes=26, critic='fresh', integration='other'))
        self.assertEqual(result['status'], 'budget-stop')

    def new_evidence(self, content):
        file = self.folder / (content + '.txt')
        file.write_text(content)
        return [file.name]

    def test_replay_even_if_renamed(self):
        self.invoke('add', dict(self.row, verdict='revise', value=1))
        followup = dict(self.row, candidate='next', critic='fresh', integration='runner')
        self.invoke('add', dict(followup, evidence=self.new_evidence('3 of 3 restored')), ok=False)
        self.assertEqual(self.invoke('report')['rounds'], 1)
        result = self.invoke('add', dict(followup, evidence=self.new_evidence('fresh review')))
        self.assertEqual(result['status'], 'passed')

    def test_stop_an_existing_attempt(self):
        self.invoke('add', dict(self.row, verdict='revise', value=1))
        stop = dict(self.row, verdict='hard-stop', next_action='Withdraw access')
        self.assertEqual(self.invoke('add', stop)['status'], 'hard-stop')
        self.assertEqual(self.invoke('report')['best_value'], 1)
        self.invoke('add', stop, ok=False)

    def test_exact_fractional_budget(self):
        self.folder = self.folder.parent / 'fraction'
        self.invoke('init', dict(self.spec, budget_minutes=1))
        self.invoke('add', dict(self.row, verdict='revise', value=1, minutes=0.8,
                                evidence=self.new_evidence('start')))
        result = self.invoke('add', dict(self.row, minutes=0.2, candidate='next', critic='fresh',
                                         integration='runner', evidence=self.new_evidence('end')))
        self.assertEqual(result['status'], 'passed')
        self.assertEqual(result['remaining_minutes'], 0)

    def test_frozen_bar(self):
        path = self.folder / 'run.json'
        path.write_text(path.read_text().replace('restored baskets', 'all baskets'))
        self.invoke('report', ok=False)


if __name__ == '__main__':
    unittest.main()
