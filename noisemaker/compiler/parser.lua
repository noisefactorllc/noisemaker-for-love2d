local values = require('noisemaker.compiler.values')
local M = {}
local NULL = values.NULL
local DEFAULT_NAMESPACES = {'io','classicNoisedeck','synth','mixer','filter','render','points','synth3d','filter3d','vj','tiles','user'}
local stages = {P001='parser',P002='parser',P003='parser',P004='parser',P005='parser',P006='parser',P007='parser',P008='parser',P009='parser',P010='parser',P011='parser',P012='parser',P013='parser',P014='parser'}
local severity = {P008='warning',P009='warning',P010='warning'}
local function set(items)
  local out={}
  for _,item in ipairs(items) do out[item]=true end
  return out
end
local exprStart=set{'PLUS','MINUS','NUMBER','HEX','FUNC','STRING','IDENT','OUTPUT_REF','SOURCE_REF','VOL_REF','GEO_REF','MESH_REF','XYZ_REF','VEL_REF','RGBA_REF','LPAREN','LBRACKET','TRUE','FALSE'}
local memberTypes=set{'IDENT','SOURCE_REF','OUTPUT_REF','VOL_REF','GEO_REF','MESH_REF','XYZ_REF','VEL_REF','RGBA_REF','LET','RENDER','TRUE','FALSE','IF','ELIF','ELSE','BREAK','CONTINUE','RETURN','WRITE','WRITE3D','SUBCHAIN'}
local namespaceTypes=set{'IDENT','RENDER','WRITE','WRITE3D','TRUE','FALSE','IF','ELIF','ELSE','BREAK','CONTINUE','RETURN'}
local function copyArray(a)
  local b={}
  for i=1,#a do b[i]=a[i] end
  return b
