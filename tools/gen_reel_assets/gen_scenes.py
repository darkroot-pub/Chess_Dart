import numpy as np, cv2, math, sys
from scipy import ndimage as ndi
from PIL import Image, ImageFilter
sys.path.insert(0,'.')
import scene_lib as S

W,H=1080,1920
FOG=np.array([0.52,0.60,0.68],np.float32)

def smooth(a,b,x): t=np.clip((x-a)/(b-a),0,1); return t*t*(3-2*t)

_marble_cache={}
def marble_map(seed=3):
    if seed not in _marble_cache: _marble_cache[seed]=S.marble(1536,1536,seed=seed,vein=1.0,freq=6.0)
    return _marble_cache[seed]

def render_floor(hy,fx,cam_h,cam_x=0.0,yaw=0.0,top_down=False,tile_px=190,rot=0.0,tile=1.0):
    ys,xs=np.mgrid[0:H,0:W].astype(np.float32)
    if top_down:
        c,s=math.cos(rot),math.sin(rot)
        x=(xs-W/2); y=(ys-H/2)
        u=(c*x+s*y)/tile_px+0.5; v=(-s*x+c*y)/tile_px+0.5
        d=np.full((H,W),5.0,np.float32)
    else:
        dy=np.maximum(ys-hy,0.7)
        d=cam_h*fx/dy
        wx=(xs-W/2)*d/fx+cam_x
        u=(wx*math.cos(yaw)+d*math.sin(yaw))/tile; v=(-wx*math.sin(yaw)+d*math.cos(yaw))/tile
    iu=np.floor(u).astype(np.int64); iv=np.floor(v).astype(np.int64)
    chk=((iu+iv)&1).astype(np.float32)
    fu=u-np.floor(u); fv=v-np.floor(v)
    edge=np.minimum(np.minimum(fu,1-fu),np.minimum(fv,1-fv))
    grout=smooth(0.0,0.02,edge)
    M=marble_map(3); M2=marble_map(9)
    mx=((u*260)%1536).astype(np.float32); my=((v*260+iu*37)%1536).astype(np.float32)
    t1=cv2.remap(M,mx,my,cv2.INTER_LINEAR,borderMode=cv2.BORDER_WRAP)
    t2=cv2.remap(M2,mx,my,cv2.INTER_LINEAR,borderMode=cv2.BORDER_WRAP)
    light=np.stack([0.78*t1,0.80*t1,0.83*t1],-1)
    dark=np.stack([0.060+0.07*t2,0.068+0.075*t2,0.085+0.085*t2],-1)
    col=np.where(chk[...,None]>0.5,light,dark)
    col*= (0.55+0.45*grout)[...,None]
    return col.astype(np.float32),d

def fog_amt(d,k=0.11): return 1-np.exp(-d*k)

def sprite_to_canvas(canvas,sp,x,ybase,height,blur=0,fog=0.0,alpha=1.0,flip=False,tint=None):
    h0,w0,_=sp.shape
    sc=height/h0; w=max(2,int(w0*sc)); h=max(2,int(height))
    rgba=cv2.resize(sp,(w,h),interpolation=cv2.INTER_AREA if sc<1 else cv2.INTER_CUBIC)
    rgb=rgba[...,:3]*(1-fog)+FOG*fog
    if tint is not None: rgb=rgb*tint
    a=rgba[...,3:4]*alpha
    if flip:
        rgb=rgb[::-1]; a=a[::-1]
        fade=np.linspace(0.55,0.0,h,dtype=np.float32)[:,None,None]
        a=a*fade
    pad=int(blur*3)+2
    big=np.zeros((h+2*pad,w+2*pad,4),np.float32)
    big[pad:pad+h,pad:pad+w,:3]=rgb; big[pad:pad+h,pad:pad+w,3:4]=a
    if blur>0.3:
        big[...,:3]=cv2.GaussianBlur(big[...,:3]*big[...,3:4],(0,0),blur)
        big[...,3]=cv2.GaussianBlur(big[...,3],(0,0),blur)
        big[...,:3]=big[...,:3]/np.maximum(big[...,3:4],1e-4)
    x0=int(x-w/2)-pad; y0=int((ybase-h) if not flip else ybase)-pad
    ya,yb=max(0,y0),min(H,y0+big.shape[0]); xa,xb=max(0,x0),min(W,x0+big.shape[1])
    if ya>=yb or xa>=xb: return
    sub=big[ya-y0:yb-y0,xa-x0:xb-x0]
    al=sub[...,3:4]
    canvas[ya:yb,xa:xb]=canvas[ya:yb,xa:xb]*(1-al)+sub[...,:3]*al

