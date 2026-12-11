// Stage math shared by the demo and the pipeline screen. The database test
// covers the same rules in sql/sales-pipeline-schedule.sql.
import { createRequire } from 'module';
import assert from 'assert';

const require = createRequire(import.meta.url);
const pipe = require('../contractor/sales-pipeline.js');

assert.strictEqual(pipe.stageOf('open', null), 'new_lead');
assert.strictEqual(pipe.stageOf('open', ''), 'new_lead');
assert.strictEqual(pipe.stageOf('open', '2026-12-08'), 'scheduled');
assert.strictEqual(pipe.stageOf('approved', null), 'approved');
assert.strictEqual(pipe.stageOf('sent_to_production', null), 'sent_to_production');
assert.strictEqual(pipe.stageOf(null, null), 'new_lead');
assert.strictEqual(pipe.stageOf('cancelled', null), 'cancelled');

const now = Date.parse('2026-12-08T18:00:00Z');
const daysAgo = n => new Date(now - n * 864e5).toISOString();
const jobs = [
  { id: 'lead', status: 'open', start_date: null, contract_amount: null, stage_changed_at: daysAgo(1) },
  { id: 'dated', status: 'open', start_date: '2026-12-10', contract_amount: 50, stage_changed_at: daysAgo(1) },
  { id: 'est', status: 'estimate_sent', contract_amount: 80, stage_changed_at: daysAgo(20), next_follow_up: '2026-12-01' },
  { id: 'fresh', status: 'estimate_sent', contract_amount: 10, stage_changed_at: daysAgo(2) },
  { id: 'won', status: 'approved', contract_amount: 40, won_at: daysAgo(1), stage_changed_at: daysAgo(1) },
  { id: 'ready', status: 'sent_to_production', contract_amount: 15, won_at: daysAgo(3), stage_changed_at: daysAgo(1) },
  { id: 'lost', status: 'lost', contract_amount: 10, lost_at: daysAgo(1), lost_reason: 'price', stage_changed_at: daysAgo(1) },
  { id: 'oldwin', status: 'approved', contract_amount: 999, won_at: '2026-11-02T12:00:00Z', stage_changed_at: '2026-11-02T12:00:00Z' },
  { id: 'done', status: 'complete', contract_amount: 5, stage_changed_at: daysAgo(30) }
];
const sum = pipe.summarize(jobs, now, 14);
assert.strictEqual(sum.header.open_count, 3);
assert.strictEqual(sum.header.open_amount, 90);
assert.strictEqual(sum.header.won_count, 2);
assert.strictEqual(sum.header.won_amount, 55);
assert.strictEqual(sum.header.lost_count, 1);
assert.strictEqual(sum.header.win_rate, 0.6667);
assert.strictEqual(sum.jobs.find(j => j.id === 'est').stale, true);
assert.strictEqual(sum.jobs.find(j => j.id === 'fresh').stale, false);
assert.strictEqual(sum.jobs.find(j => j.id === 'est').follow_up_overdue, true);
assert.strictEqual(sum.jobs.find(j => j.id === 'dated').stage, 'scheduled');
assert.strictEqual(sum.stages.find(s => s.key === 'approved').label, 'Won');
assert.strictEqual(sum.stages.find(s => s.key === 'sent_to_production').label, 'Ready to Schedule');

assert.deepStrictEqual(pipe.resolveRep('salesman', 'me', null), { rep: 'me' });
assert.deepStrictEqual(pipe.resolveRep('salesman', 'me', 'me'), { rep: 'me' });
assert.deepStrictEqual(pipe.resolveRep('salesman', 'me', 'other'), { error: 'rep_not_allowed' });
assert.deepStrictEqual(pipe.resolveRep('owner', 'me', 'other'), { rep: 'other' });
assert.deepStrictEqual(pipe.resolveRep('manager', 'me', null), { rep: 'me' });
assert.deepStrictEqual(pipe.resolveRep('guest', 'me', null), { error: 'not_allowed' });

console.log('sales-pipeline.mjs ok');
