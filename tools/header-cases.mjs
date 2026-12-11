export function headerCases(){
 const body='noise().write(o0)\nrender(o0)',cases=[]
 const add=(name,source)=>cases.push({name:'header-'+name,source})
 for(const [name,directive] of [['seed-zero','seed 0'],['seed-max','seed 4294967295'],['seed-leading-zero','seed 0007'],
  ['gamut','gamut p3'],['migration','migration 9'],['migration-max','migration 4294967295']])
  add(name,'search synth\n'+directive+'\n'+body)
 const directives=['seed 7','gamut p3','migration 9']
 for(const order of [[0,1,2],[0,2,1],[1,0,2],[1,2,0],[2,0,1],[2,1,0]])
  add('order-'+order.join(''),'search synth\n'+order.map(i=>directives[i]).join(';\n')+'\n'+body)
 for(const name of ['seed','migration'])for(const value of ['-1','+1','1.0','1e3','4294967296','"1"','NaN',''])
  add(name+'-invalid-'+(value||'missing'),'search synth\n'+name+' '+value+'\n'+body)
 add('migration-zero','search synth\nmigration 0\n'+body)
 for(const value of ['p2','"p3"','3',''])add('gamut-invalid-'+(value||'missing'),'search synth\ngamut '+value+'\n'+body)
 for(const [name,directive] of [['seed','seed 1'],['gamut','gamut p3'],['migration','migration 1']]){
  add(name+'-before-search',directive+'\nsearch synth\n'+body)
  add(name+'-after-let','search synth\nlet x = 1\n'+directive+'\n'+body)
  add(name+'-after-chain','search synth\nnoise().write(o1)\n'+directive+'\n'+body)
  add(name+'-duplicate','search synth\n'+directive+'\n'+directive+'\n'+body)
  add(name+'-after-render','search synth\n'+body+'\n'+directive)
  add(name+'-call','search user\n'+name+'().write(o0)\nrender(o0)')
 }
 add('all-with-shaders','search synth\nshaders 1.0.353\nseed 7\ngamut p3\nmigration 9\n'+body)
 add('comments','// search\nsearch synth\n// seed\nseed 7\n// gamut\ngamut p3\n// migration\nmigration 9\n'+body)
 add('header-only','search synth\nseed 7\ngamut p3\nmigration 9')
 return cases
}