def sky(hy):
    ys=np.arange(H,dtype=np.float32)[:,None]
    g=np.clip(1-np.abs(ys-hy)/(H*0.42),0,1)**1.6
    base=FOG[None,None,:]*(0.40+0.75*g[...,None])
    return np.broadcast_to(base,(H,W,3)).copy()

def light_shafts(canvas,seed,origin=(-100,-150),n=7,strength=0.10,spread=1.0):
    r=np.random.default_rng(seed)
    layer=np.zeros((H,W),np.float32)
    for i in range(n):
        ang=math.radians(r.uniform(52,78)); wdt=r.uniform(40,150)*spread
        L=2600
        p0=origin; dx,dy=math.cos(ang),math.sin(ang); nx,ny=-dy,dx
        pts=np.array([[p0[0]+nx*wdt*0.2,p0[1]+ny*wdt*0.2],[p0[0]+dx*L+nx*wdt*3,p0[1]+dy*L+ny*wdt*3],[p0[0]+dx*L-nx*wdt*3,p0[1]+dy*L-ny*wdt*3],[p0[0]-nx*wdt*0.2,p0[1]-ny*wdt*0.2]],np.int32)
        tmp=np.zeros((H,W),np.float32); cv2.fillConvexPoly(tmp,pts,float(r.uniform(0.4,1.0)))
        layer+=tmp
    layer=cv2.GaussianBlur(layer,(0,0),38)
    n2=cv2.resize(S.fbm(60,34,4,3,0.6,seed+4),(W,H),interpolation=cv2.INTER_CUBIC)
    layer*=(0.55+0.9*n2)
    canvas+=layer[...,None]*np.array([0.95,1.0,1.05],np.float32)*strength

def fog_banks(canvas,seed,amount=0.35,y0=0.45,y1=0.9):
    n=cv2.resize(S.fbm(48,27,5,3,0.55,seed),(W,H),interpolation=cv2.INTER_CUBIC)
    ys=np.linspace(0,1,H,dtype=np.float32)[:,None]
    band=smooth(y0-0.1,y0+0.05,ys)*(1-smooth(y1-0.05,y1+0.1,ys))
    m=np.clip((n-0.35)*1.8,0,1)*band*amount
    canvas[:]=canvas*(1-m[...,None])+FOG*1.05*m[...,None]

def dust(canvas,seed,count=120,strength=0.55):
    r=np.random.default_rng(seed); lay=np.zeros((H,W),np.float32)
    for _ in range(count):
        x,y=r.integers(0,W),r.integers(0,H); rad=r.uniform(1.2,7)
        cv2.circle(lay,(int(x),int(y)),int(rad),float(r.uniform(0.3,1.0)),-1,cv2.LINE_AA)
    lay=cv2.GaussianBlur(lay,(0,0),1.6)
    canvas+=lay[...,None]*np.array([1,1,1.05],np.float32)*strength*0.45

def finish(canvas,seed,vig=0.55,grain=0.035,exposure=1.0,contrast=1.08):
    x=canvas*exposure
    x=np.clip((x-0.5)*contrast+0.5,0,1.4)
    yy,xx=np.mgrid[0:H,0:W].astype(np.float32)
    r=np.sqrt(((xx-W/2)/(W*0.75))**2+((yy-H*0.5)/(H*0.7))**2)
    x*= (1-vig*np.clip(r,0,1.2)**2.2)[...,None]
    g=np.random.default_rng(seed).normal(0,grain,(H,W,1)).astype(np.float32)
    x=x+g
    # soft highlight rolloff
    x=np.where(x>0.8,0.8+(x-0.8)/(1+4*(x-0.8)),x)
    return np.clip(x,0,1)

