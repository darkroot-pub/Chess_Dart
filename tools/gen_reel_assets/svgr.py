"""Tiny SVG path rasteriser for the simple piece SVGs (M L H V C S Q T A Z, relative and absolute)."""
import re, math
import numpy as np
from PIL import Image, ImageDraw, ImageChops

NUM = re.compile(r'[-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?')

def tokens(d):
    for m in re.finditer(r'([MmLlHhVvCcSsQqTtAaZz])|([-+]?(?:\d*\.\d+|\d+\.?)(?:[eE][-+]?\d+)?)', d):
        if m.group(1): yield m.group(1)
        else: yield float(m.group(2))

def arc_points(x1,y1,rx,ry,phi,fa,fs,x2,y2,n=24):
    if rx==0 or ry==0: return [(x2,y2)]
    phi=math.radians(phi); c,s=math.cos(phi),math.sin(phi)
    dx,dy=(x1-x2)/2,(y1-y2)/2
    x1p=c*dx+s*dy; y1p=-s*dx+c*dy
    rx,ry=abs(rx),abs(ry)
    lam=(x1p**2)/(rx**2)+(y1p**2)/(ry**2)
    if lam>1: rx*=math.sqrt(lam); ry*=math.sqrt(lam)
    num=rx**2*ry**2-rx**2*y1p**2-ry**2*x1p**2
    den=rx**2*y1p**2+ry**2*x1p**2
    co=math.sqrt(max(0,num/den)) if den else 0
    if fa==fs: co=-co
    cxp=co*rx*y1p/ry; cyp=-co*ry*x1p/rx
    cx=c*cxp-s*cyp+(x1+x2)/2; cy=s*cxp+c*cyp+(y1+y2)/2
    def ang(ux,uy,vx,vy):
        a=math.atan2(ux*vy-uy*vx, ux*vx+uy*vy); return a
    th1=ang(1,0,(x1p-cxp)/rx,(y1p-cyp)/ry)
    dth=ang((x1p-cxp)/rx,(y1p-cyp)/ry,(-x1p-cxp)/rx,(-y1p-cyp)/ry)
    if not fs and dth>0: dth-=2*math.pi
    elif fs and dth<0: dth+=2*math.pi
    pts=[]
    for i in range(1,n+1):
        t=th1+dth*i/n
        x=c*rx*math.cos(t)-s*ry*math.sin(t)+cx
        y=s*rx*math.cos(t)+c*ry*math.sin(t)+cy
        pts.append((x,y))
    return pts

def bez(p0,p1,p2,p3,n=18):
    out=[]
    for i in range(1,n+1):
        t=i/n; u=1-t
        out.append((u**3*p0[0]+3*u*u*t*p1[0]+3*u*t*t*p2[0]+t**3*p3[0], u**3*p0[1]+3*u*u*t*p1[1]+3*u*t*t*p2[1]+t**3*p3[1]))
    return out

