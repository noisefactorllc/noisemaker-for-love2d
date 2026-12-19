local compiler = require('noisemaker.compiler.init')

local cases = {
  {search='synth, filter', before='noise().text(justify: ', value='bogus', after=')', directOnly=true,
    code='S001', severity='error', message="Invalid choice 'bogus' for string parameter 'justify'", identifier='bogus'},
  {search='synth', before='noise(ridges: ', value='"bad"', after=')',
    code='S001', severity='error', message="String literal not allowed for boolean parameter 'ridges'", identifier='bad'},
  {search='synth', before='noise(ridges: ', value='bogus', after=')', directOnly=true,
    code='S003', severity='error', message="Variable used before assignment: 'bogus'", identifier='bogus'},
  {search='synth', before='noise(ridges: ', value='#ff0000', after=')',
    code='S002', severity='warning', message="Argument out of range for 'ridges' in noise()", identifier='1,0,0,1'},
  {search='synth', before='noise(ridges: ', value='#804020', after=')',
    code='S002', severity='warning', message="Argument out of range for 'ridges' in noise()",
    identifier='0.5019607843137255,0.25098039215686274,0.12549019607843137,1'},
  {search='synth3d, render', before='noise3d(seed: 1).renderLit3d(cameraPosition: ', value='5', after=')',
    code='S002', severity='warning', message="Argument out of range for 'cameraPosition' in renderLit3d()", identifier='5'},
  {search='synth', before='noise(scaleX: ', value='1 / 0', after=')', directOnly=true,
    code='S002', severity='warning', message="Argument out of range for 'scaleX' in noise() (got Infinity, requires a finite number)", identifier='Infinity'},
  {search='synth', before='noise(scaleX: ', value='0 / 0', after=')', directOnly=true,
    code='S002', severity='warning', message="Argument out of range for 'scaleX' in noise() (got NaN, requires a finite number)", identifier='[Number]'},
}

for _, case in ipairs(cases) do
  for _, bound in ipairs(case.directOnly and {false} or {false, true}) do
    local source='search '..case.search..'\n'
      ..(bound and ('let x = '..case.value..'\n') or '')
      ..case.before..(bound and 'x' or case.value)..case.after..'.write(o0)\nrender(o0)'
    local result=compiler.validate(compiler.parse(compiler.lex(source)))
    assert(#result.diagnostics==1,source..': expected one diagnostic, got '..#result.diagnostics)
    local diagnostic=result.diagnostics[1]
    for _, field in ipairs({'code','severity','message','identifier'}) do
      assert(diagnostic[field]==case[field],source..': '..field..' '..tostring(diagnostic[field])..' ~= '..case[field])
    end
  end
end

for _, source in ipairs({
  'search synth, filter\nnoise().text(justify: left).write(o0)\nrender(o0)',
  'search synth\nnoise(ridges: true).write(o0)\nrender(o0)',
  'search synth\nlet x = true\nnoise(ridges: x).write(o0)\nrender(o0)',
  'search synth\nnoise(ridges: 0).write(o0)\nrender(o0)',
  'search synth\nnoise(ridges: time).write(o0)\nrender(o0)',
  'search synth3d, render\nnoise3d(seed: 1).renderLit3d(cameraPosition: vec3(1,2,3)).write(o0)\nrender(o0)',
}) do
  local result=compiler.validate(compiler.parse(compiler.lex(source)))
  assert(#result.diagnostics==0,source..': unexpected diagnostic')
end

-- A non-finite argument takes the declared default, and a let-bound value keeps its name.
for _, case in ipairs({
  {source='search synth\nnoise(scaleX: 1 / 0).write(o0)\nrender(o0)', args={scaleX=75}},
  {source='search synth\nlet z = 1 / 0\nnoise(scaleX: z).write(o0)\nrender(o0)', args={scaleX={_varRef='z',value=75}}},
  {source='search synth\nnoise(scaleX: [1 / 0, 2]).write(o0)\nrender(o0)', args={scaleX=75}},
  {source='search synth\nsolid(color: vec3(1 / 0, 0, 0)).write(o0)\nrender(o0)', args={color={0.5,0.5,0.5}}},
  {source='search synth\nsolid(color: vec4(1 / 0, 0, 0, 1)).write(o0)\nrender(o0)', args={color={0.5,0.5,0.5}}},
}) do
  local result=compiler.validate(compiler.parse(compiler.lex(case.source)))
  local args=result.plans[1].chain[1].args
  for key, expected in pairs(case.args) do
    if type(expected)=='table' then
      assert(type(args[key])=='table',case.source..': '..key..' is not a table')
      for k, v in pairs(expected) do assert(args[key][k]==v,case.source..': '..key..'['..tostring(k)..'] '..tostring(args[key][k])..' ~= '..tostring(v)) end
      assert(args[key]._varRef==(expected._varRef),case.source..': '..key..' _varRef '..tostring(args[key]._varRef))
    else
      assert(args[key]==expected,case.source..': '..key..' '..tostring(args[key])..' ~= '..tostring(expected))
    end
  end
end

print('compiler argument diagnostic checks passed')
