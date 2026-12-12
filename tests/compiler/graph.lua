local registry = require('noisemaker.catalog.registry')
local resources = require('noisemaker.compiler.resources')
do
  local compiler = require('noisemaker.compiler.init')
  local globals = require('noisemaker.compiler.values').object()
  for _, name in ipairs({'r','g','b','alpha'}) do
    require('noisemaker.compiler.values').set(globals,name,{type='float',default=1,uniform=name})
  end
  assert(registry.registerEffect({name='RGB contract',namespace='user',func='rgbContract',globals=globals,
    passes={{program='main',outputs={color='outputTex'}}},shaders={main={glsl='out vec4 fragColor;void main(){fragColor=vec4(1.0);}'}}}))
  local ast = compiler.parse(compiler.lex('search user\nlet c = rgbContract(#804020)\nc(r: 0.25).write(o0) render(o0)'))
  local result = compiler.validate(ast)
  assert(#result.diagnostics==0)
  local args = result.plans[1].chain[1].args
  assert(args.r==.25 and args.g==64/255 and args.b==32/255 and args.alpha==1,'let-bound RGB color splat')
end

assert(registry.getEffect('synth.solid') == registry.getEffect('synth/solid'))
assert(registry.getEffect('synth.solid').globals.alpha.default == 1)

local passes = {
  {outputs = {color = 'a'}},
  {inputs = {first = 'a', second = 'a'}, outputs = {color = 'b'}},
  {inputs = {src = 'b'}, outputs = {color = 'global_o0'}},
  {outputs = {color = 'c'}}
}
local lifetime = resources.analyzeLiveness(passes)
assert(lifetime.a.start == 0 and lifetime.a['end'] == 1)
assert(lifetime.b.start == 1 and lifetime.b['end'] == 2)
local allocations = resources.allocateResources(passes)
assert(allocations.a == 'phys_0')
assert(allocations.b == 'phys_1')
assert(allocations.c == 'phys_0')
assert(allocations.global_o0 == nil)
do
  local aliasPasses = {
    {nodeId='node_0', outputs={color='node_0_out'}},
    {nodeId='node_1', inputs={color='node_1_inputColor'}, outputs={color='node_1_out'}},
    {nodeId='node_2', inputs={color='node_2_inputTex'}, outputs={color='node_2_out'}},
  }
  local spans = resources.analyzeLiveness(aliasPasses)
  assert(spans.node_0_out['end'] == 1 and spans.node_1_out['end'] == 2)
  assert(not spans.node_1_inputColor and not spans.node_2_inputTex)
  local slots = resources.allocateResources(aliasPasses)
  assert(slots.node_2_out == slots.node_0_out and slots.node_1_out ~= slots.node_0_out)
  aliasPasses[1].outputs.upload = 'node_1_inputColor'
  spans = resources.analyzeLiveness(aliasPasses)
  assert(spans.node_0_out['end'] == 0 and spans.node_1_inputColor['end'] == 1)
end
local portable={name='Portable',namespace='user',func='portable',globals={gain={type='float',default=0.5,min=0,max=1,uniform='gain'}},
  passes={{program='main',inputs={},outputs={color='outputTex'}}},
  shaders={main={glsl='#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main(){fragColor=vec4(1.0);}'}}}
local registered, diagnostics=registry.registerEffect(portable)
assert(registered, diagnostics and diagnostics[1] and diagnostics[1].message)
assert(registry.getEffect('user.portable')==portable)
local missingShader={name='Missing',namespace='user',func='missing',passes={{program='main',outputs={color='outputTex'}}}}
local rejected,shaderDiagnostics=registry.registerEffect(missingShader)
assert(not rejected and shaderDiagnostics[1].code=='ERR_PORTABLE_GLSL_REQUIRED')
assert(registry.getEffect('user.missing')==nil)
local invalid={name='Bad',namespace='user',func='bad',passes={{program='main',outputs={color='outputTex'},nonsense=true}},
  shaders={main={glsl='void main(){}'}}}
local invalidResult,invalidDiagnostics=registry.registerEffect(invalid)
assert(not invalidResult and invalidDiagnostics[1].message:find("unknown field 'nonsense'",1,true))

local expressions=require('noisemaker.compiler.expressions')
assert(expressions.evaluate('state.enabled === false ? 7 : 2',{enabled=false})==7)
assert(expressions.evaluate('typeof enabled',{enabled=false})=='boolean')
assert(expressions.evaluate('state.items[0] === false',{items={false}})==true)

local starterOverride={name='Starter override',namespace='user',func='starterOverride',starter=true,
  passes={{program='main',inputs={src='inputTex'},outputs={color='outputTex'}}},shaders=portable.shaders}
local starterResult,starterDiagnostics=registry.registerEffect(starterOverride)
assert(starterResult,starterDiagnostics and starterDiagnostics[1] and starterDiagnostics[1].message)
assert(require('noisemaker.compiler.init').compile('search user\nstarterOverride().write(o0)\nrender(o0)'))
local nonstarterOverride={name='Nonstarter override',namespace='user',func='nonstarterOverride',starter=false,
  passes=portable.passes,shaders=portable.shaders}
assert(registry.registerEffect(nonstarterOverride))
local nonstarterGraph,nonstarterDiagnostics=require('noisemaker.compiler.init').compile('search user\nnonstarterOverride().write(o0)\nrender(o0)')
assert(not nonstarterGraph and nonstarterDiagnostics[1].code=='S005')
local invalidStarter={name='Invalid starter',namespace='user',func='invalidStarter',starter='yes',
  passes=portable.passes,shaders=portable.shaders}
local badStarterResult,badStarterDiagnostics=registry.registerEffect(invalidStarter)
assert(not badStarterResult and badStarterDiagnostics[1].code=='ERR_PORTABLE_DEFINITION')

local invalidFunction={name='Invalid function',namespace='user',func='bad-name',passes=portable.passes,shaders=portable.shaders}
local badFunctionResult,badFunctionDiagnostics=registry.registerEffect(invalidFunction)
assert(not badFunctionResult and badFunctionDiagnostics[1].code=='ERR_PORTABLE_FUNCTION')
assert(registry.getEffect('user.bad-name')==nil)
-- A func that `search user` cannot call is reserved, as upstream registerPortableEffect rejects it.
for _,reserved in ipairs({'o1','s2','vol0','osc','midi','audio','read','read3d','from','if','render','write'}) do
  local reservedResult,reservedDiagnostics=registry.registerEffect({name='Reserved',namespace='user',func=reserved,passes=portable.passes,shaders=portable.shaders})
  assert(not reservedResult and reservedDiagnostics[1].code=='ERR_PORTABLE_FUNCTION' and reservedDiagnostics[1].message=='reserved func '..reserved,reserved)
  assert(registry.getEffect('user.'..reserved)==nil,reserved)
end
local aliased={name='Aliased',namespace='user',func='aliased',globals=portable.globals,paramAliases={level='gain'},passes=portable.passes,shaders=portable.shaders}
local aliasedResult,aliasedDiagnostics=registry.registerEffect(aliased)
assert(not aliasedResult and aliasedDiagnostics[1].message=='paramAliases is no longer supported')
assert(registry.getEffect('user.aliased')==nil)
print('compiler graph registry and allocation checks passed')

-- Compilation must not reorder the catalog's positional argument schema.
do
 local compiler=require('noisemaker.compiler.init')
 local source='search synth, mixer\nsolid(color: #ff0000).alphaMask(blendTex: solid(color: #808080), baseTex: solid(color: #0000ff)).write(o0)\nrender(o0)'
 for iteration=1,3 do
  local graph=assert(compiler.compile(source))
  assert(math.abs(graph.passes[2].uniforms.color[1]-128/255)<1e-12,'Nested argument order changed across compiles')
  assert(graph.passes[3].uniforms.color[3]==1 and graph.passes[3].uniforms.color[1]==0)
 end
end

-- Bare effect aliases in let bindings resolve when called, across chains and search namespaces.
do
  local compiler = require('noisemaker.compiler.init')
  local function validateSource(source)
    return compiler.validate(compiler.parse(compiler.lex(source)))
  end

  -- Direct bare alias
  do
    local v = validateSource('search synth\nlet x = noise\nx().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected direct alias to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise')
  end

  -- Chained aliases and filter alias
  do
    local v = validateSource('search synth, filter\nlet a = noise\nlet b = a\nlet f = adjust\nb(scaleX: 5).f(brightness: 0.25).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected chained alias to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX == 5)
    assert(v.plans[1].chain[2].op == 'filter.adjust' and v.plans[1].chain[2].args.brightness == 0.25)
  end

  -- Partial application and chained partial built from bare alias, plus nested chain value
  do
    local v = validateSource('search synth, mixer\nlet a = noise\nlet b = a(scaleX: 5)\nlet a = cell\nlet c = b(octaves: 3)\nc().blendMode(blendTex: b(octaves: 4)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected partial-from-alias to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX == 5 and v.plans[1].chain[1].args.octaves == 3)
    assert(v.plans[1].chain[2].op == 'synth.noise' and v.plans[1].chain[2].args.scaleX == 5 and v.plans[1].chain[2].args.octaves == 4)
    assert(v.plans[1].chain[3].op == 'mixer.blendMode')
  end

  -- Search namespace precedence and from() override on alias
  assert(registry.registerEffect({name='Alias noise',namespace='user',func='noise',starter=true,
    passes=portable.passes,shaders=portable.shaders}))
  do
    local v = validateSource('search user, synth\nlet n = noise\nn().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0)
    assert(v.plans[1].chain[1].op == 'user.noise')
  end
  do
    local v = validateSource('search synth, user\nlet n = noise\nfrom(user, n()).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0)
    assert(v.plans[1].chain[1].op == 'user.noise')
  end

  -- Reassignment, block scope, effect-name shadowing, and non-alias scalar shadowing
  do
    local v = validateSource('search synth\nlet x = noise\nlet x = cell\nx().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0 and v.plans[1].chain[1].op == 'synth.cell')
  end
  do
    local v = validateSource('search synth\nif (true) {\n  let x = noise\n  x(scaleX: 5).write(o0)\n}\nrender(o0)')
    assert(#v.diagnostics == 0 and v.plans[1]['then'][2].chain[1].op == 'synth.noise' and v.plans[1]['then'][2].chain[1].args.scaleX == 5)
  end
  do
    local v = validateSource('search synth\nlet solid = noise\nsolid(scaleX: 5).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0 and v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX == 5)
  end
  do
    local v = validateSource('search synth\nlet noise = 5\nnoise(scaleX: noise).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0 and v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX.value == 5)
  end

  -- Same-name rebinding resolves against the previous alias or partial binding
  do
    local v = validateSource('search synth\nlet a = noise\nlet a = a(scaleX: 5)\na().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected same-name alias rebinding to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX == 5)
  end
  do
    local v = validateSource('search synth\nlet a = noise(scaleX: 5)\nlet a = a(octaves: 3)\na().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected same-name partial rebinding to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX == 5 and v.plans[1].chain[1].args.octaves == 3)
  end
  do
    local v = validateSource('search synth, mixer\nlet noise = noise(5)\nnoise().blendMode(blendTex: noise(3)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0 and v.plans[1].chain[2].op == 'synth.noise'
      and v.plans[1].chain[2].args.type == 5 and v.plans[1].chain[2].args.octaves == 5
      and v.plans[1].chain[2].args.scaleX == 3)
  end

  -- Unknown and out-of-search aliases keep S001 Unknown effect on the alias name
  for _, rhs in ipairs({'bogus', 'adjust'}) do
    local v = validateSource('search synth\nlet x = ' .. rhs .. '\nx().write(o0)\nrender(o0)')
    local foundS001 = false
    for _, d in ipairs(v.diagnostics) do
      if d.code == 'S001' and d.message == "Unknown effect: 'x'" then foundS001 = true end
    end
    assert(foundS001, rhs .. ": expected S001 Unknown effect: 'x'")
  end
end

-- Unresolved identifier let bindings report S003 at declaration and bind nothing,
-- so uses of the declared name keep their own parameter diagnostics.
do
  local compiler = require('noisemaker.compiler.init')
  local function validateSource(source)
    return compiler.validate(compiler.parse(compiler.lex(source)))
  end

  -- String-parameter uses: declaration S003 names the unresolved right-hand side,
  -- the call site S001 names the declared variable.
  for _, rhs in ipairs({'bogus', 'left'}) do
    local v = validateSource('search synth, filter\nlet x = ' .. rhs .. '\nnoise().text(justify: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 2, rhs .. ': expected 2 diagnostics, got ' .. #v.diagnostics)
    assert(v.diagnostics[1].code == 'S003' and v.diagnostics[1].severity == 'error'
      and v.diagnostics[1].message == "Variable used before assignment: '" .. rhs .. "'"
      and v.diagnostics[1].identifier == rhs, rhs .. ' declaration diagnostic')
    assert(v.diagnostics[2].code == 'S001' and v.diagnostics[2].severity == 'error'
      and v.diagnostics[2].message == "Invalid choice 'x' for string parameter 'justify'"
      and v.diagnostics[2].identifier == 'x', rhs .. ' call-site diagnostic')
  end

  -- Boolean-parameter uses keep the declared name at the call site too.
  do
    local v = validateSource('search synth\nlet x = bogus\nnoise(ridges: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 2 and v.diagnostics[1].code == 'S003' and v.diagnostics[1].severity == 'error'
      and v.diagnostics[1].message == "Variable used before assignment: 'bogus'"
      and v.diagnostics[1].identifier == 'bogus')
    assert(v.diagnostics[2].code == 'S003' and v.diagnostics[2].severity == 'error'
      and v.diagnostics[2].message == "Variable used before assignment: 'x'"
      and v.diagnostics[2].identifier == 'x')
  end

  -- Numeric-parameter uses and chained lets report each unresolved name once.
  do
    local v = validateSource('search synth\nlet x = bogus\nnoise(scaleX: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 2 and v.diagnostics[1].identifier == 'bogus' and v.diagnostics[2].identifier == 'x')
  end
  do
    local v = validateSource('search synth\nlet x = bogus\nlet y = x\nnoise(scaleX: y).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 3 and v.diagnostics[1].identifier == 'bogus'
      and v.diagnostics[2].identifier == 'x' and v.diagnostics[3].identifier == 'y')
  end

  -- A failed rebinding keeps the previous scalar binding and its variable name.
  do
    local v = validateSource('search synth\nlet x = 10\nlet x = bogus\nnoise(scaleX: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].code == 'S003' and v.diagnostics[1].identifier == 'bogus')
    assert(v.plans[1].chain[1].args.scaleX._varRef == 'x' and v.plans[1].chain[1].args.scaleX.value == 10)
  end

  -- Trailing, block-scoped, and bare-value lets all report S003 at the declaration.
  do
    local v = validateSource('search synth\nnoise().write(o0)\nlet x = bogus\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].code == 'S003' and v.diagnostics[1].identifier == 'bogus')
  end
  do
    local v = validateSource('search synth\nif (true) {\n  let x = bogus\n  noise(scaleX: x).write(o0)\n}\nrender(o0)')
    assert(#v.diagnostics == 2 and v.diagnostics[1].identifier == 'bogus' and v.diagnostics[2].identifier == 'x')
  end
  do
    local v = validateSource('search synth\nlet x = none\nnoise().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].code == 'S003' and v.diagnostics[1].identifier == 'none')
  end

  -- An out-of-search effect alias stays unresolved for value lets.
  do
    local v = validateSource('search synth\nlet x = adjust\nnoise().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].code == 'S003'
      and v.diagnostics[1].message == "Variable used before assignment: 'adjust'"
      and v.diagnostics[1].identifier == 'adjust')
  end

  -- Null and undefined keeps S004 at the declaration.
  do
    local v = validateSource('search synth\nlet x = null\nnoise().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].code == 'S004')
  end

  -- Valid controls: scalars, chained scalars, state values, and search-order
  -- effect identifiers keep binding and compiling without diagnostics.
  do
    local v = validateSource('search synth\nlet a = 12\nlet b = a\nlet t = time\nlet s = solid\nnoise(scaleX: b, speed: t).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'unexpected diagnostic on valid let controls: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].args.scaleX.value == 12)
  end
end

-- Non-finite numbers, negative zero, JSON-clone let semantics, define suffixes, and JSON encoding.
do
  local compiler = require('noisemaker.compiler.init')
  local values = require('noisemaker.compiler.values')
  local json = require('noisemaker.json')
  local function compileStages(source)
    local ast = compiler.parse(compiler.lex(source))
    local validated = compiler.validate(ast)
    local expanded = compiler.expand(validated)
    return validated, expanded
  end
  local function isNegZero(n)
    return type(n) == 'number' and n == 0 and 1 / n == -math.huge
  end

  -- Non-finite values restore the default; finite values retain range clamping.
  for _, case in ipairs({
    { expr = '1 / 0', expected = 75, got = 'Infinity', finite = false, ident = 'Infinity' },
    { expr = '-1 / 0', expected = 75, got = '-Infinity', finite = false, ident = '-Infinity' },
    { expr = '0 / 0', expected = 75, got = 'NaN', finite = false, ident = '[Number]' },
    { expr = '-0', expected = 1, got = '0', clamped = '1', ident = '[Number]' },
  }) do
    local v, e = compileStages('search synth\nnoise(scaleX: ' .. case.expr .. ').write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[1].args.scaleX
    assert(arg == case.expected, 'expected ' .. tostring(case.expected) .. ' for ' .. case.expr .. ', got ' .. tostring(arg))
    assert(#v.diagnostics == 1, 'expected 1 diagnostic for ' .. case.expr)
    local d = v.diagnostics[1]
    assert(d.code == 'S002', d.code)
    local ending=case.finite==false and 'requires a finite number' or 'clamped to '..case.clamped
    local expectedMsg = "Argument out of range for 'scaleX' in noise() (got " .. case.got .. ', ' .. ending .. ')'
    assert(d.message == expectedMsg, 'message mismatch for ' .. case.expr .. ': ' .. tostring(d.message))
    assert(d.identifier == case.ident, 'identifier mismatch for ' .. case.expr .. ': ' .. tostring(d.identifier))
    assert(json.decode(json.encode(v)))
    assert(json.decode(json.encode(e)))
  end

  -- let-bound non-finite and negative-zero values mirror JSON.parse(JSON.stringify(node))
  for _, expr in ipairs({ '1 / 0', '-1 / 0', '0 / 0' }) do
    local v = compileStages('search synth\nlet x = ' .. expr .. '\nnoise(scaleX: x).write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[1].args.scaleX
    assert(type(arg) == 'table' and arg._varRef == 'x' and arg.value == 75, 'let ' .. expr .. ' scaleX')
    assert(#v.diagnostics == 1)
    assert(v.diagnostics[1].message == "Argument out of range for 'scaleX' in noise() (got null, requires a finite number)", v.diagnostics[1].message)
    assert(v.diagnostics[1].identifier == '[Number]', tostring(v.diagnostics[1].identifier))
  end
  do
    local v = compileStages('search synth\nlet x = -0\nnoise(scaleX: x).write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[1].args.scaleX
    assert(type(arg) == 'table' and arg._varRef == 'x' and arg.value == 1)
    assert(#v.diagnostics == 1)
    assert(v.diagnostics[1].message == "Argument out of range for 'scaleX' in noise() (got 0, clamped to 1)", v.diagnostics[1].message)
    assert(v.diagnostics[1].identifier == '[Number]', tostring(v.diagnostics[1].identifier))
  end
  do
    local v = compileStages('search synth, filter\nlet x = -0\nnoise().adjust(brightness: x).write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[2].args.brightness
    assert(type(arg) == 'table' and arg._varRef == 'x' and isNegZero(arg.value),
      'a let-bound -0 keeps its sign through the clone on a float parameter')
  end

  -- Discrete integers reject the value; floats restore their finite default.
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(speed: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].code == 'S016', 'expected S016 for non-finite int speed')
  end
  do
    local v = compileStages('search synth, filter\nlet x = 1 / 0\nnoise().adjust(brightness: x).write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[2].args.brightness
    assert(type(arg) == 'table' and arg._varRef == 'x' and arg.value == 1, 'let 1/0 brightness')
    assert(#v.diagnostics == 1 and v.diagnostics[1].message=="Argument out of range for 'brightness' in adjust() (got null, requires a finite number)", 'expected finite brightness diagnostic')
  end

  -- 2.x discrete int compile-time define (loopOffset): non-finite and |n| >= 2^24 fail S016; fractional values round to integer
  for _, case in ipairs({
    { expr = '1 / 0', suffix = '__LOOP_OFFSET_300__NOISE_TYPE_10', code = 'S016' },
    { expr = '-1 / 0', suffix = '__LOOP_OFFSET_300__NOISE_TYPE_10', code = 'S016' },
    { expr = '0 / 0', suffix = '__LOOP_OFFSET_300__NOISE_TYPE_10', code = 'S016' },
    { expr = '-0', suffix = '__LOOP_OFFSET_0__NOISE_TYPE_10' },
    { expr = '100000000000000000000', suffix = '__LOOP_OFFSET_300__NOISE_TYPE_10', code = 'S016' },
    { expr = '1000000000000000000000', suffix = '__LOOP_OFFSET_300__NOISE_TYPE_10', code = 'S016' },
    { expr = '0.0000001', suffix = '__LOOP_OFFSET_0__NOISE_TYPE_10' },
    { expr = '0.000001', suffix = '__LOOP_OFFSET_0__NOISE_TYPE_10' },
  }) do
    local v, e = compileStages('search synth\nnoise(loopOffset: ' .. case.expr .. ').write(o0)\nrender(o0)')
    if case.code then
      assert(#v.diagnostics == 1 and v.diagnostics[1].code == case.code, 'expected ' .. case.code .. ' for loopOffset ' .. case.expr)
    else
      assert(#v.diagnostics == 0, 'unexpected diag for loopOffset ' .. case.expr)
    end
    assert(e.passes[1].program == 'node_0_noise__COLOR_MODE_1' .. case.suffix, 'program mismatch for ' .. case.expr .. ': ' .. tostring(e.passes[1].program))
    local encoded = json.encode(e)
    assert(json.decode(encoded))
  end
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(loopOffset: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].code == 'S016')
  end
  do
    local v, e = compileStages('search synth\nlet x = -0\nnoise(loopOffset: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0)
    local val = v.plans[1].chain[1].args.loopOffset.value
    assert(val == 0 and not isNegZero(val), 'let -0 should normalize to +0')
    assert(e.passes[1].program == 'node_0_noise__COLOR_MODE_1__LOOP_OFFSET_0__NOISE_TYPE_10', tostring(e.passes[1].program))
  end

  -- Color, automation, and condition diagnostics/evaluation for non-finite and let-null values
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nsolid(color: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == '[Number]', tostring(v.diagnostics[1] and v.diagnostics[1].identifier))
  end
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(scaleX: osc(min: x)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == '[Number]' and v.diagnostics[1].message == "osc() min must resolve to a finite number: '[Number]'", tostring(v.diagnostics[1] and v.diagnostics[1].message))
  end
  do
    local v = compileStages('search synth\nnoise(scaleX: osc(min: 1 / 0)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity' and v.diagnostics[1].message == "osc() min must resolve to a finite number: 'Infinity'", tostring(v.diagnostics[1] and v.diagnostics[1].message))
  end
  do
    local v = compileStages('search synth\nnoise(scaleX: audio(band: 1 / 0)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity' and v.diagnostics[1].message == 'audio() band must resolve to an integer from 0 to 4 (got Infinity)', tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].args.scaleX.band == values.UNDEFINED, 'invalid audio() band must stay present as undefined')
  end
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(scaleX: audio(band: x)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == '[Number]' and v.diagnostics[1].message == "audio() band must resolve to an integer from 0 to 4 (got null): '[Number]'", tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].args.scaleX.band == values.UNDEFINED, 'invalid let-bound audio() band must stay present as undefined')
  end
  do
    local v = compileStages('search synth\nnoise(scaleX: audio(band: low, channel: 1 / 0)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity' and v.diagnostics[1].message == 'audio() channel must be a positive integer from 1 to 32 (got Infinity)', tostring(v.diagnostics[1] and v.diagnostics[1].message))
  end
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(scaleX: audio(band: low, channel: x)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == '[Number]' and v.diagnostics[1].message == "audio() channel must be a positive integer from 1 to 32 (got Number): '[Number]'", tostring(v.diagnostics[1] and v.diagnostics[1].message))
  end
  do
    local v1 = compiler.validate(compiler.parse(compiler.lex('search synth\nif (0 / 0) { noise().write(o0) }\nrender(o0)')))
    local v2 = compiler.validate(compiler.parse(compiler.lex('search synth\nlet x = 1 / 0\nif (x) { noise().write(o0) }\nrender(o0)')))
    assert(v1.plans[1].cond == false and v2.plans[1].cond == false, 'non-finite if condition must clone to null/false')
  end
  do
    local negMul = compileStages('search synth, filter\nnoise().adjust(brightness: 0 * -1).write(o0)\nrender(o0)')
    local dblNeg = compileStages('search synth, filter\nnoise().adjust(brightness: -(-0)).write(o0)\nrender(o0)')
    assert(isNegZero(negMul.plans[1].chain[2].args.brightness), '0 * -1 should retain -0 on float param')
    assert(not isNegZero(dblNeg.plans[1].chain[2].args.brightness), '-(-0) should normalize to +0 on float param')
  end
  assert(json.encode({ a = 1 / 0, b = -1 / 0, c = 0 / 0, d = tonumber('-0') }) == '{"a":null,"b":null,"c":null,"d":0}')
end
