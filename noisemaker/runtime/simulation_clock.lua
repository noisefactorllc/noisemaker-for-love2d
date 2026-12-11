local round=require('noisemaker.compiler.discrete_int').jsRound
local M={}
local Clock={};Clock.__index=Clock
local EPSILON=1e-6
local MAX_SAFE=9007199254740991
local MAX_STEPS=2251799813685247
local function finite(value)
 return type(value)=='number' and value==value and value~=math.huge and value~=-math.huge
end
local function safe(value) return finite(value) and value==math.floor(value) and math.abs(value)<=MAX_SAFE end
local function grid(self,time) return math.floor(time*self.stepsPerLoop+EPSILON) end
local function usable(self,time)
 if not finite(time) then return false end
 local step=grid(self,time)
 return safe(step) and safe(step+1) and safe(step-1)
end
local function anchor(self,time)
 self.anchored=true;self.loops=0;self.lastTime=time;self.lastStep=grid(self,time)
end
function Clock:reset()
 self.anchored=false;self.editPending=false;self.loops=0
 self.lastTime=0;self.lastStep=0;self.stepsSinceStart=0
end
function M.new(duration)
 if duration==nil then duration=10 end
 local n=1
 if finite(duration) and duration>0 then
  n=round(60*duration)
  if not finite(n) or n>MAX_STEPS then n=MAX_STEPS end
  n=math.max(1,n)
 end
 local self=setmetatable({stepsPerLoop=n,stepSize=1/n,jumpLimit=math.min(30,math.ceil(n/2))},Clock)
 self:reset();return self
end
function Clock:markEdit() self.editPending=true end
function Clock:stepTime(step)
 if not finite(step) then return 0 end
 return ((step%self.stepsPerLoop+self.stepsPerLoop)%self.stepsPerLoop)/self.stepsPerLoop
end
function Clock:advance(time,options)
 local result={steps={},start=false,discontinuity=false,seek=false,edit=false,deltaTime=0}
 if not usable(self,time) then return result end
 local edit=self.editPending;self.editPending=false
 if not self.anchored then
  anchor(self,time);result.start=true;result.steps[1]=self.lastStep;self.stepsSinceStart=1
  return result
 end
 local same=time<=self.lastTime and self.lastTime-time<=EPSILON/self.stepsPerLoop
 local loops=not same and time<self.lastTime and self.loops+1 or self.loops
 local target=same and self.loops*self.stepsPerLoop+grid(self,self.lastTime) or loops*self.stepsPerLoop+grid(self,time)
 local due=target-self.lastStep
 local delta=same and 0 or (loops-self.loops)+(time-self.lastTime)
 if not safe(target) or not safe(target+1) or not safe(due) or due<0 or due>self.jumpLimit or delta<0 then
  anchor(self,time);result.discontinuity=true;result.steps[1]=self.lastStep;self.stepsSinceStart=1
  return result
 end
 if not same then self.loops=loops;self.lastTime=time end
 result.deltaTime=delta
 for step=self.lastStep+1,target do result.steps[#result.steps+1]=step end
 if #result.steps>0 then self.lastStep=result.steps[#result.steps]
 elseif edit and not (type(options)=='table' and options.stopped==false) then
  result.steps[1]=self.lastStep+1;result.edit=true
 end
 self.stepsSinceStart=self.stepsSinceStart+#result.steps
 return result
end
return M
