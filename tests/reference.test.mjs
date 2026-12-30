import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import { existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import test from 'node:test'

import {
  assertLockedReference,
  encodePortable,
  hashReferenceFiles,
  listReferenceSourceFiles,
  loadReferenceLock,
  resolveReference
} from '../tools/reference.mjs'
import { exportReference, loadCatalogEffect, validateManifest } from '../tools/export-reference.mjs'

const projectRoot = resolve(import.meta.dirname, '..')
const upstreamRoot = process.env.NM_REFERENCE_ROOT ? resolve(process.env.NM_REFERENCE_ROOT) : undefined

function git(root, ...args) {
  return execFileSync('git', args, { cwd: root, encoding: 'utf8' }).trim()
}

// Git for Windows installs with core.autocrlf=true; these checks run under it on every host.
async function withAutocrlf(fn) {
  const keys = ['GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0']
  const previous = keys.map(key => process.env[key])
  Object.assign(process.env, { GIT_CONFIG_COUNT: '1', GIT_CONFIG_KEY_0: 'core.autocrlf', GIT_CONFIG_VALUE_0: 'true' })
  try {
    return await fn()
  } finally {
    keys.forEach((key, index) => {
      if (previous[index] === undefined) delete process.env[key]
      else process.env[key] = previous[index]
    })
  }
}

async function fixtureRepository(fn) {
  const root = mkdtempSync(join(tmpdir(), 'love-reference-test-'))
  try {
    git(root, 'init', '-b', 'main')
    git(root, 'config', 'user.email', 'test@example.invalid')
    git(root, 'config', 'user.name', 'Reference test')
    mkdirSync(join(root, 'shaders', 'src'), { recursive: true })
    mkdirSync(join(root, 'shaders', 'effects', 'synth', 'solid'), { recursive: true })
    writeFileSync(join(root, 'shaders', 'src', 'compiler.js'), 'export const revision = 1\n')
    writeFileSync(join(root, 'shaders', 'effects', 'synth', 'solid', 'main.frag'), 'void main() {}\n')
    git(root, 'add', '.')
    git(root, 'commit', '-m', 'fixture')
    return await fn(root, git(root, 'rev-parse', 'HEAD'))
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

test('wrong locked commit is refused before reading reference source', () => fixtureRepository((root) => {
  assert.throws(() => assertLockedReference(root, { commit: '0'.repeat(40) }), /locked commit/i)
}))

test('dirty tracked source is refused even at the locked commit', () => fixtureRepository((root, commit) => {
  writeFileSync(join(root, 'shaders', 'src', 'compiler.js'), 'export const revision = 2\n')
  assert.throws(() => assertLockedReference(root, { commit }), /dirty/i)
}))

test('source inventory uses authority-relative paths and content hashes', () => fixtureRepository((root, commit) => {
  const files = listReferenceSourceFiles(root)
  assert.deepEqual(files, ['shaders/effects/synth/solid/main.frag', 'shaders/src/compiler.js'])
  const hashes = hashReferenceFiles(root, files)
  assert.equal(hashes['shaders/src/compiler.js'], createHash('sha256').update('export const revision = 1\n').digest('hex'))
  assert.equal(assertLockedReference(root, { commit }).revision, commit)
}))

test('fallback materializes the locked tree without a working checkout', async () => {
  await fixtureRepository(async (root) => {
    writeFileSync(join(root, 'package.json'), '{"type":"module"}\n')
    writeFileSync(join(root, 'LICENSE'), 'MIT License\nFixture copyright\n')
    mkdirSync(join(root, 'share'))
    writeFileSync(join(root, 'share', 'palettes.json'), '{"fixture":[1,2,3]}\n')
    git(root, 'add', 'package.json', 'LICENSE', 'share/palettes.json')
    git(root, 'commit', '-m', 'package metadata')
    const commit = git(root, 'rev-parse', 'HEAD')
    const project = mkdtempSync(join(tmpdir(), 'love-reference-lock-'))
    mkdirSync(join(project, 'parity'))
    const repository = 'https://github.com/example/reference-fallback'
    writeFileSync(join(project, 'parity', 'reference.json'), JSON.stringify({ repository, commit }))
    const keys = ['GIT_CONFIG_COUNT', 'GIT_CONFIG_KEY_0', 'GIT_CONFIG_VALUE_0', 'GIT_CONFIG_KEY_1', 'GIT_CONFIG_VALUE_1']
    const previous = keys.map(key => process.env[key])
    process.env.GIT_CONFIG_COUNT = '2'
    process.env.GIT_CONFIG_KEY_0 = `url.file://${root}.insteadOf`
    process.env.GIT_CONFIG_VALUE_0 = repository
    // Git for Windows installs with core.autocrlf=true. The materialized authority must
    // still hold the committed bytes.
    process.env.GIT_CONFIG_KEY_1 = 'core.autocrlf'
    process.env.GIT_CONFIG_VALUE_1 = 'true'
    try {
      const resolved = await resolveReference({ projectRoot: project, referenceRoot: '' })
      assert.equal(resolved.sourceIdentity.revision, commit)
      assert.equal(resolved.sourceIdentity.sourceSha256, assertLockedReference(root, { commit }).sourceSha256)
      assert.equal(existsSync(join(resolved.root, '.git')), false)
      assert.equal(readFileSync(join(resolved.root, 'LICENSE'), 'utf8'), readFileSync(join(root, 'LICENSE'), 'utf8'))
      assert.ok(resolved.sourceIdentity.files.LICENSE)
      assert.equal(readFileSync(join(resolved.root, 'share', 'palettes.json'), 'utf8'), '{"fixture":[1,2,3]}\n')
      assert.ok(resolved.sourceIdentity.files['share/palettes.json'])
      assert.equal(existsSync(join(resolved.root, '..', 'authority.git')), false)
      const again = await resolveReference({ projectRoot: project, referenceRoot: '' })
      assert.equal(again.root, resolved.root)
      writeFileSync(join(resolved.root, 'shaders', 'src', 'compiler.js'), 'export const revision = 2\n')
      await assert.rejects(resolveReference({ projectRoot: project, referenceRoot: '' }), /cached reference source changed/i)
      rmSync(resolve(resolved.root, '..'), { recursive: true, force: true })
    } finally {
      for (const [key, value] of keys.map((key, index) => [key, previous[index]])) {
        if (value === undefined) delete process.env[key]
        else process.env[key] = value
      }
      rmSync(project, { recursive: true, force: true })
    }
  })
})

test('reference lock rejects partial SHAs, non-GitHub URLs, and trailing whitespace', () => {
  const project = mkdtempSync(join(tmpdir(), 'love-reference-lock-'))
  try {
    mkdirSync(join(project, 'parity'))
    const lockPath = join(project, 'parity', 'reference.json')
    for (const lock of [
      { repository: 'https://github.com/example/reference', commit: 'a'.repeat(39) },
      { repository: 'https://github.com/example/reference', commit: 'a'.repeat(40) + '\n' },
      { repository: 'https://github.com/example/reference', commit: 'A'.repeat(40) },
      { repository: 'git@github.com:example/reference.git', commit: 'a'.repeat(40) },
      { repository: 'https://github.com/example/reference', commit: 'a'.repeat(40), extra: true }
    ]) {
      writeFileSync(lockPath, JSON.stringify(lock))
      if (lock.extra) {
        // Unknown keys are inert; the lock is still accepted when the required pair is valid.
        assert.equal(loadReferenceLock(project).commit, lock.commit)
        continue
      }
      assert.throws(() => loadReferenceLock(project), /Invalid reference lock/, JSON.stringify(lock))
    }
  } finally {
    rmSync(project, { recursive: true, force: true })
  }
})

test('portable encoding preserves maps, missing, non-finite values, and insertion order', () => {
  const encoded = encodePortable(new Map([['first', undefined], ['second', NaN], ['third', null]]))
  assert.deepEqual(encoded, {
    $type: 'map',
    entries: [
      ['first', { $type: 'undefined' }],
      ['second', { $type: 'number', value: 'NaN' }],
      ['third', null]
    ]
  })
  class Unsupported { constructor() { this.value = 1 } }
  assert.throws(() => encodePortable(new Unsupported()), /Unsupported portable object/)
})

test('portable encoding keeps sparse slots distinct from null and shares no cycle state', () => {
  const sparse = [undefined, , 'tail']
  const encoded = encodePortable(sparse)
  assert.equal(encoded.length, 3)
  assert.deepEqual(encoded[1], { $type: 'undefined' })
  assert.notDeepEqual(encoded[1], null)
  assert.notDeepEqual(encodePortable([null]), encoded)
  // A repeated reference is not a cycle and must encode twice.
  const shared = { value: 1 }
  assert.deepEqual(encodePortable([shared, shared]), [{ value: 1 }, { value: 1 }])
  const cyclic = {}
  cyclic.self = cyclic
  assert.throws(() => encodePortable(cyclic), /Circular reference value/)
  assert.throws(() => encodePortable([[[[cyclic]]]]), /Circular reference value/)
})

test('hashReferenceFiles refuses absolute, parent, missing, and symlinked authority paths', () => {
  fixtureRepository((root) => {
    assert.throws(() => hashReferenceFiles(root, ['/etc/passwd']), /Invalid authority-relative path/)
    assert.throws(() => hashReferenceFiles(root, ['shaders/../LICENSE']), /Invalid authority-relative path/)
    assert.throws(() => hashReferenceFiles(root, ['shaders/src/absent.js']), /Missing locked source/)
    symlinkSync('compiler.js', join(root, 'shaders', 'src', 'alias.js'))
    assert.throws(() => hashReferenceFiles(root, ['shaders/src/alias.js']), /Symlink authority source/)
    assert.equal(hashReferenceFiles(root, []).constructor, Object)
  })
})

test('reference export is deterministic and includes independent compiler stages', async () => {
  const lock = loadReferenceLock(projectRoot)
  const { sourceIdentity } = await resolveReference({ projectRoot, referenceRoot: upstreamRoot })
  assert.equal(sourceIdentity.revision, lock.commit)
  assert.equal(sourceIdentity.dirty, false)
  const manifest = JSON.parse(readFileSync(join(projectRoot, 'tests', 'fixtures', 'manifest.json'), 'utf8'))
  const first = await exportReference({ projectRoot, referenceRoot: upstreamRoot, manifest })
  const second = await exportReference({ projectRoot, referenceRoot: upstreamRoot, manifest })
  assert.deepEqual(first, second)
  assert.equal(first.authority.revision, lock.commit)
  assert.equal(first.cases.length, manifest.cases.length)
  assert.equal(first.normalizerVersion, 3)
  assert.equal(first.functionProbeStates.length, 4)
  const solid = first.cases.find(item => item.id === 'solid-red')
  assert.equal(solid.status, 'compiled')
  assert.equal(solid.stages.lex[0].type, 'SEARCH')
  assert.ok(solid.stages.parse)
  assert.ok(solid.stages.validate.plans.length)
  assert.ok(solid.stages.expand.passes.length)
  assert.equal(solid.stages.graph.source, manifest.cases.find(item => item.id === 'solid-red').source)
  assert.equal(solid.stages.graph.allocations.$type, 'map')
  assert.deepEqual(solid.capture, {
    width: 257, height: 129, backend: 'webgl2', target: 'o0',
    frame: 0, frames: 1, time: 0, deltaTime: 1 / 60, seed: 1, reset: true, inputs: []
  })
  assert.ok(first.sourceInventory.some(file => file.path === 'shaders/effects/synth/solid/definition.js'))
  assert.ok(first.sourceInventory.some(file => file.path === 'share/palettes.json'))
  assert.equal(first.cases.find(item => item.id === 'unknown-effect').refusal.stage, 'validate')
  assert.equal(first.cases.find(item => item.id === 'extra-positionals').stages.validate.diagnostics[0].code, 'S009')
  assert.equal(first.cases.find(item => item.id === 'read-chain-argument').refusal.diagnostics[0].code, 'S001')
  const elementIds = first.cases.find(item => item.id === 'element-ids')
  assert.equal(elementIds.status, 'compiled')
  assert.equal(elementIds.stages.validate.plans[0].chain[0].args._id, 'source_1')
  assert.ok(elementIds.stages.expand.passes.every(pass => !Object.hasOwn(pass.uniforms ?? {}, '_id')))
  const indexed = first.cases.find(item => item.id === 'let-indexed-slots').stages.validate.plans[0].chain[1].args
  assert.equal(indexed.alpha, 0.25)
  assert.equal(indexed.mode, 1)
  for (const [id, field, value] of [
    ['let-midi-channel', 'channel', 5], ['let-oscillator-max', 'max', 0.25],
    ['let-audio-band', 'band', 1], ['let-descriptor-binding-time', 'max', 0.25],
    ['let-midi-enum-channel', 'channel', 4], ['let-audio-enum-range', 'max', 1],
    ['let-oscillator-enum', 'oscType', 1], ['let-midi-controller', 'cc', 74],
    ['let-midi-nrpn', 'nrpn', 12], ['let-audio-channel', 'channel', 2],
    ['let-midi-zone', 'members', 5],
  ]) {
    const fixture = first.cases.find(item => item.id === id)
    assert.equal(fixture.status, 'compiled', id)
    assert.deepEqual(fixture.stages.validate.diagnostics, [], id)
    assert.equal(fixture.stages.validate.plans[0].chain[0].args.speed[field], value, id)
  }
  const zone = first.cases.find(item => item.id === 'let-midi-zone').stages.validate.plans[0].chain[0].args.speed
  assert.equal(zone.zone, 0)
  assert.ok(!Object.hasOwn(zone, 'channel'))
  for (const [id, channel, name] of [['let-midi-selector', 5, 'keyboard'], ['let-audio-selector', 2, 'microphone']]) {
    const fixture = first.cases.find(item => item.id === id)
    assert.equal(fixture.status, 'compiled', id)
    const descriptor = fixture.stages.validate.plans[0].chain[0].args.speed
    assert.equal(descriptor.channel, channel)
    assert.equal(descriptor.name, name)
    assert.equal(descriptor.id, 'input')
  }
  const unicode = first.cases.find(item => item.id === 'utf16-source')
  assert.equal(unicode.status, 'compiled')
  assert.equal(unicode.stages.lex.find(token => token.type === 'SEARCH').position.start, 6)
  const functionCase = first.cases.find(item => item.id === 'function-behavior')
  const octaveProbe = functionCase.stages.validate.plans[0].chain[0].args.octaves.fn
  assert.equal(octaveProbe.$type, 'functionProbe')
  // The locked integer function compiles through the seed-aware wrapper, which
  // holds the authored expression inside the evaluated state.
  assert.match(octaveProbe.source, /\(state\) => evaluate\(state, callSeed\)/)
  assert.deepEqual(octaveProbe.evaluations.map(item => item.status), ['returned', 'returned', 'returned', 'returned'])
  assert.notEqual(octaveProbe.evaluations[0].value, octaveProbe.evaluations[1].value)
})

test('missing locked effect is an exporter failure, not a DSL refusal', async () => {
  const manifest = {
    version: 1,
    cases: [{ id: 'missing-source', effects: ['synth/nonexistent'], source: 'search synth\nsolid()', capture: null }]
  }
  await assert.rejects(exportReference({ projectRoot, referenceRoot: upstreamRoot, manifest }), /Effect absent from locked manifest/)
})

test('CLI rejects unknown arguments instead of silently exporting', () => {
  assert.throws(() => execFileSync('node', ['tools/export-reference.mjs', '--unknown'], {
    cwd: projectRoot,
    env: { ...process.env, ...(upstreamRoot ? { NM_REFERENCE_ROOT: upstreamRoot } : {}) },
    stdio: 'pipe'
  }), /Usage: node tools\/export-reference\.mjs/)
})


test('explicit clean source is snapshotted before later checkout changes', () => fixtureRepository(async (root, commit) => {
  const project=mkdtempSync(join(tmpdir(),'love-reference-lock-'))
  try {
    mkdirSync(join(project,'parity'))
    writeFileSync(join(project,'parity/reference.json'),JSON.stringify({repository:'https://github.com/example/reference',commit}))
    // An LF checkout stays clean under core.autocrlf=true and must still be accepted.
    const snapshot=await withAutocrlf(()=>resolveReference({projectRoot:project,referenceRoot:root}))
    assert.notEqual(snapshot.root,root)
    const before=readFileSync(join(snapshot.root,'shaders/src/compiler.js'),'utf8')
    writeFileSync(join(root,'shaders/src/compiler.js'),'changed while a render runs')
    assert.equal(readFileSync(join(snapshot.root,'shaders/src/compiler.js'),'utf8'),before)
    await assert.rejects(resolveReference({projectRoot:project,referenceRoot:root}),/dirty/)
  } finally {rmSync(project,{recursive:true,force:true})}
}))

test('a checkout whose source list exceeds a Windows command line is snapshotted', () => fixtureRepository(async (root, commit) => {
  // The upstream source list is longer than the 32,767-character Windows command line.
  const dir = join(root, 'shaders', 'effects', 'synth', 'solid')
  for (let index = 0; index < 400; index++) writeFileSync(join(dir, `${'long_effect_program_name_'.repeat(4)}${index}.frag`), `// ${index}\n`)
  git(root, 'add', '.')
  git(root, 'commit', '-m', 'many sources')
  const head = git(root, 'rev-parse', 'HEAD')
  const project = mkdtempSync(join(tmpdir(), 'love-reference-lock-'))
  try {
    mkdirSync(join(project, 'parity'))
    writeFileSync(join(project, 'parity/reference.json'), JSON.stringify({ repository: 'https://github.com/example/reference', commit: head }))
    const files = listReferenceSourceFiles(root)
    assert.ok(files.join(' ').length > 32767)
    const snapshot = await resolveReference({ projectRoot: project, referenceRoot: root })
    assert.equal(Object.keys(snapshot.sourceIdentity.files).length, files.length)
    assert.equal(readFileSync(join(snapshot.root, 'shaders/effects/synth/solid', `${'long_effect_program_name_'.repeat(4)}399.frag`), 'utf8'), '// 399\n')
  } finally { rmSync(project, { recursive: true, force: true }) }
}))

test('a clean CRLF checkout of LF blobs keeps the committed source identity', () => fixtureRepository(async (root, commit) => {
  const lf = assertLockedReference(root, { commit })
  await withAutocrlf(() => {
    for (const path of Object.keys(lf.files)) {
      writeFileSync(join(root, path), readFileSync(join(root, path), 'utf8').replaceAll('\n', '\r\n'))
    }
    // Refresh the index as a checkout would. The blobs stay the committed LF blobs.
    git(root, 'add', '--all')
    assert.equal(git(root, 'diff', '--cached', '--name-only', commit), '')
    assert.equal(git(root, 'status', '--porcelain', '--untracked-files=all'), '')
    assert.ok(readFileSync(join(root, 'shaders/src/compiler.js'), 'utf8').includes('\r\n'))
    const crlf = assertLockedReference(root, { commit })
    assert.deepEqual(crlf.files, lf.files)
    assert.equal(crlf.sourceSha256, lf.sourceSha256)
  })
}))

test('shaders/shared files are tracked in source inventory and archived by resolveReference', () => fixtureRepository(async (root) => {
  mkdirSync(join(root, 'shaders', 'shared'), { recursive: true })
  writeFileSync(join(root, 'shaders', 'shared', 'hash.glsl'), 'uint nm_seed_u32(int s) { return uint(s); }\n')
  git(root, 'add', 'shaders/shared/hash.glsl')
  git(root, 'commit', '-m', 'add shared glsl')
  const commit = git(root, 'rev-parse', 'HEAD')
  const files = listReferenceSourceFiles(root)
  assert.ok(files.includes('shaders/shared/hash.glsl'))
  const project = mkdtempSync(join(tmpdir(), 'love-shared-lock-'))
  try {
    mkdirSync(join(project, 'parity'))
    writeFileSync(join(project, 'parity/reference.json'), JSON.stringify({ repository: 'https://github.com/example/reference', commit }))
    const snapshot = await resolveReference({ projectRoot: project, referenceRoot: root })
    assert.ok(snapshot.sourceIdentity.files['shaders/shared/hash.glsl'])
    assert.equal(
      readFileSync(join(snapshot.root, 'shaders/shared/hash.glsl'), 'utf8'),
      'uint nm_seed_u32(int s) { return uint(s); }\n'
    )
  } finally {
    rmSync(project, { recursive: true, force: true })
  }
}))

test('exporter refuses malformed fixture manifests before running any stage', () => {
  const base = { backend: 'webgl2', width: 8, height: 8, target: 'o0', frame: 0, frames: 1, time: 0, deltaTime: 0, seed: 1, reset: true, inputs: [] }
  const good = { version: 1, cases: [{ id: 'ok', effects: ['synth/solid'], source: '' }] }
  assert.doesNotThrow(() => validateManifest(good))
  assert.doesNotThrow(() => validateManifest({ version: 1, cases: [{ ...good.cases[0], capture: base }] }))
  for (const [label, manifest, pattern] of [
    ['version', { version: 2, cases: [] }, /manifest version/],
    ['no cases', { version: 1 }, /manifest version/],
    ['duplicate id', { version: 1, cases: [good.cases[0], good.cases[0]] }, /duplicate fixture id/],
    ['uppercase id', { version: 1, cases: [{ ...good.cases[0], id: 'Okay' }] }, /Invalid or duplicate fixture id/],
    ['leading dash id', { version: 1, cases: [{ ...good.cases[0], id: '-ok' }] }, /Invalid or duplicate fixture id/],
    ['unqualified effect', { version: 1, cases: [{ ...good.cases[0], effects: ['solid'] }] }, /Invalid effect id/],
    ['non-string source', { version: 1, cases: [{ ...good.cases[0], source: 1 }] }, /Invalid fixture source/],
    ['zero width', { version: 1, cases: [{ ...good.cases[0], capture: { ...base, width: 0 } }] }, /Invalid WebGL2 capture/],
    ['fractional height', { version: 1, cases: [{ ...good.cases[0], capture: { ...base, height: 1.5 } }] }, /Invalid WebGL2 capture/],
    ['target out of range', { version: 1, cases: [{ ...good.cases[0], capture: { ...base, target: 'o8' } }] }, /Invalid WebGL2 capture/],
    ['negative deltaTime', { version: 1, cases: [{ ...good.cases[0], capture: { ...base, deltaTime: -0.1 } }] }, /Invalid WebGL2 capture/],
    ['infinite seed', { version: 1, cases: [{ ...good.cases[0], capture: { ...base, seed: Infinity } }] }, /Invalid WebGL2 capture/],
    ['non-integer frames', { version: 1, cases: [{ ...good.cases[0], capture: { ...base, frames: 0 } }] }, /Invalid WebGL2 capture/]
  ]) {
    assert.throws(() => validateManifest(manifest), pattern, label)
  }
})

test('shared GLSL includes may not read outside the authority shaders tree', async () => {
  const base = mkdtempSync(join(tmpdir(), 'love-include-escape-'))
  const root = join(base, 'authority')
  try {
    mkdirSync(join(root, 'shaders', 'effects', 'synth', 'probe', 'glsl'), { recursive: true })
    writeFileSync(join(base, 'outside.glsl'), 'float leak() { return 1.0; }\n')
    writeFileSync(join(root, 'shaders', 'effects', 'synth', 'probe', 'glsl', 'probe.glsl'), '#include "../../../outside.glsl"\nvoid main() {}\n')
    mkdirSync(join(root, 'shaders', 'shared'))
    writeFileSync(join(root, 'shaders', 'shared', 'ok.glsl'), 'float fine() { return 2.0; }\n')
    const resolvePackageIncludes = ({ declaredIncludes, fileMap, stageEntries }) => ({
      expandedByStagePath: new Map(stageEntries.map(stage => [stage.stagePath, stage.source])),
      diagnostics: declaredIncludes.length > 4 ? [{ message: 'too many' }] : []
    })
    const reference = { portableIncludes: { resolvePackageIncludes } }
    const writeDefinition = includes => writeFileSync(
      join(root, 'shaders', 'effects', 'synth', 'probe', 'definition.json'),
      JSON.stringify({ format: 'noisemaker-portable-effect', version: 2, includes, passes: { main: { program: 'probe' } } })
    )
    for (const include of ['../outside.glsl', '../../outside.glsl', 'shared/../../outside.glsl', '/etc/passwd.glsl']) {
      writeDefinition([include])
      await assert.rejects(
        loadCatalogEffect(root, 'synth/probe', { glsl: { probe: 'combined' } }, reference),
        /Invalid shared GLSL include/,
        include
      )
    }
    writeDefinition(['shared/ok.glsl', 'shared/missing.glsl'])
    await assert.rejects(
      loadCatalogEffect(root, 'synth/probe', { glsl: { probe: 'combined' } }, reference),
      /Missing shared GLSL include synth\/probe: shaders\/shared\/missing\.glsl/
    )
    writeDefinition(['shared/ok.glsl'])
    const instance = await loadCatalogEffect(root, 'synth/probe', { glsl: { probe: 'combined' } }, reference)
    assert.match(instance.shaders.probe.glsl, /void main/)
  } finally {
    rmSync(base, { recursive: true, force: true })
  }
})

test('loadCatalogEffect normalizes Portable Effect v2 definition.json, composes capabilities, and expands shared GLSL includes', async () => {
  const root = mkdtempSync(join(tmpdir(), 'love-portable-effect-'))
  try {
    mkdirSync(join(root, 'shaders', 'effects', 'synth', 'probe', 'glsl'), { recursive: true })
    mkdirSync(join(root, 'shaders', 'shared'), { recursive: true })
    writeFileSync(join(root, 'shaders', 'shared', 'hash.glsl'), 'float helper() { return 1.0; }\n')
    writeFileSync(join(root, 'shaders', 'effects', 'synth', 'probe', 'glsl', 'probe.glsl'), '#include "shared/hash.glsl"\nvoid main() {}\n')
    writeFileSync(join(root, 'shaders', 'effects', 'synth', 'probe', 'definition.json'), JSON.stringify({
      format: 'noisemaker-portable-effect',
      version: 2,
      name: 'probe',
      namespace: 'synth',
      func: 'probe',
      includes: ['shared/hash.glsl', 'shared/hash.wgsl'],
      paramAliases: { oldAmt: 'amount' },
      capabilities: [{ id: 'noisemaker/program-camera', version: 1 }],
      passes: { main: { program: 'probe', inputs: {}, outputs: { fragColor: 'outputTex' } } }
    }))
    let attached = null
    class FakeEffect { constructor(fields) { Object.assign(this, fields) } }
    const seen = {}
    const fakeReference = {
      effect: { Effect: FakeEffect },
      portableDefinition: {
        normalizePortableDefinition(raw) {
          if (Object.prototype.hasOwnProperty.call(raw, 'paramAliases')) {
            return { definition: null, diagnostics: [{ message: "unknown field 'paramAliases'" }] }
          }
          if (raw.bad) return { definition: null, diagnostics: [{ message: 'bad field' }] }
          const { format: _f, version: _v, ...rest } = raw
          return {
            definition: { ...rest, passes: Object.entries(rest.passes).map(([name, pass]) => ({ name, ...pass })) },
            diagnostics: []
          }
        }
      },
      portableInstantiate: {
        composeCatalogCapabilities(normalized) {
          return {
            fields: { ...normalized, composedFlag: true },
            hooks: { _configOnInit: true },
            attach(effect) { attached = effect }
          }
        }
      },
      portableIncludes: {
        resolvePackageIncludes({ stageEntries, declaredIncludes, fileMap }) {
          seen.declaredIncludes = declaredIncludes
          seen.keys = [...fileMap.keys()]
          const shared = Buffer.from(fileMap.get('shared/hash.glsl')).toString('utf8')
          const expanded = new Map(stageEntries.map(s => [s.stagePath, s.source.replace('#include "shared/hash.glsl"', shared.trim())]))
          return { expandedByStagePath: expanded, diagnostics: [] }
        }
      }
    }
    const instance = await loadCatalogEffect(root, 'synth/probe', { glsl: { probe: 'combined' }, includes: ['shared/hash.glsl', 'shared/hash.wgsl'] }, fakeReference)
    assert.ok(instance instanceof FakeEffect)
    assert.equal(attached, instance)
    assert.equal(instance.composedFlag, true)
    assert.deepEqual(instance.paramAliases, { oldAmt: 'amount' })
    assert.deepEqual(seen.declaredIncludes, ['shared/hash.glsl'])
    assert.deepEqual(seen.keys, ['shared/hash.glsl'])
    assert.equal(instance.shaders.probe.glsl, 'float helper() { return 1.0; }\nvoid main() {}\n')

    // Missing shared include fails closed.
    rmSync(join(root, 'shaders', 'shared', 'hash.glsl'))
    await assert.rejects(
      loadCatalogEffect(root, 'synth/probe', { glsl: { probe: 'combined' }, includes: ['shared/hash.glsl'] }, fakeReference),
      /Missing shared GLSL include/
    )

    // Invalid portable definition fails closed.
    writeFileSync(join(root, 'shaders', 'effects', 'synth', 'probe', 'definition.json'), JSON.stringify({
      format: 'noisemaker-portable-effect', version: 2, bad: true, passes: {}
    }))
    await assert.rejects(
      loadCatalogEffect(root, 'synth/probe', { glsl: { probe: 'combined' } }, fakeReference),
      /Invalid portable definition.*bad field/
    )
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})
