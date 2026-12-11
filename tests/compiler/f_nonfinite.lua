local compiler=require('noisemaker.compiler.init')
local registry=require('noisemaker.catalog.registry')
local failures={}
local function check(ok,message)
 if not ok then failures[#failures+1]=message end
end
local defaults={f=1.5,fb=2.5,v2={0.4,0.6},v3={0.1,0.2,0.3},v4={0.1,0.2,0.3,1},col={0.25,0.5,0.75}}
assert(registry.registerEffect{
 name='Finite arguments',namespace='user',func='finiteArguments',starter=true,
 globals={
  f={type='float',default=defaults.f,uniform='f'},
  fb={type='float',default=defaults.fb,min=0,max=10,uniform='fb'},
  v2={type='vec2',default=defaults.v2,uniform='v2'},
  v3={type='vec3',default=defaults.v3,uniform='v3'},
  v4={type='vec4',default=defaults.v4,uniform='v4'},
  col={type='color',default=defaults.col,uniform='col'},
 },
 passes={{program='main',outputs={color='outputTex'}}},
 shaders={main={glsl='out vec4 fragColor;void main(){fragColor=vec4(1.0);}'}},
})
local cases={
 {'f: 1 / 0','f'}, {'f: -1 / 0','f'}, {'f: 0 / 0','f'},
 {'fb: 1 / 0','fb'}, {'fb: 0 / 0','fb'},
 {'v2: vec2(1 / 0, 0 / 0)','v2'},
 {'v3: vec3(1 / 0, 0 / 0, 1)','v3'},
 {'v4: vec4(1 / 0, 0 / 0, 1, 1)','v4'},
 {'v2: [1 / 0, 0]','v2'}, {'v3: [1 / 0, 0, 0]','v3'},
 {'v4: [1 / 0, 0, 0, 1]','v4'},
 {'col: [1 / 0, 0 / 0, 0]','col'},
 {'col: vec3(1 / 0, 0 / 0, 0)','col'},
 {'col: vec4(1 / 0, 0 / 0, 0, 1)','col'},
}
for _,case in ipairs(cases) do
 local source='search user\nfiniteArguments('..case[1]..').write(o0)\nrender(o0)'
 local result=compiler.validate(compiler.parse(compiler.lex(source)))
 local step=result.plans[1].chain[1]
 local arg=step.args[case[2]]
 if case[1]:find(': [',1,true) then
  check(not step.argSources or not step.argSources[case[2]],case[1]..': rejected array must not retain source form')
 end
 local expected=defaults[case[2]]
 if type(expected)=='table' then
  check(type(arg)=='table' and #arg==#expected,case[1]..': default shape')
  for i,value in ipairs(expected) do check(type(arg)=='table' and arg[i]==value,case[1]..': finite default component '..i) end
  check(arg~=expected,case[1]..': default must be copied')
 else check(arg==expected,case[1]..': finite scalar default') end
 check(#result.diagnostics>0,case[1]..': missing diagnostic')
 for _,diagnostic in ipairs(result.diagnostics) do
  check(diagnostic.code=='S002' and diagnostic.message:find('requires a finite number',1,true),
   case[1]..': '..tostring(diagnostic.message))
  check(not diagnostic.message:find('clamped to NaN',1,true),case[1]..': NaN clamp')
 end
end
for _,expr in ipairs({'1 / 0','-1 / 0','0 / 0'}) do
 local result=compiler.validate(compiler.parse(compiler.lex('search user\nlet x = '..expr..'\nfiniteArguments(f: x).write(o0)\nrender(o0)')))
 local arg=result.plans[1].chain[1].args.f
 check(type(arg)=='table' and arg._varRef=='x' and arg.value==defaults.f,'let '..expr..': preserve variable and finite default')
 check(#result.diagnostics==1 and result.diagnostics[1].message=="Argument out of range for 'f' in finiteArguments() (got null, requires a finite number)",
  'let '..expr..': finite diagnostic')
end
local finite=compiler.validate(compiler.parse(compiler.lex('search user\nfiniteArguments(v3: [0.1,0.2,0.3]).write(o0)\nrender(o0)')))
check(#finite.diagnostics==0 and finite.plans[1].chain[1].argSources.v3=='array','finite array must retain source form')
assert(#failures==0,table.concat(failures,'\n'))
print('finite argument default and diagnostic checks passed')
