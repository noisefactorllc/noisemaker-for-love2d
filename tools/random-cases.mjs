export function randomCases(){
 return [
  'rand()', 'rand(1, 9)', 'randInt(-2, 2)', 'pick(1, 2, 3)', 'chance(0.5)', 'randColor()',
  'randColor(h: 0.5, s: 1, v: rand())', 'pick(choices(gradient, type))',
  'rand(seed: 7)', 'randInt(1, 100, seed: 0)', 'pick(#ff0000, #00ff00)',
  'rand() + 2 * 3', '-rand()', '+rand()', 'rand() - pick(1, 2) * randInt(1, 4)',
  '[rand(), randInt(0, 255), 0.5]', 'vec3(rand(), rand(), rand())',
  'osc(min: rand(), max: rand(1, 2))', 'midi(1, min: rand(), max: 1)',
  'audio(audioBand.low, min: rand(), max: 1)', 'rand(min: 1)', 'rand(seed: rand())',
  'pick()', 'randInt(1.5, 3)', 'chance(2)', 'randColor(s: 2)',
  'noise(1, seed: 2)', 'noise(seed: 2, 1)',
 ].map((expression,index)=>({name:'random-value-'+index,expressionSource:expression,
  source:'search synth, filter\nseed 7\nlet chosen = '+expression+'\nnoise().write(o0)\nrender(o0)'}))
}
export function randomizeCases(lex,parse){
 const context={seed:7,key:'filter.tint@tint_1/color'}
 const expr=expression=>parse(lex('search synth\nlet chosen = '+expression)).vars[0].expr
 const cases=randomCases().map(({name,source})=>({name,node:parse(lex(source)).vars[0].expr,context}))
 for(const expression of ['rand()/0','rand(1, 2, 3)','rand(1, min: 2, max: 3)','pick(one: 1)','randInt(1)','choices(gradient, type)'])
  cases.push({name:expression,node:expr(expression),context})
 cases.push({name:'overflow',node:{type:'Binary',op:'*',left:{type:'Binary',op:'*',left:expr('rand()'),right:{type:'Number',value:1e308}},right:{type:'Number',value:1e308}},context})
 cases.push({name:'shadowed-rand',node:expr('rand()'),context:{...context,shadowed:['rand']}})
 cases.push({name:'no-choices',node:expr('pick(choices(gradient, type))'),context:{...context,noChoices:true}})
 cases.push({name:'cycle',cycle:true,node:{type:'Binary',op:'+',right:{type:'Number',value:1}},context})
 for(const sourceProbe of ['() => rand()','obj.rand()','randInt (1, 3)','strangeRand()','randColor(seed: 1)','rand\u00a0()','rand\u2028()'])
  cases.push({sourceProbe})
 return cases
}