def make_piece_bank():
    bank={}
    for c in 'KQRBNP':
        bank['w'+c]=S.piece_sprite('w'+c,520,'white',seed=ord(c))
        bank['b'+c]=S.piece_sprite('b'+c,520,'black',seed=ord(c)+3)
    return bank

PH={'K':1.30,'Q':1.20,'R':0.82,'B':1.02,'N':0.95,'P':0.62}

def place(canvas,bank,code,wx,z,hy,fx,cam_h,focus,dofk=900,cam_x=0.0,fogk=0.11,reflect=True,boost=1.0):
    d=z
    ybase=hy+cam_h*fx/d
    x=W/2+(wx-cam_x)*fx/d
    height=PH[code[1]]*fx/d*boost
    blur=min(18.0,abs(1/d-1/focus)*dofk)
    fog=min(0.55,fog_amt(d,fogk)*0.75)
    sp=bank[code]
    if reflect:
        sprite_to_canvas(canvas,sp,x,ybase,height*0.92,blur=blur+2.5,fog=fog,alpha=0.7,flip=True)
    sprite_to_canvas(canvas,sp,x,ybase,height,blur=blur,fog=fog)
    # contact shadow
    return

def scene_a(bank,seed=11):
    hy=H*0.43; fx=1150; cam_h=0.55
    floor,d=render_floor(hy,fx,cam_h,cam_x=0.0,yaw=0.0,tile=0.55)
    fa=fog_amt(d,0.075)[...,None]
    cv_=floor*(1-fa)+FOG*fa
    ys=np.arange(H,dtype=np.float32)[:,None,None]
    refl=np.clip(1-(ys-hy)/(H*0.25),0,1)**2.2*0.45
    cv_=cv_+refl*FOG*0.9
    canvas=np.where((ys>hy+1),cv_,sky(hy)[...,:]).astype(np.float32)
    types=['R','N','B','Q','K','B','N','R']
    items=[]
    for k in range(8):
        z=2.6+k*0.95
        items.append(('w'+types[k],-0.95,z)); items.append(('b'+types[k],0.95,z+0.1))
        items.append(('wP',-0.45,z)); items.append(('bP',0.45,z+0.05))
    items.append(('wN',-0.38,1.7))
    items.sort(key=lambda t:-t[2])
    for code,wx,z in items:
        place(canvas,bank,code,wx,z,hy,fx,cam_h,focus=4.6,dofk=150,fogk=0.075,boost=0.9)
    fog_banks(canvas,seed,0.38,0.40,0.80)
    light_shafts(canvas,seed,n=8,strength=0.12)
    dust(canvas,seed,120)
    return finish(canvas,seed,vig=0.58,exposure=1.12)

def scene_b(bank,seed=21):
    hy=H*0.40; fx=1300; cam_h=0.50
    floor,d=render_floor(hy,fx,cam_h,cam_x=0.4,yaw=0.22)
    fa=fog_amt(d,0.10)[...,None]
    cv_=floor*(1-fa)+FOG*fa
    ys=np.arange(H,dtype=np.float32)[:,None,None]
    cv_=cv_+np.clip(1-(ys-hy)/(H*0.2),0,1)**2.4*0.5*FOG
    canvas=np.where((ys>hy+1),cv_,sky(hy)).astype(np.float32)
    items=[]
    r=np.random.default_rng(seed)
    codes=['wR','bN','wB','bQ','wK','bB','wN','bR','wP','bP','wP','bP']
    for i in range(14):
        c=codes[i%len(codes)]
        items.append((c,float(r.uniform(-3.2,3.6)),float(r.uniform(3.6,12))))
    items.append(('bR',-0.55,1.45))
    items.append(('wN',1.15,2.8))
    items.sort(key=lambda t:-t[2])
    for code,wx,z in items:
        place(canvas,bank,code,wx,z,hy,fx,cam_h,focus=1.5,dofk=520,cam_x=0.4,reflect=True)
    fog_banks(canvas,seed,0.45,0.42,0.9)
    light_shafts(canvas,seed,origin=(900,-180),n=6,strength=0.10)
    dust(canvas,seed,180,0.7)
    return finish(canvas,seed,vig=0.66,exposure=1.0)

