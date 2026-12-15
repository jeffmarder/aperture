// Tests for the heuristic field detection. Run: node priv/driver/fields.test.mjs
import assert from 'node:assert/strict';
import { pickFields, pickPassword, pickUsername, pickSubmit } from './fields.mjs';

const inp = (o) => ({ tag: 'input', ...o });
const btn = (o) => ({ tag: 'button', ...o });

function test_single_page() {
  const els = [
    inp({ type: 'email', name: 'email', selector: '#email' }),
    inp({ type: 'password', name: 'password', selector: '#pw' }),
    btn({ type: 'submit', text: 'Sign in', selector: '#go' }),
  ];
  const f = pickFields(els);
  assert.equal(f.username.selector, '#email');
  assert.equal(f.password.selector, '#pw');
  assert.equal(f.submit.selector, '#go');
  assert.equal(f.confident, true);
}

function test_email_step_no_password() {
  // Step 1 of a multi-step login: email + a "Next" button, no password yet.
  const els = [
    inp({ type: 'text', name: 'identifier', autocomplete: 'username', selector: '#id' }),
    btn({ type: 'button', text: 'Next', selector: '#next' }),
  ];
  const f = pickFields(els);
  assert.equal(f.username.selector, '#id');
  assert.equal(f.password, null);
  assert.equal(f.submit.selector, '#next');
  assert.equal(f.confident, true); // username + submit, no password → a confident email step
}

function test_password_step() {
  // Step 2: just the password field + a "Sign in" button (email already submitted).
  const els = [
    inp({ type: 'password', name: 'Passwd', selector: '#Passwd' }),
    btn({ text: 'Sign in', selector: '#signin' }),
  ];
  const f = pickFields(els);
  assert.equal(f.password.selector, '#Passwd');
  assert.equal(f.submit.selector, '#signin');
  assert.equal(f.confident, true);
}

function test_username_by_name_no_type() {
  const els = [
    inp({ name: 'username', selector: '#u' }),       // no type → plain text
    inp({ type: 'password', name: 'pass', selector: '#p' }),
    btn({ text: 'Log In', selector: '#l' }),
  ];
  const f = pickFields(els);
  assert.equal(f.username.selector, '#u');
  assert.equal(f.submit.selector, '#l');
}

function test_ambiguous_falls_through() {
  // A weird page with no recognizable fields → not confident → broker uses the LLM.
  const els = [
    inp({ type: 'text', name: 'q', placeholder: 'Search', selector: '#q' }),
  ];
  const f = pickFields(els);
  assert.equal(f.password, null);
  assert.equal(f.submit, null);          // no button at all
  assert.equal(f.confident, false);      // → LLM fallback
}

function test_password_definitive_over_text() {
  const els = [
    inp({ type: 'text', name: 'first_name', selector: '#fn' }),
    inp({ type: 'text', name: 'user', selector: '#user' }),
    inp({ type: 'password', name: 'secret', selector: '#pw' }),
    btn({ type: 'submit', text: 'Continue', selector: '#c' }),
  ];
  const f = pickFields(els);
  assert.equal(f.password.selector, '#pw');
  assert.equal(f.username.selector, '#user'); // 'user' beats 'first_name'
}

const tests = Object.entries({ test_single_page, test_email_step_no_password, test_password_step,
  test_username_by_name_no_type, test_ambiguous_falls_through, test_password_definitive_over_text });
for (const [name, fn] of tests) { fn(); console.log('ok', name); }
console.log(`ALL ${tests.length} PASS`);
