local compiler=require('noisemaker.compiler.init')
local values=require('noisemaker.compiler.values')
return function(fixture)
  local checked,excluded=0,0
  for _,program in ipairs(fixture.programs) do
    if program.name=='inherited-seeds-and-scopes' then
      local ok,err=pcall(function()return compiler.parse(compiler.lex(program.dsl)) end)
      assert(not ok and err.diagnostic.code=='P007','experimental mixed arguments retain their parser rejection')
      excluded=excluded+1
      print('SEED-PROGRAM excluded-experimental '..program.name..' lang.mixedArguments')
    else
      local compiled=compiler.validate(compiler.parse(compiler.lex(program.dsl)))
      local warnings={}
      for _,d in ipairs(compiled.diagnostics) do
        assert(d.severity~='error',program.name..': '..d.message)
        warnings[#warnings+1]=d.code
      end
      assert(#warnings==#program.warnings,program.name..': warning count')
      for i,code in ipairs(warnings) do assert(code==program.warnings[i],program.name..': warning '..i) end
      local elements={}
      local function visit(plans)
        for _,plan in ipairs(plans or {}) do
          for _,step in ipairs(plan.chain or {}) do if not step.builtin then elements[#elements+1]=step end end
          visit(plan['then'])
          for _,branch in ipairs(plan.elif or {}) do visit(branch['then']) end
          visit(plan['else'])
        end
      end
      visit(compiled.plans)
      assert(#elements==#program.elements,program.name..': element count '..#elements..' ~= '..#program.elements)
      for i,witness in ipairs(program.elements) do
        local actual=elements[i]
        assert(actual.op==witness.op,program.name..': element op '..i)
        for _,key in ipairs(values.keys(witness.values)) do
          local value=actual.args[key]
          if type(value)=='table' and value.value~=nil then value=value.value end
          assert(value==witness.values[key],program.name..': '..i..'/'..key..' '..tostring(value)..' ~= '..tostring(witness.values[key]))
        end
      end
      checked=checked+1
    end
  end
  print('SEED-PROGRAM-GOLDEN stable='..checked..' excluded-experimental='..excluded)
end
