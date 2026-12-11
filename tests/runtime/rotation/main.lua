local root=love.filesystem.getSource()..'/../../..'
package.path=root..'/?.lua;'..root..'/?/init.lua;'..package.path
local renderer=require('noisemaker.runtime.renderer')
local function check(namespace,func,shaders,scalar)
 local radians=shaders==nil and namespace=='render' and
  (func=='pointsRender' or func=='pointsBillboardRender' or func=='renderLandscape3d')
 local rotation=scalar and 90 or {90,180,270}
 local expected=scalar and (radians and math.pi/2 or 90) or
  (radians and {math.pi/2,math.pi,math.pi*1.5} or {90,180,270})
 local shader=scalar and
  'uniform float rotation;uniform float expected;out vec4 fragColor;void main(){fragColor=vec4(abs(rotation-expected)<0.0001?1.0:0.0,1.0,1.0,1.0);}' or
  'uniform vec3 rotation;uniform vec3 expected;out vec4 fragColor;void main(){fragColor=vec4(vec3(lessThan(abs(rotation-expected),vec3(0.0001))),1.0);}'
 local pass={id='rotation',program='rotation',effectNamespace=namespace,effectFunc=func,
  inputs={},outputs={color='global_o0'},uniforms={rotation=rotation,expected=expected}}
 local graph={passes={pass},programs={rotation={glsl=shader}},textures={},allocations={},renderSurface='o0',shaders=shaders}
 local instance,diagnostics=renderer.new(graph,{width=4,height=4})
 assert(instance,diagnostics and diagnostics[1].message)
 for _=1,2 do
  local canvas,errors=instance:render{}
  assert(canvas,errors and errors[1].message)
  local data=canvas:newImageData()
  local red,green,blue=data:getPixel(0,0);data:release()
  assert(red>.99 and green>.99 and blue>.99,namespace..'.'..func..' submission rotation differs')
 end
 assert(pass.uniforms.rotation==rotation,'submission must retain the authored uniform')
 if not scalar then assert(rotation[1]==90 and rotation[2]==180 and rotation[3]==270,'submission mutated degree components') end
 instance:release()
end
local function run()
 for _,func in ipairs({'pointsRender','pointsBillboardRender','renderLandscape3d'}) do
  check('render',func);check('render',func,'1');check('render',func,nil,true)
 end
 check('render','renderLit3d');check('render','meshRender');check('user','pointsRender')
 print('render submission converts degree rotations once and preserves authored and legacy values')
end
function love.load()
 local ok,err=xpcall(run,debug.traceback)
 if not ok then io.stderr:write(tostring(err),'\n') end
 love.event.quit(ok and 0 or 1)
end
