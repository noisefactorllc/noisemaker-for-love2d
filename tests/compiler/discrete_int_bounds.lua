local discreteInt = require('noisemaker.compiler.discrete_int')

for _, case in ipairs({
  {value=3, min=3.5, max=8},
  {value=3, min=0, max=2.5},
  {value=16777215, min=16777216},
  {value=-16777215, max=-16777216},
}) do
  local coerced = discreteInt.coerce(case.value, case.min, case.max)
  assert(coerced.ok and coerced.value == case.value and not coerced.clamped,
    'fractional and out-of-precision integer bounds must be ignored')
end
