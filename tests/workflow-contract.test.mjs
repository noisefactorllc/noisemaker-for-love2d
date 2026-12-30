// The 2.x branch's workflow contract.
//
// The test jobs run on every push to 2.x, and every release, notice or
// dispatch job runs only for main. A job runs only for main when its condition
// names refs/heads/main or a workflow_run head branch of main, or when every
// trigger of its workflow is a schedule (which runs only from the default
// branch) or a push or workflow_run filtered to main alone.
//
// Reads the YAML text: the repository has no YAML parser. A workflow whose
// triggers or jobs cannot be read is an error, never a vacuous pass, and job
// and trigger names that collide with Object members are read like any other.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

const WORKFLOWS = new URL('../.github/workflows/', import.meta.url);

// Workflows whose jobs are test jobs, and must run on every 2.x push.
const TEST_WORKFLOWS = ['ci.yml'];
// Workflows whose jobs release, notify or dispatch, and must run only for main.
const RELEASE_WORKFLOWS = ['export-kit.yml'];
// Manual-only 2.x export-kit dispatch jobs: never triggered by push, schedule,
// or workflow_run, gated on refs/heads/2.x + workflow_dispatch + ci.yml, and
// pinned to series=2.0.
const MANUAL_2X_DISPATCH_JOBS = {
  'export-kit.yml': ['dispatch-2x'],
};

const MAIN_ONLY_CONDITIONS = [
  /github\.ref\s*==\s*'refs\/heads\/main'/,
  /github\.event\.workflow_run\.head_branch\s*==\s*'main'/,
];

