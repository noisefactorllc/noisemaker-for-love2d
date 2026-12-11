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

assert(#failures == 0, table.concat(failures, '\n'))
