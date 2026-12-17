#!/usr/bin/env node
// Prints `scrypt$<salt>$<hash>` for INSIGHTS_ADMIN_PASSWORD_HASH.
// Reads the password from INSIGHTS_ADMIN_PASSWORD, never from argv (shell history).
import { randomBytes, scryptSync } from 'node:crypto';

const password = process.env.INSIGHTS_ADMIN_PASSWORD ?? '';
if (password.length < 12) {
  console.error('INSIGHTS_ADMIN_PASSWORD must be at least 12 characters');
  process.exit(2);
}
const salt = randomBytes(16);
const hash = scryptSync(password, salt, 64, { N: 16384, r: 8, p: 1 });
process.stdout.write(`scrypt$${salt.toString('hex')}$${hash.toString('hex')}\n`);