const unquote = (s) => s.replace(/^['"]+|['"]+$/g, '');

function partition(text, sep) {
  const at = text.indexOf(sep);
  return at < 0 ? [text, ''] : [text.slice(0, at), text.slice(at + sep.length)];
}

// raw without its trailing comment: the first '#' outside quotes that starts a
// word. A '#' inside '...' or "..." is content, however many apostrophes the
// comment after it holds.
function stripComment(raw) {
  let quote = '';
  for (let at = 0; at < raw.length; at++) {
    const char = raw[at];
    const startsWord = at === 0 || /[\s[{,:]/.test(raw[at - 1]);
    if (quote) {
      if (char === quote) {
        if (raw[at + 1] === quote) at++;
        else quote = '';
      } else if (char === '\\' && quote === '"') at++;
    } else if (char === '#' && startsWord) {
      return raw.slice(0, at);
    } else if ((char === "'" || char === '"') && startsWord) {
      quote = char;
    }
  }
  return raw;
}

// Each meaningful line as [indent, text], without full-line or trailing comments.
function readLines(base, name) {
  const lines = [];
  for (let raw of readFileSync(new URL(name, base), 'utf8').split(/\r?\n/)) {
    raw = stripComment(raw);
    if (raw.trim() && !raw.trimStart().startsWith('#')) {
      lines.push([raw.length - raw.replace(/^ +/, '').length, raw.trim()]);
    }
  }
  return lines;
}

// [key, value, index] for each key one level below lines[start].
function children(lines, start, indent) {
  const found = [];
  let child = null;
  for (let index = start + 1; index < lines.length; index++) {
    const [depth, text] = lines[index];
    if (depth <= indent) break;
    if (child === null) child = depth;
    if (depth === child && !text.startsWith('- ')) {
      const [key, value] = partition(text, ':');
      found.push([unquote(key.trim()), value.trim(), index]);
    }
  }
  return found;
}

// The scalar at lines[index]: inline, or a folded or literal block.
function block(lines, index) {
  const [depth, text] = lines[index];
  const value = partition(text, ':')[1].trim();
  if (!['>', '|'].includes(value.slice(0, 1))) return value;
  const parts = [];
  for (let later = index + 1; later < lines.length; later++) {
    if (lines[later][0] <= depth) break;
    parts.push(lines[later][1]);
  }
  return parts.join(' ');
}

function top(lines, key) {
  const index = lines.findIndex(
    ([depth, text]) => depth === 0 && unquote(partition(text, ':')[0].trim()) === key,
  );
  if (index < 0) throw new assert.AssertionError({ message: `no top-level ${key}` });
  return index;
}

// A quoted or unquoted inline flow sequence, or [] when the value lists none.
function flow(value) {
  return value
    .replace(/^\s*\[/, '')
    .replace(/\]\s*$/, '')
    .split(',')
    .map((item) => unquote(item.trim()))
    .filter(Boolean);
}

// The sequence items below lines[child], one per line.
function items(lines, child) {
  const found = [];
  for (let later = child + 1; later < lines.length; later++) {
    const [depth, text] = lines[later];
    if (depth <= lines[child][0] && !text.startsWith('- ')) break;
    if (text.startsWith('- ')) found.push(unquote(text.slice(2).trim()));
  }
  return found;
}

// Each trigger mapped to the branches it positively names (null when the
// trigger names no filter at all, so it runs on every branch; [] when it names
// none positively, as with a branches-ignore filter alone) and to whether it
// names a tag filter. A tag push can be created from any branch, so a tag
// filter never confines a job to main.
function triggerFilters(base, name) {
  const lines = readLines(base, name);
  const start = top(lines, 'on');
  const inline = partition(lines[start][1], ':')[1].trim();
  const branches = Object.create(null);
  const tags = new Set();
  for (const [event, value, index] of children(lines, start, 0)) {
    // 'push: {branches: [main]}' is a flow mapping this reader cannot read;
    // reading it as a trigger with no branch filter would let a push that
    // never runs on 2.x look like it covers every branch.
    if (value) {
      throw new assert.AssertionError({
        message: `${name} triggers unreadable (${event}: ${value})`,
      });
    }
    let named = null;
    let ignore = false;
    let tag = false;
    for (const [key, childValue, child] of children(lines, index, lines[index][0])) {
      if (key === 'branches') {
        named = childValue.startsWith('[') ? flow(childValue) : items(lines, child);
      }
      if (key === 'branches-ignore') ignore = true;
      if (key === 'tags' || key === 'tags-ignore') tag = true;
    }
    // A named filter that excludes branches counts as naming none positively,
    // and a tag filter without a branches filter leaves the branches open to
    // every branch, since any branch can push a tag.
    if (ignore || (tag && named === null)) named = named ?? [];
    branches[event] = named;
    if (tag) tags.add(event);
  }
  if (!Object.keys(branches).length) {
    // 'on: push', a flow mapping or a sequence spell triggers this reader cannot
    // read; reporting none would make every job look main-only.
    throw new assert.AssertionError({
      message: `${name} triggers unreadable (on: ${inline || 'empty'})`,
    });
  }
  return { branches, tags };
}

// The branches each trigger positively names, ignoring tag filters.
function triggers(base, name) {
  return triggerFilters(base, name).branches;
}

// Each job mapped to its condition ('' when it has none).
function jobs(base, name) {
  const lines = readLines(base, name);
  const start = top(lines, 'jobs');
  const result = Object.create(null);
  for (const [job, value, index] of children(lines, start, 0)) {
    // 'qualify: {if: ..., runs-on: ...}', or that mapping on the line below, is
    // a body this reader cannot read. Recording it with no condition would let
    // a job that only runs for main look unconditional.
    const body = lines[index + 1];
    const flowBody = body && body[0] > lines[index][0] && body[1].startsWith('{');
    if (value || flowBody) {
      throw new assert.AssertionError({
        message: `${name} job ${job} unreadable (${value || body[1]})`,
      });
    }
    let condition = '';
    for (const [key, value, child] of children(lines, index, lines[index][0])) {
      if (key !== 'if') continue;
      // 'if:' with its value on an indented line below — a plain scalar, or a
      // '>-' or '|' indicator there — is valid YAML this reader places
      // nowhere, so it would read as no condition and let a main-only job look
      // unconditional.
      const below = lines[child + 1];
      if (!value && below && below[0] > lines[child][0]) {
        throw new assert.AssertionError({
          message: `${name} job ${job} unreadable (if: ${below[1]})`,
        });
      }
      condition = block(lines, child);
    }
    result[job] = condition;
  }
  if (!Object.keys(result).length) {
    throw new assert.AssertionError({ message: `no jobs read from ${name}` });
  }
  return result;
}

function runsOnlyForMain(base, name, condition) {
  // A condition with an alternative can hold outside main, so only the
  // triggers can make such a job main-only.
  if (
    !condition.includes('||') &&
    MAIN_ONLY_CONDITIONS.some((pattern) => pattern.test(condition))
  ) {
    return true;
  }
  const { branches, tags } = triggerFilters(base, name);
  for (const [event, named] of Object.entries(branches)) {
    if (event === 'schedule') continue;
    // A tag filter matches a tag push from any branch, so it never confines a
    // job to main even when the branch filter names main alone.
    if (tags.has(event)) return false;
    if (
      (event === 'push' || event === 'workflow_run') &&
      named?.length === 1 &&
      named[0] === 'main'
    ) {
      continue;
    }
    return false;
  }
  return true;
}

for (const name of TEST_WORKFLOWS) {
  test(`the test jobs of ${name} run on every 2.x push`, () => {
    const found = triggers(WORKFLOWS, name);
    // A push trigger with no branch filter runs on every branch.
    assert.ok(
      'push' in found && (found.push === null || found.push.includes('2.x')),
      `${name} does not run on a 2.x push`,
    );
    for (const [job, condition] of Object.entries(jobs(WORKFLOWS, name))) {
      assert.ok(
        !condition.includes('refs/heads/main') || condition.includes('refs/heads/2.x'),
        `${name} job ${job} runs only for main: ${condition}`,
      );
    }
  });
}

for (const name of RELEASE_WORKFLOWS) {
  test(`every release, notice or dispatch job of ${name} runs only for main`, () => {
    const manual2x = new Set(MANUAL_2X_DISPATCH_JOBS[name] ?? []);
    const found = Object.entries(jobs(WORKFLOWS, name)).filter(([job]) => !manual2x.has(job));
    assert.ok(found.length, `${name} has no main-only release jobs`);
    for (const [job, condition] of found) {
      assert.ok(
        runsOnlyForMain(WORKFLOWS, name, condition),
        `${name} job ${job} can run outside main`,
      );
    }
  });
}

test('manual 2.x export-kit dispatch jobs run only on 2.x workflow_dispatch', () => {
  for (const [name, jobNames] of Object.entries(MANUAL_2X_DISPATCH_JOBS)) {
    const found = jobs(WORKFLOWS, name);
    const text = readFileSync(new URL(name, WORKFLOWS), 'utf8');
    for (const job of jobNames) {
      assert.ok(job in found, `${name} has no job ${job}`);
      const cond = found[job];
      assert.ok(!cond.includes('||'), `${name} job ${job} condition has alternative: ${cond}`);
      assert.match(cond, /github\.event_name\s*==\s*'workflow_dispatch'/);
      assert.match(cond, /github\.ref\s*==\s*'refs\/heads\/2\.x'/);
      assert.ok(text.includes('ci.yml/runs'), `${name} job ${job} checks ci.yml gate runs`);
      assert.ok(text.includes('-f series=2.0'), `${name} job ${job} dispatches series 2.0`);
    }
  }
});

test('the contract reader finds every workflow trigger and job', () => {
  for (const name of [...TEST_WORKFLOWS, ...RELEASE_WORKFLOWS]) {
    assert.ok(Object.keys(triggers(WORKFLOWS, name)).length, `no triggers read from ${name}`);
    assert.ok(Object.keys(jobs(WORKFLOWS, name)).length, `no jobs read from ${name}`);
  }
  assert.ok('dispatch' in jobs(WORKFLOWS, 'export-kit.yml'));
  assert.ok('dispatch-2x' in jobs(WORKFLOWS, 'export-kit.yml'));
  assert.ok('qualify' in jobs(WORKFLOWS, 'ci.yml'));
  assert.ok('push' in triggers(WORKFLOWS, 'ci.yml'));
});

// Synthetic workflows, so the reader is exercised on shapes this repository does
// not contain and cannot pass a contract merely because it read nothing.
function fixture(t, files) {
  const dir = mkdtempSync(join(tmpdir(), 'nm-workflow-contract-'));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  for (const [name, body] of Object.entries(files)) writeFileSync(join(dir, name), body);
  return pathToFileURL(`${dir}/`);
}

const yaml = (...lines) => lines.join('\n') + '\n';

test('a job or trigger named like an Object member is read like any other', (t) => {
  const base = fixture(t, {
    'odd.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      '  __proto__:',
      "    if: github.ref == 'refs/heads/main'",
      '  constructor:',
      "    if: github.ref == 'refs/heads/2.x'",
      '  toString:',
      '    runs-on: ubuntu-latest',
    ),
  });
  const found = jobs(base, 'odd.yml');
  assert.deepEqual(Object.keys(found).sort(), ['__proto__', 'constructor', 'toString']);
  assert.equal(found.constructor, "github.ref == 'refs/heads/2.x'");
  assert.equal(found['__proto__'], "github.ref == 'refs/heads/main'");
  assert.equal(found.toString, '');
  assert.ok(runsOnlyForMain(base, 'odd.yml', found['__proto__']));
  assert.ok(!runsOnlyForMain(base, 'odd.yml', found.constructor));
  assert.ok(!runsOnlyForMain(base, 'odd.yml', found.toString));
  assert.equal(Object.getPrototypeOf(found), null);
});

test('an unreadable on: is an error, never a vacuous main-only verdict', (t) => {
  const base = fixture(t, {
    'scalar-on.yml': yaml('on: pull_request', 'jobs:', '  dispatch:', '    runs-on: x'),
    'flow-on.yml': yaml('on: {push: {branches: [main]}}', 'jobs:', '  dispatch:', '    runs-on: x'),
    'list-on.yml': yaml(
      'on:',
      '  - push',
      '  - workflow_dispatch',
      'jobs:',
      '  dispatch:',
      '    runs-on: x',
    ),
    'empty-on.yml': yaml('on:', 'jobs:', '  dispatch:', '    runs-on: x'),
    // A single event whose value is a flow mapping: reading it as a trigger
    // with no branch filter would pass the 2.x contract for a push that never
    // runs on 2.x.
    'flow-push.yml': yaml(
      'on:',
      '  push: {branches: [main]}',
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
    'flow-ignore.yml': yaml(
      'on:',
      '  push: {branches-ignore: [2.x]}',
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
    'flow-tags.yml': yaml('on:', "  push: {tags: ['v*']}", 'jobs:', '  qualify:', '    runs-on: x'),
  });
  for (const name of [
    'scalar-on.yml',
    'flow-on.yml',
    'list-on.yml',
    'empty-on.yml',
    'flow-push.yml',
    'flow-ignore.yml',
    'flow-tags.yml',
  ]) {
    assert.throws(() => triggers(base, name), /triggers unreadable/, name);
  }
});

test('a workflow with no readable jobs is an error, not an empty contract', (t) => {
  const base = fixture(t, {
    'no-jobs.yml': yaml('on:', '  push:', 'jobs: {}'),
    'no-jobs-key.yml': yaml('on:', '  push:', 'name: x'),
  });
  assert.throws(() => jobs(base, 'no-jobs.yml'), /no jobs read/, 'no-jobs.yml');
  assert.throws(() => jobs(base, 'no-jobs-key.yml'), /no top-level jobs/, 'no-jobs-key.yml');
});

test('a job body this reader cannot read is an error, never an unconditional job', (t) => {
  const base = fixture(t, {
    // The whole body is an inline flow mapping: recording it with no condition
    // would let a job gated on refs/heads/main pass the 2.x push contract.
    'flow-body.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      "  qualify: {if: github.ref == 'refs/heads/main', runs-on: ubuntu-latest}",
    ),
    // The same mapping on the line below reads no differently.
    'nested-flow-body.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      '  qualify:',
      "    {if: github.ref == 'refs/heads/main'}",
    ),
    // A block body beside it still reads: one unreadable job fails the file.
    'mixed.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      '  qualify:',
      '    runs-on: ubuntu-latest',
      '  release: {if: github.ref == \'refs/heads/main\'}',
    ),
    // 'if:' with its value on an indented line below: valid YAML this reader
    // places nowhere, so recording no condition would let a main-only job pass.
    'next-line-if.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      '  qualify:',
      '    if:',
      "      github.ref == 'refs/heads/main'",
      '    runs-on: ubuntu-latest',
    ),
    'next-line-folded-if.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      '  qualify:',
      '    if:',
      '      >-',
      "      github.ref == 'refs/heads/main'",
      '    runs-on: ubuntu-latest',
    ),
    'next-line-literal-if.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      '  qualify:',
      '    runs-on: ubuntu-latest',
      '  release:',
      '    if:',
      '      |-',
      "      github.event.workflow_run.head_branch == 'main'",
    ),
  });
  for (const name of [
    'flow-body.yml',
    'nested-flow-body.yml',
    'mixed.yml',
    'next-line-if.yml',
    'next-line-folded-if.yml',
    'next-line-literal-if.yml',
  ]) {
    assert.throws(() => jobs(base, name), /job \w+ unreadable/, name);
  }
  // An empty flow body names no job, so it is the no-jobs error, not a silent
  // empty contract.
  const empty = fixture(t, { 'empty-flow.yml': yaml('on:', '  push:', 'jobs: {}') });
  assert.throws(() => jobs(empty, 'empty-flow.yml'), /no jobs read/, 'empty-flow.yml');
});