def parse_path(d):
    """returns list of subpaths, each a list of (x,y) and a closed flag"""
    toks=list(tokens(d)); i=0; cmd=None
    x=y=sx=sy=0.0; subs=[]; cur=[]; lastc=None; lastq=None
    def num():
        nonlocal i
        v=toks[i]; i+=1; return v
    while i<len(toks):
        if isinstance(toks[i],str): cmd=toks[i]; i+=1
        rel=cmd.islower(); C=cmd.upper()
        if C=='Z':
            if cur: subs.append((cur,True)); cur=[]
            x,y=sx,sy; lastc=lastq=None; continue
        if C=='M':
            nx,ny=num(),num()
            if rel: nx+=x; ny+=y
            if cur: subs.append((cur,False))
            x,y=nx,ny; sx,sy=x,y; cur=[(x,y)]; cmd='l' if rel else 'L'; lastc=lastq=None
        elif C=='L':
            nx,ny=num(),num()
            if rel: nx+=x; ny+=y
            x,y=nx,ny; cur.append((x,y)); lastc=lastq=None
        elif C=='H':
            nx=num(); x=nx+x if rel else nx; cur.append((x,y)); lastc=lastq=None
        elif C=='V':
            ny=num(); y=ny+y if rel else ny; cur.append((x,y)); lastc=lastq=None
        elif C=='C':
            a=[num() for _ in range(6)]
            if rel: a=[a[0]+x,a[1]+y,a[2]+x,a[3]+y,a[4]+x,a[5]+y]
            cur+=bez((x,y),(a[0],a[1]),(a[2],a[3]),(a[4],a[5])); lastc=(a[2],a[3]); x,y=a[4],a[5]; lastq=None
        elif C=='S':
            a=[num() for _ in range(4)]
            if rel: a=[a[0]+x,a[1]+y,a[2]+x,a[3]+y]
            c1=(2*x-lastc[0],2*y-lastc[1]) if lastc else (x,y)
            cur+=bez((x,y),c1,(a[0],a[1]),(a[2],a[3])); lastc=(a[0],a[1]); x,y=a[2],a[3]; lastq=None
        elif C=='Q':
            a=[num() for _ in range(4)]
            if rel: a=[a[0]+x,a[1]+y,a[2]+x,a[3]+y]
            c1=(x+2/3*(a[0]-x),y+2/3*(a[1]-y)); c2=(a[2]+2/3*(a[0]-a[2]),a[3]+2/3*(a[1]-a[3]))
            cur+=bez((x,y),c1,c2,(a[2],a[3])); lastq=(a[0],a[1]); x,y=a[2],a[3]; lastc=None
        elif C=='T':
            a=[num() for _ in range(2)]
            if rel: a=[a[0]+x,a[1]+y]
            q=(2*x-lastq[0],2*y-lastq[1]) if lastq else (x,y)
            c1=(x+2/3*(q[0]-x),y+2/3*(q[1]-y)); c2=(a[0]+2/3*(q[0]-a[0]),a[1]+2/3*(q[1]-a[1]))
            cur+=bez((x,y),c1,c2,(a[0],a[1])); lastq=q; x,y=a[0],a[1]; lastc=None
        elif C=='A':
            rx,ry,phi,fa,fs,nx,ny=[num() for _ in range(7)]
            if rel: nx+=x; ny+=y
            cur+=arc_points(x,y,rx,ry,phi,int(fa),int(fs),nx,ny); x,y=nx,ny; lastc=lastq=None
        else:
            raise ValueError(cmd)
    if cur: subs.append((cur,False))
    return subs

def render_svg(path, size=700, ss=3):
    """Returns (fill_mask, stroke_mask, white_fill, black_fill) as float arrays (size,size)."""
    import xml.etree.ElementTree as ET
    tree=ET.parse(path); root=tree.getroot()
    vb=[float(v) for v in root.attrib['viewBox'].split()]
    S=size*ss; sc=S/vb[2]
    fill=Image.new('L',(S,S),0); stroke=Image.new('L',(S,S),0)
    def walk(el,inh):
        st=dict(inh)
        for k in ('fill','stroke','stroke-width'):
            if k in el.attrib: st[k]=el.attrib[k]
        tag=el.tag.split('}')[-1]
        if tag=='path':
            subs=parse_path(el.attrib['d'])
            pxs=[([((px-vb[0])*sc,(py-vb[1])*sc) for px,py in pts],cl) for pts,cl in subs]
            nonlocal fill, stroke
            if st.get('fill','#000')!='none':
                mask=Image.new('L',(S,S),0)
                for pts,cl in pxs:
                    if len(pts)<3: continue
                    t=Image.new('L',(S,S),0); ImageDraw.Draw(t).polygon(pts,fill=255)
                    mask=ImageChops.difference(mask,t)
                fill=ImageChops.lighter(fill,mask)
            if st.get('stroke','none')!='none':
                sw=float(st.get('stroke-width','1'))
                sd=ImageDraw.Draw(stroke)
                for pts,cl in pxs:
                    p=pts+([pts[0]] if cl else [])
                    if len(p)>1: sd.line(p,fill=255,width=max(1,int(sw*sc)),joint='curve')
        for ch in el: walk(ch,st)
    walk(root,{'fill':'#000'})
    r=lambda im: np.asarray(im.resize((size,size),Image.LANCZOS),dtype=np.float32)/255
    return r(fill),r(stroke),None,None
