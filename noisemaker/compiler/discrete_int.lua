-- Discrete integer parameter coercion matching ECMAScript Math.round in binary64,
-- round-before-clamp, and S016 refusal for non-finite values or |rounded| >= 2^24.
local M = {}

local LIMIT = 16777216 -- 2^24
local TWO52 = 4503599627370496 -- 2^52

M.EXACT_INT_LIMIT = LIMIT

function M.jsRound(x)
  if type(x) ~= 'number' or x ~= x or x == math.huge or x == -math.huge then
    return nil
  end
  if x == 0 then return 0 end
  if x >= TWO52 or x <= -TWO52 then return x end
  local f = math.floor(x)
  local r = (x - f) >= 0.5 and (f + 1) or f
  if r == 0 then return 0 end
  return r
end

local function isFiniteNumber(x)
  return type(x) == 'number' and x == x and x ~= math.huge and x ~= -math.huge
end

local function isExactIntegerBound(x)
  return isFiniteNumber(x) and x == math.floor(x) and x > -LIMIT and x < LIMIT
end

-- Coerce a numeric value for a discrete integer parameter.
-- Returns: { ok = true, value = clamped, rounded = rounded, clamped = (clamped ~= rounded) }
-- or       { ok = false, reason = 'non_finite' | 'out_of_exact_range', rounded = rounded }
function M.coerce(value, minVal, maxVal)
  if not isFiniteNumber(value) then
    return { ok = false, reason = 'non_finite' }
  end
  if value <= -LIMIT or value >= LIMIT then
    return { ok = false, reason = 'out_of_exact_range', rounded = value }
  end
  local rounded = M.jsRound(value)
  if rounded == nil then
    return { ok = false, reason = 'non_finite' }
  end
  if rounded <= -LIMIT or rounded >= LIMIT then
    return { ok = false, reason = 'out_of_exact_range', rounded = rounded }
  end
  local clamped = rounded
  if isExactIntegerBound(minVal) and clamped < minVal then clamped = minVal end
  if isExactIntegerBound(maxVal) and clamped > maxVal then clamped = maxVal end
  if clamped == 0 then clamped = 0 end
  return { ok = true, value = clamped, rounded = rounded, clamped = clamped ~= rounded }
end

return M
