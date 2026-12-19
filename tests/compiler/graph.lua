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

-- Color constructors preserve the supplied components like their array literals, and a
-- malformed constructor gives S002 with the parameter's default (upstream GAP-086).
do
  local compiler = require('noisemaker.compiler.init')
  local function colorArg(source, op)
    local result = compiler.validate(compiler.parse(compiler.lex('search synth, filter\n' .. source .. '.write(o0)\nrender(o0)')))
    local codes = {}
    for _, d in ipairs(result.diagnostics) do codes[#codes + 1] = d.code end
    for _, entry in ipairs(result.plans[1].chain) do
      if entry.op == op then return entry.args.color, codes end
    end
    error('missing step ' .. op)
  end
  local function same(actual, expected, label)
    assert(#actual == #expected, label)
    for i = 1, #expected do assert(actual[i] == expected[i], label) end
  end
  for _, case in ipairs({
    {call = 'solid(color: %s)', op = 'synth.solid', fallback = {0.5, 0.5, 0.5}},
    {call = 'solid().tint(color: %s)', op = 'filter.tint', fallback = {1, 1, 1}},
  }) do
    for _, form in ipairs({'vec3(0.3, 0.2, 0.25)', '[0.3, 0.2, 0.25]'}) do
      local value, codes = colorArg(case.call:format(form), case.op)
      same(value, {0.3, 0.2, 0.25}, form); same(codes, {}, form)
    end
    for _, form in ipairs({'vec4(0.3, 0.2, 0.25, 0.4)', '[0.3, 0.2, 0.25, 0.4]'}) do
      local value, codes = colorArg(case.call:format(form), case.op)
      same(value, {0.3, 0.2, 0.25, 0.4}, form); same(codes, {}, form)
    end
    for _, form in ipairs({'vec2(0.3, 0.2)', 'vec3(0.3, 0.2)', 'vec3(0.3, 0.2, 0.25, 0.4)',
      'vec4(0.3, 0.2, 0.25)', 'vec4(0.3, 0.2, 0.25, 0.4, 1)'}) do
      local value, codes = colorArg(case.call:format(form), case.op)
      same(value, case.fallback, form); same(codes, {'S002'}, form)
    end
    -- The parser refuses mixed positional and keyword arguments (P007), so a
    -- kwargs-bearing constructor cannot reach the validator's constructor branch.
    for _, form in ipairs({'vec3(0.3, 0.2, 0.25, bogus: 1)', 'vec4(0.3, 0.2, 0.25, 0.4, bogus: 1)'}) do
      assert(not pcall(colorArg, case.call:format(form), case.op), form)
    end
  end
  print('compiler color constructor checks passed')
end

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
 local source='search synth, mixer\nsolid(color: #ff0000).alphaMask(tex: solid(color: #808080), baseTex: solid(color: #0000ff)).write(o0)\nrender(o0)'
 for iteration=1,3 do
  local graph=assert(compiler.compile(source))
  assert(math.abs(graph.passes[2].uniforms.color[1]-128/255)<1e-12,'Nested argument order changed across compiles')
  assert(graph.passes[3].uniforms.color[3]==1 and graph.passes[3].uniforms.color[1]==0)
 end
end

-- Non-finite numbers, negative zero, structural-clone let semantics, define suffixes, and JSON encoding.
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

  -- Direct non-finite and negative-zero scaleX clamping and S002 formatting
  for _, case in ipairs({
    { expr = '1 / 0', expected = 100, got = 'Infinity', clamped = '100', ident = 'Infinity' },
    { expr = '-1 / 0', expected = 1, got = '-Infinity', clamped = '1', ident = '-Infinity' },
    { expr = '0 / 0', nan = true, got = 'NaN', clamped = 'NaN', ident = '[Number]' },
    { expr = '-0', expected = 1, got = '0', clamped = '1', ident = '[Number]' },
  }) do
    local v, e = compileStages('search synth\nnoise(scaleX: ' .. case.expr .. ').write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[1].args.scaleX
    if case.nan then assert(arg ~= arg, 'expected NaN for ' .. case.expr)
    else assert(arg == case.expected, 'expected ' .. tostring(case.expected) .. ' for ' .. case.expr .. ', got ' .. tostring(arg)) end
    assert(#v.diagnostics == 1, 'expected 1 diagnostic for ' .. case.expr)
    local d = v.diagnostics[1]
    assert(d.code == 'S002', d.code)
    local expectedMsg = "Argument out of range for 'scaleX' in noise() (got " .. case.got .. ', clamped to ' .. case.clamped .. ')'
    assert(d.message == expectedMsg, 'message mismatch for ' .. case.expr .. ': ' .. tostring(d.message))
    assert(d.identifier == case.ident, 'identifier mismatch for ' .. case.expr .. ': ' .. tostring(d.identifier))
    assert(json.decode(json.encode(v)))
    assert(json.decode(json.encode(e)))
  end

  -- let-bound non-finite and negative-zero values keep their sign through the structural clone
  for _, case in ipairs({
    { expr = '1 / 0', value = 100, message = "Argument out of range for 'scaleX' in noise() (got Infinity, clamped to 100)", identifier = 'Infinity' },
    { expr = '-1 / 0', value = 1, message = "Argument out of range for 'scaleX' in noise() (got -Infinity, clamped to 1)", identifier = '-Infinity' },
    { expr = '0 / 0', nan = true, message = "Argument out of range for 'scaleX' in noise() (got NaN, clamped to NaN)", identifier = '[Number]' },
    { expr = '-0', value = 1, message = "Argument out of range for 'scaleX' in noise() (got 0, clamped to 1)", identifier = '[Number]' },
  }) do
    local v = compileStages('search synth\nlet x = ' .. case.expr .. '\nnoise(scaleX: x).write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[1].args.scaleX
    assert(type(arg) == 'table' and arg._varRef == 'x', 'let ' .. case.expr .. ' scaleX')
    if case.nan then assert(arg.value ~= arg.value, 'expected NaN for let ' .. case.expr)
    else assert(arg.value == case.value, 'let ' .. case.expr .. ' scaleX value') end
    assert(#v.diagnostics == 1)
    assert(v.diagnostics[1].message == case.message, v.diagnostics[1].message)
    assert(v.diagnostics[1].identifier == case.identifier, tostring(v.diagnostics[1].identifier))
  end

  -- let-bound non-finite values keep their sign, so the range check reports them
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(speed: x).write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[1].args.speed
    assert(type(arg) == 'table' and arg._varRef == 'x' and arg.value == 100, 'let 1/0 speed')
    assert(#v.diagnostics == 1, 'expected one diagnostic for speed')
    assert(v.diagnostics[1].message == "Argument out of range for 'speed' in noise() (got Infinity, clamped to 100)", v.diagnostics[1].message)
    assert(v.diagnostics[1].identifier == 'Infinity', tostring(v.diagnostics[1].identifier))
  end
  do
    local v = compileStages('search synth, filter\nlet x = 1 / 0\nnoise().adjust(brightness: x).write(o0)\nrender(o0)')
    local arg = v.plans[1].chain[2].args.brightness
    assert(type(arg) == 'table' and arg._varRef == 'x' and arg.value == 10, 'let 1/0 brightness')
    assert(#v.diagnostics == 1, 'expected one diagnostic for brightness')
    assert(v.diagnostics[1].message == "Argument out of range for 'brightness' in adjust() (got Infinity, clamped to 10)", v.diagnostics[1].message)
    assert(v.diagnostics[1].identifier == 'Infinity', tostring(v.diagnostics[1].identifier))
  end

  -- Direct and let-bound compile-time define suffixes and negative-zero preservation/normalization
  for _, case in ipairs({
    { expr = '1 / 0', suffix = '__LOOP_OFFSET_Infinity__NOISE_TYPE_10', diags = 0 },
    { expr = '-1 / 0', suffix = '__LOOP_OFFSET_-Infinity__NOISE_TYPE_10', diags = 0 },
    { expr = '0 / 0', suffix = '__LOOP_OFFSET_NaN__NOISE_TYPE_10', diags = 1 },
    { expr = '-0', suffix = '__LOOP_OFFSET_0__NOISE_TYPE_10', diags = 0, negZero = true },
    { expr = '100000000000000000000', suffix = '__LOOP_OFFSET_100000000000000000000__NOISE_TYPE_10', diags = 0 },
    { expr = '1000000000000000000000', suffix = '__LOOP_OFFSET_1e+21__NOISE_TYPE_10', diags = 0 },
    { expr = '0.0000001', suffix = '__LOOP_OFFSET_1e-7__NOISE_TYPE_10', diags = 0 },
    { expr = '0.000001', suffix = '__LOOP_OFFSET_0.000001__NOISE_TYPE_10', diags = 0 },
  }) do
    local v, e = compileStages('search synth\nnoise(loopOffset: ' .. case.expr .. ').write(o0)\nrender(o0)')
    assert(#v.diagnostics == case.diags, 'diag count for loopOffset ' .. case.expr)
    assert(e.passes[1].program == 'node_0_noise' .. case.suffix, 'program mismatch for ' .. case.expr .. ': ' .. tostring(e.passes[1].program))
    if case.negZero then
      assert(isNegZero(v.plans[1].chain[1].args.loopOffset), 'direct -0 loopOffset should retain -0 in plan')
    end
    local encoded = json.encode(e)
    assert(json.decode(encoded))
    if case.negZero then
      assert(json.encode(e.passes[1].uniforms):find('"loopOffset":0', 1, true) and not json.encode(e.passes[1].uniforms):find('"loopOffset":-0', 1, true), 'json.encode must format -0 as 0')
    end
  end
  do
    local v, e = compileStages('search synth\nlet x = 1 / 0\nnoise(loopOffset: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0)
    assert(v.plans[1].chain[1].args.loopOffset.value == math.huge)
    assert(e.passes[1].program == 'node_0_noise__LOOP_OFFSET_Infinity__NOISE_TYPE_10', tostring(e.passes[1].program))
    assert(json.decode(json.encode(e)))
  end
  do
    local v, e = compileStages('search synth\nlet x = -0\nnoise(loopOffset: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0)
    local val = v.plans[1].chain[1].args.loopOffset.value
    assert(val == 0 and isNegZero(val), 'let -0 should keep its sign')
    assert(e.passes[1].program == 'node_0_noise__LOOP_OFFSET_0__NOISE_TYPE_10', tostring(e.passes[1].program))
  end

  -- Color, automation, and condition diagnostics/evaluation for non-finite and let-bound values
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nsolid(color: x).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity', tostring(v.diagnostics[1] and v.diagnostics[1].identifier))
  end
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(scaleX: osc(min: x)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity' and v.diagnostics[1].message == "osc() min must resolve to a finite number: 'Infinity'", tostring(v.diagnostics[1] and v.diagnostics[1].message))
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
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity' and v.diagnostics[1].message == 'audio() band must resolve to an integer from 0 to 4 (got Infinity)', tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].args.scaleX.band == values.UNDEFINED, 'invalid let-bound audio() band must stay present as undefined')
  end
  do
    local v = compileStages('search synth\nnoise(scaleX: audio(band: low, channel: 1 / 0)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity' and v.diagnostics[1].message == 'audio() channel must be a positive integer from 1 to 32 (got Infinity)', tostring(v.diagnostics[1] and v.diagnostics[1].message))
  end
  do
    local v = compileStages('search synth\nlet x = 1 / 0\nnoise(scaleX: audio(band: low, channel: x)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1 and v.diagnostics[1].identifier == 'Infinity' and v.diagnostics[1].message == 'audio() channel must be a positive integer from 1 to 32 (got Infinity)', tostring(v.diagnostics[1] and v.diagnostics[1].message))
  end
  do
    local v1 = compiler.validate(compiler.parse(compiler.lex('search synth\nif (0 / 0) { noise().write(o0) }\nrender(o0)')))
    local v2 = compiler.validate(compiler.parse(compiler.lex('search synth\nlet x = 1 / 0\nif (x) { noise().write(o0) }\nrender(o0)')))
    assert(v1.plans[1].cond == true and v2.plans[1].cond == true, 'non-finite if condition stays truthy')
  end
  do
    local negMul = compileStages('search synth\nnoise(loopOffset: 0 * -1).write(o0)\nrender(o0)')
    local dblNeg = compileStages('search synth\nnoise(loopOffset: -(-0)).write(o0)\nrender(o0)')
    assert(isNegZero(negMul.plans[1].chain[1].args.loopOffset), '0 * -1 should retain -0 in plan')
    assert(not isNegZero(dblNeg.plans[1].chain[1].args.loopOffset), '-(-0) should normalize to +0 in plan')
  end
  assert(json.encode({ a = 1 / 0, b = -1 / 0, c = 0 / 0, d = tonumber('-0') }) == '{"a":null,"b":null,"c":null,"d":0}')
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

  -- Chained aliases, and a filter alias called by its alias name on a chain step
  do
    local v = validateSource('search synth, filter\nlet a = noise\nlet b = a\nlet f = adjust\nb(scaleX: 5).f(brightness: 0.25).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected chained alias to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX == 5)
    assert(v.plans[1].chain[2].op == 'filter.adjust' and v.plans[1].chain[2].args.brightness == 0.25)
  end
  do
    -- The chain step names the alias `f`, not the effect, so the step resolves to
    -- filter.adjust only when the alias rewrite supplies the effect name.
    local v = validateSource('search synth, filter\nlet f = adjust\nnoise().f(brightness: 0.25).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected filter alias on a chain step to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise')
    assert(v.plans[1].chain[2].op == 'filter.adjust' and v.plans[1].chain[2].args.brightness == 0.25)
  end

  -- Partial application and chained partial built from bare alias, plus nested chain value
  do
    local v = validateSource('search synth, mixer\nlet a = noise\nlet b = a(scaleX: 5)\nlet a = cell\nlet c = b(octaves: 3)\nc().blendMode(tex: b(octaves: 4)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected partial-from-alias to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.scaleX == 5 and v.plans[1].chain[1].args.octaves == 3)
    assert(v.plans[1].chain[2].op == 'synth.noise' and v.plans[1].chain[2].args.scaleX == 5 and v.plans[1].chain[2].args.octaves == 4)
    assert(v.plans[1].chain[3].op == 'mixer.blendMode')
  end

  -- Search namespace precedence and from() override on alias
  do
    local v = validateSource('search classicNoisedeck, synth\nlet n = noise\nn().write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0)
    assert(v.plans[1].chain[1].op == 'classicNoisedeck.noise')
  end
  do
    local v = validateSource('search synth, classicNoisedeck\nlet n = noise\nfrom(classicNoisedeck, n()).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0)
    assert(v.plans[1].chain[1].op == 'classicNoisedeck.noise')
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
    local v = validateSource('search synth, mixer\nlet noise = noise(5)\nnoise().blendMode(tex: noise(3)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0 and v.plans[1].chain[2].op == 'synth.noise'
      and v.plans[1].chain[2].args.type == 5 and v.plans[1].chain[2].args.octaves == 5
      and v.plans[1].chain[2].args.scaleX == 3)
  end

  -- A nested call through a rebound partial, and a second nested step, each bind on their own
  do
    local v = validateSource('search synth, mixer\nlet a = noise(5)\nlet a = a(3)\na().blendMode(tex: a(4)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected rebound-partial nested call to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.type == 5
      and v.plans[1].chain[1].args.octaves == 3)
    assert(v.plans[1].chain[2].op == 'synth.noise' and v.plans[1].chain[2].args.type == 5
      and v.plans[1].chain[2].args.octaves == 3 and v.plans[1].chain[2].args.scaleX == 4)
  end
  do
    local v = validateSource('search synth, mixer\nlet noise = noise(5)\nnoise().blendMode(tex: noise(3)).blendMode(tex: noise(4), mix: 0.5).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected two nested steps to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[2].op == 'synth.noise' and v.plans[1].chain[2].args.octaves == 5
      and v.plans[1].chain[2].args.scaleX == 3)
    assert(v.plans[1].chain[4].op == 'synth.noise' and v.plans[1].chain[4].args.octaves == 5
      and v.plans[1].chain[4].args.scaleX == 4)
    assert(v.plans[1].chain[5].op == 'mixer.blendMode' and v.plans[1].chain[5].args.mix == 0.5)
  end
  do
    -- The nested call resolves under the selected namespace, not the registry default.
    local v = validateSource('search classicNoisedeck, synth, mixer\nlet n = noise\nn().blendMode(tex: n(3)).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 0, 'expected namespace-selected nested call to compile: ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
    assert(v.plans[1].chain[1].op == 'classicNoisedeck.noise' and v.plans[1].chain[1].args.type == 10)
    assert(v.plans[1].chain[2].op == 'classicNoisedeck.noise' and v.plans[1].chain[2].args.type == 3)
  end

  -- Unknown and out-of-search aliases keep S001 Unknown effect on the alias name
  do
    -- 'bogus' is not an effect name in any namespace.
    local v = validateSource('search synth\nlet x = bogus\nx().write(o0)\nrender(o0)')
    local foundS001 = false
    for _, d in ipairs(v.diagnostics) do
      if d.code == 'S001' and d.message == "Unknown effect: 'x'" then foundS001 = true end
    end
    assert(foundS001, "bogus: expected S001 Unknown effect: 'x'")
  end
  do
    -- 'adjust' is a registry effect that the search order does not name, so the alias
    -- stays unresolved and the diagnostic names the alias, not the effect.
    local v = validateSource('search synth\nlet x = adjust\nnoise().x(brightness: 0.25).write(o0)\nrender(o0)')
    assert(#v.diagnostics == 1, 'expected one diagnostic, got ' .. #v.diagnostics)
    assert(v.diagnostics[1].code == 'S001' and v.diagnostics[1].message == "Unknown effect: 'x'",
      tostring(v.diagnostics[1] and v.diagnostics[1].message))
    -- The same out-of-search effect written without an alias still reports its own name.
    local literal = validateSource('search synth\nnoise().adjust(brightness: 0.25).write(o0)\nrender(o0)')
    assert(#literal.diagnostics == 1, 'expected one diagnostic, got ' .. #literal.diagnostics)
    assert(literal.diagnostics[1].code == 'S001' and literal.diagnostics[1].message == "Unknown effect: 'adjust'",
      tostring(literal.diagnostics[1] and literal.diagnostics[1].message))
  end

  do
    local registry = require('noisemaker.catalog.registry')
    local source = 'search synth, mixer\nlet b = blendMode\nnoise().b(tex: noise(3)).write(o0)\nrender(o0)'

    local function assertCompiled(label)
      local v = validateSource(source)
      assert(#v.diagnostics == 0, label .. ': ' .. tostring(v.diagnostics[1] and v.diagnostics[1].message))
      assert(v.plans[1].chain[1].op == 'synth.noise' and v.plans[1].chain[1].args.type == 10)
      assert(v.plans[1].chain[2].op == 'synth.noise' and v.plans[1].chain[2].args.type == 3)
      assert(v.plans[1].chain[3].op == 'mixer.blendMode')
      assert(v.plans[1].chain[4].op == '_write')
    end

    assertCompiled('catalog')

    local effects = registry.getAllEffects()
    local keys = { 'mixer.blendMode', 'mixer/blendMode', 'mixer/BlendMode', 'blendMode' }
    local saved = {}
    for _, key in ipairs(keys) do saved[key] = effects[key] end
    local function registerOverride(change)
      local override = {}
      for key, value in pairs(effects['mixer.blendMode']) do override[key] = value end
      override.shaders = { blendMode = { glsl = 'out vec4 fragColor;\nvoid main(){fragColor=vec4(1.0);}' } }
      change(override)
      local registered, registrationErrors = registry.registerEffect('mixer.blendMode', override)
      assert(registered, registrationErrors and registrationErrors[1] and registrationErrors[1].message)
    end

    registerOverride(function(override) override.starter = true end)
    local registeredStarter = validateSource(source)
    for _, key in ipairs(keys) do effects[key] = saved[key] end
    assert(#registeredStarter.diagnostics == 1, 'expected one diagnostic, got ' .. #registeredStarter.diagnostics)
    assert(registeredStarter.diagnostics[1].code == 'S005' and registeredStarter.diagnostics[1].message == "Illegal chain structure: 'b'",
      tostring(registeredStarter.diagnostics[1] and registeredStarter.diagnostics[1].message))
    assert(registeredStarter.diagnostics[1].identifier == 'b')
    assert(registeredStarter.diagnostics[1].location.line == 3 and registeredStarter.diagnostics[1].location.column == 9,
      tostring(registeredStarter.diagnostics[1].location and registeredStarter.diagnostics[1].location.line))

    registerOverride(function(override)
      override.passes = { { name = 'render', program = 'blendMode', outputs = { fragColor = 'outputTex' } } }
    end)
    local rejected = validateSource(source)
    for _, key in ipairs(keys) do effects[key] = saved[key] end
    assert(#rejected.diagnostics == 1, 'expected one diagnostic, got ' .. #rejected.diagnostics)
    assert(rejected.diagnostics[1].code == 'S005' and rejected.diagnostics[1].message == "Illegal chain structure: 'b'",
      tostring(rejected.diagnostics[1] and rejected.diagnostics[1].message))
    assert(rejected.diagnostics[1].identifier == 'b')

    assertCompiled('catalog after the starter registration is cleared')

    for _, input in ipairs({ 'inputGeo', 'inputXyz', 'inputVel', 'inputRgba' }) do
      local geo = { name = 'Geo input', namespace = 'user', func = 'geoInput', globals = {},
        passes = { { name = 'render', program = 'main', inputs = { tex = input }, outputs = { fragColor = 'outputTex' } } },
        shaders = { main = { glsl = 'out vec4 fragColor;\nvoid main(){fragColor=vec4(1.0);}' } } }
      local registeredGeo, geoErrors = registry.registerEffect(geo)
      assert(registeredGeo, geoErrors and geoErrors[1] and geoErrors[1].message)
      local geoResult = validateSource('search user, synth\nnoise().geoInput().write(o0)\nrender(o0)')
      for _, key in ipairs({ 'user.geoInput', 'user/Geo input', 'geoInput' }) do registry.unregisterEffect(key) end
      assert(#geoResult.diagnostics == 0, input .. ': ' .. tostring(geoResult.diagnostics[1] and geoResult.diagnostics[1].message))
    end
  end
end
