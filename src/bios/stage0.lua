-- LunaBIOS Stage 0 (BootROM / POST / CMOS / Boot Manager)
-- ERTH Ind. | Fits inside 4096-byte blade alongside /cmos.cfg

local G=_G
local C,F,T,O=G.cee or {},G.fs,G.term,G.os
local cm={boot="mem,disk",delay=1.5,min_v=10,mem_wait=4,boot_id=-1}

local function S(f,...)
  if type(f)~="function" then return false end
  local a,b,c,d=pcall(f,...)
  if not a then
    if tostring(b or ""):lower():sub(-10)=="terminated" then error(b,0) end
    return false,b
  end
  return a,b,c,d
end

local _,IC=S(T.isColor)
local _,SW=S(T.getSize)
SW=SW or 51
local tc,pe,fo,wr,cp,sl=T.setTextColor,O.pullEvent,F.open,T.write,T.setCursorPos,O.sleep
local function L(c) if IC then S(tc,c) end end
local function R(m,t,c)
  L(1) S(wr,m..(" "):rep(SW-#m-#t-2)) L(c) print("["..t.."]")
end

local function V(k,v)
  if cm[k]~=nil then cm[k]=type(cm[k])=="number" and (tonumber(v) or cm[k]) or v end
end

local function M(r)
  local f,h=S(fo,"/cmos.cfg",r and "r" or "w")
  if not(f and h) then return end
  if not r then
    local t={} for k,v in pairs(cm) do t[#t+1]=k.."="..v end
    S(h.write,table.concat(t,"\n"))
  else
    local d,s=S(h.readAll)
    if d and s then for k,v in s:gmatch("([%w_]+)=([^\r\n]+)") do V(k,v) end end
  end
  S(h.close)
end

local function X(p,a)
  local f,h=S(fo,p,"r")
  if not(f and h) then return false,"open" end
  local d,s=S(h.readAll) S(h.close)
  if not(d and s) then return false,"read" end
  local fn,er=(loadstring or load)(s,"@"..p)
  if not fn then return false,er end
  return S(fn,a)
end

local function I()
  local w={storage={}}
  S(T.clear) S(cp,1,1) L(512) print("LunaBIOS v0.1 // ERTH Ind.") L(128) print(("="):rep(SW))
  local _,hp=S(C.hasPower)
  local _,vv=S(C.getPowerVoltage)
  local _,bi=S(C.busInfo)
  local o2,st=S(C.getSupplyState)
  local v=math.max(tonumber(vv) or 0,type(bi)=="table" and bi.volts or 0)
  w.power={ok=hp==true,volts=v,state=o2 and st or "NO"}
  local q=w.power.ok and v>=cm.min_v
  R(("PWR  %s %.1fV"):format(w.power.state,v),q and "OK" or "WN",q and 32 or 16)

  local dl=O.clock()+cm.mem_wait
  local l
  repeat
    l={}
    local bz
    local _,ls=S(C.listStorage)
    if type(ls)=="table" then
      for _,s in ipairs(ls) do
        if s.busy then bz=true end
        if s.online and not s.busy and s.path and s.path~="" then
          if cm.boot_id>=0 and s.id==cm.boot_id then table.insert(l,1,s) else l[#l+1]=s end
        end
      end
    end
  until (#l>0 and not bz) or O.clock()>=dl or not S(sl,.1)

  w.storage=l
  local kb,_,__,cy=0,S(T.getCursorPos)
  for _,s in ipairs(l) do
    kb=kb+(s.capacity or 0)/1000
    if cy then S(cp,1,cy) S(wr,("Mem: %.0f KB"):format(kb)) S(sl,.04) end
  end
  if cy then S(cp,1,cy) end
  R(("Mem: %.0f KB (%dx)"):format(kb,#l),#l==0 and "FAIL" or "OK",#l==0 and 16384 or 32)
  local _,sp=S(C.getSpeakers)
  if sp then S(sp.playNote,"harp",0.5,#l>0 and 12 or 2) end
  return w
end

local function U(w)
  for _,s in ipairs(w.storage) do
    if X("/"..s.path.."/boot/bios_setup.lua",{cmos=cm,hw=w,save_cmos=M,raw_env=G}) then return end
  end
  for k,v in pairs(cm) do print(k,v) end
  S(wr,"cmos> ")
  local o,ln=S(G.read)
  local k,v=(o and ln or ""):match("^([%w_]+)=(.+)$")
  if k then V(k,v) M() end
end

local function W(w)
  if cm.delay<=0 then return end
  L(256) print("[2] Setup")
  local o,tid=S(O.startTimer,cm.delay)
  if not o then return end
  while true do
    local oe,ev,p=S(pe)
    if not oe or (ev=="timer" and p==tid) then return end
    if ev=="key" and p==50 then U(w) return end
  end
end

local function B(w)
  for dv in cm.boot:gmatch("[^,]+") do
    local ds=dv=="disk" and {{id=-1,path="disk"}} or w.storage
    for _,s in ipairs(ds) do
      for _,r in ipairs({"/boot/grub/boot.lua","/boot/stage1.lua"}) do
        local p="/"..s.path..r
        local _,e=S(F.exists,p)
        if e then return p,s end
      end
    end
  end
end

M(1)
while true do
  local w=I()
  W(w)
  local g,v
  if #w.storage>0 then g,v=B(w) end
  local ok,er=false,"No Boot"
  if g then
    L(2048) print(g)
    ok,er=X(g,{vendor="ERTH Ind.",bios_version="0.1",cmos=cm,hw=w,boot_dev=v,stage1_path=g,raw_env=G})
  end
  if ok then break end
  if #w.storage>0 then R(er,"FL",16384) end
  L(16) print("[R]etry [S]etup [Q]Off")
  while true do
    local _,ev,k=S(pe,"key")
    if ev=="key" then
      if k==82 or k==83 then if k==83 then U(w) end break
      elseif k==81 then S(O.shutdown) return end
    end
  end
end