end
local function join(a) return table.concat(a,', ') end
function M.parse(tokens,options)
  options=options or {}
  local validNamespaces=options.validNamespaces or DEFAULT_NAMESPACES
  local validSet=set(validNamespaces)
  local current=1
  local parsingPartLetExpression=false
  local partLetExpressionStart
  local function peek(offset) return tokens[current+(offset or 0)] or tokens[#tokens] end
  local function advance() local token=peek(); current=current+1; return token end
  local function parserError(code,message,token,override)
    local diag={code=code,stage=stages[code],severity=override or severity[code] or 'error',message=message,
      location=NULL,span=NULL}
    local position=token and token.position
    if position and position.line and position.column and position.start and position['end'] then
      diag.location={line=position.line,column=position.column}
      diag.span={start=position.start,['end']=position['end']}
    elseif token and token.line and token.col and token.line>0 and token.col>0 then
      diag.location={line=token.line,column=token.col}
    end
    return {message=message,diagnostic=diag}
  end
  local function fail(code,message,token,override) error(parserError(code,message,token,override),0) end
  local function expect(t,message)
    local token=peek()
    if token.type==t then return advance() end
    fail(t=='RPAREN' and 'P002' or 'P001',string.format('%s at line %d col %d',message,token.line,token.col),token)
  end
  local function collectComments()
    local comments={}
    while peek().type=='COMMENT' do comments[#comments+1]=advance().lexeme end
    return comments
  end
  local function skipComments()
    while peek().type=='COMMENT' do advance() end
  end
  local function locOf(token) return {line=token.line,col=token.col} end
  local function attachComments(node,comments)
    if #comments>0 then node.leadingComments=comments end
  end
  local function catComments(a,b)
    for _,v in ipairs(b) do a[#a+1]=v end
    return a
  end
  local parseAdditive, parseCall, parseChain, parseStatement, parseBlock
  local randomFunctions=set{'rand','randInt','pick','chance','randColor','choices'}
  local function isDeferred(node)
    return type(node)=='table' and (node.type=='Random' or node.type=='Binary' or node.type=='Unary')
  end
  local function toNumber(node)
    if node.type~='Number' then
      fail('P001','Expected number',{position=node.position,line=node.loc and node.loc.line,col=node.loc and node.loc.col})
    end
    return node.value
  end
  local function transformParamCall(call,nameToken,kind)
    local args,kwargs=call.args,call.kwargs or {}
    local paramOrder,keywordOnly,defaults
    if kind=='osc' then
      paramOrder={'type','min','max','speed','offset','seed'}
      keywordOnly={}
      defaults={type={type='Ident',name='sine'},min={type='Number',value=0},max={type='Number',value=1},speed={type='Number',value=1},offset={type='Number',value=0},seed={type='Number',value=1}}
    elseif kind=='midi' then
      paramOrder={'channel','mode','min','max','sensitivity'}
      keywordOnly={'name','id','cc','nrpn','zone','members'}
      defaults={mode={type='Ident',name='velocity'},min={type='Number',value=0},max={type='Number',value=1},sensitivity={type='Number',value=1}}
    else
      paramOrder={'band','min','max'}
      keywordOnly={'channel','name','id'}
      defaults={min={type='Number',value=0},max={type='Number',value=1}}
    end
    local valid={}
    for _,name in ipairs(paramOrder) do valid[name]=true end
    for _,name in ipairs(keywordOnly) do valid[name]=true end
    if kind~='osc' and #args>#paramOrder then
      local msg=kind=='midi' and 'midi() name, id, cc, nrpn, zone and members are keyword-only' or 'audio() channel, name and id are keyword-only'
      fail('P003',string.format('%s at line %d col %d',msg,nameToken.line,nameToken.col),nameToken)
    end
    for _,key in ipairs(values.keys(kwargs)) do
      if not valid[key] then
        local list={}
        for _,v in ipairs(paramOrder) do list[#list+1]=v end
        for _,v in ipairs(keywordOnly) do list[#list+1]=v end
        fail('P003',string.format("%s() unknown parameter '%s' at line %d col %d. Valid: %s",kind,key,nameToken.line,nameToken.col,join(list)),nameToken)
      end
    end
    local resolved,posCursor={},1
    for index,name in ipairs(paramOrder) do
      if kwargs[name]~=nil then resolved[name]=kwargs[name]
      elseif kind=='osc' and args[index]~=nil then resolved[name]=args[index]
      elseif kind~='osc' and posCursor<=#args then resolved[name]=args[posCursor]; posCursor=posCursor+1
      else resolved[name]=defaults[name] end
    end
    if kind~='osc' and posCursor<=#args then
      fail('P003',string.format('%s() has an excess positional argument at line %d col %d',kind,nameToken.line,nameToken.col),nameToken)
    end
    if kind=='osc' then
      return {type='Oscillator',oscType=resolved.type,min=resolved.min,max=resolved.max,speed=resolved.speed,offset=resolved.offset,seed=resolved.seed,loc={line=nameToken.line,col=nameToken.col}}
    end
    local function requireCondition(condition,message)
      if condition then fail('P003',string.format('%s at line %d col %d',message,nameToken.line,nameToken.col),nameToken) end
    end
    if kind=='midi' then
      requireCondition(not resolved.channel and kwargs.zone==nil,"midi() requires 'channel' or 'zone' argument")
      requireCondition(resolved.channel and kwargs.zone~=nil,"midi() 'channel' and 'zone' are mutually exclusive")
      requireCondition(kwargs.members~=nil and kwargs.zone==nil,"midi() 'members' requires 'zone'")
      requireCondition(kwargs.id~=nil and kwargs.name==nil,"midi() 'id' requires readable 'name'")
    else
      requireCondition(not resolved.band,"audio() requires 'band' argument")
      requireCondition(kwargs.id~=nil and kwargs.name==nil,"audio() 'id' requires readable 'name'")
      requireCondition(kwargs.name~=nil and kwargs.channel==nil,"audio() selected device requires both 'name' and 'channel'")
    end
    for _,name in ipairs{'name','id'} do
      local value=kwargs[name]
      if value then
        requireCondition(value.type~='String',string.format("%s() '%s' requires a quoted string",kind,name))
        requireCondition(#value.value==0,string.format("%s() '%s' must not be empty",kind,name))
      end
    end
    if kind=='midi' then
      return {type='Midi',channel=resolved.channel,mode=resolved.mode,min=resolved.min,max=resolved.max,sensitivity=resolved.sensitivity,
        cc=kwargs.cc,nrpn=kwargs.nrpn,zone=kwargs.zone,members=kwargs.members,name=kwargs.name,id=kwargs.id,loc={line=nameToken.line,col=nameToken.col}}
    end
    return {type='Audio',band=resolved.band,min=resolved.min,max=resolved.max,channel=kwargs.channel,name=kwargs.name,id=kwargs.id,loc={line=nameToken.line,col=nameToken.col}}
  end
  local function transformFrom(call,nameToken)
    local function bad(message) fail('P007',string.format('%s at line %d col %d',message,nameToken.line,nameToken.col),nameToken) end
    if call.kwargs and next(call.kwargs) then bad("'from' does not support named arguments") end
    if #call.args~=2 then bad("'from' requires exactly two arguments (namespace, call)") end
    local namespaceArg,targetArg=call.args[1],call.args[2]
    if not namespaceArg or (namespaceArg.type~='Ident' and namespaceArg.type~='Member') then bad("'from' namespace argument must be an identifier") end
    local namespaceName=namespaceArg.type=='Member' and table.concat(namespaceArg.path,'.') or namespaceArg.name
    if not namespaceName or namespaceName=='' then bad("'from' namespace argument must be non-empty") end
    local targetCall=targetArg
    if targetArg and targetArg.type=='Chain' and #targetArg.chain==1 then targetCall=targetArg.chain[1] end
    if not targetCall or targetCall.type~='Call' then bad("'from' second argument must be a call expression") end
    local replacement={}
    for k,v in pairs(targetCall) do replacement[k]=v end
    replacement.args=copyArray(targetCall.args or {})
    if targetCall.kwargs then local kw={}; for k,v in pairs(targetCall.kwargs) do kw[k]=v end; replacement.kwargs=kw end
    replacement.namespace={name=namespaceName,path={namespaceName},explicit=true,source='from',resolved=namespaceName,searchOrder={namespaceName},fromOverride=true}
    return replacement
  end
  local function isPartLetTailDot(index)
    if not parsingPartLetExpression or tokens[index].type~='DOT' then return false end
    local depth=0
    for i=partLetExpressionStart,index-1 do
      local t=tokens[i].type
      if t=='LPAREN' or t=='LBRACKET' or t=='LBRACE' then depth=depth+1
      elseif t=='RPAREN' or t=='RBRACKET' or t=='RBRACE' then depth=depth-1 end
    end
    if depth~=0 then return false end
    local previous=index-1
    while tokens[previous] and tokens[previous].type=='COMMENT' do previous=previous-1 end
    return tokens[index].line>(tokens[previous] and tokens[previous].line or tokens[index].line)
  end
  local function isMaybeStart(index)
    local t=tokens[index];return t and t.type=='IDENT' and t.lexeme=='maybe' and tokens[index+1] and tokens[index+1].type=='LPAREN'
  end
  local function maybeBodyIsTail(index)
    local i,depth=index+1,0
    while tokens[i] do
      local t=tokens[i].type
      if t=='LPAREN' then depth=depth+1 elseif t=='RPAREN' then depth=depth-1;if depth==0 then break end end
      i=i+1
    end
    i=i+1
    if not tokens[i] or tokens[i].type~='LBRACE' then return false end
    i=i+1
    while tokens[i] and tokens[i].type=='COMMENT' do i=i+1 end
    return tokens[i] and tokens[i].type=='DOT' or false
  end
  local function toUse(call)
    if #call.args~=1 then fail('P007',string.format('use() takes one part, and its other arguments by name, at line %d col %d',call.loc.line,call.loc.col),call.loc) end
    return {type='Use',target=call.args[1],kwargs=call.kwargs,loc=call.loc}
  end
  local function hasCallAfterDot(index)
    local k=index+1
    if not tokens[k] or tokens[k].type~='DOT' then return false end
    while tokens[k] and tokens[k].type=='DOT' do
      if isPartLetTailDot(k) then return false end
      local seg=tokens[k+1]
      if not seg or not memberTypes[seg.type] then return false end
      k=k+2
    end
    return tokens[k] and tokens[k].type=='LPAREN' or false
  end
  local function parseKwarg(obj)
    local key=expect('IDENT','Expected identifier').lexeme
    expect('COLON',"Expect ':'")
    skipComments()
    if not exprStart[peek().type] then
      local t=peek(); fail('P001',string.format("Expected expression after '=' at line %d col %d",t.line,t.col),t)
    end
    local at=peek()
    local value=parseAdditive()
    if key=='_id' and type(value)=='table' and not value.loc then value.loc=locOf(at) end
    values.set(obj,key,value)
  end
  local function parseFromNamespaceKeyword()
    local token=peek()
    if token.type=='IDENT' or not namespaceTypes[token.type] or not validSet[token.lexeme] then return nil end
    local index=current+1
    while tokens[index] and tokens[index].type=='COMMENT' do index=index+1 end
    local nextType=tokens[index] and tokens[index].type
    if nextType~='COMMA' and nextType~='RPAREN' then return nil end
    advance()
    local ident={type='Ident',name=token.lexeme}
    local position=token.position
    if position then
      setmetatable(ident,{__index={position={line=position.line,column=position.column,start=position.start,['end']=position['end']}}})
    end
    return ident
  end
  parseCall=function()
    local nameToken=expect('IDENT','Expected identifier')
    if peek().type=='DOT' and peek(1).type=='IDENT' and peek(2).type=='LPAREN' then
      fail('P007',string.format("Inline namespace syntax '%s.%s()' is not allowed. Use 'search %s' at the start of the program instead, at line %d col %d",nameToken.lexeme,peek(1).lexeme,nameToken.lexeme,nameToken.line,nameToken.col),nameToken)
    end
    expect('LPAREN',"Expect '('")
    local args,kwargs={},values.object()
    local keyword,positional=false,false
    local allowMixed=nameToken.lexeme=='use' or nameToken.lexeme=='midi' or nameToken.lexeme=='audio'
    skipComments()
    if peek().type~='RPAREN' then
      while true do
        skipComments()
        if peek().type=='IDENT' and peek(1).type=='COLON' then
          if positional and not allowMixed then
            local t=peek(); fail('P007',string.format('Cannot mix positional and keyword arguments at line %d col %d',t.line,t.col),t)
          end
          keyword=true; parseKwarg(kwargs)
        else
          if keyword and not allowMixed then
            local t=peek(); fail('P007',string.format('Cannot mix positional and keyword arguments at line %d col %d',t.line,t.col),t)
          end
          local namespace=nameToken.lexeme=='from' and #args==0 and not keyword and parseFromNamespaceKeyword() or nil
          positional=true; args[#args+1]=namespace or parseAdditive()
        end
        skipComments()
        if peek().type~='COMMA' then break end
        advance()
        skipComments()
        if peek().type=='RPAREN' then break end
      end
    end
    expect('RPAREN',"Expect ')'")
    local call={type='Call',name=nameToken.lexeme,args=args,loc=locOf(nameToken)}
    if keyword then call.kwargs=kwargs end
    if call.name=='from' then return transformFrom(call,nameToken) end
    if call.name=='osc' then
      local valid=set{'type','min','max','speed','offset','seed'}
      local oscKinds=set{'sine','tri','saw','sawInv','square','noise','noise1d','noise2d'}
      local only=true
      for _,key in ipairs(values.keys(kwargs)) do if not valid[key] then only=false end end
      local first=args[1]
      local firstKind=first and ((first.type=='Member' and first.path and first.path[1]=='oscKind')
        or (first.type=='Ident' and oscKinds[first.name]))
      local bare=#args==0 and #values.keys(kwargs)==0
      if kwargs.type or firstKind or bare or (#values.keys(kwargs)>0 and only) then
        return transformParamCall(call,nameToken,'osc')
      end
    end
    if call.name=='midi' then return transformParamCall(call,nameToken,'midi') end
    if call.name=='audio' then return transformParamCall(call,nameToken,'audio') end
    if call.name=='read' then
      local node={type='Read',surface=args[1] or kwargs.tex or kwargs.surface,loc={line=nameToken.line,col=nameToken.col}}
      if kwargs._skip and kwargs._skip.type=='Boolean' and kwargs._skip.value==true then node._skip=true end
      node._id=kwargs._id
      return node
    end
    if call.name=='read3d' then
      local node={type='Read3D',tex3d=args[1] or kwargs.tex3d,geo=args[2] or kwargs.geo or NULL,loc={line=nameToken.line,col=nameToken.col}}
      if kwargs._skip and kwargs._skip.type=='Boolean' and kwargs._skip.value==true then node._skip=true end
      node._id=kwargs._id
      return node
    end
    return call
  end
  local function parsePrimary()
    local token=peek()
    local t=token.type
    if t=='NUMBER' then advance(); return {type='Number',value=tonumber(token.lexeme),loc=locOf(token)} end
    if t=='STRING' then advance(); return {type='String',value=token.lexeme,loc=locOf(token)} end
    if t=='HEX' then
      advance()
      local h=token.lexeme:sub(2)
      local r,g,b,a
      if #h==3 then r=tonumber(h:sub(1,1)..h:sub(1,1),16);g=tonumber(h:sub(2,2)..h:sub(2,2),16);b=tonumber(h:sub(3,3)..h:sub(3,3),16);a=1
      else r=tonumber(h:sub(1,2),16);g=tonumber(h:sub(3,4),16);b=tonumber(h:sub(5,6),16);a=#h==8 and tonumber(h:sub(7,8),16)/255 or 1 end
      return {type='Color',value={r/255,g/255,b/255,a},loc=locOf(token)}
    end
    if t=='LBRACKET' then
      advance()
      local elements={}
      skipComments()
      if peek().type~='RBRACKET' then
        elements[#elements+1]=parseAdditive()
        skipComments()
        while peek().type=='COMMA' do
          advance(); skipComments()
          if peek().type=='RBRACKET' then break end
          elements[#elements+1]=parseAdditive(); skipComments()
        end
      end
      if peek().type~='RBRACKET' then
        local bad=peek(); fail('P001',string.format("Expected ']' at line %d col %d",bad.line,bad.col),bad)
      end
      advance()
      local node={type='ArrayLiteral',elements=elements,loc={line=token.line,col=token.col}}
      if token.position then setmetatable(node,{__index={position=token.position}}) end
      return node
    end
    if t=='FUNC' then advance(); return {type='Func',src=token.lexeme} end
    if t=='TRUE' then advance(); return {type='Boolean',value=true,loc=locOf(token)} end
    if t=='FALSE' then advance(); return {type='Boolean',value=false,loc=locOf(token)} end
    if t=='IDENT' then
      if token.lexeme=='Math' and peek(1).type=='DOT' and peek(2).type=='IDENT' and peek(2).lexeme=='PI' then
        advance();advance();advance();return {type='Number',value=math.pi,loc=locOf(token)}
      end
      if randomFunctions[token.lexeme] and peek(1).type=='LPAREN' then
        local call=parseCall()
        local node={type='Random',fn=call.name,args=call.args,loc=call.loc}
        if call.kwargs then node.kwargs=call.kwargs end
        return node
      end
      if peek(1).type=='LPAREN' or hasCallAfterDot(current) then
        local chain=parseChain('expression')
        return #chain==1 and chain[1] or {type='Chain',chain=chain}
      end
      advance()
      local path={token.lexeme}
      while peek().type=='DOT' do
        local nextToken=peek(1)
        if peek(2).type=='LPAREN' then break end
        if not memberTypes[nextToken.type] then
          fail('P001',string.format("Expected identifier after '.' at line %d col %d",nextToken.line,nextToken.col),nextToken)
        end
        advance();advance();path[#path+1]=nextToken.lexeme
      end
      if #path>1 then return {type='Member',path=path} end
      local ident={type='Ident',name=path[1]}
      -- Source position for structured diagnostics, outside the AST's fields as upstream
      -- keeps it non-enumerable.
      local position=token.position
      if position then
        setmetatable(ident,{__index={position={line=position.line,column=position.column,start=position.start,['end']=position['end']}}})
      end
      return ident
    end
    local refs={OUTPUT_REF='OutputRef',SOURCE_REF='SourceRef',VOL_REF='VolRef',GEO_REF='GeoRef',XYZ_REF='XyzRef',VEL_REF='VelRef',RGBA_REF='RgbaRef',MESH_REF='MeshRef'}
    if refs[t] then advance(); return {type=refs[t],name=token.lexeme} end
    if t=='LPAREN' then advance(); local expr=parseAdditive();expect('RPAREN',"Expect ')'");return expr end
    fail('P001',string.format('Unexpected token %s at line %d col %d',t,token.line,token.col),token)
  end
  local NEG_ZERO = tonumber('-0')
  local function isNegZero(n) return n == 0 and 1 / n == -math.huge end
  local function negateNumber(n)
    if n == 0 then return isNegZero(n) and 0 or NEG_ZERO end
    return -n
  end
  local function multiplyNumber(a, b)
    local product = a * b
    if product == 0 and (a < 0 or isNegZero(a)) ~= (b < 0 or isNegZero(b)) then return NEG_ZERO end
    return product
  end
  local function parseUnary()
    if peek().type=='PLUS' then advance();return parseUnary() end
    if peek().type=='MINUS' then
      advance();local val=parseUnary()
      if isDeferred(val) then return {type='Unary',op='-',arg=val,loc=val.loc} end
      return {type='Number',value=negateNumber(toNumber(val)),loc=val.loc}
    end
    return parsePrimary()
  end
  local function parseMultiplicative()
    local node=parseUnary()
    while peek().type=='STAR' or peek().type=='SLASH' do
      local op=advance().type
      local right=parseUnary()
      if isDeferred(node) or isDeferred(right) then
        node={type='Binary',op=op=='STAR' and '*' or '/',left=node,right=right,loc=node.loc}
      else
        node={type='Number',value=op=='STAR' and multiplyNumber(toNumber(node),toNumber(right)) or toNumber(node)/toNumber(right),loc=node.loc}
      end
    end
    return node
  end
  parseAdditive=function()
    local node=parseMultiplicative()
    while peek().type=='PLUS' or peek().type=='MINUS' do
      local op=advance().type
      local right=parseMultiplicative()
      if isDeferred(node) or isDeferred(right) then
        node={type='Binary',op=op=='PLUS' and '+' or '-',left=node,right=right,loc=node.loc}
      else
        node={type='Number',value=op=='PLUS' and toNumber(node)+toNumber(right) or toNumber(node)-toNumber(right),loc=node.loc}
      end
    end
    return node
  end
  local function parseWriteId()
    if peek().type~='COMMA' or peek(1).type~='IDENT' or peek(1).lexeme~='_id' or peek(2).type~='COLON' then return nil end
    advance()
    local kwargs=values.object()
    parseKwarg(kwargs)
    return kwargs._id
  end
  local function parseWriteCall()
    local token=peek()
    local tokenType=token.type
    local loc={line=token.line,col=token.col}
    if tokenType=='WRITE' then
      advance();expect('LPAREN',"Expect '('")
      local t=peek()
      local refs={OUTPUT_REF='OutputRef',XYZ_REF='XyzRef',VEL_REF='VelRef',RGBA_REF='RgbaRef',MESH_REF='MeshRef'}
      local surface
      if refs[t.type] then surface={type=refs[t.type],name=advance().lexeme}
      elseif t.type=='IDENT' and t.lexeme=='none' then surface={type='OutputRef',name=advance().lexeme}
      else fail('P005',string.format('write() requires an explicit surface reference (e.g., o0, o1, xyz0, vel0, rgba0, mesh0, none) at line %d col %d',t.line,t.col),t) end
      local id=parseWriteId()
      expect('RPAREN',"Expect ')'")
      return {type='Write',surface=surface,loc=loc,_id=id}
    elseif tokenType=='WRITE3D' then
      advance();expect('LPAREN',"Expect '('")
      local t=peek()
      if t.type~='IDENT' and t.type~='OUTPUT_REF' and t.type~='VOL_REF' then
        fail('P005',string.format('Expected tex3d reference in write3d() at line %d col %d',t.line,t.col),t)
      end
      local refType={IDENT='Ident',OUTPUT_REF='OutputRef',VOL_REF='VolRef'}
      local tex3d={type=refType[t.type],name=advance().lexeme}
      expect('COMMA',"Expect ',' between tex3d and geo in write3d()")
      t=peek()
      if t.type~='IDENT' and t.type~='OUTPUT_REF' and t.type~='GEO_REF' then
        fail('P005',string.format('Expected geo reference in write3d() at line %d col %d',t.line,t.col),t)
      end
      refType={IDENT='Ident',OUTPUT_REF='OutputRef',GEO_REF='GeoRef'}
      local geo={type=refType[t.type],name=advance().lexeme}
      local id=parseWriteId()
      expect('RPAREN',"Expect ')'")
      return {type='Write3D',tex3d=tex3d,geo=geo,loc=loc,_id=id}
    end
    fail('P005',string.format('Expected write or write3d at line %d col %d',token.line,token.col),token)
  end
  local function parseSubchainCall()
    local nameToken=advance()
    expect('LPAREN',"Expect '(' after subchain")
    local argDiagnostics={}
    local function report(code,message,token)
      if options.subchainArguments=='strict' then fail(code,message,token,'error') end
      local d={code=code,message=message,severity=severity[code]}
      if token.position then
        d.location={line=token.position.line,column=token.position.column}
        d.span={start=token.position.start,['end']=token.position['end']}
      elseif token.line and token.col then d.location={line=token.line,column=token.col} end
      argDiagnostics[#argDiagnostics+1]=d
    end
    local kwargs={}
    if peek().type~='RPAREN' then
      if peek().type=='STRING' then
        kwargs.name={type='String',value=advance().lexeme}
      elseif peek().type=='IDENT' and peek(1).type=='COLON' then
        while peek().type=='IDENT' and peek(1).type=='COLON' do
          local keyToken=advance();local key=keyToken.lexeme;advance()
          if peek().type~='STRING' then
            local t=peek();fail('P006',string.format('Expected string value for subchain %s at line %d col %d',key,t.line,t.col),t)
          end
          local value=advance().lexeme
          if key~='name' and key~='id' then
            report('P008',string.format("Unknown subchain argument '%s' at line %d col %d. Valid keys: name, id. The value is discarded.",key,keyToken.line,keyToken.col),keyToken)
          elseif kwargs[key]~=nil then
            report('P009',string.format("Duplicate subchain argument '%s' at line %d col %d. The last value wins.",key,keyToken.line,keyToken.col),keyToken)
          end
          kwargs[key]={type='String',value=value}
          if peek().type=='COMMA' then advance()
          elseif peek().type=='IDENT' and peek(1).type=='COLON' then
            local t=peek();report('P010',string.format("Missing ',' between subchain arguments at line %d col %d",t.line,t.col),t)
          end
        end
      end
    end
    expect('RPAREN',"Expect ')' after subchain arguments")
    expect('LBRACE',"Expect '{' to start subchain body")
    local body={}
    while peek().type~='RBRACE' do
      local comments=collectComments()
      if peek().type=='RBRACE' then break end
      if peek().type~='DOT' then
        local t=peek();fail('P006',string.format("Expected '.' before chain element in subchain body at line %d col %d",t.line,t.col),t)
      end
      advance();catComments(comments,collectComments())
      local call=parseCall()
      attachComments(call,comments)
      body[#body+1]=call
    end
    expect('RBRACE',"Expect '}' to end subchain body")
    if #body==0 then fail('P006',string.format('Subchain body cannot be empty at line %d col %d',nameToken.line,nameToken.col),nameToken) end
    local node={type='Subchain',name=kwargs.name and kwargs.name.value or NULL,id=kwargs.id and kwargs.id.value or NULL,
      body=body,loc={line=nameToken.line,col=nameToken.col}}
    if #argDiagnostics>0 then setmetatable(node,{__index={subchainArgumentDiagnostics=argDiagnostics}}) end
    return node
  end
  local parseChainTail,parseMaybeTail,parseChainElement
  parseMaybeTail=function()
    local t=advance();expect('LPAREN',"Expect '('")
    local probability=parseAdditive();expect('RPAREN',"Expect ')'")
    expect('LBRACE',"Expect '{'")
    local body=parseChainTail();expect('RBRACE',"Expect '}'")
    return {type='MaybeTail',probability=probability,body=body,loc=locOf(t)}
  end
  parseChainElement=function(context)
    local t=peek().type
    if t=='WRITE' or t=='WRITE3D' then
      if context=='expression' then local at=peek();fail('P005',string.format("'.write()' is only allowed in statement context at line %d col %d",at.line,at.col),at) end
      return parseWriteCall()
    end
    if t=='SUBCHAIN' then return parseSubchainCall() end
    if isMaybeStart(current) then return parseMaybeTail() end
    local call=parseCall()
    return call.type=='Call' and call.name=='use' and toUse(call) or call
  end
  parseChainTail=function()
    local calls={}
    while true do
      local saved=current;local comments=collectComments()
      if isMaybeStart(current) and maybeBodyIsTail(current) then
        local tail=parseMaybeTail();attachComments(tail,comments);calls[#calls+1]=tail
      elseif peek().type=='DOT' then
        advance();catComments(comments,collectComments())
        local element=parseChainElement('statement');attachComments(element,comments);calls[#calls+1]=element
      else current=saved;break end
    end
    return calls
  end
  parseChain=function(context)
    context=context or 'statement'
    local head=parseCall()
    local calls={head.type=='Call' and head.name=='use' and toUse(head) or head}
    while true do
      local saved=current;local comments=collectComments()
      if context=='statement' and isMaybeStart(current) and maybeBodyIsTail(current) then
        local tail=parseMaybeTail();attachComments(tail,comments);calls[#calls+1]=tail
      elseif peek().type~='DOT' or context=='expression' and isPartLetTailDot(current) then current=saved;break
      else
        advance();catComments(comments,collectComments())
        local node=parseChainElement(context);attachComments(node,comments);calls[#calls+1]=node
      end
    end
    return calls
  end
  parseBlock=function()
    expect('LBRACE',"Expect '{'")
    local body=values.array()
    while true do
      -- Comments attach to the next statement, as at top level. Comments before '}' have no
      -- statement; upstream keeps them only for its unparser, as a non-enumerable property.
      local comments=collectComments()
      if peek().type=='RBRACE' then break end
      local statement=parseStatement()
      attachComments(statement,comments)
      body[#body+1]=statement
      while peek().type=='SEMICOLON' do advance() end
    end
    expect('RBRACE',"Expect '}'")
    return body
  end
  parseStatement=function(inPartBody)
    local t=peek()
    if t.type=='SEARCH' then fail('P004',string.format("'search' directive is only allowed at the start of the program at line %d col %d",t.line,t.col),t) end
    if t.type=='IDENT' and t.lexeme=='shaders' and peek(1).type~='LPAREN' and peek(1).type~='DOT' then
      fail('P014',string.format("'shaders' directive must appear before other statements at line %d col %d",t.line,t.col),t)
    end
    if t.type=='LET' then
      advance()
      local name=expect('IDENT','Expected identifier').lexeme
      expect('EQUAL',"Expect '='")
      if not exprStart[peek().type] then
        t=peek();fail('P001',string.format("Expected expression after '=' at line %d col %d",t.line,t.col),t)
      end
      local previous,previousStart=parsingPartLetExpression,partLetExpressionStart
      parsingPartLetExpression=inPartBody;partLetExpressionStart=inPartBody and current or nil
      local expr=parseAdditive()
      parsingPartLetExpression=previous;partLetExpressionStart=previousStart
      return {type='VarAssign',name=name,expr=expr}
    end
    if isMaybeStart(current) and not maybeBodyIsTail(current) then
      local at=advance();expect('LPAREN',"Expect '('")
      local probability=parseAdditive();expect('RPAREN',"Expect ')'")
      return {type='MaybeStmt',probability=probability,body=parseBlock(),loc=locOf(at)}
    end
    if t.type=='IF' then
      advance();expect('LPAREN',"Expect '('")
      local condition=parseAdditive()
      expect('RPAREN',"Expect ')'")
      local thenBody=parseBlock()
      local elif={}
      while peek().type=='ELIF' do
        advance();expect('LPAREN',"Expect '('")
        local c=parseAdditive();expect('RPAREN',"Expect ')'")
        elif[#elif+1]={condition=c,['then']=parseBlock()}
      end
      local elseBranch=NULL
      if peek().type=='ELSE' then advance();elseBranch=parseBlock() end
      return {type='IfStmt',condition=condition,['then']=thenBody,elif=elif,['else']=elseBranch}
    end
    if t.type=='BREAK' then advance();return {type='Break'} end
    if t.type=='CONTINUE' then advance();return {type='Continue'} end
    if t.type=='RETURN' then
      advance()
      if exprStart[peek().type] then return {type='Return',value=parseAdditive()} end
      return {type='Return'}
    end
    local chain=parseChain()
    local write,write3d=NULL,NULL
    local last=chain[#chain]
    if last.type=='Write' then write=last.surface
    elseif last.type=='Write3D' then write3d={tex3d=last.tex3d,geo=last.geo} end
    return {chain=chain,write=write,write3d=write3d}
  end
  local programSearchOrder
  local programShaders
  local programSeed,programGamut,programMigration
  local programNamespace={imports={},default=NULL}
  local function isShadersVersionValid(version)
    if type(version)~='string' then return false end
    local parts={}
    for part in version:gmatch('[^.]+') do parts[#parts+1]=part end
    if #parts<1 or #parts>3 then return false end
    if table.concat(parts,'.')~=version then return false end
    if parts[1]~='1' then return false end
    for i=2,#parts do
      local p=parts[i]
      if not (p=='0' or p:match('^[1-9][0-9]*$')) then return false end
    end
    return true
  end
  local function isShadersDirectiveStart()
    local t=peek()
    if t.type~='IDENT' or t.lexeme~='shaders' then return false end
    local nextType=peek(1).type
    return nextType~='LPAREN' and nextType~='DOT'
  end
  local plans,vars,parts,render,trailingComments={},{},{},NULL,{}
  local function isPartDeclStart()
    return peek().type=='IDENT' and peek().lexeme=='part' and peek(1).type=='IDENT' and peek(2).type=='LBRACE'
  end
  local function parsePartDecl()
    local t=advance();local name=advance().lexeme
    expect('LBRACE',"Expect '{'")
    local body=values.array()
    while true do
      local comments=collectComments()
      if peek().type=='RBRACE' then break end
      local stmt
      if peek().type=='DOT' or isMaybeStart(current) and maybeBodyIsTail(current) then stmt={type='ChainTail',chain=parseChainTail()}
      else stmt=parseStatement(true) end
      attachComments(stmt,comments);body[#body+1]=stmt
      while peek().type=='SEMICOLON' do advance() end
    end
    expect('RBRACE',"Expect '}'")
    return {type='PartDecl',name=name,body=body,loc=locOf(t)}
  end
  local function isLiteralDirectiveStart(name)
    local t=peek()
    if t.type~='IDENT' or t.lexeme~=name then return false end
    local nextType=peek(1).type
    return nextType~='LPAREN' and nextType~='DOT'
  end
  local function parseLiteralDirective(name,code)
    local t=advance()
    if name=='seed' and programSeed~=nil or name=='gamut' and programGamut~=nil or name=='migration' and programMigration~=nil then
      fail(code,string.format('Only one %s directive is allowed per program at line %d col %d',name,t.line,t.col),t)
    end
    if #plans>0 or #vars>0 or #parts>0 or render~=NULL then
      fail(code,string.format("'%s' directive must appear before other statements at line %d col %d",name,t.line,t.col),t)
    end
    if not programSearchOrder then
      fail(code,string.format("'%s' directive must follow the search directive at line %d col %d",name,t.line,t.col),t)
    end
    local valueToken,value=peek()
    if name=='gamut' then
      if valueToken.type~='IDENT' or valueToken.lexeme~='p3' then
        fail(code,string.format('The gamut must be p3 at line %d col %d',valueToken.line,valueToken.col),valueToken)
      end
      value='p3'
    else
      local minimum=name=='seed' and 0 or 1
      value=tonumber(valueToken.lexeme)
      if valueToken.type~='NUMBER' or not valueToken.lexeme:match('^[0-9]+$') or not value or value<minimum or value>4294967295 then
        local label=name=='seed' and 'seed' or 'migration revision'
        fail(code,string.format('The %s must be a whole number from %d to 4294967295 at line %d col %d',label,minimum,valueToken.line,valueToken.col),valueToken)
      end
    end
    advance()
    local directive={value=value,loc=locOf(t)}
    if name=='seed' then programSeed=directive elseif name=='gamut' then programGamut=directive else programMigration=directive end
    while peek().type=='SEMICOLON' do advance() end
  end
  local function parseShadersDirective()
    local t=advance()
    if programShaders~=nil then
      fail('P014',string.format('Only one shaders directive is allowed per program at line %d col %d',t.line,t.col),t)
    end
    if #plans>0 or #vars>0 or #parts>0 or render~=NULL then
      fail('P014',string.format("'shaders' directive must appear before other statements at line %d col %d",t.line,t.col),t)
    end
    if not programSearchOrder then
      fail('P014',string.format("'shaders' directive must follow the search directive at line %d col %d",t.line,t.col),t)
    end
    local first=peek()
    if first.type~='NUMBER' or first.line~=t.line then
      fail('P014',string.format('The shaders version must be a 1.x version (1, 1.0, or 1.0.353) at line %d col %d',first.line,first.col),first)
    end
    local prev=advance()
    local version=prev.lexeme
    while peek().type=='NUMBER' and peek().lexeme:sub(1,1)=='.' and peek().line==prev.line and peek().col==prev.col+#prev.lexeme do
      prev=advance()
      version=version..prev.lexeme
    end
    local trailing=peek()
    if trailing.line==t.line and trailing.type~='EOF' and trailing.type~='SEMICOLON' and trailing.type~='COMMENT' then
      fail('P014',string.format("Unexpected token '%s' in shaders directive at line %d col %d",trailing.lexeme,trailing.line,trailing.col),trailing)
    end
    if not isShadersVersionValid(version) then
      fail('P014',string.format("The shaders version '%s' must be a 1.x version (1, 1.0, or 1.0.353) at line %d col %d",version,first.line,first.col),first)
    end
    programShaders={value=version,loc=locOf(t)}
    while peek().type=='SEMICOLON' do advance() end
  end
  local function parseSearchDirective()
    if programSearchOrder then
      local t=peek();fail('P004',string.format('Only one search directive is allowed per program at line %d col %d',t.line,t.col),t)
    end
    advance()
    local namespaces={}
    local function validate(token)
      local valid=options.isValidNamespace and options.isValidNamespace(token.lexeme) or validSet[token.lexeme]
      if not valid then
        fail('P004',string.format("Invalid namespace '%s' at line %d col %d. Valid namespaces: %s",token.lexeme,token.line,token.col,join(validNamespaces)),token)
      end
    end
    local t=peek()
    if not namespaceTypes[t.type] then fail('P004',string.format('Expected namespace identifier after search at line %d col %d',t.line,t.col),t) end
    advance();validate(t);namespaces[#namespaces+1]=t.lexeme
    while peek().type=='COMMA' do
      advance();t=peek()
      if not namespaceTypes[t.type] then fail('P004',string.format('Expected namespace identifier after comma at line %d col %d',t.line,t.col),t) end
      advance();validate(t);namespaces[#namespaces+1]=t.lexeme
    end
    programSearchOrder=namespaces
    for _,name in ipairs(namespaces) do programNamespace.imports[#programNamespace.imports+1]={name=name,source='search',explicit=true} end
    programNamespace.default={name=namespaces[1],source='search',explicit=true}
    while peek().type=='SEMICOLON' do advance() end
  end
  local function parseRenderDirective()
    advance();expect('LPAREN',"Expect '('")
    if peek().type~='OUTPUT_REF' then fail('P005','Expected output reference in render()',peek()) end
    local out={type='OutputRef',name=advance().lexeme}
    expect('RPAREN',"Expect ')'")
    return out
  end
  while peek().type~='EOF' do
    if peek().type=='SEMICOLON' then advance()
    else
      local comments=collectComments()
      if peek().type=='EOF' then catComments(trailingComments,comments);break end
      if peek().type~='SEMICOLON' then
        if peek().type=='SEARCH' then
          if #plans>0 or #vars>0 or #parts>0 or render~=NULL then
            local t=peek();fail('P004',string.format("'search' directive must appear before other statements at line %d col %d",t.line,t.col),t)
          end
          parseSearchDirective()
        elseif isLiteralDirectiveStart('seed') then
          parseLiteralDirective('seed','P011')
        elseif isLiteralDirectiveStart('gamut') then
          parseLiteralDirective('gamut','P012')
        elseif isLiteralDirectiveStart('migration') then
          parseLiteralDirective('migration','P013')
        elseif isShadersDirectiveStart() then
          parseShadersDirective()
        elseif isPartDeclStart() then
          local part=parsePartDecl();attachComments(part,comments)
          setmetatable(part,{__index={planIndex=#plans}});parts[#parts+1]=part
        elseif peek().type=='RENDER' then
          if render~=NULL then
            local t=peek();fail('P005',string.format('Duplicate render() directive at line %d col %d',t.line,t.col),t)
          end
          render=parseRenderDirective()
          while peek().type=='SEMICOLON' do advance() end
          attachComments(render,comments)
          catComments(trailingComments,collectComments())
          break
        else
          local statement=parseStatement()
          attachComments(statement,comments)
          if statement.type=='VarAssign' then
            -- Statement order: the number of plans written before this let, outside the
            -- AST's fields as upstream keeps it non-enumerable.
            setmetatable(statement,{__index={planIndex=#plans}})
            vars[#vars+1]=statement
          else plans[#plans+1]=statement end
          while peek().type=='SEMICOLON' do advance() end
        end
      end
    end
  end
  if isShadersDirectiveStart() then parseShadersDirective() end
  local eof=expect('EOF','Expected end of input')
  if not programSearchOrder or #programSearchOrder==0 then
    fail('P004',"Missing required 'search' directive. Every program must start with 'search <namespace>, ...' to specify namespace search order.",eof)
  end
  local program={type='Program',plans=plans,render=render,
    namespace={imports=programNamespace.imports,default=programNamespace.default,searchOrder=copyArray(programSearchOrder)}}
  if programShaders~=nil then program.shaders=programShaders end
  if programSeed~=nil then program.seed=programSeed end
  if programGamut~=nil then program.gamut=programGamut end
  if programMigration~=nil then program.migration=programMigration end
  if #vars>0 then program.vars=vars end
  if #parts>0 then program.parts=parts end
  if #trailingComments>0 then program.trailingComments=trailingComments end
  return program
end
return M
