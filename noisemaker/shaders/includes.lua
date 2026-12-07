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
  local full = 'noisemaker/shaders/source/' .. relPath
  if love and love.filesystem then
    local contents = love.filesystem.read(full)
    if type(contents) == 'string' then return contents end
  end
  if packageRoot then
    local file = io.open(packageRoot .. '/' .. full, 'rb')
    if file then
      local contents = file:read('*a')
      file:close()
      return contents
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

local function stripLineComments(text)
  local out = {}
  local i, n = 1, #text
  while i <= n do
    local c, d = text:sub(i, i), text:sub(i + 1, i + 1)
    if c == '/' and d == '/' then
      break
    elseif c == '/' and d == '*' then
      local close = text:find('*/', i + 2, true)
      if not close then return nil, 'unterminated block comment in #include directive' end
      out[#out + 1] = ' '
      i = close + 2
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  return table.concat(out)
end

local function expandImpl(source, options, stack, depth)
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
      local rawDirective = source:sub(i, directiveEnd)
      local stripped, stripErr = stripLineComments(rawDirective)
      if stripped and stripped:match('^#%s*include%f[^%w_]') then
        local target = stripped:match('^#%s*include%s+"([^"\r\n]+)"%s*$')
        if not target then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = 'malformed #include directive: ' .. rawDirective, line = line, path = options and options.path }
        end
        if not isValidSharedTarget(target) then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "forbidden #include target '" .. target .. "' (only shared/<name>.glsl is allowed)", line = line, path = options and options.path }
        end
        if stack[target] then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "cyclic #include detected for '" .. target .. "'", line = line, path = options and options.path }
        end
        local content = resolver(target)
        if type(content) ~= 'string' then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "missing #include target '" .. target .. "'", line = line, path = options and options.path }
        end
        if content:match('^%s*#%s*version%f[^%w_]') or content:find('\n%s*#%s*version%f[^%w_]') then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = "shared header '" .. target .. "' must not contain #version", line = line, path = options and options.path }
        end
        stack[target] = true
        local expanded, err = expandImpl(content, options, stack, depth + 1)
        stack[target] = nil
        if not expanded then return nil, err end
        if i > chunkStart then out[#out + 1] = source:sub(chunkStart, i - 1) end
        out[#out + 1] = expanded
        if expanded:sub(-1) ~= '\n' and lineEnd then out[#out + 1] = '\n' end
        chunkStart = lineEnd and (lineEnd + 1) or (n + 1)
        if lineEnd then line = line + 1; atLineStart = true; i = lineEnd + 1 else i = n + 1 end
      else
        if stripErr and rawDirective:match('^#%s*include%f[^%w_]') then
          return nil, { code = 'ERR_SHADER_INCLUDE', detail = stripErr, line = line, path = options and options.path }
        end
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

function M.expand(source, options)
  if type(source) ~= 'string' then
    return nil, { code = 'ERR_SHADER_INCLUDE', detail = 'shader source must be a string' }
  end
  if not source:find('#', 1, true) or not source:find('include', 1, true) then
    return source
  end
  return expandImpl(source, options, {}, 0)
end

return M
