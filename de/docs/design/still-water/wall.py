import numpy as np, cv2, sys
W,H=2560,1440
def hexc(s): return np.array([int(s[i:i+2],16) for i in (1,3,5)],np.float32)/255
P={
'dusk':dict(sky=['#1d2b4f','#4a5486','#a5789a','#f0a184','#ffd3a1'],far='#dc9a92',near='#10192f',mist='#f3b295',sun='#fff0cf',deep='#14213f',sx=.69,sy=.335,glow=.55),
'day':dict(sky=['#6fa9d2','#9cc6dd','#c6dfe4','#ecead9','#fbeed6'],far='#b9d0d3',near='#2f6466',mist='#f1efe2',sun='#fffdf2',deep='#3f8792',sx=.36,sy=.33,glow=.42)}
def ridge(rng,rough,x):
    y=np.zeros_like(x)
    for o in range(9):
        f=1.3*2**o; y+=np.interp(x*f,np.arange(int(f)+4),rng.uniform(-1,1,int(f)+4))*rough**o if o>4 else np.sin(x*f*2.1+rng.uniform(0,6.3))*rough**o
    return y
def make(n):
    p=P[n];rng=np.random.default_rng(11)
    hz=int(H*.60); yy,xx=np.mgrid[0:H,0:W].astype(np.float32)
    t=np.clip(yy[:,0]/hz,0,1); st=np.stack([hexc(c) for c in p['sky']])
    sky=np.stack([np.interp(t,np.linspace(0,1,len(st)),st[:,k]) for k in range(3)],1)
    img=np.repeat(sky[:,None,:],W,1).astype(np.float32)
    d=np.hypot(xx-p['sx']*W,(yy-p['sy']*H))/H; sun=hexc(p['sun'])
    g=(np.exp(-d*5.5)*p['glow'])[...,None]; img=img*(1-g)+sun*g
    # soft long clouds
    noise=cv2.resize(rng.uniform(0,1,(26,9)).astype(np.float32),(W,H),interpolation=cv2.INTER_CUBIC)
    noise+=.5*cv2.resize(rng.uniform(0,1,(60,16)).astype(np.float32),(W,H),interpolation=cv2.INTER_CUBIC)
    c=(np.clip((noise-.85)*1.5,0,1)*np.exp(-((yy/H-.24)/.15)**2)*.38)[...,None]
    img=img*(1-c)+(sun*.55+hexc(p['mist'])*.45)*c
    s=np.clip((.043-d)*H/1.6,0,1)[...,None]; img=img*(1-s)+sun*s
    x=np.linspace(0,1,W,dtype=np.float32); L=7
    for i in range(L):
        k=i/(L-1); amp=H*(.052+.012*i); valley=(np.abs(x-.52)*2)**1.6
        top=hz-H*(.185-.022*i)-ridge(rng,.46+.02*i,x+i*3)*amp*.62-valley*H*(.03+.026*i)
        if i>=4: top=hz-(hz-top)*(1.2*np.tanh((valley*1.7+.08)/1.2))
        a=np.clip(yy-top[None,:],0,1)[...,None]
        col=hexc(p['far'])*(1-k**.8)+hexc(p['near'])*k**.8
        dep=np.clip((yy-top[None,:])/(hz-top[None,:]+1),0,1)
        m=((dep**1.7)*(.75-.5*k))[...,None]
        layer=col*(1-m)+hexc(p['mist'])*m
        img=img*(1-a)+layer*a
    # water: reflection with ripples that lengthen toward us
    wy=np.arange(H-hz,dtype=np.float32); dep=wy/(H-hz)
    nz=cv2.GaussianBlur(rng.normal(0,1,(H-hz,W)).astype(np.float32),(0,0),sigmaX=60,sigmaY=1.6); nz/=nz.std()
    nz2=cv2.GaussianBlur(rng.normal(0,1,(H-hz,W)).astype(np.float32),(0,0),sigmaX=170,sigmaY=6); nz2/=nz2.std()
    rip=nz*(1-dep[:,None])*.8+nz2*dep[:,None]*1.2
    sy=np.clip(hz-2-wy[:,None]*1.28-np.abs(rip)*(3+26*dep[:,None]),0,H-1).astype(np.float32)
    sx=(xx[hz:]+rip*(1+7*dep[:,None])).astype(np.float32)
    ref=cv2.remap(img.astype(np.float32),sx,sy,cv2.INTER_LINEAR,borderMode=cv2.BORDER_REFLECT)
    hot=np.clip((ref.mean(2)-.70)*5,0,1)[...,None]*(.7 if n=='dusk' else 0); ref=ref*(1-hot)+np.array([1,.74,.60],np.float32)*hot
    mix=((.10+.50*(1-hot[...,0]*.7))[...,None]*dep[:,None,None]**1.1 if 0 else (.10+.50*dep**1.1)[:,None,None]*(1-hot*.75)); w=ref*(1-mix)+hexc(p['deep'])*mix
    w+=np.clip(rip-.9,0,2)[...,None]*.028*sun
    img[hz:]=w
    line=np.exp(-((yy-hz)/9)**2)[...,None]*.35; img=img*(1-line)+hexc(p['mist'])*line
    v=1-.16*np.clip(np.hypot((xx/W-.5)*1.2,yy/H-.5)-.35,0,1)[...,None]
    out=np.clip(img*v*255+rng.uniform(-.8,.8,(H,W,1)),0,255).astype(np.uint8)
    cv2.imwrite(f'{n}.png',out[...,::-1]); cv2.imwrite(f'{n}-s.jpg',cv2.resize(out,(1280,720),interpolation=cv2.INTER_AREA)[...,::-1])
for n in P: make(n)
