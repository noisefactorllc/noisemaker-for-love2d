import test from 'node:test'
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import {existsSync,mkdtempSync,readFileSync,rmSync,writeFileSync} from 'node:fs'
import {tmpdir} from 'node:os'
import {join,resolve} from 'node:path'
import {pathToFileURL} from 'node:url'
import {parseParityArguments,selectParityCases} from '../tools/parity-args.mjs'

const root=resolve(import.meta.dirname,'..')
const cases=['coverage-synth_noise','coverage-synth_cell','programs-chain','timed-x-frame1'].map(id=>({id}))

test('case-ID arguments select only those cases',()=>{
 const args=parseParityArguments(['coverage-synth_noise','programs-chain'])
 assert.deepEqual(args.ids,['coverage-synth_noise','programs-chain'])
 assert.equal(args.tier,'all')
 const selected=selectParityCases(cases,args.ids)
 assert.deepEqual(selected.map(item=>item.id),['coverage-synth_noise','programs-chain'])
 assert.equal(selected.length,2)
})

test('an unknown case-ID argument is refused',()=>{
 assert.throws(()=>selectParityCases(cases,parseParityArguments(['coverage-no_such_case']).ids),/Unknown parity case coverage-no_such_case/)
 assert.throws(()=>selectParityCases(cases,parseParityArguments(['coverage-synth_noise','--bogus']).ids),/Unknown parity case --bogus/)
})

test('no arguments keep the full --tier all set',()=>{
 const args=parseParityArguments([])
 assert.deepEqual(args,{tier:'all',limit:Infinity,out:null,ids:null})
 assert.equal(selectParityCases(cases,args.ids),cases)
})

test('--ids, --tier, --limit and --out keep their behavior',()=>{
 assert.deepEqual(parseParityArguments(['--tier','coverage','--limit','3','--out','/tmp/x','--ids','coverage-synth_noise,coverage-synth_cell']),
  {tier:'coverage',limit:3,out:'/tmp/x',ids:['coverage-synth_noise','coverage-synth_cell']})
 assert.deepEqual(parseParityArguments(['--ids','coverage-synth_cell','programs-chain']).ids,['coverage-synth_cell','programs-chain'])
 assert.deepEqual(parseParityArguments(['--out','coverage-synth_noise']).ids,null)
 assert.throws(()=>parseParityArguments(['--tier']),/Missing value for --tier/)
 assert.throws(()=>selectParityCases(cases,parseParityArguments(['--ids','nope']).ids),/Unknown parity case nope/)
})

test('a --limit that is not a whole non-negative count is refused',()=>{
 // Number() would accept '3x' and '' as NaN, and a NaN limit slices the run down to no cases
 // at all, so the run would report success with nothing executed.
 for(const bad of ['3x','-1','1.5','-0',' 3','3 ','1e3','0x10','NaN','Infinity','9007199254740993'])
  assert.throws(()=>parseParityArguments(['--limit',bad]),/Invalid value for --limit: /,bad)
 assert.equal(parseParityArguments(['--limit','0']).limit,0)
 assert.equal(parseParityArguments(['--limit','007']).limit,7)
 assert.equal(parseParityArguments([]).limit,Infinity)
 // Only ASCII digits are accepted: a Unicode digit and a sign look numeric but are not the
 // documented syntax, and a trailing newline from a command substitution would otherwise pass.
 for(const bad of ['+3','٣','3\n','٣٣'])
  assert.throws(()=>parseParityArguments(['--limit',bad]),/Invalid value for --limit: /,JSON.stringify(bad))
 // The safe-integer bound is the last accepted value, and one past it is refused rather than
 // silently becoming a rounded slice bound.
 assert.equal(parseParityArguments(['--limit','9007199254740991']).limit,Number.MAX_SAFE_INTEGER)
 assert.throws(()=>parseParityArguments(['--limit','9007199254740992']),/Invalid value for --limit: /)
})

test('an empty option value counts as a missing value',()=>{
 // An unset shell variable expands to nothing, and an empty --out would resolve to the working
 // directory while an empty --ids would silently select no case at all.
 for(const option of ['--tier','--limit','--out','--ids']){
  assert.throws(()=>parseParityArguments([option,'']),new RegExp(`Missing value for ${option}`),option)
  assert.throws(()=>parseParityArguments([option]),new RegExp(`Missing value for ${option}`),option)
 }
 assert.throws(()=>parseParityArguments(['--tier','--limit','3']),/Missing value for --tier/)
 assert.throws(()=>parseParityArguments(['--ids','a','--out']),/Missing value for --out/)
 assert.throws(()=>parseParityArguments(['--out','--tier','coverage']),/Missing value for --out/)
 // A negative number is a case ID, not a missing option value.
 assert.deepEqual(parseParityArguments(['-1']).ids,['-1'])
})

