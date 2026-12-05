local bit = require('bit')
local M = {}
M.NULL = setmetatable({}, { __tostring = function() return 'null' end })
M.UNDEFINED = setmetatable({}, { __tostring = function() return 'undefined' end })
local array_mt = { __nm_kind = 'array' }
local object_mt = { __nm_kind = 'object' }
local function arrayIndex(key)
  local number = type(key)=='number' and key or type(key)=='string' and tonumber(key) or nil
  if number and number>=0 and number<4294967295 and number%1==0 and tostring(number)==tostring(key) then return number end
end
local function keyLess(a,b)
  local ai,bi=arrayIndex(a),arrayIndex(b)
  if ai and bi then return ai<bi end
  if ai then return true end
  if bi then return false end
  return tostring(a)<tostring(b)
end
function M.array(items) return setmetatable(items or {}, array_mt) end
function M.object(items)
  local out = setmetatable(items or {}, object_mt)
  if not rawget(out, '__nm_order') then
    local order = {}
    for key in pairs(out) do
      if key ~= '__nm_order' then order[#order + 1] = key end
    end
    table.sort(order, keyLess)
    rawset(out, '__nm_order', order)
  end
  return out
end
function M.isArray(v) return type(v) == 'table' and getmetatable(v) == array_mt end
function M.isObject(v) return type(v) == 'table' and getmetatable(v) == object_mt end
function M.isNull(v) return v == M.NULL end
function M.isUndefined(v) return v == M.UNDEFINED or v == nil end
function M.set(obj, key, value)
  if rawget(obj, key) == nil then
    local order = rawget(obj, '__nm_order')
    if order then order[#order + 1] = key end
  end
  rawset(obj, key, value)
  return obj
end
function M.keys(obj)
  local order = rawget(obj, '__nm_order')
  if order then
    local copy = {}
    for i = 1, #order do copy[i] = order[i] end
    return copy
  end
  local keys = {}
  for key in pairs(obj) do if key ~= '__nm_order' then keys[#keys+1] = key end end
  table.sort(keys, keyLess)
  return keys
end
function M.truthy(value)
  if value == nil or value == false or value == M.NULL or value == M.UNDEFINED then return false end
  if type(value) == 'number' and (value == 0 or value ~= value) then return false end
  if value == '' then return false end
  return true
end
local function incDigits(digits, exp)
  local bytes = {}
  for i = 1, #digits do bytes[i] = digits:byte(i) - 48 end
  local carry = 1
  for i = #bytes, 1, -1 do
    local sum = bytes[i] + carry
    if sum >= 10 then bytes[i] = sum - 10; carry = 1
    else bytes[i] = sum; carry = 0; break end
  end
  if carry == 1 then return '1', exp + 1 end
  for i = 1, #bytes do bytes[i] = string.char(bytes[i] + 48) end
  return table.concat(bytes):gsub('0+$', ''), exp
end
-- ECMA-262 Number::toString(x, 10): JS tokens for non-finite values, -0 -> "0",
-- shortest round-trip decimal digits, and fixed/exponential thresholds matching String(n).
function M.formatJSNumber(n)
  if n ~= n then return 'NaN' end
  if n == 0 then return '0' end
  if n < 0 then return '-' .. M.formatJSNumber(-n) end
  if n == math.huge then return 'Infinity' end
  if n == math.floor(n) and n < 9007199254740992 then return string.format('%.0f', n) end
  local digits, exp
  for p = 1, 17 do
    local formatted = string.format('%.' .. (p - 1) .. 'e', n)
    local mantissa, exponent = formatted:match('^([0-9%.]+)e([+-]?%d+)$')
    local parsed = tonumber(formatted)
    if parsed == n then
      digits = mantissa:gsub('%.', ''):gsub('0+$', '')
      exp = tonumber(exponent)
      break
    elseif parsed < n then
      local upDigits, upExp = incDigits(mantissa:gsub('%.', ''), tonumber(exponent))
      local upStr = (#upDigits == 1 and upDigits or (upDigits:sub(1, 1) .. '.' .. upDigits:sub(2)))
        .. 'e' .. (upExp >= 0 and '+' or '') .. tostring(upExp)
      if tonumber(upStr) == n then
        digits, exp = upDigits, upExp
        break
      end
    end
  end
  local k = #digits
  local npos = exp + 1
  if k <= npos and npos <= 21 then
    return digits .. string.rep('0', npos - k)
  elseif 0 < npos and npos <= 21 then
    return digits:sub(1, npos) .. '.' .. digits:sub(npos + 1)
  elseif -6 < npos and npos <= 0 then
    return '0.' .. string.rep('0', -npos) .. digits
  elseif k == 1 then
    return digits .. 'e' .. (exp >= 0 and '+' or '') .. tostring(exp)
  else
    return digits:sub(1, 1) .. '.' .. digits:sub(2) .. 'e' .. (exp >= 0 and '+' or '') .. tostring(exp)
  end
end
function M.toJSString(value)
  if value == nil or value == M.UNDEFINED then return 'undefined' end
  if value == M.NULL then return 'null' end
  if type(value) == 'number' then return M.formatJSNumber(value) end
  return tostring(value)
end
function M.utf16(source)
  local units, starts, ends = {}, {}, {}
  local byte = 1
  while byte <= #source do
    local b = source:byte(byte)
    local cp, width
    if b < 128 then cp, width = b, 1
    elseif b >= 194 and b <= 223 then cp, width = b - 192, 2
    elseif b >= 224 and b <= 239 then cp, width = b - 224, 3
    elseif b >= 240 and b <= 244 then cp, width = b - 240, 4
    else cp, width = 65533, 1 end
    if width > 1 then
      local valid = byte + width - 1 <= #source
      if valid then
        for j=1,width-1 do
          local tail = source:byte(byte+j)
          if tail < 128 or tail > 191 then valid = false; break end
          cp = cp * 64 + tail - 128
        end
      end
      if not valid or cp > 1114111 or (cp >= 55296 and cp <= 57343) or
         (width == 2 and cp < 128) or (width == 3 and cp < 2048) or (width == 4 and cp < 65536) then
        cp, width = 65533, 1
      end
    end
    if cp <= 65535 then
      units[#units+1], starts[#starts+1], ends[#ends+1] = cp, byte, byte+width-1
    else
      cp = cp - 65536
      local start = byte
      units[#units+1], starts[#starts+1], ends[#ends+1] = 55296 + math.floor(cp/1024), start, byte+width-1
      units[#units+1], starts[#starts+1], ends[#ends+1] = 56320 + cp%1024, start, byte+width-1
    end
    byte = byte + width
  end
  return units, starts, ends
end
function M.hashSource(source)
  local units = M.utf16(source)
  local hash = 0
  for i=1,#units do hash = bit.tobit(hash * 31 + units[i]) end
  if hash == 0 then return '0' end
  local negative = hash < 0
  local value = math.abs(hash)
  local chars = '0123456789abcdefghijklmnopqrstuvwxyz'
  local s = ''
  while value > 0 do
    local digit = value % 36
    s = chars:sub(digit+1,digit+1) .. s
    value = math.floor(value/36)
  end
  return (negative and '-' or '') .. s
end
return M
