local ffi=require('ffi')
local M={}
local float=ffi.new('float[1]')
local names={'viewMatrix','projectionMatrix','inverseViewProjection','viewPosition',
 'viewNear','viewFar','viewTanHalfFov','viewOrthoHeight'}
local function f32(value) float[0]=value;return tonumber(float[0]) end
local function finite(value)
 return type(value)=='number' and value==value and value~=math.huge and value~=-math.huge
end
local function zeros()
 local result={};for i=1,16 do result[i]=0 end;return result
end
local function multiply(a,b)
 local result=zeros()
 for column=1,4 do for row=1,4 do
  local value=0
  for k=1,4 do value=value+a[(k-1)*4+row]*b[(column-1)*4+k] end
  result[(column-1)*4+row]=f32(value)
 end end
 return result
end
local function inverse(out,matrix)
 local rows={}
 for row=1,4 do
  rows[row]={}
  for column=1,4 do
   rows[row][column]=matrix[(column-1)*4+row]
   rows[row][column+4]=row==column and 1 or 0
  end
 end
 for column=1,4 do
  local pivot=column
  for row=column+1,4 do if math.abs(rows[row][column])>math.abs(rows[pivot][column]) then pivot=row end end
  local divisor=rows[pivot][column]
  if divisor==0 then for i=1,16 do out[i]=0 end;return end
  rows[column],rows[pivot]=rows[pivot],rows[column]
  for k=1,8 do rows[column][k]=rows[column][k]/divisor end
  for row=1,4 do if row~=column then
   local factor=rows[row][column]
   for k=1,8 do rows[row][k]=rows[row][k]-factor*rows[column][k] end
  end end
 end
 for column=1,4 do for row=1,4 do out[(column-1)*4+row]=f32(rows[row][column+4]) end end
end

function M.new()
 return {uniforms={
  viewMatrix={1,0,0,0,0,1,0,0,0,0,1,0,0,0,-5,1},
  projectionMatrix=zeros(),inverseViewProjection=zeros(),viewPosition={0,0,5},
  viewNear=0.1,viewFar=1000,viewTanHalfFov=math.tan(math.pi/6),viewOrthoHeight=2,
 }}
end

function M.writeGlobals(state,globals,width,height,region)
 local offset=type(region)=='table' and region.offset
 local full=type(region)=='table' and region.fullResolution
 local tiled=type(offset)=='table' and #offset==2 and type(full)=='table' and #full==2
  and finite(offset[1]) and finite(offset[2]) and finite(full[1]) and full[1]>0
  and finite(full[2]) and full[2]>0 and finite(width) and width>0 and finite(height) and height>0
 if tiled and offset[1]==0 and offset[2]==0 and full[1]==width and full[2]==height then tiled=false end
 if not (finite(width) and width>0 and finite(height) and height>0) then width,height=1,1 end
 local x,y=tiled and offset[1] or 0,tiled and offset[2] or 0
 local fullWidth,fullHeight=tiled and full[1] or width,tiled and full[2] or height
 local uniforms=state.uniforms
 if state.width~=width or state.height~=height or state.x~=x or state.y~=y
  or state.fullWidth~=fullWidth or state.fullHeight~=fullHeight then
  local near,far=uniforms.viewNear,uniforms.viewFar
  local aspect=fullWidth/fullHeight
  local projection=uniforms.projectionMatrix
  if tiled then
   local top=near*uniforms.viewTanHalfFov
   local right=top*aspect
   local left=-right+2*right*x/fullWidth
   local bottom=-top+2*top*y/fullHeight
   local endX=left+2*right*width/fullWidth
   local endY=bottom+2*top*height/fullHeight
   if not (endX>left and endY>bottom) then error('tileFrustumMatrix bounds are degenerate',0) end
   for i=1,16 do projection[i]=0 end
   projection[1]=f32(2*near/(endX-left));projection[6]=f32(2*near/(endY-bottom))
   projection[9]=f32((endX+left)/(endX-left));projection[10]=f32((endY+bottom)/(endY-bottom))
  else
   for i=1,16 do projection[i]=0 end
   local scale=1/uniforms.viewTanHalfFov
   projection[1]=f32(scale/aspect);projection[6]=f32(scale)
  end
  projection[11]=f32((far+near)/(near-far));projection[12]=-1
  projection[15]=f32(2*far*near/(near-far))
  inverse(uniforms.inverseViewProjection,multiply(projection,uniforms.viewMatrix))
  state.width,state.height,state.x,state.y=width,height,x,y
  state.fullWidth,state.fullHeight=fullWidth,fullHeight
 end
 for _,name in ipairs(names) do globals[name]=uniforms[name] end
 return globals
end
return M
