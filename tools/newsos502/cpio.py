"""cpio.py list|extract file [outdir]: SVR4 newc (070701/070702) archive, tolerant of a cut end"""
import sys,os
def entries(d,start=None):
    p=d.find(b'070701') if start is None else start
    while 0<=p<len(d)-110:
        h=d[p:p+110]
        if h[:6] not in (b'070701',b'070702'):
            q=d.find(b'0707',p+1)
            if q<0: return
            p=q; continue
        f=[int(h[6+8*i:14+8*i],16) for i in range(13)]
        mode,size,nlen=f[1],f[6],f[11]
        nm=d[p+110:p+110+nlen-1].decode('latin1')
        ds=(p+110+nlen+3)&~3
        if nm=='TRAILER!!!': return
        yield nm,mode,size,d[ds:ds+size],ds+size<=len(d),p
        p=(ds+size+3)&~3
if __name__=='__main__':
    d=open(sys.argv[2],'rb').read()
    for nm,mode,size,data,ok,p in entries(d):
        if sys.argv[1]=='list': print('%06o %9d %s %s'%(mode,size,'ok' if ok else 'CUT',nm))
        else:
            out=os.path.join(sys.argv[3],nm.lstrip('/'))
            if (mode&0o170000)==0o040000: os.makedirs(out,exist_ok=True); continue
            os.makedirs(os.path.dirname(out),exist_ok=True)
            if (mode&0o170000)==0o100000: open(out,'wb').write(data)