test('a branches-ignore filter alone does not count as covering 2.x', (t) => {
  const base = fixture(t, {
    'ignore.yml': yaml(
      'on:',
      '  push:',
      '    branches-ignore: [2.x]',
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
    'both.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      '    branches-ignore: [wip]',
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
  });
  const ignored = triggers(base, 'ignore.yml');
  assert.deepEqual(ignored.push, []);
  assert.ok(!(ignored.push === null || ignored.push.includes('2.x')));
  assert.deepEqual(triggers(base, 'both.yml').push, ['main', '2.x']);
});

test('a push filtered to tags alone does not cover a 2.x branch push', (t) => {
  const base = fixture(t, {
    // Any branch can push a tag, so neither shape confines a job to a branch.
    'tags-only.yml': yaml(
      'on:',
      '  push:',
      "    tags: ['v*']",
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
    'tags-ignore-only.yml': yaml(
      'on:',
      '  push:',
      '    tags-ignore: [v1.*]',
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
    'tags-and-main.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main]',
      "    tags: ['v*']",
      'jobs:',
      '  release:',
      '    runs-on: x',
    ),
    // The same filter spelled as a block sequence reads the same way.
    'tags-block.yml': yaml(
      'on:',
      '  push:',
      '    branches:',
      '      - main',
      '    tags:',
      '      - v*',
      'jobs:',
      '  release:',
      '    runs-on: x',
    ),
    'tags-and-both-branches.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      "    tags: ['v*']",
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
    // A workflow_run filtered to a tag shape is not a main head branch either.
    'run-tags-only.yml': yaml(
      'on:',
      '  workflow_run:',
      '    workflows: [Native parity]',
      "    tags: ['v*']",
      'jobs:',
      '  release:',
      '    runs-on: x',
    ),
  });
  // No branch filter at all is the fail-open shape: it must not read as "every
  // branch", so the 2.x push contract fails and the main-only verdict does too.
  for (const name of ['tags-only.yml', 'tags-ignore-only.yml']) {
    const named = triggers(base, name).push;
    assert.deepEqual(named, [], name);
    assert.ok(!(named === null || named.includes('2.x')), name);
    assert.ok(!runsOnlyForMain(base, name, ''), name);
  }
  // A tag filter beside a main branch filter still admits a tag from any branch.
  assert.deepEqual(triggers(base, 'tags-and-main.yml').push, ['main']);
  assert.ok(!runsOnlyForMain(base, 'tags-and-main.yml', ''));
  assert.deepEqual(triggers(base, 'tags-block.yml').push, ['main']);
  assert.ok(!runsOnlyForMain(base, 'tags-block.yml', ''));
  // Beside both branches the branch filter still covers 2.x, but the job can
  // still run on a tag, so it is not main-only.
  assert.deepEqual(triggers(base, 'tags-and-both-branches.yml').push, ['main', '2.x']);
  assert.ok(!runsOnlyForMain(base, 'tags-and-both-branches.yml', ''));
  assert.ok(!runsOnlyForMain(base, 'run-tags-only.yml', ''));
});

test('only a main filter, an explicit main condition or a schedule is main-only', (t) => {
  const base = fixture(t, {
    'scheduled.yml': yaml(
      'on:',
      '  schedule:',
      "    - cron: '0 0 * * *'",
      'jobs:',
      '  release:',
      '    runs-on: x',
    ),
    'main-filter.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main]',
      '  schedule:',
      "    - cron: '0 0 * * *'",
      'jobs:',
      '  release:',
      '    runs-on: x',
    ),
    'both-branches.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main, 2.x]',
      'jobs:',
      '  release:',
      '    runs-on: x',
    ),
    'manual.yml': yaml('on:', '  workflow_dispatch:', 'jobs:', '  release:', '    runs-on: x'),
    'alternative.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main]',
      'jobs:',
      '  release:',
      '    if: >-',
      "      github.ref == 'refs/heads/main' ||",
      "      github.event_name == 'workflow_dispatch'",
    ),
    'alternative-dispatch.yml': yaml(
      'on:',
      '  workflow_dispatch:',
      'jobs:',
      '  release:',
      '    if: >-',
      "      github.ref == 'refs/heads/main' ||",
      "      github.event_name == 'workflow_dispatch'",
    ),
  });
  assert.ok(runsOnlyForMain(base, 'scheduled.yml', ''), 'schedule only');
  assert.ok(runsOnlyForMain(base, 'main-filter.yml', ''), 'schedule plus main push');
  assert.ok(!runsOnlyForMain(base, 'both-branches.yml', ''), 'push on 2.x too');
  assert.ok(!runsOnlyForMain(base, 'manual.yml', ''), 'dispatch on any branch');
  // A main push filter alone still confines the job to main, whatever the condition.
  assert.ok(runsOnlyForMain(base, 'alternative.yml', jobs(base, 'alternative.yml').release));
  // A condition with '||' never makes a job main-only on its own.
  assert.ok(
    !runsOnlyForMain(
      base,
      'alternative-dispatch.yml',
      jobs(base, 'alternative-dispatch.yml').release,
    ),
  );
  assert.ok(runsOnlyForMain(base, 'manual.yml', "github.ref == 'refs/heads/main'"));
});

