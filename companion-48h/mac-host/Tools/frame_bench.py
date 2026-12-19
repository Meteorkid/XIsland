#!/usr/bin/env python3
"""Synthetic code-window JPEG bench + adaptive controller simulation.
Sandbox proxy: PIL/libjpeg sizes & encode time; NOT Mac ImageIO numbers.
Content models: code (dark editor, text lines), terminal scroll (dynamic),
photo-ish (gradient+noise) as worst case."""
import io, math, random, statistics, time, resource
from PIL import Image, ImageDraw

def code_window(w,h,seed=1,scroll=0):
    rnd=random.Random(seed)
    img=Image.new('RGB',(w,h),(30,30,46)); d=ImageDraw.Draw(img)
    d.rectangle([0,0,w,28],fill=(45,45,66))
    d.rectangle([0,28,int(w*0.18),h],fill=(37,37,56))
    colors=[(200,205,220),(130,170,255),(255,180,120),(160,230,160),(255,140,160),(120,220,230)]
    lh=max(14,h//42)
    for i in range((h-40)//lh):
        y=40+i*lh; x=int(w*0.20)+rnd.randint(0,60)
        for _ in range(rnd.randint(3,9)):
            seg=rnd.randint(18,90)
            d.rectangle([x,y+3,x+seg,y+lh-6],fill=rnd.choice(colors))
            x+=seg+rnd.randint(8,20)
            if x>w-40: break
    # dynamic element: cursor / progress
    d.rectangle([int(w*0.2),h-24,int(w*0.2)+ (scroll%(w//2)),h-14],fill=(90,200,255))
    return img

def photo_window(w,h,seed=2):
    rnd=random.Random(seed)
    img=Image.new('RGB',(w,h)); px=img.load()
    for y in range(0,h,4):
        for x in range(0,w,4):
            c=(int(127+120*math.sin(x/90+y/140)),int(127+110*math.cos(y/80)),int(100+90*math.sin((x+y)/120)))
            for dy in range(4):
                for dx in range(4):
                    if x+dx<w and y+dy<h: px[x+dx,y+dy]=c
    d=ImageDraw.Draw(img)
    for _ in range(300):
        x,y=rnd.randint(0,w),rnd.randint(0,h); r=rnd.randint(4,40)
        d.ellipse([x-r,y-r,x+r,y+r],fill=(rnd.randint(0,255),rnd.randint(0,255),rnd.randint(0,255)))
    return img

def bench(img,q,reps=12):
    sizes=[]; times=[]
    for i in range(reps):
        buf=io.BytesIO(); t=time.perf_counter()
        img.save(buf,'JPEG',quality=int(q*100))
        times.append((time.perf_counter()-t)*1000); sizes.append(buf.tell())
    return statistics.median(sizes), statistics.median(times)

print("== JPEG size / encode (PIL proxy, median of 12) ==")
print(f"{'content':8} {'res':12} {'q':>5} {'bytes':>8} {'enc_ms':>7} {'15fps_Mbps':>10} {'chunks':>6} {'sig_msg/min@2.5fps':>18}")
results={}
for name,maker in [('code',code_window),('photo',photo_window)]:
    for (w,h) in [(840,664),(1280,800),(1440,900),(1920,1080)]:
        img=maker(w,h)
        for q in [0.35,0.5,0.62,0.75,0.85]:
            b,ms=bench(img,q)
            chunks=math.ceil(b/32768)
            results[(name,w,q)]=(b,ms)
            print(f"{name:8} {w}x{h:<7} {q:>5} {b:>8} {ms:>7.2f} {b*15*8/1e6:>10.2f} {chunks:>6} {chunks*2.5*60:>18.0f}")

# ---- adaptive simulation: mirror Swift logic, old vs tuned params ----
class Ctrl:
    def __init__(self,ceiling,cooldown,good_mult,quality_step,severe_mult=1.0,severe_step=None,fps_first=False,net_ms=350):
        self.fps_first=fps_first;self.net_ms=net_ms
        self.fps=15;self.q=0.62;self.scale=1.0
        self.ceiling=ceiling;self.cd=cooldown;self.good_mult=good_mult
        self.qstep=quality_step;self.severe_mult=severe_mult;self.severe_step=severe_step or quality_step
        self.since=0;self.good=0;self.changes=[]
    def observe(self,enc,rtt,drop,fb,t):
        self.since+=1; budget=1000/self.fps
        enc_h=enc>budget*0.7; net=(rtt or 0)>self.net_ms; dr=drop>0.25; byt=fb>self.ceiling
        if enc_h or net or dr or byt:
            self.good=0
            if self.since<self.cd: return
            before=(self.fps,round(self.q,3),round(self.scale,3))
            severe = fb>self.ceiling*self.severe_mult
            if enc_h and not byt and self.scale>0.4: self.scale=max(0.4,self.scale*0.8)
            elif self.q>0.36: self.q=max(0.35,self.q-(self.severe_step if severe else self.qstep))
            elif self.fps>2: self.fps=max(2,round(self.fps*0.75))
            elif self.scale>0.4: self.scale=max(0.4,self.scale*0.8)
            if (self.fps,round(self.q,3),round(self.scale,3))!=before:
                self.since=0;self.changes.append((round(t,2),before,(self.fps,round(self.q,3),round(self.scale,3))))
            return
        if enc<budget*0.3 and (rtt or 0)<120 and drop<0.05 and fb<self.ceiling*(0.8 if self.fps_first else 0.5):
            self.good+=1
            if self.good>=self.cd*self.good_mult and self.since>=self.cd:
                self.good=0;before=(self.fps,round(self.q,3),round(self.scale,3))
                if self.scale<1.0: self.scale=min(1.0,self.scale*1.2)
                elif self.fps_first and self.fps<15: self.fps=min(15,self.fps+2)
                elif self.q<0.75: self.q=min(0.75,self.q+0.05)
                elif self.fps<20: self.fps=min(20,self.fps+2)
                if (self.fps,round(self.q,3),round(self.scale,3))!=before:
                    self.since=0;self.changes.append((round(t,2),before,(self.fps,round(self.q,3),round(self.scale,3))))
            return
        self.good=0

def size_at(name,w,q,scale):
    # interpolate from measured table (nearest q, scale area ~ bytes scale^1.6 approx)
    qs=[0.35,0.5,0.62,0.75,0.85]; qq=min(qs,key=lambda x:abs(x-q))
    b,ms=results[(name,w,qq)]
    return b*(scale**1.6), ms*(scale**2)

def simulate(label,ctrl,scenario,seconds=12):
    # scenario(t)->(rtt,drop,content,width)
    t=0.0; frames=0; total_bytes=0
    while t<seconds:
        rtt,drop,content,width=scenario(t)
        fb,enc=size_at(content,width,ctrl.q,ctrl.scale)
        ctrl.observe(enc,rtt,drop,fb,t)
        frames+=1; total_bytes+=fb; t+=1/ctrl.fps
    print(f"\n[{label}] end fps={ctrl.fps} q={ctrl.q:.2f} scale={ctrl.scale:.2f} "
          f"avgMbps={total_bytes*8/seconds/1e6:.2f} changes={len(ctrl.changes)}")
    for c in ctrl.changes: print("   t=%.2fs %s -> %s"%c)
    return ctrl

OLD=lambda: Ctrl(140_000,8,3,0.08)
NEW=lambda: Ctrl(96_000,5,2,0.08,severe_mult=1.5,severe_step=0.12,fps_first=True,net_ms=450)

print("\n== Adaptive sim A: LAN good, code 1440 (rtt 30) ==")
simulate("old",OLD(),lambda t:(30,0,'code',1440))
simulate("new",NEW(),lambda t:(30,0,'code',1440))
print("\n== Adaptive sim B: photo/video window 1440 LAN (bytes pressure) ==")
simulate("old",OLD(),lambda t:(30,0,'photo',1440))
simulate("new",NEW(),lambda t:(30,0,'photo',1440))
print("\n== Adaptive sim C: weak net rtt 500 code 1280 ==")
simulate("old",OLD(),lambda t:(500,0,'code',1280))
simulate("new",NEW(),lambda t:(500,0,'code',1280))
print("\n== Adaptive sim D: recover: rtt 500 for 4s then 30, code 1280 ==")
simulate("old",OLD(),lambda t:((500 if t<4 else 30),0,'code',1280),seconds=16)
simulate("new",NEW(),lambda t:((500 if t<4 else 30),0,'code',1280),seconds=16)

print("\n== stats cadence / bitrate formula (current code) ==")
for label,actual_fps,avg_bytes in [('static heartbeat',0.5,29967),('dynamic',15,28744),('signaling trickle',2.5,64900)]:
    old_est=avg_bytes*15*8/1000; true=avg_bytes*actual_fps*8/1000
    print(f"{label}: stats every {30/actual_fps:.1f}s (30-frame rule); estBitrate old={old_est:.0f}kbps true={true:.0f}kbps ratio={old_est/true:.1f}x")
print(f"\nbench process peak RSS: {resource.getrusage(resource.RUSAGE_SELF).ru_maxrss/1024:.1f} MB (sandbox proxy only)")
# e2e latency budget estimate
print("\n== e2e latency budget (estimate, LAN) ==")
print("capture interval@15fps avg wait 33ms + encode ~5-15 + WS tx 30KB@50Mbps ~5 + decode/render ~16-33 => ~60-90ms typical, worst ~120ms")
print("signaling trickle: pacing wait avg 200ms (0-400) + chunk tx + ack path => frame age 250-600ms typical")
