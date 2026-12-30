#!/usr/bin/env node
import { existsSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

import { encodePortable, resolveReference } from './reference.mjs'
import {legacyReference} from './legacy-reference.mjs'

const NORMALIZER_VERSION = 3
const DEFAULT_PROJECT_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const FUNCTION_PROBE_STATES = [
  { time: 0, frame: 0, deltaTime: 0, seed: 1, mouse: [0, 0], resolution: [64, 64], a: 0,
    u1: 0, u2: 0.25, u3: 0.5, u4: 1, s1: -1, s2: 0, b1: false, b2: true, a1: 0.125, a2: 0.875,
    audio: { low: 0, mid: 0, high: 0, vol: 0, fft: [0, 0, 0], spectrum: [0, 0, 0] },
    midi: { key: 0, velocity: 0, gate: 0, clockCount: 0 }, audioLow: 0, midiKey: 0 },
  { time: 0.125, frame: 1, deltaTime: 1 / 60, seed: 7, mouse: [0.25, 0.75], resolution: [257, 129], a: 0.2,
    u1: 0.1, u2: 0.3, u3: 0.7, u4: 0.9, s1: -0.4, s2: 0.6, b1: true, b2: false, a1: 0.3, a2: 0.7,
    audio: { low: 0.1, mid: 0.4, high: 0.8, vol: 0.5, fft: [0.1, 0.4, 0.8], spectrum: [0.2, 0.6, 0.9] },
    midi: { key: 48, velocity: 64, gate: 1, clockCount: 12 }, audioLow: 0.1, midiKey: 48 },
  { time: 2.5, frame: 17, deltaTime: 0.125, seed: 42, mouse: [0.9, 0.1], resolution: [512, 256], a: 0.75,
    u1: 0.95, u2: 0.6, u3: 0.2, u4: 0.05, s1: 0.75, s2: -0.5, b1: false, b2: true, a1: 0.9, a2: 0.2,
    audio: { low: 0.9, mid: 0.25, high: 0.05, vol: 0.7, fft: [0.9, 0.25, 0.05], spectrum: [0.95, 0.5, 0.1] },
    midi: { key: 73, velocity: 112, gate: 1, clockCount: 97 }, audioLow: 0.9, midiKey: 73 },
  { time: 9.75, frame: 120, deltaTime: 1 / 30, seed: 0, mouse: [0.5, 0.5], resolution: [1920, 1080], a: 1,
    u1: 1, u2: 0.8, u3: 0.4, u4: 0, s1: 1, s2: -1, b1: true, b2: false, a1: 1, a2: 0,
    audio: { low: 0.35, mid: 0.65, high: 0.95, vol: 0.85, fft: [0.35, 0.65, 0.95], spectrum: [0.4, 0.7, 1] },
    midi: { key: 127, velocity: 127, gate: 0, clockCount: 384 }, audioLow: 0.35, midiKey: 127 }
]

function encodeStage(value) {
  if (typeof value === 'function') return {
    $type: 'functionProbe', source: String(value),
    evaluations: FUNCTION_PROBE_STATES.map(state => {
      try { return { status: 'returned', value: encodePortable(value(structuredClone(state))) } }
      catch (error) { return { status: 'threw', error: String(error) } }
    })
  }
  if (Array.isArray(value)) return value.map(encodeStage)
  if (value instanceof Map) return { $type: 'map', entries: [...value].map(([key, item]) => [encodeStage(key), encodeStage(item)]) }
  if (value instanceof Set) return { $type: 'set', values: [...value].map(encodeStage) }
  if (value && typeof value === 'object' && (Object.getPrototypeOf(value) === Object.prototype || Object.getPrototypeOf(value) === null)) {
    // Lua nil represents an absent optional descriptor field. JavaScript ASTs
    // and compiled descriptors carry own undefined fields; keep every defined
    // value, including null, and preserve undefined outside these optional fields.
    const selectorFields = value.type === 'Midi' ? new Set(['channel', 'name', 'id', 'cc', 'nrpn', 'zone', 'members'])
      : value.type === 'Audio' ? new Set(['channel', 'name', 'id']) : null
    return Object.fromEntries(Object.entries(value)
      .filter(([key, item]) => !(selectorFields?.has(key) && item === undefined))
      .map(([key, item]) => [key, encodeStage(item)]))
  }
  return encodePortable(value)
}

function loadModule(root, path) {
  return import(pathToFileURL(join(root, path)).href)
}

function stageError(error) {
  return encodePortable({
    code: error?.code ?? error?.name ?? 'ERR_REFERENCE',
    message: error?.message ?? String(error),
    diagnostics: error?.diagnostics,
    errors: error?.errors,
    diagnostic: error?.diagnostic
  })
}

export function validateManifest(manifest) {
  if (manifest?.version !== 1 || !Array.isArray(manifest.cases)) throw new Error('Invalid fixture manifest version or cases')
  const seen = new Set()
  for (const fixture of manifest.cases) {
    if (!/^[a-z0-9][a-z0-9-]*$/.test(fixture.id) || seen.has(fixture.id)) throw new Error(`Invalid or duplicate fixture id: ${fixture.id}`)
    seen.add(fixture.id)
    if (typeof fixture.source !== 'string' || !Array.isArray(fixture.effects)) throw new Error(`Invalid fixture source/effects: ${fixture.id}`)
    for (const effect of fixture.effects) {
      if (!/^[a-zA-Z0-9_-]+\/[a-zA-Z0-9_-]+$/.test(effect)) throw new Error(`Invalid effect id in ${fixture.id}: ${effect}`)
    }
    if (fixture.capture) {
      const capture = fixture.capture
      if (capture.backend !== 'webgl2' || !Number.isInteger(capture.width) || !Number.isInteger(capture.height) || capture.width < 1 || capture.height < 1 ||
          !/^o[0-7]$/.test(capture.target) || !Number.isInteger(capture.frame) || capture.frame < 0 || !Number.isInteger(capture.frames) || capture.frames < 1 ||
          !Number.isFinite(capture.time) || !Number.isFinite(capture.deltaTime) || capture.deltaTime < 0 || !Number.isFinite(capture.seed) ||
          typeof capture.reset !== 'boolean' || !Array.isArray(capture.inputs)) {
        throw new Error(`Invalid WebGL2 capture specification: ${fixture.id}`)
      }
    }
  }
}

function loadOptionalModule(root, path) {
  return existsSync(join(root, path)) ? loadModule(root, path) : Promise.resolve(null)
}

export async function loadCatalogEffect(root, effectId, entry, reference) {
  const jsonPath = join(root, 'shaders', 'effects', effectId, 'definition.json')
  let instance
  let rawIncludes = null
  if (existsSync(jsonPath)) {
    const raw = JSON.parse(readFileSync(jsonPath, 'utf8'))
    if (Array.isArray(raw?.includes)) rawIncludes = raw.includes
    let aliases
    if (raw && typeof raw === 'object' && !Array.isArray(raw) && Object.prototype.hasOwnProperty.call(raw, 'paramAliases')) {
      aliases = raw.paramAliases
      delete raw.paramAliases
    }
    let normalized
    const normalizePortableDefinition = reference.portableDefinition?.normalizePortableDefinition
    if (typeof normalizePortableDefinition === 'function') {
      const res = normalizePortableDefinition(raw)
      if (res.diagnostics?.length) {
        throw new Error(`Invalid portable definition ${effectId}: ${res.diagnostics.map(d => d.message).join('; ')}`)
      }
      normalized = res.definition
    } else {
      const passes = Array.isArray(raw.passes)
        ? raw.passes
        : (raw.passes && typeof raw.passes === 'object'
          ? Object.entries(raw.passes).map(([name, pass]) => (pass && typeof pass === 'object' && pass.name == null ? { name, ...pass } : pass))
          : [])
      normalized = { ...raw, passes }
    }
    if (aliases !== undefined) normalized.paramAliases = aliases
    const EffectCtor = reference.effect?.Effect
    const composeCatalogCapabilities = reference.portableInstantiate?.composeCatalogCapabilities
    if (typeof composeCatalogCapabilities === 'function' && typeof EffectCtor === 'function') {
      const composed = composeCatalogCapabilities(normalized)
      instance = new EffectCtor({ ...composed.fields, ...composed.hooks })
      composed.attach(instance)
    } else {
      instance = typeof EffectCtor === 'function' ? new EffectCtor(normalized) : normalized
    }
  } else {
    const { default: exported } = await loadModule(root, `shaders/effects/${effectId}/definition.js`)
    instance = typeof exported === 'function' ? new exported() : exported
  }
  if (!instance.shaders) instance.shaders = {}
  const stageEntries = []
  for (const [program, glsl] of Object.entries(entry.glsl || {})) {
    const shader = instance.shaders[program] ?? (instance.shaders[program] = {})
    const base = join(root, 'shaders', 'effects', effectId, 'glsl', program)
    if (glsl === 'combined') {
      const source = readFileSync(`${base}.glsl`, 'utf8')
      shader.glsl = source
      stageEntries.push({ stagePath: `glsl/${program}.glsl`, language: 'glsl', program, key: 'glsl', source })
    } else {
      if (glsl.v) {
        const source = readFileSync(`${base}.vert`, 'utf8')
        shader.vertex = source
        stageEntries.push({ stagePath: `glsl/${program}.vert`, language: 'glsl', program, key: 'vertex', source })
      }
      if (glsl.f) {
        const source = readFileSync(`${base}.frag`, 'utf8')
        shader.fragment = source
        stageEntries.push({ stagePath: `glsl/${program}.frag`, language: 'glsl', program, key: 'fragment', source })
      }
    }
  }
  const declared = Array.isArray(rawIncludes) ? rawIncludes : (Array.isArray(entry.includes) ? entry.includes : [])
  const glslIncludes = declared.filter(inc => typeof inc === 'string' && inc.endsWith('.glsl'))
  const resolvePackageIncludes = reference.portableIncludes?.resolvePackageIncludes
  if (glslIncludes.length > 0 && typeof resolvePackageIncludes === 'function') {
    const sharedFileMap = new Map()
    for (const inc of glslIncludes) {
      // Includes are authority-relative to shaders/. A definition must not read outside it.
      if (inc.startsWith('/') || inc.split('/').includes('..')) {
        throw new Error(`Invalid shared GLSL include ${effectId}: shaders/${inc}`)
      }
      const incPath = join(root, 'shaders', inc)
      if (!existsSync(incPath)) throw new Error(`Missing shared GLSL include ${effectId}: shaders/${inc}`)
      sharedFileMap.set(inc, new Uint8Array(readFileSync(incPath)))
    }
    const resolved = resolvePackageIncludes({ stageEntries, declaredIncludes: glslIncludes, fileMap: sharedFileMap })
    if (resolved.diagnostics?.length) {
      throw new Error(`GLSL include resolution failed for ${effectId}: ${resolved.diagnostics.map(d => d.message).join('; ')}`)
    }
    for (const stage of stageEntries) {
      instance.shaders[stage.program][stage.key] = resolved.expandedByStagePath.get(stage.stagePath)
    }
  }
  return instance
}

async function loadEffects(root, effectIds, reference) {
  const manifest = JSON.parse(readFileSync(join(root, 'shaders', 'effects', 'manifest.json'), 'utf8'))
  const { CanvasRenderer } = reference.canvas
  for (const effectId of effectIds) {
    const [namespace, name] = effectId.split('/')
    const entry = manifest[effectId]
    if (!entry) throw new Error(`Effect absent from locked manifest: ${effectId}`)
    const instance = await loadCatalogEffect(root, effectId, entry, reference)
    const effect = { namespace, name, instance }
    const choices = CanvasRenderer.prototype.registerEffectWithRuntime.call({}, effect)
    if (choices && Object.keys(choices).length) await reference.enums.mergeIntoEnums(choices)
    CanvasRenderer.prototype.registerStarterOpForEffect.call({}, effect)
  }
}

async function compilerModules(root) {
  const [lang, expander, resources, compiler, canvas, enums, stdEnums, effect, portableDefinition, portableInstantiate, portableIncludes] = await Promise.all([
    loadModule(root, 'shaders/src/lang/index.js'),
    loadModule(root, 'shaders/src/runtime/expander.js'),
    loadModule(root, 'shaders/src/runtime/resources.js'),
    loadModule(root, 'shaders/src/runtime/compiler.js'),
    loadModule(root, 'shaders/src/renderer/canvas.js'),
    loadModule(root, 'shaders/src/lang/enums.js'),
    loadModule(root, 'shaders/src/lang/std_enums.js'),
    loadOptionalModule(root, 'shaders/src/runtime/effect.js'),
    loadOptionalModule(root, 'shaders/src/portable/definition.js'),
    loadOptionalModule(root, 'shaders/src/portable/instantiate.js'),
    loadOptionalModule(root, 'shaders/src/portable/includes.js')
  ])
  await enums.mergeIntoEnums(stdEnums.stdEnums)
  const pragma=await loadModule(root,'shaders/src/runtime/shaders-pragma.js')
  return { lang, expander, resources, compiler, canvas, enums, effect, portableDefinition, portableInstantiate, portableIncludes, pragma, legacyEditions:new Map() }
}

async function exportCase(root, fixture, reference) {
  const result = { id: fixture.id, source: fixture.source, effects: [...fixture.effects], capture: fixture.capture ?? null, status: 'compiled', stages: {} }
  let stage = 'effect-loading'
  try {
    let edition
    if(fixture.qualification?.edition){
      const pin=fixture.qualification.edition
      edition=reference.legacyEditions.get(pin.version)
      if(!edition){
        const legacy=legacyReference(pin.version)
        if(legacy.revision!==pin.revision)throw Error('Legacy fixture revision mismatch')
        edition=reference.pragma.createLegacyEdition(pin.version,{kind:'host-provider'})
        const manifest=JSON.parse(readFileSync(join(legacy.root,'shaders/effects/manifest.json'),'utf8'))
        edition.manifest=manifest
        reference.pragma.registerLegacyManifestStarterOps(edition)
        for(const[id,entry]of Object.entries(manifest)){
          const[namespace,name]=id.split('/')
          const instance=await loadCatalogEffect(legacy.root,id,entry,reference)
          reference.pragma.registerLegacyEffectInEdition(edition,{namespace,name,instance})
        }
        reference.legacyEditions.set(pin.version,edition)
      }
    }else await loadEffects(root, fixture.effects, reference)
    const exportStages=()=>{
    stage = 'lex'
    const tokens = reference.lang.lex(fixture.source)
    result.stages.lex = encodePortable(tokens.map(token => ({ ...token, position: token.position ?? null })))
    stage = 'parse'
    const ast = reference.lang.parse(tokens)
    result.stages.parse = encodePortable(ast)
    stage = 'validate'
    const validated = reference.lang.validate(ast)
    result.stages.validate = encodeStage(validated)
    if (validated.diagnostics?.some(item => item.severity === 'error')) {
      result.status = 'refused'
      result.refusal = { stage, diagnostics: encodePortable(validated.diagnostics) }
      return result
    }
    stage = 'expand'
    const expansion = reference.expander.expand(validated)
    result.stages.expand = encodeStage(expansion)
    if (expansion.errors?.length) {
      result.status = 'refused'
      result.refusal = { stage, errors: encodePortable(expansion.errors) }
      return result
    }
    stage = 'allocate'
    result.stages.allocate = encodePortable(reference.resources.allocateResources(expansion.passes))
    stage = 'graph'
    const graph = reference.compiler.compileGraph(fixture.source)
    if(edition)graph.shadersEdition=fixture.qualification.edition.version
    // Scene execution is outside this port's stable contract. Reject any active
    // scene data before omitting its inert schema defaults from comparison.
    if (graph._isScene !== false || graph.sceneIR !== null ||
        !graph.sceneVolumeAtlasScopes || Object.keys(graph.sceneVolumeAtlasScopes).length !== 0) {
      throw new Error('Experimental scene graph cannot be compared as a stable graph')
    }
    const { compiledAt: _compiledAt, _isScene, sceneIR, sceneVolumeAtlasScopes, ...semanticGraph } = graph
    result.stages.graph = encodeStage(semanticGraph)
    return result
    }
    return edition?reference.pragma.withLegacyEdition(edition,exportStages):exportStages()
  } catch (error) {
    if (stage === 'effect-loading' || !error?.diagnostic && !['ERR_COMPILATION_FAILED', 'ERR_EXPANSION_FAILED'].includes(error?.code) && !(error instanceof SyntaxError)) {
      throw new Error(`Reference export infrastructure failure in ${fixture.id} at ${stage}: ${error?.message ?? String(error)}`, { cause: error })
    }
    result.status = 'refused'
    result.refusal = { stage, error: stageError(error) }
    return result
  }
}

export async function exportReference({ projectRoot = DEFAULT_PROJECT_ROOT, referenceRoot, manifest } = {}) {
  const { root, lock, sourceIdentity } = await resolveReference({ projectRoot, referenceRoot })
  const fixtures = manifest ?? JSON.parse(readFileSync(join(projectRoot, 'tests', 'fixtures', 'manifest.json'), 'utf8'))
  validateManifest(fixtures)
  const reference = await compilerModules(root)
  const cases = []
  for (const fixture of fixtures.cases) cases.push(await exportCase(root, fixture, reference))
  return {
    schemaVersion: 1,
    normalizerVersion: NORMALIZER_VERSION,
    functionProbeStates: FUNCTION_PROBE_STATES,
    authority: { repository: lock.repository, revision: sourceIdentity.revision, dirty: sourceIdentity.dirty, sourceSha256: sourceIdentity.sourceSha256 },
    sourceInventory: Object.entries(sourceIdentity.files).map(([path, sha256]) => ({ path, sha256 })),
    cases
  }
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  const args = process.argv.slice(2)
  const outIndex = args.indexOf('--out')
  if ((outIndex === -1 && args.length !== 0) || (outIndex !== -1 && (!args[outIndex + 1] || outIndex !== 0 || args.length !== 2))) {
    throw new Error('Usage: node tools/export-reference.mjs [--out FILE]')
  }
  const output = `${JSON.stringify(await exportReference(), null, 2)}\n`
  if (outIndex === -1) process.stdout.write(output)
  else writeFileSync(resolve(args[outIndex + 1]), output)
}
