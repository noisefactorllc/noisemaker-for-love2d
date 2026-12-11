local json=require('noisemaker.json')
local M={}
local function unicode(code)
  if code<128 then return string.char(code) end
  if code<2048 then return string.char(192+math.floor(code/64),128+code%64) end
  if code<65536 then return string.char(224+math.floor(code/4096),128+math.floor(code/64)%64,128+code%64) end
  return string.char(240+math.floor(code/262144),128+math.floor(code/4096)%64,128+math.floor(code/64)%64,128+code%64)
end
function M.decodeJsonStringLiteralContent(raw)
  assert(type(raw)=='string','decodeJsonStringLiteralContent requires a string')
  local ok,value=pcall(json.decode,'"'..raw..'"')
  if ok and type(value)=='string' then return value end
  local escapes={['\'']='\'',['"']='"',['/']='/', ['\\']='\\',n='\n',r='\r',t='\t',b='\b',f='\f',v='\v',['0']='\0'}
  local out={}
  local i=1
  while i<=#raw do
    local c=raw:sub(i,i)
    if c=='\\' and i<#raw then
      local nextChar=raw:sub(i+1,i+1)
      if nextChar=='u' and raw:sub(i+2,i+5):match('^%x%x%x%x$') then
        local code=tonumber(raw:sub(i+2,i+5),16)
        i=i+6
        if code>=0xD800 and code<=0xDBFF and raw:sub(i,i+1)=='\\u' then
          local hex=raw:sub(i+2,i+5)
          local low=hex:match('^%x%x%x%x$') and tonumber(hex,16) or nil
          if low and low>=0xDC00 and low<=0xDFFF then
            code=0x10000+(code-0xD800)*0x400+low-0xDC00
            i=i+6
          end
        end
        out[#out+1]=unicode(code)
      else
        out[#out+1]=escapes[nextChar] or ('\\'..nextChar)
        i=i+2
      end
    else out[#out+1]=c;i=i+1 end
  end
  return table.concat(out)
end
return M
