// Argument handling for scripts/parity-summary [case-id ...] (family contract: with case-id
// arguments, only those cases are expected). Each argument that is not an option or an
// option value is a case ID.
const VALUE_OPTIONS=new Set(['--tier','--limit','--out','--ids'])
// The case families tools/parity.mjs can build a list from. An unknown family is refused here,
// before the authority is fetched, because it would otherwise surface later as a missing
// directory under parity/ only after the network round trip.
const TIERS=new Set(['defaults','all','coverage','programs','portable','curated','timed','boundary','upstream','supplemental'])
// An empty value is a missing value: an unset shell variable or a quoted empty string would
// otherwise become an empty --out (the current directory) or an --ids that selects nothing.
// Every occurrence of an option is validated, not only the one that wins, so a typo cannot hide
// in a repeated option.
// --limit must be decimal digits, because Number() turns '3x' into NaN and a NaN limit slices the
// run down to no cases at all; ' 3' and '3 ' do convert, but they are not the documented syntax.
// --ids must name at least one case, because an empty selection would run nothing while the
// required-effect check also derives from that empty selection, so the run would report success.
export function parseParityArguments(argv){
 const options={},caseIds=[]
 for(let i=0;i<argv.length;i++){
  const arg=argv[i]
  if(VALUE_OPTIONS.has(arg)){
   const value=argv[i+1]
   // A value that looks like another option is a forgotten value, not a tier or case ID named
   // '--limit', so it must not swallow the next option silently.
   if(value===undefined||value===''||value.startsWith('--'))throw Error('Missing value for '+arg)
   if(arg==='--limit'&&(!/^\d+$/.test(value)||!Number.isSafeInteger(Number(value))))
    throw Error('Invalid value for --limit: '+value)
   if(arg==='--tier'&&!TIERS.has(value))
    throw Error('Invalid value for --tier: '+value)
   // ',', ',,' and ', ,' split into no ID at all.
   if(arg==='--ids'&&!value.split(',').some(token=>token.trim()))
    throw Error('Invalid value for --ids: '+value)
   if(!(arg in options))options[arg]=value
   i++
  }else caseIds.push(arg)
 }
 const rawLimit=options['--limit']
 // A whitespace-only token is a paste artifact between commas, not a case ID: it can never match
 // a case, so it is dropped like the empty tokens around a trailing comma.
 const ids=[...(options['--ids']?.split(',').filter(token=>token.trim())??[]),...caseIds]
 return {
  tier:options['--tier']??'all',
  limit:rawLimit===undefined?Infinity:Number(rawLimit),
  out:options['--out']??null,
  ids:ids.length||options['--ids']!==undefined?[...new Set(ids)]:null
 }
}
// Unknown IDs stop the run here, before any runner or browser starts.
export function selectParityCases(cases,ids){
 if(!ids)return cases
 const available=new Set(cases.map(item=>item.id))
 for(const id of ids)if(!available.has(id))throw Error('Unknown parity case '+id)
 return cases.filter(item=>ids.includes(item.id))
}
