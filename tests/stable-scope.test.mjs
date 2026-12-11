import test from 'node:test'
import assert from 'node:assert/strict'
import {join, resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {resolveReference} from '../tools/reference.mjs'
import {experimentalSource} from '../tools/stable-scope.mjs'

const projectRoot=resolve(import.meta.dirname,'..')
const {root}=await resolveReference({projectRoot,referenceRoot:process.env.NM_REFERENCE_ROOT})
const {lex}=await import(pathToFileURL(join(root,'shaders/src/lang/lexer.js')))
for (const [source,expected] of [
  ['noise(1, seed: 2)', ['lang.mixedArguments']],
  ['noise(seed: 2, 1)', ['lang.mixedArguments']],
  ['randInt(1, 100, seed: 0)', ['lang.mixedArguments']],
  ['use(partName, scale: randInt(1, 9))', []],
  ['midi(1, mode: midiMode.velocity)', []],
  ['audio(audioBand.low, min: 0)', []],
  ['noise().write(o0, _id: "out")', []],
  ['noise3d().write3d(vol0, geo0, _id: "out")', []],
  ['noise(scaleX: rand(1, 2), scaleY: 2)', []],
  ['noise([1, 2], seed: 3)', ['lang.mixedArguments']],
  ['noise(seed: rand(1, 2), 3)', ['lang.mixedArguments']],
  ['noise(text: "camera(a, b: 3)") // noise(1, seed: 2)', []],
  ['noise().camera()', ['scene']],
  ['scene(mesh())', ['scene']],
  ['let x = {key: 1}', ['lang.objectLiteral']],
  ['if (true) { noise() }', []],
  ['noise(scaleX: () => 1 + 2, scaleY: 3)', []],
]) test(`qualification scope: ${source}`,()=>assert.deepEqual(experimentalSource(source,lex),expected))
