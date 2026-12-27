'use strict';
// Starts a service without changing its code:
//   1. reads secrets from files and puts them where the app expects them
//   2. lets only one replica at a time run its migrations and seed data
//   3. starts the original src/index.js
const fs = require('node:fs');

const DIR = process.env.SECRETS_DIR || '/run/secrets';
const env = process.env;

function readSecret(name) {
  try {
    return fs.readFileSync(`${DIR}/${name}`, 'utf8').trim();
  } catch (err) {
    if (err.code === 'ENOENT') return undefined; // this service was not given that secret
    throw err; // for example EACCES: fail loudly
  }
}

for (const name of ['jwt_secret', 'internal_token', 'admin_password']) {
  const value = readSecret(name);
  if (value) env[name.toUpperCase()] = value;
}

const redisPassword = readSecret('redis_password');
if (redisPassword) {
  env.REDIS_URL = `redis://:${encodeURIComponent(redisPassword)}@${env.REDIS_HOST || 'redis'}:6379`;
}

const dbPassword = readSecret('db_password');
if (dbPassword) {
  env.DATABASE_URL = `postgres://app:${encodeURIComponent(dbPassword)}@${env.DB_HOST || 'postgres'}:5432/${env.DB_NAME}`;
}

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function connect(attempts = 60) {
  const { Client } = require('pg');
  for (let i = 1; ; i++) {
    const client = new Client({ connectionString: env.DATABASE_URL });
    client.on('error', () => {}); // losing the lock connection must not kill the app
    try {
      await client.connect();
      return client;
    } catch (err) {
      await client.end().catch(() => {});
      if (i === attempts) throw err;
      await sleep(1000);
    }
  }
}

async function main() {
  if (!dbPassword) return require('./src/index.js'); // the gateway has no database

  // Postgres holds this lock until the connection closes, even if we crash.
  const lock = await connect();
  await lock.query('SELECT pg_advisory_lock(1)');
  require('./src/index.js');

  // Healthy means migrations and seeding are finished: let the next replica in.
  for (let i = 0; i < 60; i++) {
    const ok = await fetch(`http://127.0.0.1:${env.PORT}/health`).then((r) => r.ok, () => false);
    if (ok) break;
    await sleep(500);
  }
  await lock.end();
}

main().catch((err) => {
  console.error('bootstrap failed:', err.message);
  process.exit(1);
});