def scene_c(bank,seed=31):
    floor,d=render_floor(0,0,0,top_down=True,tile_px=205,rot=math.radians(-14))
    canvas=floor.copy()*0.75
    r=np.random.default_rng(seed)
    # pools of light and dark
    yy,xx=np.mgrid[0:H,0:W].astype(np.float32)
    spot=np.exp(-(((xx-W/2)/430)**2+((yy-H*0.5)/430)**2))
    canvas=canvas*(0.35+0.95*spot[...,None])+FOG*0.06
    names=['wK','bQ','wR','bB','wN','bP','wP','bN','wB','bR','wQ','bK','wP','bP','wR','bB']
    pos=[]
    tries=0
    while len(pos)<16 and tries<400:
        tries+=1
        x,y=r.uniform(60,W-60),r.uniform(80,H-80)
        if ((x-W/2)/390)**2+((y-H*0.5)/390)**2<1.0: continue
        if any((x-a)**2+(y-b)**2<(230**2) for a,b in pos): continue
        pos.append((x,y))
    for i,(x,y) in enumerate(pos):
        sp=bank[names[i%len(names)]]
        h0=sp.shape[0]; hh=r.uniform(240,330)
        sc=hh/h0
        im=cv2.resize(sp,(max(2,int(sp.shape[1]*sc)),int(hh)),interpolation=cv2.INTER_AREA)
        ang=r.uniform(-180,180)
        hh_,ww_=im.shape[:2]; pad=int(max(hh_,ww_)*0.6)
        big=np.zeros((hh_+2*pad,ww_+2*pad,4),np.float32); big[pad:pad+hh_,pad:pad+ww_]=im
        M=cv2.getRotationMatrix2D((big.shape[1]/2,big.shape[0]/2),ang,1.0)
        rot=cv2.warpAffine(big,M,(big.shape[1],big.shape[0]),flags=cv2.INTER_CUBIC)
        dist_c=math.hypot(x-W/2,y-H/2)/900
        bl=0.8+3.5*dist_c
        rgb=rot[...,:3]; a=rot[...,3]
        sh=cv2.GaussianBlur(a,(0,0),11)*0.55
        rgb=rgb*(1-0.25*dist_c)
        if bl>0.5:
            pre=rgb*a[...,None]; pre=cv2.GaussianBlur(pre,(0,0),bl); a2=cv2.GaussianBlur(a,(0,0),bl); rgb=pre/np.maximum(a2[...,None],1e-4); a=a2
        x0=int(x-rot.shape[1]/2); y0=int(y-rot.shape[0]/2)
        def comp(src_rgb,src_a,ox,oy,col=None):
            ya,yb=max(0,y0+oy),min(H,y0+oy+src_a.shape[0]); xa,xb=max(0,x0+ox),min(W,x0+ox+src_a.shape[1])
            if ya>=yb or xa>=xb: return
            sa=src_a[ya-(y0+oy):yb-(y0+oy),xa-(x0+ox):xb-(x0+ox),None]
            sr=(src_rgb[ya-(y0+oy):yb-(y0+oy),xa-(x0+ox):xb-(x0+ox)] if col is None else col)
            canvas[ya:yb,xa:xb]=canvas[ya:yb,xa:xb]*(1-sa)+sr*sa
        comp(None,sh,18,26,col=np.zeros(3,np.float32))
        comp(rgb,a,0,0)
    fog_banks(canvas,seed,0.55,0.0,1.0)
    dust(canvas,seed,220,0.8)
    light_shafts(canvas,seed,origin=(540,-300),n=5,strength=0.08,spread=1.6)
    return finish(canvas,seed,vig=0.7,exposure=1.15,grain=0.04)

def save(img,path,q=82):
    Image.fromarray((img*255).astype(np.uint8)).save(path,quality=q,optimize=True)

if __name__=='__main__':
    bank=make_piece_bank()
    import os; os.makedirs('out',exist_ok=True)
    which=sys.argv[1:] or ['a','b','c']
    if 'a' in which: save(scene_a(bank),'out/intro_a.jpg')
    if 'b' in which: save(scene_b(bank),'out/intro_b.jpg')
    if 'c' in which: save(scene_c(bank),'out/intro_c.jpg')
    print('done')