test('repeated options keep the first value and IDs stay deduplicated in order',()=>{
 assert.equal(parseParityArguments(['--out','/tmp/a','--out','/tmp/b']).out,'/tmp/a')
 assert.equal(parseParityArguments(['--tier','coverage','--tier','all']).tier,'coverage')
 assert.deepEqual(parseParityArguments(['--ids','b,a,b','b','c']).ids,['b','a','c'])
 assert.deepEqual(parseParityArguments(['a','--ids','a']).ids,['a'])
 assert.deepEqual(parseParityArguments(['--ids','a,,b,']).ids,['a','b'])
 assert.deepEqual(parseParityArguments(['--ids',' a']).ids,[' a'])
})

test('whitespace-only --ids tokens are dropped instead of becoming case IDs',()=>{
 // 'a, ,b' is a paste artifact; a ' ' token can never name a case, so it must not turn a valid
 // selection into an "Unknown parity case  " failure.
 assert.deepEqual(parseParityArguments(['--ids','a, ,b']).ids,['a','b'])
 // Only tokens that are entirely whitespace are dropped; a padded ID keeps its bytes and is
 // still refused by name, so a typo cannot be silently repaired into a different case.
 assert.deepEqual(parseParityArguments(['--ids',' a ,\t,b']).ids,[' a ','b'])
 assert.throws(()=>selectParityCases(cases,parseParityArguments(['--ids',' a ']).ids),/Unknown parity case  a /)
 assert.equal(selectParityCases(cases,parseParityArguments(['--ids','coverage-synth_noise, ,programs-chain']).ids).length,2)
})

test('a --tier that names no case family is refused',()=>{
 // An unknown family would be read as a directory under parity/ only after the pinned authority
 // is fetched, so the run would spend the network round trip to report a missing directory.
 for(const bad of ['Coverage','all ','coverage/','','  ','programs,coverage','upstreams'])
  assert.throws(()=>parseParityArguments(['--tier',bad]),/Missing value for --tier|Invalid value for --tier: /,JSON.stringify(bad))
 for(const good of ['defaults','all','coverage','programs','portable','curated','timed','boundary','upstream','supplemental'])
  assert.equal(parseParityArguments(['--tier',good]).tier,good)
 assert.throws(()=>parseParityArguments(['--tier','coverage','--tier','nope']),/Invalid value for --tier: nope/)
})

test('a repeated option validates every value it is given',()=>{
 // The first value wins, but only after each later occurrence has been checked, so a typo in a
 // repeated option is refused instead of being silently dropped.
 assert.throws(()=>parseParityArguments(['--limit','3','--limit','3x']),/Invalid value for --limit: 3x/)
 assert.throws(()=>parseParityArguments(['--limit','3x','--limit','3']),/Invalid value for --limit: 3x/)
 assert.throws(()=>parseParityArguments(['--out','/tmp/a','--out','']),/Missing value for --out/)
 assert.equal(parseParityArguments(['--limit','3','--limit','4']).limit,3)
 assert.equal(parseParityArguments(['--limit','3','--limit','3']).limit,3)
 assert.equal(parseParityArguments(['--out','/tmp/a','--out','/tmp/a']).out,'/tmp/a')
})

test('an --ids that names no case is refused instead of selecting nothing',()=>{
 // An empty selection also makes the required-effect check empty (tools/parity.mjs), so the run
 // would exit 0 with zero cases executed: a false green rather than an error.
 for(const bad of [',',',,',', ,',' , ',' , , '])
  assert.throws(()=>parseParityArguments(['--ids',bad]),/Invalid value for --ids: /,JSON.stringify(bad))
 assert.throws(()=>parseParityArguments(['--ids','--tier','coverage']),/Missing value for --ids/)
 // A bare ',' is a case ID, not an empty --ids, so selection refuses it by name.
 assert.deepEqual(parseParityArguments(['--ids','coverage-synth_noise',',']).ids,['coverage-synth_noise',','])
 assert.throws(()=>selectParityCases(cases,parseParityArguments(['--ids','coverage-synth_noise',',']).ids),/Unknown parity case ,/)
})

