import assert from 'node:assert/strict';
import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const require = createRequire(import.meta.url);
const rp = require('./request-profile.js');
const sql = readFileSync(join(here, '../sql/bug02-job-link-no-overwrite.sql'), 'utf8');

const saved = { contact_name: 'Pat Example', phone: '555-0101', email: 'pat@example.com', address: '100 Sample Pkwy' };

test('a connected card is not updated from a job request', () => {
  const info = Object.assign({ profile_save: 'locked' }, saved);
  assert.equal(rp.shouldFillEmptyCard(info), false);
  assert.equal(rp.shouldPushProfileEdit(info), false);
  assert.deepEqual(rp.mergeCardContact(saved, { name: 'Someone Else', phone: '', email: 'new@example.com', address: '' }, 'locked'), {
    contact_name: 'Pat Example', phone: '555-0101', email: 'pat@example.com', address: '100 Sample Pkwy'
  });
});

test('before the SQL script, peek has no profile_save, so the page does not push', () => {
  const info = Object.assign({}, saved);
  assert.equal(info.profile_save, undefined);
  assert.equal(rp.shouldFillEmptyCard(info), false);
  assert.equal(rp.shouldPushProfileEdit({ contact_name: '' }), false);
});

test('a card that is not connected can be filled, and a later edit can update it', () => {
  assert.equal(rp.shouldFillEmptyCard({ profile_save: 'fill', contact_name: '' }), true);
  assert.equal(rp.shouldFillEmptyCard({ profile_save: 'fill', contact_name: '   ' }), true);
  assert.equal(rp.shouldFillEmptyCard({ profile_save: 'fill', contact_name: 'Pat Example' }), false);
  assert.equal(rp.shouldPushProfileEdit({ profile_save: 'fill', contact_name: 'Pat Example' }), true);
});

test('blank fields never wipe saved phone, email, or address', () => {
  const merged = rp.mergeCardContact(saved, { name: 'Sam Roe', phone: '  ', email: '', address: '' }, 'fill');
  assert.equal(merged.contact_name, 'Sam Roe');
  assert.equal(merged.phone, '555-0101');
  assert.equal(merged.email, 'pat@example.com');
  assert.equal(merged.address, '100 Sample Pkwy');
  const phoneOnly = rp.mergeCardContact(saved, { name: 'Sam Roe', phone: '555-0199', email: '', address: '' }, 'fill');
  assert.equal(phoneOnly.phone, '555-0199');
  assert.equal(phoneOnly.email, 'pat@example.com');
});

test('the job request keeps the submitted contact details, name and phone first', () => {
  const line = rp.requestedBy({ name: 'Jane Roe', phone: '555-0100', email: 'jane@example.com', address: '12 Main St, Anytown, WI' });
  assert.equal(line, 'Jane Roe · 555-0100 · jane@example.com · 12 Main St, Anytown, WI');
  assert.equal(rp.requestedBy({ name: 'Jane Roe', phone: '', email: '', address: '' }), 'Jane Roe');
  const long = rp.requestedBy({ name: 'Jane Roe', phone: '555-0100', email: 'jane@example.com', address: 'x'.repeat(800) });
  assert.ok(long.startsWith('Jane Roe · 555-0100 · jane@example.com · '));
  assert.equal(long.length, rp.REQUESTED_BY_MAX);
  assert.ok(long.slice(0, 200).includes('Jane Roe'));
  assert.ok(long.slice(0, 200).includes('555-0100'));
});

test('the SQL file tells Blake not to treat it as already run, and refuses a connected overwrite', () => {
  assert.match(sql, /NOT RUN - Blake runs this in the Supabase SQL editor/);
  assert.match(sql, /CREATE OR REPLACE FUNCTION public\.request_profile_save/);
  assert.match(sql, /link_status = 'active'/);
  assert.match(sql, /phone = coalesce\(v_phone, phone\)/);
  assert.match(sql, /email = coalesce\(v_email, email\)/);
  assert.match(sql, /address = coalesce\(v_address, address\)/);
  assert.match(sql, /profile_save/);
  assert.doesNotMatch(sql, /GRANT /);
});
