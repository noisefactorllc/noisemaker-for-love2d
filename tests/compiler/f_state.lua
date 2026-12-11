local compiler=require('noisemaker.compiler.init')
local graphlib=require('noisemaker.runtime.graph')
local graph,diagnostics=compiler.compile('search synth\nsolid(_id: "source").write(o0)\nrender(o0)')
assert(graph,diagnostics and diagnostics[1] and diagnostics[1].message)
local valid,errors=graphlib.validate(graph)
assert(valid,errors and errors[1] and errors[1].message)

graph.passes[1].unknownExecutionField=true
valid,errors=graphlib.validate(graph)
assert(not valid and errors[1].code=='ERR_GRAPH_FIELD',
  'state metadata must not bypass execution field validation')

local combined,combineDiagnostics=compiler.compile('search synth, mixer\n'
 ..'testPattern(pattern: gradient).write(o1)\n'
 ..'testPattern(pattern: colorBars).write(o2)\n'
 ..'solid(color: #4080c0).write(o3)\n'
 ..'channelCombine(rTex: read(o1), gTex: read(o2), bTex: read(o3), gLevel: 75, bLevel: 50).write(o0)\nrender(o0)')
assert(combined and #combineDiagnostics==0,
 'built-in starter inference must admit standalone channelCombine: '
 ..tostring(combineDiagnostics and combineDiagnostics[1] and combineDiagnostics[1].message))