test('selection follows the catalog order, not the requested order',()=>{
 assert.deepEqual(selectParityCases(cases,['timed-x-frame1','coverage-synth_cell']).map(item=>item.id),
  ['coverage-synth_cell','timed-x-frame1'])
 assert.deepEqual(selectParityCases(cases,['coverage-synth_noise','coverage-synth_noise']).map(item=>item.id),
  ['coverage-synth_noise'])
 assert.equal(selectParityCases(cases,[]).length,0)
 assert.equal(selectParityCases(cases,null),cases)
})

test('positional case IDs and option values do not consume each other',()=>{
 // A value belongs to the option before it and never becomes a case ID, and a positional ID
 // listed next to an --ids value joins that list after it.
 assert.deepEqual(parseParityArguments(['--limit','2','coverage-synth_noise']).ids,['coverage-synth_noise'])
 assert.deepEqual(parseParityArguments(['coverage-synth_noise','--limit','2']).ids,['coverage-synth_noise'])
 assert.deepEqual(parseParityArguments(['--ids','a','b','c']).ids,['a','b','c'])
 assert.deepEqual(parseParityArguments(['--tier','coverage','--ids','a','a']).ids,['a'])
 // '--limit 0' is a valid, explicit empty run: it is not the missing-value case and it keeps a
 // case selection that was asked for, so the caller can tell an empty run from an unset option.
 assert.deepEqual(parseParityArguments(['--limit','0','--ids','a']),{tier:'all',limit:0,out:null,ids:['a']})
 assert.deepEqual(parseParityArguments(['--limit','0']),{tier:'all',limit:0,out:null,ids:null})
})

test('the first unknown case ID is reported and nothing else runs',()=>{
 assert.throws(()=>selectParityCases(cases,['coverage-synth_noise','nope','also-nope']),/^Error: Unknown parity case nope$/m)
 assert.throws(()=>selectParityCases([],['coverage-synth_noise']),/Unknown parity case coverage-synth_noise/)
 assert.throws(()=>selectParityCases(cases,['']),/Unknown parity case $/)
})

// Argument handling runs before the pinned authority is resolved, which needs the network. The
// ordering is proven offline by replacing tools/reference.mjs with a module whose resolveReference
// raises a marker, for the run under test only: the run either reports the argument error (the
// parser stopped first) or the marker (resolution was reached). Both are local strings, so the
// check does not depend on a host's network, git identity or error wording. A module-resolve hook
// keyed on the importing module keeps every other importer of reference.mjs untouched.
function markerModules(work){
 const stub=join(work,'reference-stub.mjs'),hook=join(work,'reference-hook.mjs'),load=join(work,'load-hook.mjs')
 writeFileSync(stub,"export async function resolveReference(){throw Error('UNEXPECTED-AUTHORITY-RESOLVE')}\n")
 // A synchronous resolve hook serves both the current (registerHooks) and the older (register)
 // module hook APIs, so the fixture works on every supported Node major.
 writeFileSync(hook,"import {pathToFileURL} from 'node:url'\n"+
  "export function resolve(specifier,context,next){\n"+
  " const result=next(specifier,context)\n"+
  " if(String(result.url).endsWith('/tools/reference.mjs')&&String(context.parentURL).endsWith('/tools/parity.mjs'))\n"+
  "  return {...result,url:pathToFileURL(process.env.PARITY_STUB_REFERENCE).href,shortCircuit:true}\n"+
  " return result\n}\n")
 writeFileSync(load,"import {register,registerHooks} from 'node:module'\n"+
  "const hook=process.env.PARITY_REFERENCE_HOOK\n"+
  "if(registerHooks)registerHooks(await import(hook))\n"+
  "else register(hook)\n")
 return {stub,hook,load}
}

function runWithMarker(argv,modules,work){
 return spawnSync(process.execPath,['tools/parity.mjs',...argv,'--out',join(work,'out')],{cwd:root,encoding:'utf8',
  env:{...process.env,PARITY_STUB_REFERENCE:modules.stub,PARITY_REFERENCE_HOOK:pathToFileURL(modules.hook).href,
   NODE_OPTIONS:`--import=${pathToFileURL(modules.load).href}`}})
}

