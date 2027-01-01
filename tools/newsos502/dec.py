"""LZW (compress) decoder starting fresh at a byte offset, as after a CLEAR. Stops at a bad code."""
def decode(z, pos, maxbits=16, limit=None):
    nb=9; maxcode=511; free=257; tab=[bytes([i]) for i in range(256)]+[b'']
    out=bytearray(); prev=None; bp=pos*8; gstart=pos; ncode=0
    end=len(z)*8
    while bp+nb<=end:
        v=int.from_bytes(z[bp>>3:(bp>>3)+4],'little')>>(bp&7)&((1<<nb)-1); bp+=nb; ncode+=1
        if v==256:
            # skip to end of this group, restart at 9 bits
            gl=nb*8; used=bp-gstart*8; bp=gstart*8+((used+gl-1)//gl)*gl
            nb=9; maxcode=511; free=257; prev=None; del tab[257:]; gstart=bp>>3; ncode=0
            continue
        if v<len(tab) and (v<256 or v>=257): cur=tab[v]
        elif v==len(tab) and prev is not None: cur=prev+prev[:1]
        else: return out, bp>>3, 'bad code %d at bit %d'%(v,bp)
        if prev is not None and free<(1<<maxbits):
            tab.append(prev+cur[:1]); free+=1
        out+=cur; prev=cur
        if free>maxcode and nb<maxbits:
            gl=nb*8; used=bp-gstart*8; bp=gstart*8+((used+gl-1)//gl)*gl; gstart=bp>>3
            nb+=1; maxcode=(1<<nb)-1
        if limit and len(out)>=limit: return out,bp>>3,'limit'
    return out,bp>>3,'end'
