-- Bit-exact 32-bit unsigned integer hash, random, and lattice helpers (LuaJIT).
-- Matches shaders/shared/hash.glsl and hash-bitexact.json vectors bit-for-bit.
local bit = require('bit')

local M = {}

local TWO32 = 4294967296
local INV_24 = 1.0 / 16777216.0

local function toU32(x)
  local s = bit.tobit(x)
  return s < 0 and (s + TWO32) or s
end

local function mul32(a, b)
  a = bit.tobit(a)
  b = bit.tobit(b)
  local alo = bit.band(a, 0xffff)
  local ahi = bit.rshift(a, 16)
  local blo = bit.band(b, 0xffff)
  local bhi = bit.rshift(b, 16)
  return bit.tobit(alo * blo + bit.lshift(bit.tobit(alo * bhi + ahi * blo), 16))
end

local function add32(a, b)
  return bit.tobit(bit.tobit(a) + bit.tobit(b))
end

local function hashU32Signed(u)
  local state = add32(mul32(u, 747796405), 2891336453)
  local shift = bit.rshift(state, 28) + 4
  local word = mul32(bit.bxor(bit.rshift(state, shift), state), 277803737)
  return bit.bxor(bit.rshift(word, 22), word)
end

function M.u32(x)
  return toU32(x)
end

function M.mul32(a, b)
  return toU32(mul32(a, b))
end

function M.hash_u32(u)
  return toU32(hashU32Signed(u))
end

function M.hash_uvec2(x, y)
  return toU32(hashU32Signed(bit.bxor(bit.tobit(x), hashU32Signed(y))))
end

function M.hash_uvec3(x, y, z)
  local hz = hashU32Signed(z)
  local hy = hashU32Signed(bit.bxor(bit.tobit(y), hz))
  return toU32(hashU32Signed(bit.bxor(bit.tobit(x), hy)))
end

function M.hash_uvec4(x, y, z, w)
  local hw = hashU32Signed(w)
  local hz = hashU32Signed(bit.bxor(bit.tobit(z), hw))
  local hy = hashU32Signed(bit.bxor(bit.tobit(y), hz))
  return toU32(hashU32Signed(bit.bxor(bit.tobit(x), hy)))
end

function M.pcg3d(vx, vy, vz)
  local x = add32(mul32(vx, 1664525), 1013904223)
  local y = add32(mul32(vy, 1664525), 1013904223)
  local z = add32(mul32(vz, 1664525), 1013904223)
  x = add32(x, mul32(y, z))
  y = add32(y, mul32(z, x))
  z = add32(z, mul32(x, y))
  x = bit.bxor(x, bit.rshift(x, 16))
  y = bit.bxor(y, bit.rshift(y, 16))
  z = bit.bxor(z, bit.rshift(z, 16))
  x = add32(x, mul32(y, z))
  y = add32(y, mul32(z, x))
  z = add32(z, mul32(x, y))
  return toU32(x), toU32(y), toU32(z)
end

function M.hash_to_unorm(h)
  return bit.rshift(bit.tobit(h), 8) * INV_24
end

function M.seed_u32(seed)
  return toU32(seed)
end

function M.rand_u32(seed, index)
  return M.hash_uvec2(seed, index)
end

function M.rand_f32(seed, index)
  return M.hash_to_unorm(M.rand_u32(seed, index))
end

function M.lattice_i32(x)
  return bit.tobit(math.floor(x))
end

function M.cell_hash2(cx, cy, seed)
  return M.hash_uvec3(cx, cy, seed)
end

function M.cell_hash3(cx, cy, cz, seed)
  return M.hash_uvec4(cx, cy, cz, seed)
end

return M
