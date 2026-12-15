// Heuristic login-field detection. Copied from Prism's login broker (see docs/lineage.md).
//
// Pure logic, no Playwright dependency, so it can be tested on its own. login.mjs scrapes the page into
// an array of element descriptors and asks this for the username, password and submit elements. Each
// may be null: the email page of a multi-step login has no password field yet.
//
// Element descriptor shape (what the page scraper provides):
//   { tag: 'input'|'button', type, name, id, autocomplete, placeholder, label, ariaLabel, text, selector }

const RX = {
  user: /user|email|e-mail|login|account|userid|signin/i,
  pass: /pass|pwd/i,
  submit: /sign\s?-?\s?in|log\s?-?\s?in|continue|next|submit|proceed|^go$|^ok$/i,
};

const NON_TEXT_INPUT = new Set(['hidden', 'submit', 'button', 'checkbox', 'radio', 'file', 'image', 'reset']);

function inputAttrs(el) {
  return [el.name, el.id, el.autocomplete, el.placeholder, el.label, el.ariaLabel]
    .filter(Boolean).join(' ').toLowerCase();
}
function buttonText(el) {
  return (el.text || el.label || el.ariaLabel || el.name || el.id || '').toLowerCase();
}

export function pickPassword(els) {
  // `type=password` is a definitive signal; first one wins.
  return els.find((e) => e.tag === 'input' && e.type === 'password') ?? null;
}

export function pickUsername(els, passwordEl) {
  const inputs = els.filter(
    (e) => e.tag === 'input' && e !== passwordEl && !NON_TEXT_INPUT.has(e.type),
  );
  // 1. an explicit email / username-autocomplete field
  let m = inputs.find((e) => e.type === 'email' || /^(email|username)$/.test(e.autocomplete || ''));
  if (m) return m;
  // 2. name/id/label that reads like a user/email field (and not a password one)
  m = inputs.find((e) => RX.user.test(inputAttrs(e)) && !RX.pass.test(inputAttrs(e)));
  if (m) return m;
  // 3. fall back to the first plain text-ish input
  return inputs.find((e) => ['text', 'email', 'tel', '', undefined].includes(e.type)) ?? null;
}

export function pickSubmit(els) {
  const buttons = els.filter(
    (e) => e.tag === 'button' || (e.tag === 'input' && (e.type === 'submit' || e.type === 'button')),
  );
  // 1. an explicit submit button
  let m = buttons.find((e) => e.type === 'submit');
  if (m) return m;
  // 2. text that reads like a login / continue button
  m = buttons.find((e) => RX.submit.test(buttonText(e)));
  if (m) return m;
  // 3. if there's exactly one button, it's the one
  return buttons.length === 1 ? buttons[0] : null;
}

/**
 * Best-guess login fields for the current page. `confident` is true when we found enough to act on this
 * step deterministically: a password field + a submit (the password step), OR a username field + a submit
 * with no password present (a username/email step). Otherwise the login stops.
 */
export function pickFields(els) {
  const password = pickPassword(els);
  const username = pickUsername(els, password);
  const submit = pickSubmit(els);
  const confident = Boolean(submit) && (Boolean(password) || Boolean(username));
  return { username, password, submit, confident };
}
