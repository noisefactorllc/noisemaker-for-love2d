local compiler = require('noisemaker.compiler.init')
local discreteInt = require('noisemaker.compiler.discrete_int')
local uintMath = require('noisemaker.runtime.uint_math')
local resources = require('noisemaker.runtime.resources')
local includes = require('noisemaker.shaders.includes')
local adapter = require('noisemaker.shaders.adapter')
local registry = require('noisemaker.catalog.registry')
local effectValidator = require('noisemaker.catalog.effect_validator')
require('tests.compiler.f_language')
require('tests.compiler.f_resources')
require('tests.compiler.f_state')
require('tests.compiler.f_nonfinite')
require('tests.compiler.f_view_defaults')
require('tests.compiler.f_simulation')

local function hasCode(diags, code, severity)
  for _, d in ipairs(diags or {}) do
    if d.code == code and (severity == nil or d.severity == severity) then return true end
  end
  return false
end

-- 1. Bit-exact uint32 hash library (verified against full hash-bitexact.json vectors)
do
  local json = require('noisemaker.json')
  local function readFixture(relPath)
    if love and love.filesystem and love.filesystem.read then
      local data = love.filesystem.read(relPath)
      if data then return data end
    end
    local src = debug.getinfo(1, 'S').source or ''
    local dir = src:match('^@(.+)[/\\][^/\\]+$')
    local candidates = { relPath }
    if dir then candidates[#candidates + 1] = dir .. '/../' .. relPath end
    for _, path in ipairs(candidates) do
      local f = io.open(path, 'rb')
      if f then
        local content = f:read('*a')
        f:close()
        return content
      end
    end
    error('Unable to read fixture: ' .. relPath)
  end
  local fixture = json.decode(readFixture('tests/fixtures/hash-bitexact.json'))
  for _, v in ipairs(fixture.hash_u32) do
    assert(uintMath.hash_u32(v.input) == v.output, 'hash_u32 mismatch for ' .. tostring(v.input))
    assert(uintMath.hash_to_unorm(v.output) == v.unorm, 'hash_to_unorm mismatch for ' .. tostring(v.input))
  end
  for _, v in ipairs(fixture.hash_uvec2) do
    assert(uintMath.hash_uvec2(v.input[1], v.input[2]) == v.output, 'hash_uvec2 mismatch')
  end
  for _, v in ipairs(fixture.hash_uvec3) do
    assert(uintMath.hash_uvec3(v.input[1], v.input[2], v.input[3]) == v.output, 'hash_uvec3 mismatch')
  end
  for _, v in ipairs(fixture.hash_uvec4) do
    assert(uintMath.hash_uvec4(v.input[1], v.input[2], v.input[3], v.input[4]) == v.output, 'hash_uvec4 mismatch')
  end
  for _, v in ipairs(fixture.pcg3d) do
    local x, y, z = uintMath.pcg3d(v.input[1], v.input[2], v.input[3])
    assert(x == v.output[1] and y == v.output[2] and z == v.output[3], 'pcg3d mismatch')
  end
  for _, v in ipairs(fixture.cell_hash2) do
    assert(uintMath.cell_hash2(v.cell[1], v.cell[2], v.seed) == v.output, 'cell_hash2 mismatch')
  end
  for _, v in ipairs(fixture.cell_hash3) do
    assert(uintMath.cell_hash3(v.cell[1], v.cell[2], v.cell[3], v.seed) == v.output, 'cell_hash3 mismatch')
  end
  for _, v in ipairs(fixture.lattice_floor2) do
    local cx, cy = uintMath.lattice_i32(v.coord[1]), uintMath.lattice_i32(v.coord[2])
    assert(cx == v.cell[1] and cy == v.cell[2], 'lattice_floor2 cell mismatch')
    assert(uintMath.cell_hash2(cx, cy, v.seed) == v.output, 'lattice_floor2 output mismatch')
  end
  for _, v in ipairs(fixture.seed_u32) do
    assert(uintMath.seed_u32(v.input) == v.output, 'seed_u32 mismatch')
  end
  for _, v in ipairs(fixture.rand_u32) do
    assert(uintMath.rand_u32(v.seed, v.index) == v.output, 'rand_u32 mismatch')
  end
  for _, v in ipairs(fixture.rand_f32) do
    assert(uintMath.rand_f32(v.seed, v.index) == v.output, 'rand_f32 mismatch')
  end
  for _, v in ipairs(fixture.lattice_i32) do
    local cell = uintMath.lattice_i32(v.input)
    assert(cell == v.output and uintMath.u32(cell) == v.u32_bits, 'lattice_i32 mismatch')
  end
  for _, v in ipairs(fixture.lattice_ivec3) do
    local cx, cy, cz = uintMath.lattice_i32(v.coord[1]), uintMath.lattice_i32(v.coord[2]), uintMath.lattice_i32(v.coord[3])
    assert(cx == v.cell[1] and cy == v.cell[2] and cz == v.cell[3], 'lattice_ivec3 cell mismatch')
    assert(uintMath.cell_hash3(cx, cy, cz, v.seed) == v.output, 'lattice_ivec3 output mismatch')
  end
end

-- 2. Fail-closed comment-aware GLSL #include expansion + adapter wiring
do
  local src = '#version 300 es\nprecision highp float;\n// #include "bad/path.glsl"\n/* #include "../evil.glsl" */\n#include "shared/hash.glsl"\nout vec4 fragColor;\nvoid main() {\n  uint h = nm_hash_u32(42u);\n  fragColor = vec4(nm_hash_to_unorm(h), 0.0, 0.0, 1.0);\n}\n'
  local adapted, err = adapter.adapt({ glsl = src, path = 'test.glsl' })
  assert(adapted and not err, 'valid #include "shared/hash.glsl" failed: ' .. tostring(err and err.detail))
  assert(adapted.pixel:find('nm_hash_u32', 1, true) and not adapted.pixel:find('#include "shared/hash.glsl"', 1, true))

  for _, bad in ipairs({
    '#include "../hash.glsl"\nvoid main(){}',
    '#include "other/hash.glsl"\nvoid main(){}',
    '#include "shared/nonexistent.glsl"\nvoid main(){}',
    '#include <shared/hash.glsl>\nvoid main(){}',
    '#include "shared/sub/hash.glsl"\nvoid main(){}',
    '#include "shared/hash.glsl" extra\nvoid main(){}',
  }) do
    local res, ierr = adapter.adapt({ glsl = bad, path = 'bad.glsl' })
    assert(res == nil and ierr and ierr.code == 'ERR_SHADER_INCLUDE', 'expected ERR_SHADER_INCLUDE for: ' .. bad)
  end

  local cycRes, cycErr = includes.expand('#include "shared/a.glsl"\n', {
    resolver = function(target)
      if target == 'shared/a.glsl' then return '#include "shared/b.glsl"\n' end
      if target == 'shared/b.glsl' then return '#include "shared/a.glsl"\n' end
    end
  })
  assert(cycRes == nil and cycErr and cycErr.code == 'ERR_SHADER_INCLUDE', 'expected cycle rejection')

  local verRes, verErr = includes.expand('#include "shared/v.glsl"\n', {
    resolver = function() return '#version 300 es\n' end
  })
  assert(verRes == nil and verErr and verErr.code == 'ERR_SHADER_INCLUDE', 'expected #version rejection in shared header')
end

-- 3. shaders pragma (three precisions + placement + adjacency + contextual ident)
do
  for _, ver in ipairs({'1', '1.0', '1.0.353'}) do
    local ast = compiler.parse(compiler.lex('search synth\nshaders ' .. ver .. '\nnoise().write(o0)\nrender(o0)'))
    assert(ast.shaders and ast.shaders.value == ver, 'expected shaders ' .. ver)
  end
  local noPragma = compiler.parse(compiler.lex('search synth\nnoise().write(o0)\nrender(o0)'))
  assert(noPragma.shaders == nil, 'AST without shaders pragma must omit shaders field')

  for _, badSrc in ipairs({
    'shaders 1\nsearch synth\nnoise().write(o0)\nrender(o0)',
    'search synth\nshaders 1\nshaders 1.0\nnoise().write(o0)\nrender(o0)',
    'search synth\nnoise().write(o0)\nshaders 1\nrender(o0)',
    'search synth\nlet x = 1\nshaders 1\nnoise().write(o0)\nrender(o0)',
    'search synth\nnoise().write(o0)\nrender(o0)\nshaders 1',
    'search synth\nshaders 2.0\nnoise().write(o0)\nrender(o0)',
    'search synth\nshaders 1.01\nnoise().write(o0)\nrender(o0)',
    'search synth\nshaders 1.0.353.4\nnoise().write(o0)\nrender(o0)',
    'search synth\nshaders 1.0 .353\nnoise().write(o0)\nrender(o0)',
    'search synth\nshaders 1 foo\nnoise().write(o0)\nrender(o0)',
  }) do
    local ok, err = pcall(function() return compiler.parse(compiler.lex(badSrc)) end)
    assert(not ok and type(err) == 'table' and err.diagnostic and err.diagnostic.code == 'P014',
      'expected P014 for: ' .. badSrc .. ' got ' .. tostring(err and err.diagnostic and err.diagnostic.code or err))
  end

  local ctxOk = compiler.parse(compiler.lex('search synth\nlet shaders = 2\nnoise(octaves: shaders).write(o0)\nrender(o0)'))
  assert(ctxOk.shaders == nil, 'let shaders = 2 must remain valid')
end

-- 4. Discrete integer coercion (binary64 Math.round, round-before-clamp, S016)
do
  assert(discreteInt.jsRound(0.49999999999999994) == 0)
  assert(discreteInt.jsRound(0.5) == 1)
  assert(discreteInt.jsRound(-0.5) == 0)
  assert(discreteInt.jsRound(-0.5000000000000001) == -1)
  assert(discreteInt.jsRound(-1.5) == -1)
  assert(discreteInt.jsRound(2.5) == 3)

  local c1 = discreteInt.coerce(0.6, 1, 8)
  assert(c1.ok and c1.value == 1 and not c1.clamped, 'round-before-clamp: 0.6 rounds to 1 without clamp')
  local c2 = discreteInt.coerce(0.4, 1, 8)
  assert(c2.ok and c2.value == 1 and c2.clamped, 'round-before-clamp: 0.4 rounds to 0 then clamps to 1')
  local c3 = discreteInt.coerce(16777215, -20000000, 20000000)
  assert(c3.ok and c3.value == 16777215)
  local c4 = discreteInt.coerce(16777216, 1, 8)
  assert(not c4.ok and c4.reason == 'out_of_exact_range')
  local c5 = discreteInt.coerce(-16777216, 1, 8)
  assert(not c5.ok and c5.reason == 'out_of_exact_range')
  local c6 = discreteInt.coerce(0 / 0, 1, 8)
  assert(not c6.ok and c6.reason == 'non_finite')
  local c7 = discreteInt.coerce(3, 0 / 0, math.huge)
  assert(c7.ok and c7.value == 3 and not c7.clamped, 'non-finite bounds must be ignored')
  local c8 = discreteInt.coerce(-5, -math.huge, 0 / 0)
  assert(c8.ok and c8.value == -5 and not c8.clamped, 'non-finite bounds must not clamp')

  require('tests.compiler.discrete_int_bounds')

  local vOk = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(octaves: 2.6).write(o0)\nrender(o0)')))
  assert(vOk.plans[1].chain[1].args.octaves == 3 and #vOk.diagnostics == 0)

  local vInf = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(octaves: 1/0).write(o0)\nrender(o0)')))
  assert(hasCode(vInf.diagnostics, 'S016', 'error'), 'expected S016 for 1/0')

  local vBig = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(octaves: 16777216).write(o0)\nrender(o0)')))
  assert(hasCode(vBig.diagnostics, 'S016', 'error'), 'expected S016 for 2^24')
end

-- 4b. Authored integer functions resolve from the frame state (W25 wave A)
do
  assert(discreteInt.coerce(-16777216, -10, 10, true).value == -10, 'a post-clamp check accepts a value that clamps into range')
  assert(not discreteInt.coerce(16777216, nil, nil, true).ok, 'a post-clamp check rejects |value| >= 2^24 without bounds')
  assert(not discreteInt.coerce(0 / 0, 10, 10, true).ok, 'a post-clamp check still rejects non-finite values')

  local rendererMod = require('noisemaker.runtime.renderer')
  local function seamlessPass(graph)
    for _, pass in ipairs(graph.passes or {}) do if pass.effectFunc == 'seamless' then return pass end end
  end
  for _, case in ipairs({
    { expression = 'frame', first = 3, next = 10 },
    { expression = '() => frame + 0.5', first = 4, next = 10 },
    { expression = 'seed', first = 5, next = 5 },
    { expression = '() => seed + 1', first = 6, next = 6 },
  }) do
    local graph = assert(compiler.compile('search synth, filter\nseed 5\nsolid().seamless(repeat: ' .. case.expression .. ').write(o0)\nrender(o0)'))
    local pass = assert(seamlessPass(graph), 'expected a seamless pass for ' .. case.expression)
    local authored = pass.uniforms['repeat']
    assert(type(authored) == 'table' and type(authored.fn) == 'function', 'the authored integer function must stay on the pass')
    local first = rendererMod._resolved({ graph = graph }, pass, 0, { frame = 3 }, {})
    assert(first['repeat'] == case.first, case.expression .. ' with frame 3 resolved ' .. tostring(first['repeat']))
    local clamped = rendererMod._resolved({ graph = graph }, pass, 0, { frame = discreteInt.EXACT_INT_LIMIT }, {})
    assert(clamped['repeat'] == case.next, case.expression .. ' at 2^24 resolved ' .. tostring(clamped['repeat']))
    assert(pass.uniforms['repeat'] == authored, 'resolving must not rewrite the authored value')
  end

  local seededGraph = assert(compiler.compile('search synth, filter\nseed 5\nsolid().seamless(repeat: () => seed + 1).write(o0)\nrender(o0)'))
  local seededPass = assert(seamlessPass(seededGraph))
  local frameSeeded = rendererMod._resolved({ graph = seededGraph }, seededPass, 0, { seed = 9 }, {})
  assert(frameSeeded['repeat'] == 10, 'a numeric frame seed shadows the call seed in an authored function (got ' .. tostring(frameSeeded['repeat']) .. ')')

  -- A non-numeric frame entry still shadows the call seed, as `with(state)` does.
  local identGraph = assert(compiler.compile('search synth, filter\nseed 5\nsolid().seamless(repeat: () => seed).write(o0)\nrender(o0)'))
  local identPass = assert(seamlessPass(identGraph))
  local identArg = assert(identPass.uniforms['repeat'])
  assert(identArg.fn({ seed = '7' }) == '7', 'a string frame seed shadows the call seed in an authored function')

  -- The renderer's flat global map holds authored pass values, so the frame state
  -- can carry a function under `seed`. A function-valued entry is a pass value, not a
  -- frame seed, so the authored function reads the call seed.
  local collidedGraph = assert(compiler.compile('search synth, filter\nseed 5\nnoise(seed: () => seed + 1).write(o0)\nrender(o0)'))
  local collidedArg = assert(collidedGraph.passes[1].uniforms.seed)
  local collided = assert(collidedArg.fn({ seed = collidedArg, time = 0 }))
  assert(collided == 6, 'a function-valued seed entry falls back to the call seed (got ' .. tostring(collided) .. ')')

  local oversized = { id = 'oversized', uniforms = { ['repeat'] = { fn = function() return 16777216 end } }, uniformSpecs = { ['repeat'] = { type = 'int' } } }
  assert(not pcall(rendererMod._resolved, { graph = {} }, oversized, 0, {}, {}), 'an integer function above 2^24 must raise')

  local sizingFunction = { fn = function() return 4096 end, min = 1, max = 10000 }
  local inheritingPass = { id = 'inheriting', uniforms = { stateSize = sizingFunction }, uniformSpecs = { stateSize = { type = 'int', min = 1, max = 10000 } }, inheritsStateSize = true }
  assert(rendererMod._resolved({ graph = {} }, inheritingPass, 0, {}, {}).stateSize == sizingFunction,
    'an inherited stateSize keeps its authored sizing function')
  local chainPass = { id = 'chain', uniforms = { stateSize = sizingFunction }, uniformSpecs = { stateSize = { type = 'int', min = 1, max = 10000 } }, scopedParams = { stateSize = 'stateSize_chain_0' } }
  assert(rendererMod._resolved({ graph = {} }, chainPass, 0, {}, {}).stateSize == sizingFunction,
    'a chain-scoped stateSize keeps its authored sizing function')
  local uniformPass = { id = 'uniform', uniforms = { stateSize = sizingFunction }, uniformSpecs = { stateSize = { type = 'int', min = 1, max = 10000 } } }
  assert(rendererMod._resolved({ graph = {} }, uniformPass, 0, {}, {}).stateSize == 4096,
    'a plain integer function resolves for upload')
end

-- 5. Element _id: validation, S010 duplicate handling, id_<id>@<op> state/sizing keys
do
  local badId = compiler.validate(compiler.parse(compiler.lex('search synth\nlet x = "a"\nnoise(_id: x).write(o0)\nrender(o0)')))
  assert(hasCode(badId.diagnostics, 'S001', 'error'), 'variable _id must fail S001')

  local badNumId = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(_id: 42).write(o0)\nrender(o0)')))
  assert(hasCode(badNumId.diagnostics, 'S001', 'error'), 'numeric _id must fail S001')

  local dupId = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(_id: "a").write(o0)\nnoise(_id: "a").write(o1)\nrender(o1)')))
  assert(hasCode(dupId.diagnostics, 'S010', 'warning'), 'duplicate _id must warn S010')
  assert(not dupId.plans[1].chain[1].idDuplicate and dupId.plans[2].chain[1].idDuplicate == true)

  local valReadId = compiler.validate(compiler.parse(compiler.lex('search synth, mixer\nnoise().write(o0)\nnoise().blend(tex: read(tex: o0, _id: "bad")).write(o1)\nrender(o1)')))
  assert(hasCode(valReadId.diagnostics, 'S001', 'error'), '_id on value read() must fail S001')

  local volGraph, volDiags = compiler.compile('search synth3d, synth\nnoise3d(_id: "v1", volumeSize: 32).write3d(vol0, geo0)\nread3d(vol0, geo0).write3d(vol1, geo1)\nnoise().write(o0)\nrender(o0)')
  assert(volGraph and #volDiags == 0, 'id-keyed volume compile failed')
  assert(volGraph.passes[1].uniforms['volumeSize_id_v1@synth3d.noise3d'] == 32, 'expected volumeSize_id_v1@synth3d.noise3d')
  assert(resources.isVolumeSizeUniform('volumeSize_id_v1@synth3d.noise3d') == true)
end

-- 6. Cooperating groups, private-global isolation, and Portable Effect v1/v2 admission
do
  local okA, errA = registry.registerEffect({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'PrivA',
    namespace = 'user',
    func = 'privA',
    tiling = 'exact',
    loopLevel = 'exact',
    textures = { global_shared = { width = 'screen', height = 'screen', format = 'rgba16f' } },
    passes = {
      main = { program = 'main', inputs = {}, outputs = { color = 'global_shared' } },
      finish = { program = 'main', inputs = { src = 'global_shared' }, outputs = { color = 'outputTex' } },
    },
    shaders = { main = { glsl = '#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(1.0); }' } },
  })
  assert(okA, 'v2 portable effect with object-keyed passes failed: ' .. tostring(errA and errA[1] and errA[1].message))

  local okB = registry.registerEffect({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'PrivB',
    namespace = 'user',
    func = 'privB',
    textures = { global_shared = { width = 'screen', height = 'screen', format = 'rgba16f' } },
    passes = {
      { program = 'main', inputs = { src = 'inputTex', priv = 'global_shared' }, outputs = { color = 'outputTex' } },
    },
    shaders = { main = { glsl = '#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(1.0); }' } },
  })
  assert(okB)

  local isoGraph = assert(compiler.compile('search user\nprivA().privB().write(o0)\nrender(o0)'))
  local aTex = isoGraph.passes[1].outputs.color
  local bTex = isoGraph.passes[3].inputs.priv
  assert(aTex ~= bTex, 'undeclared global_shared must be isolated between privA and privB: ' .. tostring(aTex) .. ' == ' .. tostring(bTex))

  assert(registry.registerEffect({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'CoopOwner',
    namespace = 'user',
    func = 'coopOwner',
    cooperatingGroups = { { group = 'bus', role = 'owner', resources = { global_bus = 'write' } } },
    textures = { global_bus = { width = 'screen', height = 'screen', format = 'rgba16f' } },
    passes = {
      { program = 'main', inputs = {}, outputs = { color = 'global_bus' } },
      { program = 'main', inputs = { bus = 'global_bus' }, outputs = { color = 'outputTex' } },
    },
    shaders = { main = { glsl = '#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(1.0); }' } },
  }))
  assert(registry.registerEffect({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'CoopReader',
    namespace = 'user',
    func = 'coopReader',
    cooperatingGroups = { { group = 'bus', role = 'reader', resources = { global_bus = 'read' } } },
    passes = {
      { program = 'main', inputs = { src = 'inputTex', bus = 'global_bus' }, outputs = { color = 'outputTex' } },
    },
    shaders = { main = { glsl = '#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(1.0); }' } },
  }))

  local coopGraph = assert(compiler.compile('search user\ncoopOwner(_id: "owner1").coopReader().write(o0)\nrender(o0)'))
  assert(coopGraph.passes[1].outputs.color == 'global_bus_id_owner1@user.coopOwner')
  assert(coopGraph.passes[3].inputs.bus == 'global_bus_id_owner1@user.coopOwner')

  -- Fail-closed invalid portable version / format
  local badV3 = effectValidator.validateEffectDefinition({
    format = 'noisemaker-portable-effect',
    version = 3,
    name = 'BadV3',
    passes = { { program = 'main', inputs = {}, outputs = { color = 'outputTex' } } },
  })
  assert(#badV3 > 0, 'version 3 must be rejected fail-closed')
  local badFmt = effectValidator.validateEffectDefinition({
    format = 'wrong-format',
    version = 2,
    name = 'BadFmt',
    passes = { { program = 'main', inputs = {}, outputs = { color = 'outputTex' } } },
  })
  assert(#badFmt > 0, 'wrong format must be rejected fail-closed')
end

-- 7. 2.x inline starter input binding vs shaders 1* S005 refusal
do
  assert(registry.registerEffect({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'InlineStarter',
    namespace = 'user',
    func = 'inlineStarter',
    starter = true,
    globals = {
      firstTex = { type = 'surface', default = 'none' },
      secondTex = { type = 'surface', default = 'none' },
    },
    passes = {
      { program = 'main', inputs = { a = 'firstTex', b = 'secondTex' }, outputs = { color = 'outputTex' } },
    },
    shaders = { main = { glsl = '#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(1.0); }' } },
  }))

  local g2x, d2x = compiler.compile('search synth, user\nnoise().inlineStarter().write(o0)\nrender(o0)')
  assert(g2x and #d2x == 0, '2.x inline starter must compile without S005')
  assert(g2x.passes[2].inputs.a == 'node_0_out', 'upstream 2D output must bind to first unset surface input')

  local gAuth = assert(compiler.compile('search synth, user\nnoise().write(o1)\nnoise().inlineStarter(firstTex: o1).write(o0)\nrender(o0)'))
  local inlinePass
  for _, p in ipairs(gAuth.passes) do if p.effectKey == 'user.inlineStarter' then inlinePass = p end end
  assert(inlinePass and inlinePass.inputs.a == 'global_o1', 'authored firstTex must not be overridden')
  assert(inlinePass.inputs.b == 'node_2_out', 'upstream 2D output must bind to next unset surface input')

  local v1x = compiler.validate(compiler.parse(compiler.lex('search synth, user\nshaders 1.0\nnoise().inlineStarter().write(o0)\nrender(o0)')))
  assert(hasCode(v1x.diagnostics, 'S005', 'error'), 'shaders 1.0 must reject inline starter with S005')
end

-- 8. Particle surface forwarding (emitter heightTex/diffuseTex without override leak + reset on second emitter)
do
  local emitGlobals = registry.orderedObject()
  registry.set(emitGlobals, 'heightTex', { type = 'surface', default = 'none' })
  registry.set(emitGlobals, 'diffuseTex', { type = 'surface', default = 'none' })
  assert(registry.registerEffect({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'EmitV2',
    namespace = 'user',
    func = 'emitV2',
    starter = true,
    cooperatingGroups = { { group = 'particles', role = 'owner', resources = { global_xyz = 'write', global_vel = 'write', global_rgba = 'write' } } },
    globals = emitGlobals,
    textures = {
      global_xyz = { width = 16, height = 16, format = 'rgba32f' },
      global_vel = { width = 16, height = 16, format = 'rgba32f' },
      global_rgba = { width = 16, height = 16, format = 'rgba16f' },
    },
    passes = {
      { program = 'main', inputs = {}, outputs = { color = 'global_xyz' } },
    },
    shaders = { main = { glsl = '#version 300 es\nprecision highp float;\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(1.0); }' } },
  }))
  local pGraph, pDiags = compiler.compile(table.concat({
    'search synth, user, points, render',
    'noise().write(o1)',
    'solid().write(o2)',
    'emitV2(heightTex: o1, diffuseTex: o2).flow().flow(heightTex: none).flow().emitV2(heightTex: none).flow().pointsRender().write(o0)',
    'render(o0)',
  }, '\n'))
  assert(pGraph and #pDiags == 0, 'particle surface forwarding program must compile cleanly')
  local flowPasses = {}
  for _, p in ipairs(pGraph.passes) do
    if p.effectKey == 'points.flow' and p.inputs and p.inputs.heightTex ~= nil then flowPasses[#flowPasses + 1] = p end
  end
  assert(#flowPasses == 4, 'expected 4 points.flow heightTex passes, got ' .. #flowPasses)
  assert(flowPasses[1].inputs.heightTex == 'global_o1' and flowPasses[1].uniforms.fieldActive == 1, 'first flow inherits heightTex')
  assert(flowPasses[1].inputs.diffuseTex == 'global_o2' and flowPasses[1].uniforms.diffuseActive == 1, 'first flow inherits diffuseTex')
  assert(flowPasses[2].inputs.heightTex == 'none' and flowPasses[2].uniforms.fieldActive == 0, 'second flow overrides heightTex: none')
  assert(flowPasses[3].inputs.heightTex == 'global_o1' and flowPasses[3].uniforms.fieldActive == 1, 'third flow still inherits emitter heightTex without leak')
  assert(flowPasses[4].inputs.heightTex == 'none' and flowPasses[4].uniforms.fieldActive == 0, 'second emitter resets forwarded heightTex')

  local inlineEmitGraph = assert(compiler.compile('search synth, user, points, render\nnoise().emitV2().flow().pointsRender().write(o0)\nrender(o0)'))
  local inlineFlow
  for _, p in ipairs(inlineEmitGraph.passes) do
    if p.effectKey == 'points.flow' and p.inputs and p.inputs.heightTex ~= nil then inlineFlow = p end
  end
  assert(inlineFlow and inlineFlow.inputs.heightTex == 'node_0_out' and inlineFlow.uniforms.fieldActive == 1, 'inline-bound emitter heightTex forwards to flow')
  registry.unregisterEffect('emitV2')
  registry.unregisterEffect('user.emitV2')

  -- 10. 2.x emitter stateSize preserved across downstream particle behaviors vs shaders 1 legacy overwrite
  local st2 = assert(compiler.compile(table.concat({
    'search synth, points, render',
    'solid().pointsEmit(stateSize: x64).attractor().pointsRender().pointsEmit().life().pointsBillboardRender().write(o0)',
    'render(o0)',
  }, '\n')))
  local emitNodes = {}
  local seenEmit = {}
  for _, p in ipairs(st2.passes) do
    if p.effectFunc == 'pointsEmit' and not seenEmit[p.nodeId] then
      seenEmit[p.nodeId] = true
      emitNodes[#emitNodes + 1] = p.nodeId
      assert(not p.inheritsStateSize, 'emitter must not set inheritsStateSize')
    end
  end
  assert(#emitNodes == 2, 'expected 2 emitters')
  local firstAttr, secondLife, secondBb
  for _, p in ipairs(st2.passes) do
    if p.effectFunc == 'attractor' and not firstAttr then firstAttr = p end
    if p.effectFunc == 'life' and not secondLife then secondLife = p end
    if p.effectFunc == 'pointsBillboardRender' and not secondBb then secondBb = p end
  end
  assert(firstAttr and firstAttr.inheritsStateSize == true and firstAttr.uniforms.stateSize == 64 and firstAttr.uniforms['stateSize_' .. emitNodes[1]] == 64, '2.x attractor preserves emitter stateSize x64')
  assert(secondLife and secondLife.inheritsStateSize == true and secondLife.uniforms.stateSize == 256 and secondLife.uniforms['stateSize_' .. emitNodes[2]] == 256, '2.x second emitter resets own stateSize to 256')
  assert(secondBb and secondBb.inheritsStateSize == true and secondBb.uniforms.stateSize == 256 and secondBb.uniforms['stateSize_' .. emitNodes[2]] == 256, '2.x billboard renderer preserves second emitter stateSize 256')
  local graphMod = require('noisemaker.runtime.graph')
  local okValid, validDiags = graphMod.validate(st2)
  assert(okValid, 'graph.validate must admit inheritsStateSize on 2.x particle passes: ' .. tostring(validDiags and validDiags[1] and validDiags[1].message))

  -- Discrete int uniformSpecs.type == 'int' and compiled-graph shaders pragma routing to renderer._resolved
  local valuesMod = require('noisemaker.compiler.values')
  local rendererMod = require('noisemaker.runtime.renderer')
  local ng = assert(compiler.compile('search synth\nnoise(seed: 1).write(o0)\nrender(o0)'))
  assert(ng.shaders == valuesMod.NULL, '2.x compiled graph carries null without a shaders pragma')
  local seedSpec = ng.passes[1].uniformSpecs and ng.passes[1].uniformSpecs.seed
  assert(seedSpec and seedSpec.type == 'int', '2.x uniformSpecs emits type="int" for int globals')

  for _, ver in ipairs({'1', '1.0', '1.0.353'}) do
    local g1 = assert(compiler.compile('search synth\nshaders ' .. ver .. '\nnoise(speed: osc(type: saw, min: 0, max: 1)).write(o0)\nrender(o0)'))
    assert(g1.shaders == ver, 'compiled graph must carry shaders pragma ' .. ver)
    local resolved1 = rendererMod._resolved({ graph = g1 }, g1.passes[1], 0.0625, {}, {})
    assert(resolved1.speed == -87.5, 'shaders ' .. ver .. ' graph resolves raw non-integer int automation via renderer._resolved (got ' .. tostring(resolved1.speed) .. ')')
  end
  local g2 = assert(compiler.compile('search synth\nnoise(speed: osc(type: saw, min: 0, max: 1)).write(o0)\nrender(o0)'))
  local resolved2 = rendererMod._resolved({ graph = g2 }, g2.passes[1], 0.0625, {}, {})
  assert(resolved2.speed == -87, '2.x graph rounds int automation -87.5 to -87 via renderer._resolved (got ' .. tostring(resolved2.speed) .. ')')
  local resolved2Up = rendererMod._resolved({ graph = g2 }, g2.passes[1], 0.5625, {}, {})
  assert(resolved2Up.speed == 13, '2.x graph rounds int automation 12.5 to 13 via renderer._resolved (got ' .. tostring(resolved2Up.speed) .. ')')
  local resolvedNull = rendererMod._resolved({ graph = { shaders = valuesMod.NULL } }, g2.passes[1], 0.0625, {}, {})
  assert(resolvedNull.speed == -87, 'decoded JSON null shaders field must stay on 2.x coercion path')

  -- Out-of-range int automation: 1.x passes through, 2.x errors
  local oobPass = {
    id = 'oob',
    uniforms = { speed = { type = 'Oscillator', oscType = 2, speed = 1, offset = 0, min = 0, max = 1 } },
    uniformSpecs = { speed = { type = 'int', min = 0, max = 33554432 } },
  }
  local legacyOob = rendererMod._resolved({ graph = { shaders = '1' } }, oobPass, 0.75, {}, {})
  assert(legacyOob.speed == 25165824, 'shaders 1 does not error on out-of-range int automation')
  local oobOk = pcall(rendererMod._resolved, { graph = {} }, oobPass, 0.75, {}, {})
  assert(not oobOk, '2.x int automation must reject |value| >= 2^24')

  -- Separate global_ca_state between 2D cellularAutomata and 3D cellularAutomata3d in one chain
  local caGraph, caDiags = compiler.compile('search synth, synth3d, render\ncellularAutomata().cellularAutomata3d().render3d().write(o0)\nrender(o0)')
  assert(caGraph and #caDiags == 0, '2D + 3D cellular automata chain must compile cleanly')
  local ca2dOut, ca3dOut
  for _, p in ipairs(caGraph.passes) do
    if p.effectKey == 'synth.cellularAutomata' and p.outputs and p.outputs.fragColor and p.outputs.fragColor:find('global_ca_state', 1, true) then
      ca2dOut = p.outputs.fragColor
    elseif p.effectKey == 'synth3d.cellularAutomata3d' and p.outputs and p.outputs.color then
      ca3dOut = p.outputs.color
    end
  end
  assert(ca2dOut and ca3dOut and ca2dOut ~= ca3dOut, '2D and 3D cellular automata must use distinct state textures: ' .. tostring(ca2dOut) .. ' vs ' .. tostring(ca3dOut))

  local st1 = assert(compiler.compile(table.concat({
    'search synth, points, render',
    'shaders 1',
    'solid().pointsEmit(stateSize: x64).life().pointsRender().write(o0)',
    'render(o0)',
  }, '\n')))
  local legLife
  for _, p in ipairs(st1.passes) do if p.effectFunc == 'life' and not legLife then legLife = p end end
  assert(legLife and not legLife.inheritsStateSize and legLife.uniforms.stateSize == 256, 'shaders 1 preserves 1.x downstream stateSize overwrite')
end

-- Clean up temporary user effects registered by this test
do
  local rendererMod = require('noisemaker.runtime.renderer')
  local exact, chainless, stepless = rendererMod.inputKeys('id_photo@synth/media_imageTex')
  assert(exact == 'id_photo@synth/media_imageTex' and chainless == 'id_photo@synth/media_imageTex' and stepless == 'imageTex',
    'element-keyed external texture falls back to documented binding name')
  local ex2, ch2, st2 = rendererMod.inputKeys('global_feedback_id_a@filter/feedback')
  assert(ex2 == 'global_feedback_id_a@filter/feedback' and ch2 == 'global_feedback' and st2 == 'global_feedback',
    'element-keyed chainless strips _id_ scope suffix')

  local executorMod = require('noisemaker.runtime.executor')
  local fakeMeshTex = { tag = 'mesh0' }
  local fakeRenderer = {
    uploads = { global_mesh0_positions = { texture = fakeMeshTex } },
    external = {},
    resources = { textures = {} },
  }
  assert(executorMod._countTexture(fakeRenderer, 'global_mesh0_positions_id_hero@render/meshLoader', {}, true) == fakeMeshTex,
    'countTexture strips _id_ scope suffix to resolve uploaded mesh positions texture')

  local effValidator = require('noisemaker.catalog.effect_validator')
  local v2Errs = effValidator.validateEffectDefinition({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'GlobalMeta',
    namespace = 'user',
    func = 'globalMeta',
    tiling = 'overlap',
    samplingRadius = 1,
    loopLevel = 'noise',
    globals = {
      mode = { type = 'int', default = 0, choices = { a = 0, b = 1 }, displayOrder = { 'a', 'b' }, uniform = 'mode' },
      seed = { type = 'int', default = 1, min = 1, max = 100, inheritsSeed = true, uniform = 'seed' },
      tex = { type = 'surface', default = 'none', unset = 'black' },
    },
    passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
  })
  assert(#v2Errs == 0, '2.x global metadata (displayOrder, inheritsSeed, unset, tiling=overlap+samplingRadius, loopLevel=noise) validates cleanly: ' .. table.concat(v2Errs, '; '))

  local v2OverlapExprErrs = effValidator.validateEffectDefinition({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'OverlapExpr',
    namespace = 'user',
    func = 'overlapExpr',
    tiling = 'overlap',
    samplingRadius = {
      max = {
        { px = 4, renderScale = true },
        { param = 'radius', scale = 1.5, add = 1, min = 0, max = 16, abs = true, renderScale = true },
        { sum = { { px = 1 }, { prod = { { param = 'radius' }, { px = 2 } } } } },
      },
    },
    loopLevel = 'noise',
    globals = { radius = { type = 'float', default = 2 } },
    passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
  })
  assert(#v2OverlapExprErrs == 0, 'tiling=overlap with expression samplingRadius validates cleanly: ' .. table.concat(v2OverlapExprErrs, '; '))

  local v2TilingNoneErrs = effValidator.validateEffectDefinition({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'TilingNone',
    namespace = 'user',
    func = 'tilingNone',
    tiling = 'none',
    tilingReason = 'reads frame history',
    passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
  })
  assert(#v2TilingNoneErrs == 0, 'tiling=none with tilingReason validates cleanly: ' .. table.concat(v2TilingNoneErrs, '; '))

  -- Portable format requires version 2 strictly; legacy definition without format admits arbitrary version.
  local v1PortableErrs = effValidator.validateEffectDefinition({
    format = 'noisemaker-portable-effect',
    version = 1,
    name = 'OldPortable',
    namespace = 'user',
    func = 'oldPortable',
    passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
  })
  assert(#v1PortableErrs > 0, 'Portable format version 1 must be refused')

  local legacyNoFmtErrs = effValidator.validateEffectDefinition({
    version = 1,
    name = 'LegacyNoFmt',
    namespace = 'user',
    func = 'legacyNoFmt',
    passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
  })
  assert(#legacyNoFmtErrs == 0, 'Legacy definition without format admits version 1: ' .. table.concat(legacyNoFmtErrs, '; '))

  local badTilingCases = {
    { label = 'tiling=tileable', extra = { tiling = 'tileable' } },
    { label = 'tiling=approximate', extra = { tiling = 'approximate' } },
    { label = 'overlap missing samplingRadius', extra = { tiling = 'overlap', loopLevel = 'noise' } },
    { label = 'overlap with tilingReason', extra = { tiling = 'overlap', samplingRadius = 1, tilingReason = 'not allowed' } },
    { label = 'overlap negative samplingRadius', extra = { tiling = 'overlap', samplingRadius = -1 } },
    { label = 'overlap empty samplingRadius', extra = { tiling = 'overlap', samplingRadius = {} } },
    { label = 'overlap mixed px/param', extra = { tiling = 'overlap', globals = { r = { type = 'float', default = 1 } }, samplingRadius = { px = 2, param = 'r' } } },
    { label = 'overlap unknown param', extra = { tiling = 'overlap', globals = { r = { type = 'float', default = 1 } }, samplingRadius = { param = 'missing' } } },
    { label = 'overlap min>max', extra = { tiling = 'overlap', globals = { r = { type = 'float', default = 1 } }, samplingRadius = { param = 'r', min = 5, max = 2 } } },
    { label = 'overlap empty combine array', extra = { tiling = 'overlap', samplingRadius = { max = {} } } },
    { label = 'exact non-zero samplingRadius', extra = { tiling = 'exact', samplingRadius = 2 } },
    { label = 'exact with tilingReason', extra = { tiling = 'exact', tilingReason = 'nope' } },
    { label = 'none missing tilingReason', extra = { tiling = 'none' } },
    { label = 'none with samplingRadius', extra = { tiling = 'none', tilingReason = 'stateful', samplingRadius = 1 } },
    { label = 'samplingRadius without tiling', extra = { samplingRadius = 1 } },
  }
  for _, tc in ipairs(badTilingCases) do
    local d = {
      format = 'noisemaker-portable-effect',
      version = 2,
      name = 'BadTiling',
      namespace = 'user',
      func = 'badTiling',
      passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
    }
    for k, v in pairs(tc.extra) do d[k] = v end
    local badTilingErrs = effValidator.validateEffectDefinition(d)
    assert(#badTilingErrs > 0, 'Invalid tiling case (' .. tc.label .. ') must be refused')
  end
  for _, badLoop in ipairs({ 'approximate', 'none', 'frame' }) do
    local badLoopErrs = effValidator.validateEffectDefinition({
      format = 'noisemaker-portable-effect',
      version = 2,
      name = 'BadLoop',
      namespace = 'user',
      func = 'badLoop',
      loopLevel = badLoop,
      passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
    })
    assert(#badLoopErrs > 0, 'Invalid loopLevel ' .. badLoop .. ' must be refused')
  end

  -- Portable v2 surface ui.control, unset rules, capabilities/includes/feature/inputColor, and cooperatingGroups
  local v2SurfacePkgErrs = effValidator.validateEffectDefinition({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'SurfacePkg',
    namespace = 'user',
    func = 'surfacePkg',
    feature = 'effects',
    includes = { 'shared/hash.glsl' },
    capabilities = {},
    cooperatingGroups = {
      { group = 'bus_a', role = 'owner', resources = { global_bus = 'write' } },
    },
    globals = {
      blendTex = { type = 'surface', default = 'none', unset = 'black', ui = { label = 'Blend', control = 'surface' } },
      chainTex = { type = 'surface', default = 'inputTex', unset = 'chain' },
      flagTex = { type = 'surface', default = 'none', colorModeUniform = 'useTex', unset = 'chain' },
      namedTex = { type = 'surface', default = 'tex0', unset = 'named' },
    },
    passes = {
      main = { program = 'main', inputs = { src = 'inputColor' }, outputs = { fragColor = 'outputTex' } },
    },
  })
  assert(#v2SurfacePkgErrs == 0, 'Portable v2 surface/unset/capabilities/includes/inputColor/cooperatingGroups validates cleanly: ' .. table.concat(v2SurfacePkgErrs, '; '))

  local badSurfaceAndCoopCases = {
    { label = 'surface control on float', extra = { globals = { x = { type = 'float', default = 0, ui = { control = 'surface' } } } } },
    { label = 'unset on float', extra = { globals = { x = { type = 'float', default = 0, unset = 'black' } } } },
    { label = 'unknown unset mode', extra = { globals = { t = { type = 'surface', default = 'none', unset = 'transparent' } } } },
    { label = 'unset named with none default', extra = { globals = { t = { type = 'surface', default = 'none', unset = 'named' } } } },
    { label = 'unset black with named default', extra = { globals = { t = { type = 'surface', default = 'tex0', unset = 'black' } } } },
    { label = 'unset chain missing inputTex/colorModeUniform', extra = { globals = { t = { type = 'surface', default = 'none', unset = 'chain' } } } },
    { label = 'empty cooperatingGroups', extra = { cooperatingGroups = {} } },
    { label = 'non-identifier group', extra = { cooperatingGroups = { { group = '1bad', role = 'owner', resources = { global_x = 'write' } } } } },
    { label = 'duplicate group', extra = { cooperatingGroups = {
      { group = 'dup', role = 'owner', resources = { global_a = 'write' } },
      { group = 'dup', role = 'reader', resources = { global_b = 'read' } },
    } } },
    { label = 'non-global resource name', extra = { cooperatingGroups = { { group = 'g', role = 'owner', resources = { local_x = 'write' } } } } },
    { label = 'invalid resource role', extra = { cooperatingGroups = { { group = 'g', role = 'owner', resources = { global_x = 'owner' } } } } },
  }
  for _, tc in ipairs(badSurfaceAndCoopCases) do
    local d = {
      format = 'noisemaker-portable-effect',
      version = 2,
      name = 'BadMeta',
      namespace = 'user',
      func = 'badMeta',
      passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
    }
    for k, v in pairs(tc.extra) do d[k] = v end
    local errs = effValidator.validateEffectDefinition(d)
    assert(#errs > 0, 'Invalid surface/unset/cooperatingGroups case (' .. tc.label .. ') must be refused')
  end
end

-- Bundled immutable legacy 1.x edition store, routing, isolation, and fail-closed checks
do
  local legacy1x = require('noisemaker.catalog.legacy_1x')
  assert(legacy1x.resolveEdition('1') == '1.5.48', 'shaders 1 resolves to 1.5.48')
  assert(legacy1x.resolveEdition('1.0') == '1.0.359', 'shaders 1.0 resolves to 1.0.359')
  assert(legacy1x.resolveEdition('1.0.353') == '1.0.353', 'shaders 1.0.353 resolves to 1.0.353')

  local seenShaders = {}
  local distinctCount = 0
  for _, pair in ipairs({ { '1', '1.5.48' }, { '1.0', '1.0.359' }, { '1.0.353', '1.0.353' } }) do
    local precision, expectedEd = pair[1], pair[2]
    local g, diags = compiler.compile(table.concat({
      'search synth3d, render',
      'shaders ' .. precision,
      'heightmap3d().renderLandscape3d().write(o0)',
      'render(o0)',
    }, '\n'))
    assert(g, 'legacy edition ' .. precision .. ' compiles: ' .. tostring(diags and diags[1] and diags[1].message))
    assert(g.shaders == precision, 'graph.shaders preserved')
    assert(g.shadersEdition == expectedEd, 'graph.shadersEdition resolved to ' .. expectedEd)
    local landscapeFrag = nil
    for k, prog in pairs(g.programs) do
      if type(k) == 'string' and k:find('landscape', 1, true) then
        landscapeFrag = prog.fragment or prog.glsl
      end
    end
    assert(type(landscapeFrag) == 'string' and #landscapeFrag > 0, 'legacy landscape shader emitted for ' .. precision)
    local direct = assert(legacy1x.getShader(precision, 'render/renderLandscape3d', 'landscape'))
    assert(landscapeFrag == direct.fragment, 'compiled legacy shader matches bundled edition ' .. expectedEd)
    if not seenShaders[landscapeFrag] then
      seenShaders[landscapeFrag] = true
      distinctCount = distinctCount + 1
    end
  end
  assert(distinctCount == 3, 'all 3 bundled legacy 1.x editions carry distinct landscape GLSL, got ' .. tostring(distinctCount))

  -- Caller-registered user.* Portable effects survive isolated legacy edition selection
  -- across every supported pragma precision without mutating the cached legacy archive.
  local okTint, tintErr = registry.registerEffect({
    format = 'noisemaker-portable-effect',
    version = 2,
    name = 'MyTint',
    namespace = 'user',
    func = 'myTint',
    globals = { gain = { type = 'float', default = 0.5, min = 0, max = 1, uniform = 'gain' } },
    passes = { { name = 'main', program = 'main', inputs = { inputTex = 'inputTex' }, outputs = { fragColor = 'outputTex' } } },
    shaders = { main = { glsl = '#version 300 es\nprecision highp float;\nuniform float gain;\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(gain, 0.0, 0.0, 1.0); }\n' } },
  })
  assert(okTint, 'register user.myTint failed: ' .. tostring(tintErr and tintErr[1] and tintErr[1].message))
  for _, pair in ipairs({ { '1', '1.5.48' }, { '1.0', '1.0.359' }, { '1.0.353', '1.0.353' } }) do
    local gUser = assert(compiler.compile(table.concat({
      'search synth, user',
      'shaders ' .. pair[1],
      'noise(seed: 1).myTint(gain: 0.75).write(o0)',
      'render(o0)',
    }, '\n')))
    assert(gUser.shaders == pair[1] and gUser.shadersEdition == pair[2], 'user.* compiled under shaders ' .. pair[1])
    local foundTint = false
    for _, p in ipairs(gUser.passes) do
      if p.effectKey == 'user.myTint' then
        foundTint = true
        assert(p.uniforms.gain == 0.75, 'user.myTint gain uniform preserved')
      end
    end
    assert(foundTint, 'user.myTint pass present under shaders ' .. pair[1])
  end
  assert(legacy1x.getEdition('1').getEffect('user.myTint') == nil, 'cached legacy 1.x edition must not be mutated by user.* overlay')
  registry.unregisterEffect('myTint')
  registry.unregisterEffect('user.myTint')
  registry.unregisterEffect('user/MyTint')

  local unbundled, unbundledDiags = compiler.compile('search synth\nshaders 1.9.9\nnoise().write(o0)\nrender(o0)\n')
  assert(unbundled == nil and unbundledDiags and unbundledDiags[1] and unbundledDiags[1].code == 'ERR_UNSUPPORTED_SHADERS_EDITION',
    'unbundled legacy edition fails closed with ERR_UNSUPPORTED_SHADERS_EDITION')

  local noStore, noStoreDiags = compiler.compile('search synth\nshaders 1\nnoise().write(o0)\nrender(o0)\n', { legacy1xStore = false })
  assert(noStore == nil and noStoreDiags and noStoreDiags[1] and noStoreDiags[1].code == 'ERR_UNSUPPORTED_SHADERS_EDITION',
    'disabled legacy store fails closed with ERR_UNSUPPORTED_SHADERS_EDITION')

  -- Legacy 1.x adapter refuses 2.x #include headers
  local adapterMod = require('noisemaker.shaders.adapter')
  local legAdapted, legErr = adapterMod.adapt({
    fragment = '#version 300 es\nprecision highp float;\n#include "shared/hash.glsl"\nout vec4 fragColor;\nvoid main(){ fragColor = vec4(1.0); }\n',
    legacy1x = true,
  })
  assert(legAdapted == nil and legErr, 'legacy 1.x adapter refuses 2.x #include headers')
end

-- Strict #include duplicate rejection, trailing-comment rejection, tracked shared/hash.glsl, and nm-include-v1 digest
do
  local includesMod = require('noisemaker.shaders.includes')
  local diskHash = includesMod.readFromDisk('shared/hash.glsl')
  assert(type(diskHash) == 'string' and diskHash == includesMod.BUILTINS['shared/hash.glsl'],
    'tracked noisemaker/shaders/shared/hash.glsl matches builtin shared/hash.glsl byte-for-byte')

  local dupOut, dupErr = includesMod.expand('#version 300 es\n#include "shared/hash.glsl"\n#include "shared/hash.glsl"\nvoid main(){}\n')
  assert(dupOut == nil and dupErr and dupErr.detail:find('duplicate-include', 1, true),
    'duplicate #include fails closed with duplicate-include')

  local trailOut, trailErr = includesMod.expand('#version 300 es\n#include "shared/hash.glsl" // trailing\nvoid main(){}\n')
  assert(trailOut == nil and trailErr, 'trailing comment on #include line fails closed')

  local digest = assert(includesMod.digest('#include "shared/hash.glsl"\nvoid main(){}\n', {
    stagePath = 'glsl/main.glsl',
    resolver = function(p)
      if p == 'shared/hash.glsl' then return 'uint h(){return 1u;}\n' end
      return nil
    end,
  }))
  assert(digest == 'd70f5102b3651409f6b64e5d6c92c6db88333a75576b16ececebbe3824efb5f0',
    'nm-include-v1 digest matches canonical cross-engine vector, got ' .. tostring(digest))
end

-- Integer sends retain legacy truncation; conditional selectors share the rounded value.
do
  local executorMod = require('noisemaker.runtime.executor')
  local sent = {}
  local mockShader = {
    hasUniform = function() return true end,
    send = function(_, name, val) sent[name] = val end,
  }
  executorMod.send(mockShader, 'posHalf', 2.5, { type = 'int' }, false)
  executorMod.send(mockShader, 'negHalf', -2.5, { type = 'int' }, false)
  executorMod.send(mockShader, 'negTrunc', -2.7, { type = 'int' }, true)
  executorMod.send(mockShader, 'posTrunc', 2.7, { type = 'int' }, true)
  executorMod.send(mockShader, 'negRound', -2.7, { type = 'int' }, false)
  assert(sent.posHalf == 3, '2.x executor.send rounds 2.5 -> 3')
  assert(sent.negHalf == -2, '2.x executor.send rounds -2.5 -> -2')
  assert(sent.negRound == -3, '2.x executor.send rounds -2.7 -> -3')
  assert(sent.negTrunc == -2, 'legacy 1.x executor.send truncates -2.7 -> -2')
  assert(sent.posTrunc == 2, 'legacy 1.x executor.send truncates 2.7 -> 2')

  local g1Specs = assert(compiler.compile('search synth\nshaders 1\nnoise(seed: 1).write(o0)\nrender(o0)\n'))
  assert(g1Specs.passes[1].uniformSpecs.seed.type == 'int', 'legacy 1.x emits uniformSpecs.seed.type == int')
  assert(g1Specs.passes[1].uniformSpecs.type==nil,
    'legacy nonconditional choice selectors omit uniformSpecs')
  assert(registry.registerEffect({name='Conditional choice witness',namespace='user',func='conditionalChoiceWitness',starter=true,
    globals={mode={type='int',default=1,min=0,max=2,choices={off=0,on=1,two=2},uniform='mode'}},
    passes={{program='main',inputs={},outputs={color='outputTex'},conditions={runIf={{uniform='mode',equals=1}}}}},
    shaders={main={glsl='uniform int mode;out vec4 fragColor;void main(){fragColor=vec4(float(mode));}'}}}))
  local conditional=assert(compiler.compile('search user\nshaders 1\nconditionalChoiceWitness().write(o0)\nrender(o0)'))
  local spec=conditional.passes[1].uniformSpecs.mode
  assert(spec and spec.type=='int' and spec.legacyRound==true and spec.min==0 and spec.max==2,
    'legacy conditional choices declare a shared rounding spec')
  local constant={type='Oscillator',oscType=0,min=.75,max=.75,speed=0,offset=0,seed=1}
  local rounded=require('noisemaker.runtime.automation').resolve(constant,0,spec,nil,{legacy1x=true})
  assert(rounded==2,'legacy conditional choice rounds a half value before pass selection')
  executorMod.send(mockShader,'conditional',rounded,{type='int'},false)
  assert(sent.conditional==rounded,'legacy conditional shader receives the pass-selection value')
end

-- Multi-instance particle behaviors isolate private globals (global_flow_base_color, global_points_trail)
-- while sharing cooperating particles group (global_xyz/vel/rgba). Use spatially varying noise() to drive flow().
do
  local gFlow = assert(compiler.compile(table.concat({
    'search synth, points, render',
    'noise(seed: 1).write(o1)',
    'noise(seed: 2).pointsEmit(stateSize: x64).flow(heightTex: read(o1)).flow(heightTex: read(o1)).pointsRender().pointsRender().write(o0)',
    'render(o0)',
  }, '\n')))
  local flowBases, trailOuts, xyzIns = {}, {}, {}
  local function countKeys(t) local n = 0; for _ in pairs(t) do n = n + 1 end; return n end
  for _, pass in ipairs(gFlow.passes) do
    if pass.effectFunc == 'flow' then
      for _, outTex in pairs(pass.outputs or {}) do
        if type(outTex) == 'string' and outTex:match('^global_flow_base_color') then flowBases[outTex] = true end
      end
      for _, inTex in pairs(pass.inputs or {}) do
        if type(inTex) == 'string' and inTex:match('^global_xyz') then xyzIns[inTex] = true end
      end
    elseif pass.effectFunc == 'pointsRender' then
      for _, outTex in pairs(pass.outputs or {}) do
        if type(outTex) == 'string' and outTex:match('^global_points_trail') then trailOuts[outTex] = true end
      end
    end
  end
  assert(countKeys(flowBases) == 2, 'two flow() instances must isolate global_flow_base_color')
  assert(countKeys(trailOuts) == 2, 'two pointsRender() instances must isolate global_points_trail')
  assert(countKeys(xyzIns) == 1, 'cooperating flow() instances share global_xyz on particleId')
end

-- Labelled pointsEmit(_id: "emit") propagates its element-scoped XYZ/velocity/RGBA particle
-- keys through downstream life() modifier passes and pointsRender(), distinct from an unlabelled control.
do
  local expander = require('noisemaker.compiler.expander')
  local graphMod = require('noisemaker.runtime.graph')

  local function collectParticleChain(graph)
    local emitInit, lifeBase, lifeAgent
    local renderDeposits = {}
    for _, pass in ipairs(graph.passes) do
      if pass.effectFunc == 'pointsEmit' and pass.outputs and pass.outputs.outXYZ then
        assert(not emitInit, 'expected a single pointsEmit init pass')
        emitInit = pass
      elseif pass.effectFunc == 'life' and pass.outputs and pass.outputs.outXYZ and pass.outputs.outVel then
        assert(not lifeAgent, 'expected a single life agent pass')
        lifeAgent = pass
      elseif pass.effectFunc == 'life' and pass.inputs and pass.inputs.xyzTex then
        assert(not lifeBase, 'expected a single life baseColor pass')
        lifeBase = pass
      elseif pass.effectFunc == 'pointsRender' and pass.inputs and pass.inputs.xyzTex then
        renderDeposits[#renderDeposits + 1] = pass
      end
    end
    assert(emitInit, 'missing pointsEmit init pass')
    assert(lifeBase, 'missing life baseColor pass')
    assert(lifeAgent, 'missing life agent pass')
    assert(#renderDeposits >= 1, 'missing pointsRender deposit passes')
    return emitInit, lifeBase, lifeAgent, renderDeposits
  end

  local gLabelled = assert(compiler.compile(table.concat({
    'search synth, points, render',
    'noise().pointsEmit(_id: "emit").life().pointsRender().write(o0)',
    'render(o0)',
  }, '\n')))
  local okLabelled, labelledDiags = graphMod.validate(gLabelled)
  assert(okLabelled, 'labelled particle graph must validate: ' .. tostring(labelledDiags and labelledDiags[1] and labelledDiags[1].message))

  local emitInit, lifeBase, lifeAgent, renderDeposits = collectParticleChain(gLabelled)
  assert(type(emitInit.effectKey) == 'string' and emitInit.effectKey:match('pointsEmit$') ~= nil,
    'labelled pointsEmit must carry resolved pointsEmit effectKey, got ' .. tostring(emitInit.effectKey))
  local expectedScope = expander.elementStateKey('emit', emitInit.effectKey)
  local xyzKey = 'global_xyz_' .. expectedScope
  local velKey = 'global_vel_' .. expectedScope
  local rgbaKey = 'global_rgba_' .. expectedScope

  assert(emitInit.stateId == expectedScope, 'labelled pointsEmit pass must carry stateId ' .. expectedScope)
  assert(emitInit.inputs.xyzTex == xyzKey and emitInit.outputs.outXYZ == xyzKey, 'labelled pointsEmit must use scoped XYZ key')
  assert(emitInit.inputs.velTex == velKey and emitInit.outputs.outVel == velKey, 'labelled pointsEmit must use scoped velocity key')
  assert(emitInit.inputs.rgbaTex == rgbaKey and emitInit.outputs.outRGBA == rgbaKey, 'labelled pointsEmit must use scoped RGBA key')

  assert(lifeBase.inputs.xyzTex == xyzKey and lifeBase.inputs.rgbaTex == rgbaKey, 'life baseColor must read labelled XYZ and RGBA keys')
  assert(lifeAgent.inputs.xyzTex == xyzKey and lifeAgent.outputs.outXYZ == xyzKey, 'life modifier must read/write labelled XYZ key')
  assert(lifeAgent.inputs.velTex == velKey and lifeAgent.outputs.outVel == velKey, 'life modifier must read/write labelled velocity key')
  assert(lifeAgent.inputs.rgbaTex == rgbaKey and lifeAgent.outputs.outRGBA == rgbaKey, 'life modifier must read/write labelled RGBA key')
  for _, dep in ipairs(renderDeposits) do
    assert(dep.inputs.xyzTex == xyzKey and dep.inputs.rgbaTex == rgbaKey, 'pointsRender deposit must read labelled XYZ and RGBA keys')
  end

  assert(gLabelled.textures[xyzKey] and gLabelled.textures[velKey] and gLabelled.textures[rgbaKey],
    'labelled particle graph must allocate scoped global_xyz/vel/rgba textures')
  local emitMeta = gLabelled.elementKeys and gLabelled.elementKeys.emit
  assert(emitMeta and emitMeta.key == expectedScope and emitMeta.state and
    emitMeta.state.global_xyz == xyzKey and emitMeta.state.global_vel == velKey and emitMeta.state.global_rgba == rgbaKey,
    'labelled graph elementKeys.emit must record scoped global_xyz/vel/rgba state keys')

  local gControl = assert(compiler.compile(table.concat({
    'search synth, points, render',
    'noise().pointsEmit().life().pointsRender().write(o0)',
    'render(o0)',
  }, '\n')))
  local okControl, controlDiags = graphMod.validate(gControl)
  assert(okControl, 'unlabelled control particle graph must validate: ' .. tostring(controlDiags and controlDiags[1] and controlDiags[1].message))

  local ctrlEmit, ctrlLifeBase, ctrlLifeAgent, ctrlRenderDeposits = collectParticleChain(gControl)
  local ctrlXyz = ctrlEmit.outputs.outXYZ
  local ctrlVel = ctrlEmit.outputs.outVel
  local ctrlRgba = ctrlEmit.outputs.outRGBA
  assert(ctrlEmit.stateId == nil and gControl.elementKeys == nil, 'unlabelled control must not emit elementKeys or stateId')
  assert(ctrlXyz:match('^global_xyz_node_%d+$') and ctrlXyz ~= xyzKey and not ctrlXyz:find('id_emit@', 1, true),
    'unlabelled control XYZ key must stay node-scoped: ' .. tostring(ctrlXyz))
  assert(ctrlVel:match('^global_vel_node_%d+$') and ctrlVel ~= velKey and not ctrlVel:find('id_emit@', 1, true),
    'unlabelled control velocity key must stay node-scoped: ' .. tostring(ctrlVel))
  assert(ctrlRgba:match('^global_rgba_node_%d+$') and ctrlRgba ~= rgbaKey and not ctrlRgba:find('id_emit@', 1, true),
    'unlabelled control RGBA key must stay node-scoped: ' .. tostring(ctrlRgba))

  assert(ctrlLifeBase.inputs.xyzTex == ctrlXyz and ctrlLifeBase.inputs.rgbaTex == ctrlRgba, 'unlabelled life baseColor must read node-scoped keys')
  assert(ctrlLifeAgent.inputs.xyzTex == ctrlXyz and ctrlLifeAgent.outputs.outXYZ == ctrlXyz, 'unlabelled life modifier must read/write node-scoped XYZ key')
  assert(ctrlLifeAgent.inputs.velTex == ctrlVel and ctrlLifeAgent.outputs.outVel == ctrlVel, 'unlabelled life modifier must read/write node-scoped velocity key')
  assert(ctrlLifeAgent.inputs.rgbaTex == ctrlRgba and ctrlLifeAgent.outputs.outRGBA == ctrlRgba, 'unlabelled life modifier must read/write node-scoped RGBA key')
  for _, dep in ipairs(ctrlRenderDeposits) do
    assert(dep.inputs.xyzTex == ctrlXyz and dep.inputs.rgbaTex == ctrlRgba, 'unlabelled pointsRender deposit must read node-scoped XYZ and RGBA keys')
  end
end

for _, name in ipairs({'privA', 'privB', 'coopOwner', 'coopReader', 'inlineStarter'}) do
  registry.unregisterEffect(name)
  registry.unregisterEffect('user.' .. name)
end

print('2.x contract checks passed')
