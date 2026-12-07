local compiler = require('noisemaker.compiler.init')
local discreteInt = require('noisemaker.compiler.discrete_int')
local uintMath = require('noisemaker.runtime.uint_math')
local resources = require('noisemaker.runtime.resources')
local includes = require('noisemaker.shaders.includes')
local adapter = require('noisemaker.shaders.adapter')
local registry = require('noisemaker.catalog.registry')
local effectValidator = require('noisemaker.catalog.effect_validator')

local function hasCode(diags, code, severity)
  for _, d in ipairs(diags or {}) do
    if d.code == code and (severity == nil or d.severity == severity) then return true end
  end
  return false
end

-- 1. Bit-exact uint32 hash library
assert(uintMath.hash_u32(0) == 129708002)
assert(uintMath.hash_u32(1) == 2831084092)
assert(uintMath.hash_u32(42) == 1223963391)
assert(uintMath.hash_u32(4294967295) == 3861530882)
assert(uintMath.hash_to_unorm(129708002) == 0.030199944972991943)
assert(uintMath.hash_uvec2(0, 0) == 817759070)
assert(uintMath.hash_uvec2(1, 2) == 2112726488)
assert(uintMath.hash_uvec3(1, 2, 3) == uintMath.hash_u32(bit.bxor(1, uintMath.hash_u32(bit.bxor(2, uintMath.hash_u32(3))))))
local px, py, pz = uintMath.pcg3d(1, 2, 3)
assert(type(px) == 'number' and px >= 0 and py >= 0 and pz >= 0)
assert(uintMath.rand_u32(7, 11) == uintMath.hash_uvec2(7, 11))
assert(uintMath.cell_hash2(-3, 5, 42) == uintMath.hash_uvec3(-3, 5, 42))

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

  local vOk = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(octaves: 2.6).write(o0)\nrender(o0)')))
  assert(vOk.plans[1].chain[1].args.octaves == 3 and #vOk.diagnostics == 0)

  local vInf = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(octaves: 1/0).write(o0)\nrender(o0)')))
  assert(hasCode(vInf.diagnostics, 'S016', 'error'), 'expected S016 for 1/0')

  local vBig = compiler.validate(compiler.parse(compiler.lex('search synth\nnoise(octaves: 16777216).write(o0)\nrender(o0)')))
  assert(hasCode(vBig.diagnostics, 'S016', 'error'), 'expected S016 for 2^24')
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
    tiling = 'seamless',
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

  -- F11 uniformSpecs.type == 'int' and automation integer rounding/clamping
  local automationMod = require('noisemaker.runtime.automation')
  local ng = assert(compiler.compile('search synth\nnoise(seed: 1).write(o0)\nrender(o0)'))
  local seedSpec = ng.passes[1].uniformSpecs and ng.passes[1].uniformSpecs.seed
  assert(seedSpec and seedSpec.type == 'int', '2.x uniformSpecs emits type="int" for int globals')
  local oscCfg = { type = 'Oscillator', oscType = 2, speed = 1, offset = 0, min = 0, max = 1 }
  assert(automationMod.resolve(oscCfg, 0.25, { type = 'int', min = -5, max = 5 }) == -2, '2.x int automation rounds -2.5 to -2')
  assert(automationMod.resolve(oscCfg, 0.75, { type = 'int', min = -5, max = 5 }) == 3, '2.x int automation rounds 2.5 to 3')
  assert(automationMod.resolve(oscCfg, 0.25, { type = 'int', min = -5, max = 5 }, nil, { legacy1x = true }) == -2.5, 'legacy1x skips non-conditional int automation rounding')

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
    globals = {
      mode = { type = 'int', default = 0, choices = { a = 0, b = 1 }, displayOrder = { 'a', 'b' }, uniform = 'mode' },
      seed = { type = 'int', default = 1, min = 1, max = 100, inheritsSeed = true, uniform = 'seed' },
      tex = { type = 'surface', default = 'none', unset = 'black' },
    },
    passes = { { name = 'main', program = 'main', inputs = {}, outputs = { fragColor = 'outputTex' } } },
  })
  assert(#v2Errs == 0, '2.x global metadata (displayOrder, inheritsSeed, unset) validates cleanly: ' .. table.concat(v2Errs, '; '))
end

for _, name in ipairs({'privA', 'privB', 'coopOwner', 'coopReader', 'inlineStarter'}) do
  registry.unregisterEffect(name)
  registry.unregisterEffect('user.' .. name)
end

print('2.x contract checks passed')
