"""split.py in.tap outprefix : write each tape file, bad records as 512 zero bytes; print bad map"""
import struct,sys
d=open(sys.argv[1],'rb').read(); pre=sys.argv[2]
p=f=r=0; cur=bytearray(); bad=[]
while p<len(d):
    n=struct.unpack_from('<I',d,p)[0]
    if n==0:
        p+=4
        if r==0: break
        open('%s%02d'%(pre,f),'wb').write(cur); f+=1; r=0; cur=bytearray(); continue
    if n==0xFFFF:
        bad.append((f,r,len(cur))); cur+=bytes(512); p+=8; r+=1; continue
    assert n==512,(p,n)
    cur+=d[p+4:p+4+n]; p+=8+n; r+=1
print(f,'files; bad (file,record,offset):',bad)
