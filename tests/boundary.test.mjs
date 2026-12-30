import test from 'node:test'
import assert from 'node:assert/strict'
import {mkdtempSync,mkdirSync,readFileSync,rmSync,writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join,resolve} from 'node:path'
import {boundaryCases,boundedNumericParameters,numberLiteral,withCallArgument} from '../tools/boundary.mjs'

const root=resolve(import.meta.dirname,'..')
const definitions=JSON.parse(readFileSync(join(root,'noisemaker/catalog/definitions.json'),'utf8'))

test('the boundary family has a min and a max case for each bounded numeric catalog parameter',()=>{
 const expected=[]
 for(const [effect,definition] of Object.entries(definitions))for(const [name,spec] of Object.entries(definition.globals||{})){
  if(['float','int'].includes(spec.type)&&!spec.choices&&Number.isFinite(spec.min)&&Number.isFinite(spec.max))expected.push(effect+':'+name)
 }
 assert.ok(expected.length>0)
 assert.deepEqual(boundedNumericParameters(definitions).map(item=>item.effect+':'+item.name).sort(),expected.sort())
 const cases=boundaryCases(root,definitions)
 assert.equal(cases.length,2*expected.length)
 assert.equal(new Set(cases.map(item=>item.id)).size,cases.length)
 for(const item of cases){
  const spec=definitions[item.effect].globals[item.parameter]
  assert.equal(item.value,item.bound==='min'?spec.min:spec.max)
  assert.ok(item.source.includes(`${item.parameter}: ${numberLiteral(item.value)}`),item.id)
  const again=withCallArgument(item.source,definitions[item.effect].func,item.parameter,numberLiteral(item.value))
  assert.equal(again,item.source,item.id)
 }
})

test('boundary values replace or add one keyword argument on the first call',()=>{
 assert.equal(withCallArgument('noise(seed: 1).blur(radius: 4).write(o0)','blur','radius','0'),'noise(seed: 1).blur(radius: 0).write(o0)')
 assert.equal(withCallArgument('noise(seed: 1).blur().write(o0)','blur','radius','0.5'),'noise(seed: 1).blur(radius: 0.5).write(o0)')
 assert.equal(withCallArgument('solid().write(o0)','blur','radius','1'),null)
 assert.equal(numberLiteral(1e-7),'0.0000001')
 assert.equal(numberLiteral(-200),'-200')
})

test('a call mentioned in a comment or string is not the call that receives the boundary value',()=>{
 const lineComment='// blur(radius: 4) keeps the default\nblur(blurType: 1).write(o0)\n'
 assert.equal(withCallArgument(lineComment,'blur','radius','0'),'// blur(radius: 4) keeps the default\nblur(blurType: 1, radius: 0).write(o0)\n')
 const blockComment='/* blur(radius: 4) */ blur().write(o0)'
 assert.equal(withCallArgument(blockComment,'blur','radius','1'),'/* blur(radius: 4) */ blur(radius: 1).write(o0)')
 const inString='label(text: "blur(radius: 4)").blur().write(o0)'
 assert.equal(withCallArgument(inString,'blur','radius','2'),'label(text: "blur(radius: 4)").blur(radius: 2).write(o0)')
 assert.equal(withCallArgument('blur(url: "a\\"b(c)").write(o0)','blur','radius','3'),'blur(url: "a\\"b(c)", radius: 3).write(o0)')
})

test('a call written flush against a comment is still the call, and a string is never edited',()=>{
 assert.equal(withCallArgument('/* note */blur().write(o0)','blur','radius','1'),'/* note */blur(radius: 1).write(o0)')
 assert.equal(withCallArgument('/*c*/blur()','blur','radius','1'),'/*c*/blur(radius: 1)')
 assert.equal(withCallArgument('/* one\n   two */blur().write(o0)','blur','radius','2'),'/* one\n   two */blur(radius: 2).write(o0)')
 assert.equal(withCallArgument('//c\nblur()','blur','radius','3'),'//c\nblur(radius: 3)')
 assert.equal(withCallArgument('/*c*/"blur()".write(o0)','blur','radius','1'),null)
 assert.equal(withCallArgument('/* unterminated blur()','blur','radius','1'),null)
})

