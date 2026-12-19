/**
 * src/t/js/search-overlay.test.js — the client script, without a browser.
 *
 * public/javascripts/grepcpan.js touches the page in three places a user can
 * break: submit hides the content and shows the overlay; Back returns a cached
 * page that submit left hidden; the 's' shortcut must not steal Ctrl+S.
 *
 * No browser and no jsdom here, so the page is a stub with the handful of
 * methods the script calls, and the answer is the exit code:
 *
 *     node src/t/js/search-overlay.test.js
 */

const fs = require('fs');
const path = require('path');
const vm = require('vm');

const script = path.join(__dirname, '..', '..', 'public/javascripts/grepcpan.js');

const focused = [];
let submitted = 0;

const makeElement = (id) => ({
  id,
  value: '',
  placeholder: '',
  checked: false,
  hidden: false,
  style: {},
  setAttribute() {},
  addEventListener() {},
  closest() { return null; },
  querySelector() { return null; },
  focus() { focused.push(id); },
  submit() { submitted += 1; },
});

const elements = {};
const byId = (id) => (elements[id] ||= makeElement(id));

const documentHandlers = {};
const windowHandlers = {};
const context = vm.createContext({
  console,
  sessionStorage: { getItem: () => null, setItem() {}, removeItem() {} },
  requestAnimationFrame: (fn) => fn(),
  document: {
    getElementById: byId,
    querySelector: () => null,
    addEventListener: (type, fn) => (documentHandlers[type] ||= []).push(fn),
  },
  window: {
    addEventListener: (type, fn) => (windowHandlers[type] ||= []).push(fn),
    matchMedia: () => ({ matches: false }),
    location: { href: 'https://grep.metacpan.org/search?q=test', reload() {} },
  },
});

vm.runInContext(fs.readFileSync(script, 'utf8'), context, { filename: script });

const fire = (handlers, type, event) => (handlers[type] || []).forEach((fn) => fn(event));
const keydown = (event) => fire(documentHandlers, 'keydown', { preventDefault() {}, target: { tagName: 'BODY' }, ...event });

let failures = 0;
const test = (name, passed) => {
  console.log(`${passed ? 'ok' : 'not ok'} - ${name}`);
  if (!passed) failures += 1;
};

/* submit: the content goes away, the overlay comes up, the form navigates */
byId('search-form');
vm.runInContext('doGrepping()', context);
test('doGrepping hides the page', elements.firstcontainer.style.display === 'none');
test('doGrepping shows the overlay', elements.overlay.hidden === false);
test('doGrepping submits the form', submitted === 1);

/* Back / forward: the browser hands back the page submit left behind, so a
 * restored page has to undo it or it claims to be searching for ever. */
fire(windowHandlers, 'pageshow', { persisted: true });
test('a restored page shows its content again', elements.firstcontainer.style.display === '');
test('a restored page hides the overlay', elements.overlay.hidden === true);

/* The same event on a normal first load has nothing to undo. */
elements.firstcontainer.style.display = 'none';
elements.overlay.hidden = false;
fire(windowHandlers, 'pageshow', { persisted: false });
test('a first load leaves the page alone',
  elements.firstcontainer.style.display === 'none' && elements.overlay.hidden === false);
elements.firstcontainer.style.display = '';
elements.overlay.hidden = true;

/* 's' focuses the search box; a browser shortcut on the same key does not. */
keydown({ key: 's' });
test("'s' focuses the search box", focused.includes('search-input'));
focused.length = 0;
keydown({ key: 's', ctrlKey: true });
keydown({ key: 's', metaKey: true });
test('Ctrl+S and Cmd+S reach the browser', focused.length === 0);

console.log(`\n${failures ? `FAILED ${failures} of` : 'all'} checks`);
process.exit(failures ? 1 : 0);
