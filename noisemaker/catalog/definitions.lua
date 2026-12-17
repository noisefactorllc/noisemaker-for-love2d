-- Generated from 0bd35aa1adf866a17d22f4cbff1a3d0597625f7c; run node tools/import-catalog.mjs to refresh.
-- Objects retain key order as entries; arrays retain their type even when empty.
-- The effects are split across noisemaker/catalog/definitions by namespace; the parts keep this order.
-- MIT License
--
-- Copyright (c) 2017-2026 Noise Factor LLC
--
-- Permission is hereby granted, free of charge, to any person obtaining a copy
-- of this software and associated documentation files (the "Software"), to deal
-- in the Software without restriction, including without limitation the rights
-- to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
-- copies of the Software, and to permit persons to whom the Software is
-- furnished to do so, subject to the following conditions:
--
-- The above copyright notice and this permission notice shall be included in all
-- copies or substantial portions of the Software.
--
-- THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
-- IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
-- FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
-- AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
-- LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
-- OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
-- SOFTWARE.
local parts = { 'classicNoisedeck', 'filter', 'filter3d', 'mixer', 'points', 'render', 'synth', 'synth3d', 'tiles', 'vj' }
local entries = {}
for _, name in ipairs(parts) do
  local part = require('noisemaker.catalog.definitions.' .. name)
  for index = 1, #part.entries do entries[#entries + 1] = part.entries[index] end
end
return { __nm_type = 'object', entries = entries }
