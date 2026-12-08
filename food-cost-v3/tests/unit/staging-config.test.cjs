'use strict';
// Unit tests for the safety guards that keep the integration tests off production.
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { loadConfig, PROD_PROJECT_REF, KITCHEN, ACCOUNTS, emailFor } = require('../helpers/staging-config.cjs');

const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const jwt = (payload) => `${b64({ alg: 'HS256', typ: 'JWT' })}.${b64(payload)}.signature`;
const STG = 'stagingref123456789';
const good = {
  FC3_STAGING_URL: `https://${STG}.supabase.co`,
  FC3_STAGING_KEY: jwt({ role: 'anon', ref: STG }),
  FC3_TEST_PASSWORD: 'x',
};

describe('loadConfig guards', () => {
  it('accepts a staging URL with an anon key', () => {
    const c = loadConfig(good);
    assert.equal(c.url, `https://${STG}.supabase.co`);
  });
  it('accepts a new-style publishable key', () => {
    assert.ok(loadConfig({ ...good, FC3_STAGING_KEY: 'sb_publishable_abc' }));
  });
  it('reports every missing variable', () => {
    assert.throws(() => loadConfig({}), /FC3_STAGING_URL, FC3_STAGING_KEY, FC3_TEST_PASSWORD/);
  });
  it('refuses the production project URL', () => {
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_URL: `https://${PROD_PROJECT_REF}.supabase.co` }), /PRODUCTION/);
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_URL: `https://${PROD_PROJECT_REF.toUpperCase()}.supabase.co` }), /PRODUCTION/);
  });
  it('refuses a key that belongs to production', () => {
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_KEY: jwt({ role: 'anon', ref: PROD_PROJECT_REF }) }), /PRODUCTION/);
  });
  it('refuses a key from a different project than the URL', () => {
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_KEY: jwt({ role: 'anon', ref: 'otherproject' }) }), /does not belong/);
  });
  it('refuses service_role and secret keys', () => {
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_KEY: jwt({ role: 'service_role', ref: STG }) }), /role "service_role"/);
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_KEY: 'sb_secret_abc' }), /secret key/);
  });
  it('refuses non-https and invalid URLs', () => {
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_URL: `http://${STG}.supabase.co` }), /https/);
    assert.throws(() => loadConfig({ ...good, FC3_STAGING_URL: 'not a url' }), /valid URL/);
  });
});

describe('fixtures constants', () => {
  it('uses synthetic kitchen ids and the V3-only accounts', () => {
    assert.deepEqual(Object.values(KITCHEN), [
      '00000000-0000-4000-8000-0000000000a1',
      '00000000-0000-4000-8000-0000000000b1',
      '00000000-0000-4000-8000-0000000000c1',
    ]);
    assert.deepEqual(Object.keys(ACCOUNTS).sort(), ['chefA', 'chefB', 'chefC', 'cookA', 'cookB', 'nomember']);
    assert.equal(emailFor('fc3chef'), 'fc3chef@hanoura.example.com');
  });
});
