import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { copyFileSync, existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { pathToFileURL, fileURLToPath } from 'node:url'
import { resolveReference } from '../tools/reference.mjs'
import test from 'node:test'

const projectRoot = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const referenceRoot = (await resolveReference({ projectRoot })).root
const generatedRoot = join(projectRoot, 'noisemaker/catalog')
const run = (...args) => spawnSync(process.execPath, ['tools/import-catalog.mjs', ...args], {
  cwd: projectRoot,
  env: { ...process.env },
  encoding: 'utf8',
})

async function sourceDefinitions() {
  const base = join(referenceRoot, 'shaders/effects')
  const result = {}
  for (const namespace of readdirSync(base).sort()) {
    const nsDir = join(base, namespace)
    if (!statSync(nsDir).isDirectory()) continue
    for (const name of readdirSync(nsDir).sort()) {
      const jsonPath = join(nsDir, name, 'definition.json')
      if (existsSync(jsonPath)) {
        result[`${namespace}/${name}`] = JSON.parse(readFileSync(jsonPath, 'utf8'))
        continue
      }
      const path = join(nsDir, name, 'definition.js')
      if (!existsSync(path)) continue
      const exported = (await import(pathToFileURL(path).href)).default
      const instance = typeof exported === 'function' ? new exported() : exported
      result[`${namespace}/${name}`] = JSON.parse(JSON.stringify(instance))
    }
  }
  return result
}

test('generated catalog is fresh against the locked authority', () => {
  const result = run('--check')
  assert.equal(result.status, 0, result.stderr || result.stdout)
})

test('generated definitions preserve every upstream own data value', async () => {
  const actual = JSON.parse(readFileSync(join(generatedRoot, 'definitions.json'), 'utf8'))
  const expected = await sourceDefinitions()
  const authored = structuredClone(actual)
  for (const [id, definition] of Object.entries(authored)) {
    if (!Array.isArray(expected[id]?.passes) && expected[id]?.passes) {
      assert.ok(Array.isArray(definition.passes), `${id}: normalized passes must be an array`)
      const passes = Object.fromEntries(definition.passes.map(({ name, ...pass }) => {
        assert.equal(typeof name, 'string', `${id}: pass name must preserve its source key`)
        return [name, pass]
      }))
      assert.equal(Object.keys(passes).length, definition.passes.length, `${id}: duplicate pass name`)
      definition.passes = passes
    }
  }
  assert.deepEqual(authored, expected)
  assert.deepEqual(actual['synth/remap'].globals.zone0Tex.default, 'none')
})

test('inventory counts all shader stages and identifies feature owners', () => {
  const inventory = JSON.parse(readFileSync(join(generatedRoot, 'inventory.json'), 'utf8'))
  assert.deepEqual(inventory.counts.shaderExtensions, { frag: 8, glsl: 808, vert: 8 })
  assert.equal(inventory.counts.definitions, 403)
  assert.equal(inventory.sources.length, 824)
  assert.equal(inventory.effects['synth/remap'].features.uniformBlock, true)
  assert.equal(inventory.effects['filter/median'].features.halfPacking, true)
  assert.deepEqual(inventory.byFeature.halfPacking, ['filter/median'])
  assert.equal(inventory.effects['render/meshRender'].features.vertexId, true)
  assert.equal(inventory.effects['render/meshRender'].features.vertexTexelFetch, true)
  assert.equal(inventory.effects['points/lenia'].features.vertexPointSize, true)
  assert.equal(inventory.effects['synth3d/heightmap3d'].features.computePassType, true)
  assert.equal(inventory.effects['synth3d/heightmap3d'].features.computeConvention, false)
  assert.equal(inventory.effects['synth3d/heightmap3d'].features.nativeCompute, false)
  assert.equal(inventory.effects['synth/remap'].features.volumeTexture, false)
  assert.equal(inventory.portableRequirements.volumeTexture, true)
  assert.deepEqual(inventory.unownedSources, ['shaders/effects/filter/_shared/glsl/overlayBlend.glsl', 'shaders/shared/hash.glsl'])
})

test('freshness check rejects changed generated Lua without editing the catalog', () => {
  const temporaryRoot = mkdtempSync(join(tmpdir(), 'nm-catalog-check-'))
  try {
    for (const name of ['definitions.json', 'definitions.lua', 'inventory.json']) {
      copyFileSync(join(generatedRoot, name), join(temporaryRoot, name))
    }
    const path = join(temporaryRoot, 'definitions.lua')
    writeFileSync(path, `${readFileSync(path, 'utf8')}\n-- stale\n`)
    const result = run('--check', '--output-root', temporaryRoot)
    assert.notEqual(result.status, 0)
    assert.match(result.stderr, /definitions\.lua/)
  } finally {
    rmSync(temporaryRoot, { recursive: true, force: true })
  }
})

test('native compute, storage buffers, cube and integer samplers are rejected', async () => {
  const { shaderFeatures, rejectUnexpected } = await import('../tools/import-catalog.mjs')
  for (const [source, field] of [
    ['layout(local_size_x = 8) in; void main() {}', 'nativeCompute'],
    ['layout(std430) buffer Pixels { vec4 pixels[]; };', 'storageBuffer'],
    ['uniform samplerCube environment;', 'cubeSampler'],
    ['uniform isampler2D indices;', 'integerSampler'],
  ]) {
    const features = shaderFeatures(source, '.glsl')
    assert.equal(features[field], true, source)
    assert.throws(() => rejectUnexpected('synthetic/effect', features), new RegExp(field))
  }
  assert.equal(shaderFeatures('// uniform samplerCube example\nuniform sampler2D image;', '.glsl').cubeSampler, false)
  assert.equal(shaderFeatures('void main() { gl_Position = vec4(float(gl_VertexID)); gl_PointSize = 2.0; }', '.vert').vertexPointSize, true)
  assert.equal(shaderFeatures('uint bits = packHalf2x16(vec2(0.5));', '.glsl').halfPacking, true)
})

test('compute convention output mapping follows the WebGL2 reference', async () => {
  const { convertComputeConvention } = await import('../tools/import-catalog.mjs')
  assert.equal(convertComputeConvention({ type: 'compute', outputs: { color: 'surface' } }), null)
  assert.deepEqual(convertComputeConvention({ type: 'compute', storageTextures: { state: 'stateTex' } }).outputs, { state: 'stateTex' })
  assert.deepEqual(convertComputeConvention({ type: 'compute', storageTextures: { ignored: 'old' }, outputs: { outputBuffer: 'next', geo: 'normal' } }).outputs, { color: 'next', geo: 'normal' })
})

test('definition validation refuses values that JSON or Lua would silently change', async () => {
  const { requireData } = await import('../tools/import-catalog.mjs')
  assert.throws(() => requireData({ negativeZero: -0 }, 'fixture'), /negative zero/)
  assert.throws(() => requireData({ missing: undefined }, 'fixture'), /unsupported undefined/)
  const sparse = new Array(2)
  sparse[1] = 'value'
  assert.throws(() => requireData(sparse, 'fixture'), /sparse array/)
  const decorated = ['value']
  decorated.extra = true
  assert.throws(() => requireData(decorated, 'fixture'), /array properties/)
  const hiddenIndex = ['value']
  Object.defineProperty(hiddenIndex, '0', { enumerable: false })
  assert.throws(() => requireData(hiddenIndex, 'fixture'), /array properties/)
})

test('definition validation refuses non-finite, cyclic and exotic values at any depth', async () => {
  const { requireData } = await import('../tools/import-catalog.mjs')
  assert.throws(() => requireData({ depth: { list: [Number.NaN] } }, 'fixture'), /fixture\.depth\.list\.0: non-finite number/)
  assert.throws(() => requireData({ positive: Number.POSITIVE_INFINITY }, 'fixture'), /non-finite number/)
  assert.throws(() => requireData({ negative: Number.NEGATIVE_INFINITY }, 'fixture'), /non-finite number/)
  const cyclic = { pass: {} }
  cyclic.pass.self = cyclic
  assert.throws(() => requireData(cyclic, 'fixture'), /fixture\.pass\.self: cyclic definition data/)
  assert.throws(() => requireData({ at: new Date(0) }, 'fixture'), /unsupported Date/)
  assert.throws(() => requireData([new Map()], 'fixture'), /unsupported Map/)
  assert.throws(() => requireData({ count: 1n }, 'fixture'), /unsupported bigint/)
  assert.throws(() => requireData({ hook: () => {} }, 'fixture'), /unsupported function/)
  assert.throws(() => requireData([undefined], 'fixture'), /fixture\.0: unsupported undefined/)
  assert.throws(() => requireData(Object.defineProperty({}, 'hidden', { value: 1 }), 'fixture'), /non-enumerable properties/)
})

test('definition validation accepts values JSON and Lua preserve exactly', async () => {
  const { requireData } = await import('../tools/import-catalog.mjs')
  const shared = { value: 1 }
  assert.doesNotThrow(() => requireData({ first: shared, second: shared }, 'fixture'))
  assert.doesNotThrow(() => requireData(Object.assign(Object.create(null), { value: 1 }), 'fixture'))
  assert.doesNotThrow(() => requireData({ high: Number.MAX_VALUE, low: -Number.MIN_VALUE, zero: 0 }, 'fixture'))
  assert.doesNotThrow(() => requireData({ empty: [], missing: null, text: '' }, 'fixture'))
})

test('shader feature detection ignores commented code and gates vertex-only features by extension', async () => {
  const { shaderFeatures } = await import('../tools/import-catalog.mjs')
  const commented = shaderFeatures('/* uniform samplerCube env;\nlayout(std430) buffer Pixels { vec4 p[]; };\nlayout(local_size_x = 8) in; */\nuniform sampler2D image;', '.glsl')
  assert.deepEqual(commented, {
    uniformBlock: false, halfPacking: false, vertexId: false, vertexTexelFetch: false, vertexPointSize: false,
    volumeTexture: false, cubeSampler: false, integerSampler: false, nativeCompute: false, storageBuffer: false,
  })
  assert.equal(shaderFeatures('uniform sampler2D image; // uniform samplerCube env', '.glsl').cubeSampler, false)
  assert.equal(shaderFeatures('// gl_VertexID gl_PointSize texelFetch\nvoid main() {}', '.vert').vertexTexelFetch, false)
  const fragmentVertexTokens = shaderFeatures('void main() { int i = gl_VertexID; gl_PointSize = 1.0; texelFetch(t, ivec2(i), 0); }', '.frag')
  assert.equal(fragmentVertexTokens.vertexId, false)
  assert.equal(fragmentVertexTokens.vertexPointSize, false)
  assert.equal(fragmentVertexTokens.vertexTexelFetch, false)
  assert.equal(shaderFeatures('uniform usampler2D indices;', '.glsl').integerSampler, true)
  assert.equal(shaderFeatures('uniform samplerCubeShadow shadows;', '.glsl').cubeSampler, true)
  assert.equal(shaderFeatures('void main() { imageStore(target, ivec2(0), vec4(1)); }', '.glsl').storageBuffer, true)
  assert.equal(shaderFeatures('layout(local_size_x=8) in; void main() {}', '.glsl').nativeCompute, true)
  assert.equal(shaderFeatures('', '.comp').nativeCompute, true)
  assert.equal(shaderFeatures('', '.compute').nativeCompute, true)
})

test('unsupported capability rejection names the effect and the field', async () => {
  const { shaderFeatures, rejectUnexpected } = await import('../tools/import-catalog.mjs')
  assert.throws(() => rejectUnexpected('synth/effect', shaderFeatures('', '.comp')), /synth\/effect: unsupported catalog requirement nativeCompute/)
  assert.throws(() => rejectUnexpected('synth/effect', { cubeSampler: true }), /synth\/effect: unsupported catalog requirement cubeSampler/)
  assert.doesNotThrow(() => rejectUnexpected('synth/effect', { uniformBlock: true, volumeTexture: true, mrt: true, storageBuffer: false }))
})

test('compute convention keeps the pass untouched and substitutes only the missing outputs', async () => {
  const { convertComputeConvention } = await import('../tools/import-catalog.mjs')
  assert.deepEqual(convertComputeConvention({ type: 'compute', storageTextures: {} }).outputs, { color: 'outputTex' })
  assert.deepEqual(convertComputeConvention({ type: 'compute', outputs: { outputBuffer: 'next' } }).outputs, { color: 'next' })
  assert.equal(convertComputeConvention({ type: 'compute', outputs: { color: 'surface', geo: 'normal' } }), null)
  const pass = { type: 'compute', storageTextures: { state: 'stateTex' }, outputs: { outputBuffer: 'next', state: 'carried' } }
  const converted = convertComputeConvention(pass)
  assert.deepEqual(converted.outputs, { color: 'next', state: 'carried' })
  converted.outputs.state = 'mutated'
  assert.equal(pass.storageTextures.state, 'stateTex')
  assert.equal(pass.outputs.outputBuffer, 'next')
})

test('the command line refuses malformed or repeated options before reading the authority', () => {
  for (const args of [
    ['--unknown'],
    ['--output-root'],
    ['--output-root', '--check'],
    ['--check', '--check'],
    ['--output-root', '/tmp/first', '--output-root', '/tmp/second'],
  ]) {
    const result = run(...args)
    assert.equal(result.status, 1, args.join(' '))
    assert.match(result.stderr, /usage: node tools\/import-catalog\.mjs \[--check\] \[--output-root DIR\]/, args.join(' '))
  }
})

test('generated inventory agrees with the definitions it describes', () => {
  const definitions = JSON.parse(readFileSync(join(generatedRoot, 'definitions.json'), 'utf8'))
  const inventory = JSON.parse(readFileSync(join(generatedRoot, 'inventory.json'), 'utf8'))
  const ids = Object.keys(definitions)
  assert.deepEqual(Object.keys(inventory.effects), ids)
  assert.equal(inventory.counts.definitions, ids.length)
  assert.equal(inventory.counts.sources, inventory.sources.length)
  assert.equal(inventory.counts.computeTypePasses, ids.reduce((count, id) => count + (definitions[id].passes || []).filter(pass => pass.type === 'compute').length, 0))
  assert.equal(inventory.counts.webgl2ConversionPasses, ids.reduce((count, id) => count + inventory.effects[id].webgl2Conversions.length, 0))
  assert.equal(new Set(inventory.sources.map(source => source.path)).size, inventory.sources.length)
  assert.deepEqual(inventory.sources.map(source => source.path), [...inventory.sources.map(source => source.path)].sort())
  for (const source of inventory.sources) assert.match(source.sha256, /^[0-9a-f]{64}$/, source.path)
  for (const [id, effect] of Object.entries(inventory.effects)) {
    assert.equal(effect.sources.length, inventory.sources.filter(source => source.effect === id).length, id)
    assert.ok(effect.definition.path.startsWith(`shaders/effects/${id}/`), id)
    for (const listed of Object.entries(inventory.byFeature).filter(([, owners]) => owners.includes(id))) {
      assert.equal(effect.features[listed[0]], true, `${id}: ${listed[0]}`)
    }
  }
  for (const [feature, owners] of Object.entries(inventory.byFeature)) {
    for (const id of owners) assert.equal(inventory.effects[id].features[feature], true, `${id}: ${feature}`)
  }
  const header = `-- Generated from ${inventory.authority.commit}; run node tools/import-catalog.mjs to refresh.`
  assert.ok(readFileSync(join(generatedRoot, 'definitions.lua'), 'utf8').startsWith(header))
  for (const part of readdirSync(join(generatedRoot, 'definitions'))) {
    assert.ok(readFileSync(join(generatedRoot, 'definitions', part), 'utf8').startsWith(header), part)
  }
})