test('argument errors are raised before the pinned authority is resolved',()=>{
 const work=mkdtempSync(join(tmpdir(),'love-parity-order-'))
 try{
  const modules=markerModules(work)
  for(const argv of [['--limit','3x'],['--ids',',,'],['--tier','nope'],['--out',''],['--tier','--limit','3']]){
   const run=runWithMarker(argv,modules,work)
   assert.notEqual(run.status,0,JSON.stringify(argv))
   assert.match(run.stderr,/Missing value for --|Invalid value for --(limit|ids|tier): /,JSON.stringify(argv))
   // The marker would appear instead if the run had resolved the authority before parsing.
   assert.doesNotMatch(run.stderr,/UNEXPECTED-AUTHORITY-RESOLVE/,JSON.stringify(argv))
  }
  // Valid arguments do reach resolution, so the check above is not passing merely because the
  // hook never applies.
  const valid=runWithMarker(['--tier','coverage'],modules,work)
  assert.notEqual(valid.status,0)
  assert.match(valid.stderr,/UNEXPECTED-AUTHORITY-RESOLVE/)
  // An unknown case ID cannot be refused at parse time: the case list it is checked against only
  // exists after resolution, so it is not a parse error and the run must resolve first.
  const unknown=runWithMarker(['coverage-no_such_case'],modules,work)
  assert.match(unknown.stderr,/UNEXPECTED-AUTHORITY-RESOLVE/)
  assert.doesNotMatch(unknown.stderr,/Unknown parity case/)
 }finally{rmSync(work,{recursive:true,force:true})}
})

// The end-to-end run needs the pinned authority to build its case list (the IDs come from it), so
// the unknown-ID check is only reached after that resolve succeeds, which needs the network. The
// ordering guarantee itself is covered offline by the test above; this one is skipped loudly when
// the authority is unreachable instead of reporting an unrelated network failure.
function authorityPrecondition(){
 const local=process.env.NM_REFERENCE_ROOT
 if(local)return existsSync(local)?false:'NM_REFERENCE_ROOT does not exist'
 const lock=JSON.parse(readFileSync(join(root,'parity/reference.json'),'utf8'))
 const probe=spawnSync('git',['ls-remote','--exit-code',lock.repository,'HEAD'],{encoding:'utf8',timeout:5000})
 return probe.status===0?false:'pinned authority is unreachable: '+`${probe.stderr?.trim().split('\n')[0]||probe.status}`
}

// parity.mjs exits on an unknown case-ID argument before it starts the native runner
// (and so before the reference browser, which starts after it). The stub LÖVE records any start.
// The stub is Node itself with a preloaded module, because Windows cannot execute a shell
// script as LOVE_BIN. The module acts only when Node is started on parity/runner.
function runWithStub(argv){
 const work=mkdtempSync(join(tmpdir(),'love-parity-args-'))
 try{
  const stub=join(work,'love-stub.mjs'),marker=join(work,'love-started')
  writeFileSync(stub,"import {appendFileSync} from 'node:fs'\nimport {relative,sep} from 'node:path'\n"+
   "const main=process.argv[1]&&relative(process.cwd(),process.argv[1]).split(sep).join('/')\n"+
   "if(main==='parity/runner'){appendFileSync(process.env.STUB_LOVE_MARKER,main+'\\n');process.exit(3)}\n")
  const run=spawnSync(process.execPath,['tools/parity.mjs',...argv,'--out',join(work,'out')],{cwd:root,encoding:'utf8',
   env:{...process.env,LOVE_BIN:process.execPath,NODE_OPTIONS:`--import=${pathToFileURL(stub).href}`,STUB_LOVE_MARKER:marker}})
  return {status:run.status,stderr:run.stderr,loveStarted:existsSync(marker)?readFileSync(marker,'utf8'):null}
 }finally{rmSync(work,{recursive:true,force:true})}
}

test('parity-summary stops on an unknown case-ID argument before the native runner',(t)=>{
 const blocked=authorityPrecondition()
 if(blocked)return t.skip(blocked)
 const unknown=runWithStub(['coverage-no_such_case'])
 assert.notEqual(unknown.status,0)
 assert.match(unknown.stderr,/Unknown parity case coverage-no_such_case/)
 assert.equal(unknown.loveStarted,null)
 const known=runWithStub(['coverage-synth_noise'])
 assert.notEqual(known.status,0)
 assert.equal(known.loveStarted?.trim(),'parity/runner')
})
