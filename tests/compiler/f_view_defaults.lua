local view=require('noisemaker.runtime.default_view')
local function globals(width,height,tile)
 local result={}
 view.writeGlobals(view.new(),result,width,height,tile)
 return result
end
local function transform(matrix,point)
 local result={}
 for row=1,4 do
  local value=0
  for column=1,4 do value=value+matrix[(column-1)*4+row]*point[column] end
  result[row]=value
 end
 return result
end
local function close(a,b,label,tolerance)
 assert(math.abs(a-b)<(tolerance or 1e-5),label..': '..a..' ~= '..b)
end
local full=globals(960,540)
assert(full.viewPosition[1]==0 and full.viewPosition[2]==0 and full.viewPosition[3]==5)
assert(full.viewNear==0.1 and full.viewFar==1000 and full.viewOrthoHeight==2)
close(full.viewTanHalfFov,math.tan(math.pi/6),'default fov')
close(full.projectionMatrix[1]/full.projectionMatrix[6],540/960,'projection aspect')
local origin=transform(full.viewMatrix,{0,0,0,1})
assert(origin[1]==0 and origin[2]==0 and origin[3]==-5 and origin[4]==1)
local point={-0.5,0.7,-1,1}
local clip=transform(full.projectionMatrix,transform(full.viewMatrix,point))
local restored=transform(full.inverseViewProjection,clip)
for i=1,3 do close(restored[i]/restored[4],point[i],'inverse projection '..i,2e-5) end
for _,case in ipairs({{z=4.9,expected=-1},{z=-995,expected=1}}) do
 local p=transform(full.projectionMatrix,transform(full.viewMatrix,{0,0,case.z,1}))
 close(p[3]/p[4],case.expected,'clip depth',2e-5)
end
for _,case in ipairs({
 {width=240,height=180,tile={offset={120,80},fullResolution={960,540}}},
 {width=200,height=100,tile={offset={-10,20},fullResolution={1024,512}}},
}) do
 local tiled=globals(case.width,case.height,case.tile)
 local source=globals(case.tile.fullResolution[1],case.tile.fullResolution[2])
 local whole=transform(source.projectionMatrix,transform(source.viewMatrix,point))
 local part=transform(tiled.projectionMatrix,transform(tiled.viewMatrix,point))
 for i=1,2 do
  local fullPixel=(whole[i]/whole[4]+1)*case.tile.fullResolution[i]/2
  local tilePixel=(part[i]/part[4]+1)*(i==1 and case.width or case.height)/2+case.tile.offset[i]
  close(tilePixel,fullPixel,'tile pixel '..i,0.0001)
 end
end
local cache=view.new()
local first={};view.writeGlobals(cache,first,960,540)
local buffer=first.projectionMatrix
local second={};view.writeGlobals(cache,second,960,540)
assert(second.projectionMatrix==buffer,'unchanged viewport must retain its matrix buffer')
view.writeGlobals(cache,second,540,960)
close(second.projectionMatrix[1]/second.projectionMatrix[6],960/540,'resized projection aspect')
local malformed=globals(960,540,{offset={0/0,0},fullResolution={960,540}})
for i=1,16 do assert(malformed.projectionMatrix[i]==full.projectionMatrix[i],'malformed tile must use the full frame') end
for _,case in ipairs({
 {width=240,height=180,tile={offset={1e30,80},fullResolution={960,540}}},
 {width=1e-300,height=180,tile={offset={0,80},fullResolution={960,540}}},
}) do
 local state=view.new()
 local prior={};view.writeGlobals(state,prior,960,540)
 local matrix={};for i=1,16 do matrix[i]=prior.projectionMatrix[i] end
 local ok,err=pcall(view.writeGlobals,state,{},case.width,case.height,case.tile)
 assert(not ok and tostring(err):find('bounds are degenerate',1,true),'degenerate tile must refuse projection')
 for i=1,16 do assert(prior.projectionMatrix[i]==matrix[i],'rejected tile must retain the prior projection') end
end
print('default GL view globals, inverse and tile checks passed')