test('a comment between the call name and its parenthesis does not hide the call',()=>{
 assert.equal(withCallArgument('blur/*c*/(radius: 4).write(o0)','blur','radius','1'),'blur/*c*/(radius: 1).write(o0)')
 assert.equal(withCallArgument('blur /* a\n b */ (radius: 4)','blur','radius','1'),'blur /* a\n b */ (radius: 1)')
 assert.equal(withCallArgument('blur/*c*/()','blur','radius','1'),'blur/*c*/(radius: 1)')
})

test('a default program whose call follows a comment still yields its boundary cases',t=>{
 const projectRoot=mkdtempSync(join(tmpdir(),'boundary-'))
 t.after(()=>rmSync(projectRoot,{recursive:true,force:true}))
 mkdirSync(join(projectRoot,'parity','coverage'),{recursive:true})
 writeFileSync(join(projectRoot,'parity','coverage','tiles_x.dsl'),'/* note */blur().write(o0)')
 const cases=boundaryCases(projectRoot,{'tiles/x':{func:'blur',globals:{radius:{type:'float',min:0,max:8}}}})
 assert.deepEqual(cases.map(item=>item.source),['/* note */blur(radius: 0).write(o0)','/* note */blur(radius: 8).write(o0)'])
})

test('the call match is a whole identifier, not a suffix or prefix of another name',()=>{
 assert.equal(withCallArgument('noise1d().blur().write(o0)','blur','radius','2'),'noise1d().blur(radius: 2).write(o0)')
 assert.equal(withCallArgument('blur(radius: 1).sharpen(radius: 1)','sharpen','radius','9'),'blur(radius: 1).sharpen(radius: 9)')
 assert.equal(withCallArgument('myblur(radius: 1)','blur','radius','2'),null)
})

test('a multiline or template string is skipped as one literal, not scanned for calls',()=>{
 const template='label(text: `a ) b`).blur().write(o0)'
 assert.equal(withCallArgument(template,'blur','radius','2'),'label(text: `a ) b`).blur(radius: 2).write(o0)')
 const triple='label(text: """say "hi"\nblur(radius: 4)\n""").blur().write(o0)'
 assert.equal(withCallArgument(triple,'blur','radius','2'),'label(text: """say "hi"\nblur(radius: 4)\n""").blur(radius: 2).write(o0)')
 assert.equal(withCallArgument('label(text: """blur()""")','blur','radius','2'),null)
})

test('comments inside the argument list are dropped instead of splitting arguments',()=>{
 assert.equal(withCallArgument('blur(blurType: 1 // note\n).write(o0)','blur','radius','0'),'blur(blurType: 1, radius: 0).write(o0)')
 assert.equal(withCallArgument('blur(blurType: 1 /* ) or , */).write(o0)','blur','radius','0'),'blur(blurType: 1, radius: 0).write(o0)')
 assert.equal(withCallArgument('blur(blurType: 1, // note\n radius: 4).write(o0)','blur','radius','0'),'blur(blurType: 1, radius: 0).write(o0)')
})

test('a nested call keeps its own arguments when the outer call is targeted',()=>{
 assert.equal(withCallArgument('blur(kernel: solid(), radius: 4)','blur','radius','1'),'blur(kernel: solid(), radius: 1)')
 assert.equal(withCallArgument('blur(kernel: mix(radius: 2, 1), radius: 4)','blur','radius','1'),'blur(kernel: mix(radius: 2, 1), radius: 1)')
})

test('a call that cannot take the argument is rejected instead of silently skipped',()=>{
 assert.equal(withCallArgument('blur(radius: 4','blur','radius','1'),null)
 assert.equal(withCallArgument('blur(4)','blur','radius','1'),null)
 assert.equal(withCallArgument('blur(radius: 4, 0)','blur','radius','1'),null)
 assert.throws(()=>numberLiteral(Infinity),/not finite/)
 assert.throws(()=>numberLiteral(NaN),/not finite/)
})

test('exponent values expand to plain DSL literals that read back exactly',()=>{
 for(const value of [1e-7,1.5e-7,-2.5e-9,1e-21,1e21,0.1+0.2]){
  const literal=numberLiteral(value)
  assert.ok(!/e/i.test(literal),literal)
  assert.ok(/^-?\d+(\.\d+)?$/.test(literal),literal)
  assert.equal(Number(literal),value,literal)
 }
 assert.equal(numberLiteral(1e-7),'0.0000001')
 assert.equal(numberLiteral(1e21),'1000000000000000000000')
 assert.equal(numberLiteral(-2.5e-9),'-0.0000000025')
})
