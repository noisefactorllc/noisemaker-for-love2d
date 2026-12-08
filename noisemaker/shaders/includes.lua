-- Fail-closed, comment-aware #include "shared/<module>.glsl" expander for GLSL sources.
local M = {}

local MAX_DEPTH = 8

local location = debug.getinfo(1, 'S').source:sub(2)
local packageRoot = location:match('^(.*)[/\\]noisemaker[/\\]shaders[/\\]includes%.lua$')

M.BUILTINS = {
  ['shared/hash.glsl'] = [[// Bit-exact 32-bit unsigned integer hash, random, and lattice helpers (GLSL ES 3.00).
// Shared module shared/hash.glsl. Contains no version directive.

uint nm_hash_u32(uint u) {
    uint state = u * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

uint nm_hash_uvec2(uvec2 v) {
    return nm_hash_u32(v.x ^ nm_hash_u32(v.y));
}

uint nm_hash_uvec3(uvec3 v) {
    return nm_hash_u32(v.x ^ nm_hash_u32(v.y ^ nm_hash_u32(v.z)));
}

uint nm_hash_uvec4(uvec4 v) {
    return nm_hash_u32(v.x ^ nm_hash_u32(v.y ^ nm_hash_u32(v.z ^ nm_hash_u32(v.w))));
}

uvec3 nm_pcg3d(uvec3 v) {
    v = v * 1664525u + 1013904223u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z;
    v.y += v.z * v.x;
    v.z += v.x * v.y;
    return v;
}

float nm_hash_to_unorm(uint h) {
    return float(h >> 8u) * (1.0 / 16777216.0);
}

uint nm_seed_u32(int seed) {
    return uint(seed);
}

uint nm_rand_u32(uint seed, uint index) {
    return nm_hash_uvec2(uvec2(seed, index));
}

float nm_rand_f32(uint seed, uint index) {
    return nm_hash_to_unorm(nm_rand_u32(seed, index));
}

int nm_lattice_i32(float x) {
    return int(floor(x));
}

ivec2 nm_lattice_ivec2(vec2 p) {
    return ivec2(floor(p));
}

ivec3 nm_lattice_ivec3(vec3 p) {
    return ivec3(floor(p));
}

uint nm_cell_hash2(ivec2 cell, uint seed) {
    return nm_hash_uvec3(uvec3(uint(cell.x), uint(cell.y), seed));
}

uint nm_cell_hash3(ivec3 cell, uint seed) {
    return nm_hash_uvec4(uvec4(uint(cell.x), uint(cell.y), uint(cell.z), seed));
}
]],
}

local function readFromDisk(relPath)
  local candidates = {
    'noisemaker/shaders/source/' .. relPath,
    'noisemaker/shaders/' .. relPath,
  }
  for _, full in ipairs(candidates) do
    if love and love.filesystem then
      local contents = love.filesystem.read(full)
      if type(contents) == 'string' then
        return (contents:gsub('\r\n', '\n'))
      end
    end
    if packageRoot then
      local file = io.open(packageRoot .. '/' .. full, 'rb')
      if file then
        local contents = file:read('*a')
        file:close()
        return (contents:gsub('\r\n', '\n'))
      end
    end
  end
  return nil
end

local function isValidSharedTarget(target)
  if type(target) ~= 'string' then return false end
  if target:find('..', 1, true) or target:find('\\', 1, true) then return false end
  local file = target:match('^shared/([A-Za-z0-9_%-]+%.glsl)$')
  return file ~= nil
end

local function defaultResolver(target)
  local disk = readFromDisk(target)
  if disk ~= nil then return disk end
  return M.BUILTINS[target]
end

local function expandImpl(source, options, stack, seen, deps, depth)
  if depth > MAX_DEPTH then
    return nil, { code = 'ERR_SHADER_INCLUDE', detail = 'maximum #include nesting depth exceeded' }
  end
  local resolver = (options and options.resolver) or defaultResolver
  local out = {}
  local i, n, line = 1, #source, 1
  local atLineStart = true
  local inBlockComment = false
  local chunkStart = 1

  while i <= n do
    local c = source:sub(i, i)
    local d = source:sub(i + 1, i + 1)
    if inBlockComment then
      if c == '*' and d == '/' then
        inBlockComment = false
        i = i + 2
      else
        if c == '\n' then line = line + 1; atLineStart = true end
        i = i + 1
      end
    elseif c == '/' and d == '*' then
      inBlockComment = true
      atLineStart = false
      i = i + 2
    elseif c == '/' and d == '/' then
      local nl = source:find('\n', i + 2, true)
      if nl then
        line = line + 1
        atLineStart = true
        i = nl + 1
      else
        i = n + 1
      end
    elseif c == '\n' then
      line = line + 1
      atLineStart = true
      i = i + 1
    elseif c == ' ' or c == '\t' or c == '\r' then
      i = i + 1
    elseif c == '#' and atLineStart then
      local lineEnd = source:find('\n', i, true)
      local directiveEnd = lineEnd and (lineEnd - 1) or n
      local rawDirective = source:sub(i, directiveEnd):gsub('\r$', '')
      if rawDirective:match('^#%s*include%f[^%w_]') then
        local target = rawDirective:match('^#%s*include[ \t]+"([^"\r\n]+)"[ \t]*$')
        if not target then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = 'malformed #include directive (whole-line syntax required, no trailing comments): ' .. rawDirective, line = line, path = options and options.path }
        end
        if not isValidSharedTarget(target) then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "forbidden #include target '" .. target .. "' (only shared/<name>.glsl is allowed)", line = line, path = options and options.path }
        end
        if stack[target] then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "cyclic #include detected for '" .. target .. "'", line = line, path = options and options.path }
        end
        if seen[target] then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "duplicate-include: '" .. target .. "' already included", line = line, path = options and options.path }
        end
        local content = resolver(target)
        if type(content) ~= 'string' then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "missing #include target '" .. target .. "'", line = line, path = options and options.path }
        end
        if content:match('^%s*#%s*version%f[^%w_]') or content:find('\n%s*#%s*version%f[^%w_]') then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "shared header '" .. target .. "' must not contain #version", line = line, path = options and options.path }
        end
        seen[target] = true
        deps[target] = content
        stack[target] = true
        local expanded, err = expandImpl(content, options, stack, seen, deps, depth + 1)
        stack[target] = nil
        if not expanded then return nil, err end
        if i > chunkStart then out[#out + 1] = source:sub(chunkStart, i - 1) end
        out[#out + 1] = expanded
        if expanded:sub(-1) ~= '\n' and lineEnd then out[#out + 1] = '\n' end
        chunkStart = lineEnd and (lineEnd + 1) or (n + 1)
        if lineEnd then line = line + 1; atLineStart = true; i = lineEnd + 1 else i = n + 1 end
      else
        atLineStart = false
        i = i + 1
      end
    else
      atLineStart = false
      i = i + 1
    end
  end

  if chunkStart <= n then out[#out + 1] = source:sub(chunkStart) end
  return table.concat(out)
end

local bit = require('bit')
local band, bor, bxor, rshift, lshift, ror = bit.band, bit.bor, bit.bxor, bit.rshift, bit.lshift, bit.ror

local SHA256_K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
}

local function sha256Hex(msg)
  local len = #msg
  local rem = (len + 1) % 64
  local padLen = (rem <= 56) and (56 - rem) or (120 - rem)
  local bitLenHi = math.floor((len * 8) / 4294967296)
  local bitLenLo = (len * 8) % 4294967296
  local function u32be(v)
    return string.char(
      band(rshift(v, 24), 0xff),
      band(rshift(v, 16), 0xff),
      band(rshift(v, 8), 0xff),
      band(v, 0xff)
    )
  end
  local padded = msg .. '\128' .. string.rep('\0', padLen) .. u32be(bitLenHi) .. u32be(bitLenLo)
  local h0,h1,h2,h3,h4,h5,h6,h7 = 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19
  local w = {}
  for offset = 1, #padded, 64 do
    for j = 0, 15 do
      local b1,b2,b3,b4 = padded:byte(offset + j*4, offset + j*4 + 3)
      w[j + 1] = bor(lshift(b1, 24), lshift(b2, 16), lshift(b3, 8), b4)
    end
    for j = 17, 64 do
      local v1, v2 = w[j - 15], w[j - 2]
      local s0 = bxor(ror(v1, 7), ror(v1, 18), rshift(v1, 3))
      local s1 = bxor(ror(v2, 17), ror(v2, 19), rshift(v2, 10))
      w[j] = bit.tobit(w[j - 16] + s0 + w[j - 7] + s1)
    end
    local a,b,c,d,e,f,g,h = h0,h1,h2,h3,h4,h5,h6,h7
    for j = 1, 64 do
      local S1 = bxor(ror(e, 6), ror(e, 11), ror(e, 25))
      local ch = bxor(band(e, f), band(bit.bnot(e), g))
      local t1 = bit.tobit(h + S1 + ch + SHA256_K[j] + w[j])
      local S0 = bxor(ror(a, 2), ror(a, 13), ror(a, 22))
      local maj = bxor(band(a, b), band(a, c), band(b, c))
      local t2 = bit.tobit(S0 + maj)
      h,g,f,e,d,c,b,a = g,f,e,bit.tobit(d + t1),c,b,a,bit.tobit(t1 + t2)
    end
    h0 = bit.tobit(h0 + a); h1 = bit.tobit(h1 + b); h2 = bit.tobit(h2 + c); h3 = bit.tobit(h3 + d)
    h4 = bit.tobit(h4 + e); h5 = bit.tobit(h5 + f); h6 = bit.tobit(h6 + g); h7 = bit.tobit(h7 + h)
  end
  local function hex32(v)
    if v < 0 then v = v + 4294967296 end
    return string.format('%08x', v)
  end
  return hex32(h0)..hex32(h1)..hex32(h2)..hex32(h3)..hex32(h4)..hex32(h5)..hex32(h6)..hex32(h7)
end

local function u64be(n)
  local hi = math.floor(n / 4294967296)
  local lo = n % 4294967296
  return string.char(
    band(rshift(hi, 24), 0xff), band(rshift(hi, 16), 0xff),
    band(rshift(hi, 8), 0xff), band(hi, 0xff),
    band(rshift(lo, 24), 0xff), band(rshift(lo, 16), 0xff),
    band(rshift(lo, 8), 0xff), band(lo, 0xff)
  )
end

function M.expand(source, options)
  if type(source) ~= 'string' then
    return nil, { code = 'ERR_SHADER_INCLUDE', detail = 'shader source must be a string' }
  end
  if not source:find('#', 1, true) or not source:find('include', 1, true) then
    return source
  end
  return expandImpl(source, options, {}, {}, {}, 0)
end

function M.digest(source, options)
  if type(source) ~= 'string' then
    return nil, { code = 'ERR_SHADER_INCLUDE', detail = 'shader source must be a string' }
  end
  local stagePath = (options and options.stagePath) or (options and options.path) or ''
  local deps = {}
  if source:find('#', 1, true) and source:find('include', 1, true) then
    local expanded, err = expandImpl(source, options, {}, {}, deps, 0)
    if not expanded then return nil, err end
  end
  local depKeys = {}
  for k in pairs(deps) do depKeys[#depKeys + 1] = k end
  table.sort(depKeys)
  local parts = { 'nm-include-v1\0', u64be(#stagePath), stagePath, u64be(#source), source }
  for _, k in ipairs(depKeys) do
    local v = deps[k]
    parts[#parts + 1] = u64be(#k)
    parts[#parts + 1] = k
    parts[#parts + 1] = u64be(#v)
    parts[#parts + 1] = v
  end
  return sha256Hex(table.concat(parts))
end

M.readFromDisk = readFromDisk
return M
