import {execFileSync} from 'node:child_process'
import {mkdtempSync,readFileSync,writeFileSync,rmSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join,resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {isDeepStrictEqual} from 'node:util'
import {resolveReference} from './reference.mjs'
import {randomizeCases} from './random-cases.mjs'
const projectRoot=resolve(import.meta.dirname,'..')
const {root,sourceIdentity}=await resolveReference({projectRoot,referenceRoot:process.env.NM_REFERENCE_ROOT})
const {lex}=await import(pathToFileURL(join(root,'shaders/src/lang/lexer.js')))
const {parse}=await import(pathToFileURL(join(root,'shaders/src/lang/parser.js')))
const random=await import(pathToFileURL(join(root,'shaders/src/lang/randomize.js')))
const cases=randomizeCases(lex,parse)
function drawsOf(node){
 const rows=[],seen=new Set()
 function visit(value,path){
  if(!value||typeof value!=='object'||seen.has(value))return
  seen.add(value)
  if(value.type==='Random'&&Object.hasOwn(value,'_draw'))rows.push({path,fn:value.fn,u:value._draw})
  for(const[key,item]of Object.entries(value))if(key!=='loc'&&key!=='position')visit(item,path+'/'+key)
 }
 visit(node,'');return rows
}
const expected=JSON.parse(JSON.stringify(cases.map(item=>{
 if(Object.hasOwn(item,'sourceProbe'))return{sourceCallsRandom:random.sourceCallsRandom(item.sourceProbe)}
 const node=structuredClone(item.node)
 if(item.cycle)node.left=node
 const input=item.context,ctx={seed:input.seed,key:input.key,isShadowed:name=>input.shadowed?.includes(name)??false,
  ...(!input.noChoices?{choicesFor:()=>input.choices??['one','two','three']}:{})}
 const row={containsRandom:random.containsRandom(node)}
 try{row.value=random.resolveRandom(node,ctx);row.ok=true}catch(error){
  row.ok=false;row.error={message:error.message,code:error.code??null,loc:error.node?.loc??null,...(error.nonFinite?{nonFinite:true}:{})}
 }
 row.draws=drawsOf(node);return row
})))
const directory=mkdtempSync(join(tmpdir(),'nm-love-random-'))
try{
 const input=join(directory,'input.json'),output=join(directory,'output.json')
 writeFileSync(input,JSON.stringify(cases))
 execFileSync(process.env.LOVE_BIN||'love',['tests/compiler'],{cwd:projectRoot,
  env:{...process.env,NM_RANDOM_INPUT:input,NM_RANDOM_OUTPUT:output},stdio:'inherit'})
 const actual=JSON.parse(readFileSync(output,'utf8'))
 if(actual.length!==cases.length)throw Error('Random runner omitted a case')
 let errors=0
 for(let i=0;i<cases.length;i++)if(!isDeepStrictEqual(expected[i],actual[i])){
  errors++;console.error('RANDOM-MISMATCH '+JSON.stringify({name:cases[i].name,expected:expected[i],actual:actual[i]}))
 }
 console.log('RANDOM-DIFFERENTIAL '+JSON.stringify({reference:sourceIdentity.revision,cases:cases.length,errors}))
 if(errors)process.exitCode=1
}finally{rmSync(directory,{recursive:true,force:true})}