test('trailing comments with quotes are stripped, quoted hashes are kept', (t) => {
  const base = fixture(t, {
    'flow-comment.yml': yaml(
      'on:',
      '  push:',
      "    branches: [main, 2.x]  # was '3.x' until the cut",
      'jobs:',
      '  qualify:',
      '    runs-on: x',
    ),
    'condition-comment.yml': yaml(
      'on:',
      '  workflow_dispatch:',
      'jobs:',
      '  release:',
      "    if: github.event_name == 'workflow_dispatch'  # not 'refs/heads/main'",
    ),
    'quoted-hash.yml': yaml(
      'on:',
      '  push:',
      '    branches: [main]',
      'jobs:',
      '  release:',
      "    if: 'github.ref == refs/heads/2.x # kept'",
    ),
  });
  // A comment holding a quote is removed, so the flow sequence still parses.
  assert.deepEqual(triggers(base, 'flow-comment.yml').push, ['main', '2.x']);
  assert.ok(!runsOnlyForMain(base, 'flow-comment.yml', ''));
  // Comment text after a condition is removed, so it cannot make a
  // workflow_dispatch job look main-only.
  const cond = jobs(base, 'condition-comment.yml').release;
  assert.equal(cond, "github.event_name == 'workflow_dispatch'");
  assert.ok(!runsOnlyForMain(base, 'condition-comment.yml', cond));
  // A '#' inside a quoted scalar is content, not a comment.
  assert.match(jobs(base, 'quoted-hash.yml').release, /# kept'$/);
});

test('the reader tolerates CRLF line endings and comment text in quotes', (t) => {
  const body = yaml(
    'on:',
    '  push:',
    "    branches: [main, 2.x]  # the 2.x line is tested",
    'jobs:',
    '  qualify:',
    '    if: github.ref == \'refs/heads/main\' || github.ref == \'refs/heads/2.x\' # both',
  );
  const base = fixture(t, {
    'crlf.yml': body.replace(/\n/g, '\r\n'),
    'lf.yml': body,
  });
  assert.deepEqual(triggers(base, 'crlf.yml'), triggers(base, 'lf.yml'));
  assert.deepEqual(jobs(base, 'crlf.yml'), jobs(base, 'lf.yml'));
  assert.deepEqual(triggers(base, 'lf.yml').push, ['main', '2.x']);
  assert.match(jobs(base, 'lf.yml').qualify, /'refs\/heads\/2\.x'$/);
});
