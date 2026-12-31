import zlib, struct, os, math
W=H=1024
# polygons: thick diagonal, thin diagonal, serif caps
polys=[
 [(205,175),(435,175),(825,850),(595,850)],
 [(700,175),(825,175),(330,850),(205,850)],
 [(185,175),(455,175),(455,205),(185,205)],
 [(575,175),(845,175),(845,205),(575,205)],
 [(185,820),(350,820),(350,850),(185,850)],
 [(575,820),(845,820),(845,850),(575,850)],
]
def inside(x,y,poly):
    c=False; n=len(poly); j=n-1
    for i in range(n):
        xi,yi=poly[i]; xj,yj=poly[j]
        if ((yi>y)!=(yj>y)) and (x < (xj-xi)*(y-yi)/(yj-yi)+xi): c=not c
        j=i
    return c
# precompute row spans via scanline intersections for speed
spans=[[] for _ in range(H)]
for poly in polys:
    rows=[[] for _ in range(H)]
    n=len(poly)
    for i in range(n):
        x1,y1=poly[i]; x2,y2=poly[(i+1)%n]
        if y1==y2: continue
        ymin,ymax=min(y1,y2),max(y1,y2)
        for y in range(max(0,ymin),min(H,ymax)):
            x=x1+(x2-x1)*(y+0.5-y1)/(y2-y1)
            rows[y].append(x)
    for y in range(H):
        xs=sorted(rows[y])
        for i in range(0,len(xs)-1,2): spans[y].append((xs[i],xs[i+1]))
def coverage(x,y):
    # 2x2 supersample approx using span distance
    cov=0.0
    for dx in (0.25,0.75):
        px=x+dx
        for a,b in spans[y]:
            if a<=px<=b: cov+=0.5; break
    return cov
raw=bytearray()
for y in range(H):
    raw.append(0)
    t=y/(H-1)
    if t<0.5: a,b,u=(246,232,196),(224,168,62),t*2
    else: a,b,u=(224,168,62),(150,96,24),(t-0.5)*2
    gold=tuple(int(a[i]+(b[i]-a[i])*u) for i in range(3))
    for x in range(W):
        # background with subtle radial glow
        dx=(x-512)/512; dy=(y-512)/512; d2=dx*dx+dy*dy
        glow=max(0.0,1-d2)*38
        r,g,bl=int(7+glow*0.9),int(6+glow*0.62),int(5+glow*0.22)
        # hairline rounded frame
        m=46; rad=150
        # distance to rounded rect border approx
        qx=abs(x-512)-(512-m-rad); qy=abs(y-512)-(512-m-rad)
        ax,ay=max(qx,0),max(qy,0)
        dist=math.hypot(ax,ay)+min(max(qx,qy),0)-rad
        if abs(dist)<1.6: r,g,bl=150,108,42
        cov=coverage(x,y)
        if cov>0:
            r=int(r+(gold[0]-r)*cov); g=int(g+(gold[1]-g)*cov); bl=int(bl+(gold[2]-bl)*cov)
        raw+=bytes((r,g,bl))
def chunk(t,data):
    c=t+data; return struct.pack('>I',len(data))+c+struct.pack('>I',zlib.crc32(c)&0xffffffff)
png=b'\x89PNG\r\n\x1a\n'+chunk(b'IHDR',struct.pack('>IIBBBBB',W,H,8,2,0,0,0))+chunk(b'IDAT',zlib.compress(bytes(raw),6))+chunk(b'IEND',b'')
root=os.environ.get('SRCROOT', os.path.join(os.path.dirname(os.path.abspath(__file__)),'..'))
out=os.path.join(root,'EH12GoldBot/Assets.xcassets/EH12XIcon.appiconset/eh12-x-icon-1024.png')
os.makedirs(os.path.dirname(out),exist_ok=True)
open(out,'wb').write(png)
print('icon written',out,len(png))
