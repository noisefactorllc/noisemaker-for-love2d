// The parameter-boundary family: one `min` case and one `max` case for each bounded numeric
// parameter of the locked catalog (type float or int, numeric min and max, no choices). Each
// case is the effect's coverage default program, parity/coverage/<ns>_<func>.dsl, with the
// parameter set on the effect's first call, as the shared coverage generator sets a choice.
import {existsSync,readFileSync} from 'node:fs'
import {join} from 'node:path'

export function boundedNumericParameters(definitions){
 const parameters=[]
 for(const effect of Object.keys(definitions).sort())for(const [name,spec] of Object.entries(definitions[effect].globals||{})){
  if(spec.type!=='float'&&spec.type!=='int')continue
  if(spec.choices&&typeof spec.choices==='object')continue
  if(typeof spec.min!=='number'||typeof spec.max!=='number'||!Number.isFinite(spec.min)||!Number.isFinite(spec.max))continue
  parameters.push({effect,name,spec})
 }
 return parameters
}

// A DSL number literal without exponent notation. Exponent notation is expanded by moving the
// decimal point of the shortest round-tripping form, so large and very small values keep their
// digits instead of being rounded to 20 decimal places.
export function numberLiteral(value){
 if(!Number.isFinite(value))throw Error('Boundary value is not finite: '+value)
 const text=String(value)
 const exponent=/^(-?)(\d+)(?:\.(\d+))?e([+-]\d+)$/i.exec(text)
 if(!exponent)return text
 const [,sign,whole,fraction='',power]=exponent
 const digits=whole+fraction,point=whole.length+Number(power)
 if(point<=0)return `${sign}0.${'0'.repeat(-point)}${digits}`
 if(point>=digits.length)return sign+digits+'0'.repeat(point-digits.length)
 return `${sign}${digits.slice(0,point)}.${digits.slice(point)}`
}

// The index just past the string literal that starts at `start`, using the delimiters the DSL
// lexer accepts: '...', "...", `...` and """...""" (the last two may span lines). A single-line
// literal ends at a newline and an unterminated one at the end of the source.
function stringEnd(source,start){
 const quote=source[start]
 if(quote==='"'&&source.startsWith('"""',start)){
  const end=source.indexOf('"""',start+3)
  return end<0?source.length:end+3
 }
 for(let i=start+1;i<source.length;i++){
  if(source[i]==='\\')i++
  else if(source[i]===quote)return i+1
  else if(quote!=='`'&&source[i]==='\n')return i
 }
 return source.length
}

// The index just past the whitespace or comment that starts at `start`, so a caller can resume
// scanning there. Comments count as nothing, hence a call name written flush against `*/` is
// still a call, as it is for the DSL lexer which drops comments before parsing.
function skipBlank(source,start){
 let i=start
 for(;;){
  while(i<source.length&&/\s/.test(source[i]))i++
  if(source[i]==='/'&&source[i+1]==='/'){while(i<source.length&&source[i]!=='\n')i++;continue}
  if(source[i]==='/'&&source[i+1]==='*'){const end=source.indexOf('*/',i+2);i=end<0?source.length:end+2;continue}
  return i
 }
}

// The index of the `(` that opens the first call of `func`, skipping comments and string
// literals as the DSL lexer does, or -1. A regex over the raw text would place an argument in a
// comment or a string that merely mentions the call.
function callParenthesis(source,func){
 const part=character=>/[A-Za-z0-9_]/.test(character||'')
 for(let i=0;i<source.length;i++){
  const c=source[i]
  if(c==='/'&&source[i+1]==='/'){while(i<source.length&&source[i]!=='\n')i++;continue}
  if(c==='/'&&source[i+1]==='*'){const end=source.indexOf('*/',i+2);i=(end<0?source.length:end+2)-1;continue}
  if(c==='"'||c==="'"||c==='`'){i=stringEnd(source,i)-1;continue}
  if(part(source[i-1])||!source.startsWith(func,i)||part(source[i+func.length]))continue
  const cursor=skipBlank(source,i+func.length)
  if(source[cursor]==='(')return cursor
 }
 return -1
}

// The arguments of the call whose `(` is at `open`, and the index of its `)`, or null when the
// call is unterminated. Comments are dropped and string literals are kept as written, so a `)`
// or `,` inside either does not end the call or split an argument.
function callArguments(source,open){
 const items=[]
 let current='',depth=0
 for(let i=open+1;i<source.length;i++){
  const c=source[i]
  if(c==='/'&&source[i+1]==='/'){while(i<source.length&&source[i]!=='\n')i++;continue}
  if(c==='/'&&source[i+1]==='*'){const end=source.indexOf('*/',i+2);i=(end<0?source.length:end+2)-1;continue}
  if(c==='"'||c==="'"||c==='`'){const end=stringEnd(source,i);current+=source.slice(i,end);i=end-1;continue}
  if(c===')'&&depth===0)return {close:i,items:current.trim()?[...items,current]:items}
  if('([{'.includes(c))depth++
  else if(')]}'.includes(c))depth--
  if(c===','&&depth===0){items.push(current);current='';continue}
  current+=c
 }
 return null
}

// Insert or replace a keyword argument in the first call of `func`. Returns null when the call
// is missing or takes positional arguments.
export function withCallArgument(source,func,name,literal){
 const open=callParenthesis(source,func)
 if(open<0)return null
 const call=callArguments(source,open)
 if(!call)return null
 const kept=call.items.map(item=>item.trim()).filter(Boolean).filter(item=>!new RegExp(`^${name}\\s*:`).test(item))
 if(kept.some(item=>!/^[A-Za-z_][A-Za-z0-9_]*\s*:/.test(item)))return null
 return source.slice(0,open+1)+[...kept,`${name}: ${literal}`].join(', ')+source.slice(call.close)
}

export function boundaryCases(projectRoot,definitions){
 const cases=[]
 const added=join(projectRoot,'parity/coverage.json')
 const addedDefaults=existsSync(added)?JSON.parse(readFileSync(added,'utf8')):{}
 for(const {effect,name,spec} of boundedNumericParameters(definitions)){
  const stem=effect.replace('/','_')
  const path=join(projectRoot,'parity/coverage',stem+'.dsl')
  const base=existsSync(path)?readFileSync(path,'utf8'):addedDefaults[effect]
  if(typeof base!=='string')throw Error(`Missing coverage default program for ${effect}`)
  for(const [bound,value] of [['min',spec.min],['max',spec.max]]){
   const source=withCallArgument(base,definitions[effect].func,name,numberLiteral(value))
   if(!source)throw Error(`Cannot place ${name} in the coverage default program of ${effect}`)
   cases.push({id:`boundary-${stem}__${name}_${bound}`,effect,parameter:name,uniform:spec.uniform||name,bound,value,source})
  }
 }
 return cases
}
