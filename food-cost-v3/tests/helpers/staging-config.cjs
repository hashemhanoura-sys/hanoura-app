'use strict';
// Configuration and safety guards for the Food Cost V3 integration tests.
// The tests must only ever talk to the separate STAGING Supabase project.

const PROD_PROJECT_REF = 'auudemajpdbbeykzuobd'; // production project: always refused

// Synthetic kitchens created by staging-seed.sql (unrelated to real kitchens).
const KITCHEN = {
  A: '00000000-0000-4000-8000-0000000000a1',
  B: '00000000-0000-4000-8000-0000000000b1',
  C: '00000000-0000-4000-8000-0000000000c1', // inactive
};

// usernames; the login email is <username>@hanoura.example.com
const ACCOUNTS = {
  chefA: 'fc3chef',
  cookA: 'fc3cook',
  chefB: 'fc3chefb',
  cookB: 'fc3cookb',
  chefC: 'fc3chefc',
  nomember: 'fc3nomember',
};

const emailFor = (username) => `${username}@hanoura.example.com`;

function decodeJwtPayload(token) {
  const parts = String(token).split('.');
  if (parts.length !== 3) return null;
  try {
    return JSON.parse(Buffer.from(parts[1].replace(/-/g, '+').replace(/_/g, '/'), 'base64').toString('utf8'));
  } catch {
    return null;
  }
}

function loadConfig(env = process.env) {
  const url = env.FC3_STAGING_URL;
  const key = env.FC3_STAGING_KEY;
  const password = env.FC3_TEST_PASSWORD;
  const missing = ['FC3_STAGING_URL', 'FC3_STAGING_KEY', 'FC3_TEST_PASSWORD'].filter((n) => !env[n]);
  if (missing.length) throw new Error(`Missing environment variables: ${missing.join(', ')}`);

  let u;
  try { u = new URL(url); } catch { throw new Error('FC3_STAGING_URL is not a valid URL'); }
  if (u.protocol !== 'https:') throw new Error('FC3_STAGING_URL must use https');
  if (u.hostname.toLowerCase().includes(PROD_PROJECT_REF)) {
    throw new Error('Refusing to run: FC3_STAGING_URL points at the PRODUCTION project');
  }

  if (/^sb_secret_/i.test(key)) {
    throw new Error('Refusing to run: FC3_STAGING_KEY is a secret key. Use the publishable (anon) key only');
  }
  const payload = decodeJwtPayload(key);
  if (payload) {
    if (payload.role && payload.role !== 'anon') {
      throw new Error(`Refusing to run: FC3_STAGING_KEY has role "${payload.role}". Use the anon/publishable key only`);
    }
    if (payload.ref === PROD_PROJECT_REF) {
      throw new Error('Refusing to run: FC3_STAGING_KEY belongs to the PRODUCTION project');
    }
    const hostRef = u.hostname.split('.')[0];
    if (payload.ref && hostRef && payload.ref !== hostRef) {
      throw new Error('Refusing to run: FC3_STAGING_KEY does not belong to the project in FC3_STAGING_URL');
    }
  }
  return { url: u.origin, key, password };
}

module.exports = { PROD_PROJECT_REF, KITCHEN, ACCOUNTS, emailFor, loadConfig };
