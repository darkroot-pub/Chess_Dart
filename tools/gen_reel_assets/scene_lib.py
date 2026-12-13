import numpy as np, cv2, math
from scipy import ndimage as ndi
from PIL import Image, ImageFilter
import svgr

PIECES='../../assets/pieces/cburnett/'
rng=np.random.default_rng(7)

def fbm(h,w,octaves=6,base=4,persist=0.5,seed=1):
    r=np.random.default_rng(seed); out=np.zeros((h,w),np.float32); amp=1.0; tot=0
    for o in range(octaves):
        n=base*(2**o)
        g=r.random((n+1,max(2,int(n*w/h)+1))).astype(np.float32)
        out+=amp*cv2.resize(g,(w,h),interpolation=cv2.INTER_CUBIC); tot+=amp; amp*=persist
    out/=tot; out-=out.min(); out/=out.max()+1e-6
    return out

def marble(h,w,seed=3,vein=0.9,freq=7.0):
    n=fbm(h,w,6,3,0.55,seed)
    n2=fbm(h,w,5,5,0.5,seed+11)
    xs=np.linspace(0,1,w,dtype=np.float32)[None,:]; ys=np.linspace(0,1,h,dtype=np.float32)[:,None]
    v=np.abs(np.sin((xs*freq*0.6+ys*freq*0.8+n*5.0)*math.pi))
    v=1-np.power(1-v,0.35)  # thin dark veins
    base=0.82+0.18*n2
    return np.clip(base-(1-v)*vein*0.35*(0.5+n),0,1)

def piece_sprite(code,size=520,tone='white',seed=0):
    f,s,w,b=svgr.render_svg(PIECES+code+'.svg',size,3)
    sil=np.clip(np.maximum(f,s),0,1)
    mask=sil>0.5
    dist=ndi.distance_transform_edt(mask)
    h=np.sqrt(np.clip(dist/(max(dist.max(),1)*0.30),0,1))
    h=ndi.gaussian_filter(h,size/120)
    gy,gx=np.gradient(h)
    k=size/9.0
    nx,ny,nz=-gx*k,-gy*k,np.ones_like(h)
    ln=np.sqrt(nx*nx+ny*ny+nz*nz); nx/=ln; ny/=ln; nz/=ln
    L=np.array([-0.55,-0.65,0.55]); L/=np.linalg.norm(L)
    diff=np.clip(nx*L[0]+ny*L[1]+nz*L[2],0,1)
    Hh=L+np.array([0,0,1.0]); Hh/=np.linalg.norm(Hh)
    spec=np.clip(nx*Hh[0]+ny*Hh[1]+nz*Hh[2],0,1)**(60 if tone=='black' else 28)
    rim=np.clip(1-nz,0,1)**2.2
    tex=marble(size,size,seed+5)
    if tone=='white':
        alb=np.stack([0.86*tex,0.88*tex,0.90*tex],-1)
        col=alb*(0.30+0.85*diff[...,None])+spec[...,None]*0.45+rim[...,None]*np.array([0.20,0.24,0.28])
    else:
        alb=np.stack([0.07+0.05*tex,0.075+0.055*tex,0.09+0.06*tex],-1)
        col=alb*(0.55+0.9*diff[...,None])+spec[...,None]*0.75+rim[...,None]*np.array([0.10,0.13,0.17])
    eng=ndi.gaussian_filter(s*(1-f*0.0),1.2)
    col*= (1-0.55*np.clip(eng,0,1))[...,None]
    a=ndi.gaussian_filter(sil,0.6)
    rgba=np.dstack([np.clip(col,0,1),a])
    # crop to bbox
    ys,xs=np.where(a>0.02); rgba=rgba[ys.min():ys.max()+1,xs.min():xs.max()+1]
    return rgba.astype(np.float32)
