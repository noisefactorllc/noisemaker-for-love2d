local enumPaths = require('noisemaker.compiler.enum_paths')
local strings = require('noisemaker.compiler.string_literals')
local lexer = require('noisemaker.compiler.lexer')
local failures = {}
local function check(ok, message)
  if not ok then failures[#failures + 1] = message end
end
local function sameParts(actual, expected)
  if type(actual) ~= 'table' or #actual ~= #expected then return false end
  for i, part in ipairs(expected) do if actual[i] ~= part then return false end end
  return true
end

check(sameParts(enumPaths.normalizeMemberPath({' noise ', '', ' a.b ', 0, '\t '}), {'noise', 'a.b'}),
  'enum array segments must trim whitespace and omit empty segments')
check(enumPaths.normalizeMemberPath(math.huge) == nil,
  'an infinite value must not become an enum member path')
check(enumPaths.normalizeMemberPath(0/0) == nil,
  'NaN must not become an enum member path')
check(sameParts(enumPaths.normalizeMemberPath(0), {'0'}),
  'zero must remain a numeric enum member path')
check(sameParts(enumPaths.stripEnumPrefix({'b', 'b', 'leaf'}, {'a', 'b', 'b'}), {'leaf'}),
  'enum prefix stripping must prefer the longest matching suffix')

check(strings.decodeJsonStringLiteralContent([[\v\u0041\/]]) == '\vA/',
  'legacy string escapes must preserve JSON Unicode and slash decoding')
check(strings.decodeJsonStringLiteralContent([[\v\uD83D\uDE00]]) == '\v😀',
  'legacy string escapes must preserve a Unicode surrogate pair')
check(strings.decodeJsonStringLiteralContent([[\v\uZZZZ\q]]) == '\v\\uZZZZ\\q',
  'invalid Unicode and unknown escapes must retain their source spelling')
check(not pcall(strings.decodeJsonStringLiteralContent, 42),
  'string literal decoding must refuse a non-string input')

for _, source in ipairs({false,42,{}}) do
  local ok,err=pcall(lexer.lex,source)
  check(not ok and tostring(err):find('lex() expects a string source',1,true),
    'lexer must refuse a '..type(source)..' source with its source-type diagnostic')
end
local ok,err=pcall(lexer.lex)
check(not ok and tostring(err):find('lex() expects a string source',1,true),
  'lexer must refuse a missing source with its source-type diagnostic')

-- Bare positional osc() kinds match pinned 0bd35aa1 parser.js semantics.
local compiler = require('noisemaker.compiler.init')
local parser = require('noisemaker.compiler.parser')
for _, row in ipairs({
  { expr = 'osc(sine)', expectedType = 0, expectedMin = 0, expectedMax = 1 },
  { expr = 'osc(sine, 0, 1)', expectedType = 0, expectedMin = 0, expectedMax = 1 },
  { expr = 'osc(tri, 0.1, 0.9)', expectedType = 1, expectedMin = 0.1, expectedMax = 0.9 },
  { expr = 'osc(saw, 0.2, 0.8, 2)', expectedType = 2, expectedMin = 0.2, expectedMax = 0.8, expectedSpeed = 2 },
  { expr = 'osc(sawInv, 0, 1)', expectedType = 3, expectedMin = 0, expectedMax = 1 },
  { expr = 'osc(square, 0, 1)', expectedType = 4, expectedMin = 0, expectedMax = 1 },
  { expr = 'osc(noise, 0.1, 0.5, 2, 0.25, 7)', expectedType = 5, expectedMin = 0.1, expectedMax = 0.5, expectedSpeed = 2, expectedOffset = 0.25, expectedSeed = 7 },
  { expr = 'osc(noise1d, 0, 1)', expectedType = 5, expectedMin = 0, expectedMax = 1 },
  { expr = 'osc(noise2d, 0, 1)', expectedType = 6, expectedMin = 0, expectedMax = 1 },
  { expr = 'osc(oscKind.sine, 0, 1)', expectedType = 0, expectedMin = 0, expectedMax = 1 },
  { expr = 'osc(type: sine, min: 0.25, max: 0.75)', expectedType = 0, expectedMin = 0.25, expectedMax = 0.75 },
  { expr = 'osc()', expectedType = 0, expectedMin = 0, expectedMax = 1 },
}) do
  local src = 'search synth\nnoise(speed: ' .. row.expr .. ').write(o0)\nrender(o0)\n'
  local graph, diags = compiler.compile(src)
  local speed = graph and graph.passes and graph.passes[1] and graph.passes[1].uniforms and graph.passes[1].uniforms.speed
  check(type(speed) == 'table' and speed.type == 'Oscillator',
    row.expr .. ' must compile to an Oscillator (got ' .. tostring(type(speed) == 'table' and speed.type or speed) .. ')')
  if type(speed) == 'table' and speed.type == 'Oscillator' then
    check(speed.oscType == row.expectedType, row.expr .. ' oscType expected ' .. row.expectedType .. ' got ' .. tostring(speed.oscType))
    check(speed.min == row.expectedMin, row.expr .. ' min expected ' .. row.expectedMin .. ' got ' .. tostring(speed.min))
    check(speed.max == row.expectedMax, row.expr .. ' max expected ' .. row.expectedMax .. ' got ' .. tostring(speed.max))
    if row.expectedSpeed then check(speed.speed == row.expectedSpeed, row.expr .. ' speed mismatch') end
    if row.expectedOffset then check(speed.offset == row.expectedOffset, row.expr .. ' offset mismatch') end
    if row.expectedSeed then check(speed.seed == row.expectedSeed, row.expr .. ' seed mismatch') end
  end
  check(not diags or #diags == 0, row.expr .. ' must compile without diagnostics')
end

-- Unknown bare positional identifier stays a regular Call (not an Oscillator).
local unknownAst = parser.parse(lexer.lex('search synth\nnoise(speed: osc(bogus, 0, 1)).write(o0)\nrender(o0)\n'))
local unknownArg = unknownAst.plans[1].chain[1].kwargs.speed
check(unknownArg and unknownArg.type == 'Call' and unknownArg.name == 'osc',
  'osc(bogus, 0, 1) must stay a regular Call node, not an Oscillator')

-- Non-oscillator kwargs on osc(...) stay a regular Call node.
local callAst = parser.parse(lexer.lex('search synth\nosc(freq: 10).write(o0)\nrender(o0)\n'))
local callNode = callAst.plans[1].chain[1]
check(callNode and callNode.type == 'Call' and callNode.name == 'osc',
  'osc(freq: 10) with non-oscillator kwargs must stay a regular Call node')

assert(#failures == 0, table.concat(failures, '\n'))
